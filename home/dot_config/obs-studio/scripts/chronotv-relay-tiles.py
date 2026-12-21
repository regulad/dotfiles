"""Tile an srtrelay's streams in OBS. ChronoTV handles timing and playback."""

import json
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from http.client import HTTPException
from math import ceil
from time import monotonic
from urllib.parse import quote, urlsplit
from urllib.request import urlopen

import obspython as obs

RECEIVER = "chronotv_receiver"
# The Lua script saved this private setting on each receiver. Keep those tiles.
MARK = "chronotv_relay_tiles_stream"
GRACE_POLLS = 3
MAX_BODY = 4 * 1024 * 1024
DEFAULT_PORT = 1337

pool = relay = None
warnings = {}


def warn(key, message):
    if warnings.get(key) != message:
        obs.script_log(obs.LOG_WARNING, message)
        warnings[key] = message


def fetch(api, prefix):
    """The only work on the background thread. Never call OBS from here."""
    with urlopen(api + "/streams", timeout=2) as response:
        body = response.read(MAX_BODY + 1)
    if len(body) > MAX_BODY:
        raise ValueError("oversized response")
    streams = json.loads(body)
    if streams is None:  # srtrelay can return null when no one is sending.
        return set()
    if not isinstance(streams, list):
        raise TypeError("expected a list of streams")
    names = set()
    for stream in streams:
        name = stream.get("name") if isinstance(stream, dict) else None
        if not isinstance(name, str) or not name or "\0" in name:
            raise ValueError("invalid stream name")
        if name.startswith(prefix):
            names.add(name)
    return names


@contextmanager
def data(settings):
    try:
        yield settings
    finally:
        obs.obs_data_release(settings)


def tile_stream(source):
    if source and obs.obs_source_get_unversioned_id(source) == RECEIVER:
        with data(obs.obs_source_get_private_settings(source)) as settings:
            return obs.obs_data_get_string(settings, MARK)


def add_tile(scene, stream, url, mute):
    name = stream + " (relay)"
    source = obs.obs_get_source_by_name(name)
    try:
        if source:
            if tile_stream(source) != stream:
                warn(name, f'A source named "{name}" already exists. Skipping this tile.')
                return None
        else:
            with data(obs.obs_data_create()) as settings:
                obs.obs_data_set_string(settings, "url", url)
                source = obs.obs_source_create(RECEIVER, name, settings, None)
            if not source:
                warn(name, f'Could not create a receiver for "{stream}"')
                return None
            with data(obs.obs_source_get_private_settings(source)) as private:
                obs.obs_data_set_string(private, MARK, stream)
            if mute:
                obs.obs_source_set_muted(source, True)
        warnings.pop(name, None)
        obs.script_log(obs.LOG_INFO, f'Tiling stream "{stream}" as "{name}"')
        return obs.obs_scene_add(scene, source)
    finally:
        if source:
            obs.obs_source_release(source)


def aim_tile(item, url):
    source = obs.obs_sceneitem_get_source(item)
    with data(obs.obs_source_get_settings(source)) as settings:
        if obs.obs_data_get_string(settings, "url") == url:
            return
    with data(obs.obs_data_create()) as update:
        obs.obs_data_set_string(update, "url", url)
        obs.obs_source_update(source, update)


def grid(n, width, height):
    """Largest centered 16:9 boxes, preferring more columns on ties."""
    if not n:
        return
    w = 0
    for c in range(1, n + 1):
        r = ceil(n / c)
        size = min(width / c, height / r * 16 / 9)
        if size >= w - 1e-6:
            cols, rows, w = c, r, size
    h = w * 9 / 16
    top = (height - rows * h) / 2
    for i in range(n):
        row, col = divmod(i, cols)
        left = (width - min(cols, n - row * cols) * w) / 2
        # Round shared edges together, including on odd-sized canvases.
        x, y = int(left + col * w + 0.5), int(top + row * h + 0.5)
        right, bottom = int(left + (col + 1) * w + 0.5), int(top + (row + 1) * h + 0.5)
        yield x, y, right - x, bottom - y


def lay_out(tiles, layout):
    width, height, streams = layout
    for stream, (x, y, w, h) in zip(streams, grid(len(streams), width, height)):
        item = tiles[stream]
        pos, bounds = obs.vec2(), obs.vec2()
        obs.vec2_set(pos, x, y)
        obs.vec2_set(bounds, w, h)
        obs.obs_sceneitem_set_rot(item, 0)
        obs.obs_sceneitem_set_alignment(item, 5)  # OBS_ALIGN_LEFT | OBS_ALIGN_TOP
        obs.obs_sceneitem_set_pos(item, pos)
        obs.obs_sceneitem_set_bounds_type(item, obs.OBS_BOUNDS_SCALE_INNER)
        obs.obs_sceneitem_set_bounds_alignment(item, 0)  # OBS_ALIGN_CENTER
        obs.obs_sceneitem_set_bounds(item, bounds)


class Relay:
    def __init__(self, settings, api, host):
        self.api = api
        address = obs.obs_data_get_string(settings, "srt").strip().removeprefix("srt://")
        self.srt = address.rstrip("/") or f"{host}:{DEFAULT_PORT}"
        self.password = obs.obs_data_get_string(settings, "password")
        if "/" in self.password:
            warn("password", "The play password can't contain a slash, so it isn't used")
            self.password = ""
        else:
            warnings.pop("password", None)
        self.prefix = obs.obs_data_get_string(settings, "prefix")
        self.scene = obs.obs_data_get_string(settings, "scene")
        self.interval = max(1, obs.obs_data_get_int(settings, "interval"))
        self.mute = obs.obs_data_get_bool(settings, "mute")
        self.missing = Counter()
        self.layout = self.request = None
        self.next_poll = 0

    def url(self, stream):
        # FFmpeg decodes the query, including '+' as space. Keep the ID's slashes.
        stream_id = "play/" + stream
        if self.password:
            stream_id += "/" + self.password
        return f"srt://{self.srt}?streamid={quote(stream_id)}"

    def reconcile(self, streams):
        if not obs.obs_source_get_display_name(RECEIVER):
            warn("receiver", "ChronoTV isn't loaded. No receiver is available to tile.")
            return
        warnings.pop("receiver", None)
        with ExitStack() as refs:
            source = obs.obs_get_source_by_name(self.scene)
            if source:
                refs.callback(obs.obs_source_release, source)
            scene = obs.obs_scene_from_source(source) if source else None
            if not scene:
                warn("scene", f'There is no scene named "{self.scene}"')
                return
            warnings.pop("scene", None)
            items = obs.obs_scene_enum_items(scene)
            refs.callback(obs.sceneitem_list_release, items)
            tiles = {}
            changed = False
            for item in items:
                stream = tile_stream(obs.obs_sceneitem_get_source(item))
                if not stream:
                    continue
                # A changed filter takes effect without waiting for reconnects.
                if stream in tiles or not stream.startswith(self.prefix):
                    obs.obs_sceneitem_remove(item)
                    changed = True
                else:
                    tiles[stream] = item

            for stream in tiles.keys() - streams:
                self.missing[stream] += 1
                if self.missing[stream] >= GRACE_POLLS:
                    obs.script_log(obs.LOG_INFO, f'Removing tile for "{stream}"')
                    obs.obs_sceneitem_remove(tiles.pop(stream))
                    del self.missing[stream]
                    changed = True
            for stream in sorted(streams):
                self.missing.pop(stream, None)
                url = self.url(stream)
                if stream not in tiles:
                    item = add_tile(scene, stream, url, self.mute)
                    if not item:
                        continue
                    tiles[stream] = item
                    changed = True
                aim_tile(tiles[stream], url)

            # Preserve manual moves until the canvas or the set of tiles changes.
            video = obs.obs_video_info()
            if tiles and obs.obs_get_video_info(video):
                layout = video.base_width, video.base_height, tuple(sorted(tiles))
                if changed or layout != self.layout:
                    lay_out(tiles, layout)
                    self.layout = layout

    def poll(self):
        if self.request:
            if not self.request.done():
                return
            request, self.request = self.request, None
            try:
                streams = request.result()
            except (OSError, HTTPException, ValueError, TypeError, RecursionError) as error:
                # Don't log URLs or count failed polls toward tile removal.
                warn("api", f"Could not read the relay's stream list ({type(error).__name__})")
            else:
                if warnings.pop("api", None):
                    obs.script_log(obs.LOG_INFO, "The relay's API answers again")
                self.reconcile(streams)

        now = monotonic()
        if now >= self.next_poll:
            self.next_poll = now + self.interval
            self.request = pool.submit(fetch, self.api, self.prefix)


def poll():
    if relay and relay.scene:
        relay.poll()


def script_description():
    return (
        "<b>ChronoTV relay tiles</b><br>Tiles srtrelay streams as ChronoTV "
        "Receivers in the scene you pick. ChronoTV's clock slide "
        "sets how far behind real time they all are."
    )


def script_properties():
    props = obs.obs_properties_create()
    api = obs.obs_properties_add_text(props, "api", "Relay API URL", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(api, "srtrelay's API, such as http://relay.example:8080")
    srt = obs.obs_properties_add_text(props, "srt", "Relay SRT address", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(
        srt, f"host:port, or leave empty for the API host on port {DEFAULT_PORT}"
    )
    password = obs.obs_properties_add_text(
        props, "password", "Play password", obs.OBS_TEXT_PASSWORD
    )
    obs.obs_property_set_long_description(
        password, "Use play/<stream>/<password>, or leave empty for play/<stream>"
    )
    prefix = obs.obs_properties_add_text(props, "prefix", "Stream prefix", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(
        prefix, "Match the start of each stream name, including case. Leave blank for all streams."
    )
    scene = obs.obs_properties_add_list(
        props, "scene", "Scene", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING
    )
    for name in obs.obs_frontend_get_scene_names() or []:
        obs.obs_property_list_add_string(scene, name, name)
    obs.obs_properties_add_int(props, "interval", "Ask the relay every (s)", 1, 60, 1)
    obs.obs_properties_add_bool(props, "mute", "Mute new tiles")
    return props


def script_defaults(settings):
    obs.obs_data_set_default_int(settings, "interval", 3)
    obs.obs_data_set_default_bool(settings, "mute", True)


def script_update(settings):
    global relay
    # A running request can finish, but its old Relay can no longer be polled.
    if relay and relay.request:
        relay.request.cancel()
    relay = None
    api = obs.obs_data_get_string(settings, "api").strip().rstrip("/")
    if not api:
        return
    try:
        url = urlsplit(api)
        host = url.hostname
        if url.scheme not in ("http", "https") or not host or any(c.isspace() for c in api):
            raise ValueError
    except ValueError:
        warn("config", "Enter the relay's HTTP or HTTPS API URL")
        return
    warnings.pop("config", None)
    relay = Relay(settings, api, f"[{host}]" if ":" in host else host)


def on_event(event):
    if event in (
        obs.OBS_FRONTEND_EVENT_SCENE_COLLECTION_CHANGING,
        obs.OBS_FRONTEND_EVENT_SCRIPTING_SHUTDOWN,
        obs.OBS_FRONTEND_EVENT_EXIT,
    ):
        obs.timer_remove(poll)


def script_load(settings):
    global pool
    pool = ThreadPoolExecutor(max_workers=1)
    obs.obs_frontend_add_event_callback(on_event)
    obs.timer_add(poll, 250)


def script_unload():
    obs.timer_remove(poll)
    # A worker finishing a slow read owns no OBS references. Don't block the UI.
    pool.shutdown(wait=False, cancel_futures=True)
