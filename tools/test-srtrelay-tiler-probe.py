"""tools/test-srtrelay-tiler.py loads this into its OBS, beside the srtrelay tiler.

It records the tiler's scene twice a second, and makes the changes that the test asks for. It
loads its own copy of the tiler, for the functions that tell its items apart.
"""

import importlib.util
import json
import traceback
from pathlib import Path
from time import monotonic
from types import ModuleType

import obspython as obs

options = {}
tiler: ModuleType  # loaded by script_load
done = 0


def load_tiler():
    spec = importlib.util.spec_from_file_location("tiler_copy", options["tiler"])
    assert spec and spec.loader
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def write(record):
    with open(options["records"], "a", encoding="utf-8") as records:
        records.write(json.dumps({"t": monotonic()} | record) + "\n")


def with_scene(action):
    """Call action(scene, items) on the tiler's scene. The items are bottom first."""
    source = obs.obs_get_source_by_name(options["scene"])
    if not source:
        return None
    scene = obs.obs_scene_from_source(source)
    items = obs.obs_scene_enum_items(scene)
    try:
        return action(scene, items)
    finally:
        obs.sceneitem_list_release(items)
        obs.obs_source_release(source)


def describe(item):
    source = obs.obs_sceneitem_get_source(item)
    pos, bounds = obs.vec2(), obs.vec2()
    obs.obs_sceneitem_get_pos(item, pos)
    obs.obs_sceneitem_get_bounds(item, bounds)
    with tiler.data(obs.obs_source_get_settings(source)) as settings:
        color = obs.obs_data_get_int(settings, "color")
    return {
        "name": obs.obs_source_get_name(source),
        "stream": tiler.tile_stream(source),
        "border": bool(tiler.is_border(source)),
        "muted": obs.obs_source_muted(source),
        "box": [pos.x, pos.y, bounds.x, bounds.y],
        "stretched": obs.obs_sceneitem_get_bounds_type(item) == obs.OBS_BOUNDS_STRETCH,
        "color": color,
    }


def snapshot():
    return with_scene(lambda _, items: [describe(item) for item in items])


def toggle():
    """Whether "Mute new tiles" is enabled when the settings open, and after a click on cycling.

    First with cycling saved on, then with it saved off.
    """
    other = load_tiler()
    enabled = []
    for cycling in (True, False):
        settings = obs.obs_data_create_from_json(options["settings"])
        obs.obs_data_set_bool(settings, "cycle", cycling)
        other.script_update(settings)
        props = other.script_properties()  # all that opening Tools -> Scripts does
        mute = obs.obs_properties_get(props, "mute")
        enabled.append(obs.obs_property_enabled(mute))
        obs.obs_data_set_bool(settings, "cycle", not cycling)
        obs.obs_properties_apply_settings(props, settings)  # as a click does
        enabled.append(obs.obs_property_enabled(mute))
        obs.obs_properties_destroy(props)
        obs.obs_data_release(settings)
    return enabled


def background():
    """Add a background under everything, and put the border over everything."""

    def rearrange(scene, _):
        kind = obs.obs_get_latest_input_type_id("color_source")
        source = obs.obs_source_create(kind, "background", None, None)
        obs.obs_sceneitem_set_order(obs.obs_scene_add(scene, source), obs.OBS_ORDER_MOVE_BOTTOM)
        obs.obs_source_release(source)
        border = obs.obs_scene_find_source(scene, tiler.BORDER_NAME)
        obs.obs_sceneitem_set_order(border, obs.OBS_ORDER_MOVE_TOP)

    with_scene(rearrange)


def cycle_off():
    """The scene as a tiler with cycling off leaves it."""
    other = load_tiler()
    settings = obs.obs_data_create_from_json(options["settings"])
    other.script_defaults(settings)
    obs.obs_data_set_bool(settings, "cycle", False)
    other.script_update(settings)
    other.relay.reconcile()
    obs.obs_data_release(settings)
    return snapshot()


def strip(stream):
    """Take the stream's tile off the audio mixer."""

    def deactivate(_, items):
        for item in items:
            source = obs.obs_sceneitem_get_source(item)
            if tiler.tile_stream(source) == stream:
                obs.obs_source_set_audio_active(source, False)

    with_scene(deactivate)


def hardware():
    """The `hw_decode` that the tiler gives a new tile, or None where it leaves it alone.

    For each kind of tile, with the toggle left at its default, on and off, in a scene of its
    own. Receivers are left out where ChronoTV isn't loaded.
    """
    other = load_tiler()
    # A scene of the collection: making one here, from a timer, hangs OBS 33.0.3.
    holder = obs.obs_get_source_by_name(options["hardware_scene"])
    scene = obs.obs_scene_from_source(holder)
    found = {}
    kinds = [other.MEDIA] + ([other.RECEIVER] if other.chronotv_loaded() else [])
    for kind in kinds:
        for choice in (None, True, False):
            settings = obs.obs_data_create_from_json(options["settings"])
            other.script_defaults(settings)
            obs.obs_data_set_string(settings, "scene", options["hardware_scene"])
            obs.obs_data_set_bool(settings, "cycle", False)
            obs.obs_data_set_bool(settings, "use_chronotv", kind == other.RECEIVER)
            if choice is not None:
                obs.obs_data_set_bool(settings, "hw_decode", choice)
            other.script_update(settings)
            other.relay.reconcile({f"hw-{choice}"})  # a new source each time
            items = obs.obs_scene_enum_items(scene)
            (item,) = items
            source = obs.obs_sceneitem_get_source(item)
            assert obs.obs_source_get_unversioned_id(source) == kind
            with tiler.data(obs.obs_source_get_settings(source)) as made:
                chosen = obs.obs_data_has_user_value(made, "hw_decode")
                value = obs.obs_data_get_bool(made, "hw_decode") if chosen else None
            found[f"{kind} {choice}"] = value
            obs.obs_sceneitem_remove(item)
            obs.sceneitem_list_release(items)
            obs.obs_data_release(settings)
    obs.obs_source_release(holder)
    return found


COMMANDS = {
    "toggle": toggle,
    "background": background,
    "cycle-off": cycle_off,
    "strip": strip,
    "hardware": hardware,
}


def record():
    items = snapshot()
    if items is not None:
        write({"items": items})


def run_commands():
    global done
    path = Path(options["commands"])
    if not path.exists():
        return
    lines = path.read_text().split("\n")[:-1]
    # Count a command before running it, so that one that raises isn't run again.
    while done < len(lines):
        line = lines[done]
        done += 1
        name, *arguments = line.split()
        try:
            write({"done": line, "result": COMMANDS[name](*arguments)})
        except Exception:  # noqa: BLE001 -- whatever it is, the test reports it
            # OBS keeps a script's traceback out of its log file.
            write({"done": line, "error": traceback.format_exc()})


def script_load(settings):
    global tiler
    for key in ("tiler", "records", "commands", "scene", "hardware_scene", "settings"):
        options[key] = obs.obs_data_get_string(settings, key)
    tiler = load_tiler()
    write({"border_color": tiler.DEFAULT_BORDER})
    obs.timer_add(record, 500)
    obs.timer_add(run_commands, 250)
