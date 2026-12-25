# SPDX-FileCopyrightText: 2026 Parker Wahle
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# The notice is from LICENSE.md, "How to Apply These Terms to Your New Programs".
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as
# published by the Free Software Foundation, either version 3 of the
# License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.
"""srtrelay tiler: tile an srtrelay's streams in OBS."""

import json
from collections import Counter, namedtuple
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from http.client import HTTPException
from math import ceil, sqrt
from time import monotonic
from urllib.parse import quote, urlsplit
from urllib.request import urlopen

import obspython as obs

RECEIVER = "chronotv_receiver"
MEDIA = "ffmpeg_source"  # OBS's Media Source
# Each kind of tile's URL setting and name suffix. The names differ, so that switching kinds
# can't pick up a tile of the other kind that OBS hasn't destroyed yet.
KINDS = {RECEIVER: ("url", " (relay)"), MEDIA: ("input", " (relay media)")}
# The Lua script saved this private setting on each receiver. Keep those tiles.
MARK = "chronotv_relay_tiles_stream"
GRACE_POLLS = 3
MAX_BODY = 4 * 1024 * 1024
DEFAULT_PORT = 1337
MAX_CANVAS = 32 * 1024  # OBS_SIZE_MAX in libobs/obs.c, OBS 33.0.3
# 2000%, the top of OBS's Advanced Audio Properties (OBSAdvAudioCtrl.cpp, OBS 33.0.3).
MAX_VOLUME = 20.0
# The color source that borders the playing tile, and the private setting that marks it.
BORDER_NAME = "srtrelay tiler border"
BORDER_MARK = "srtrelay_tiler_border"
DEFAULT_BORDER = 0xFF0000FF  # opaque red: OBS's colors are 0xAABBGGRR
DEFAULT_CYCLE = 20  # seconds
AREA_KEYS = ("area_x", "area_y", "area_width", "area_height")
SOURCE_URL = (
    "https://github.com/regulad/dotfiles/blob/master/"
    "home/dot_config/obs-studio/scripts/chronotv-relay-tiles.py"
)

pool = relay = None
script_settings = None  # the object the Scripts window edits, from script_update
warnings = {}


def warn(key, message):
    if warnings.get(key) != message:
        obs.script_log(obs.LOG_WARNING, message)
        warnings[key] = message


def chronotv_loaded():
    return obs.obs_source_get_display_name(RECEIVER) is not None


def fetch(api, prefix):
    """Read and filter the stream list on the worker thread."""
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
    if source and obs.obs_source_get_unversioned_id(source) in KINDS:
        with data(obs.obs_source_get_private_settings(source)) as settings:
            return obs.obs_data_get_string(settings, MARK)


def add_tile(scene, stream, url, mute, volume, kind, hw_decode):
    url_key, suffix = KINDS[kind]
    name = stream + suffix
    source = obs.obs_get_source_by_name(name)
    try:
        if source:
            if tile_stream(source) != stream:
                warn(name, f'A source named "{name}" already exists. Skipping this tile.')
                return None
        else:
            with data(obs.obs_data_create()) as settings:
                obs.obs_data_set_string(settings, url_key, url)
                if hw_decode:  # the Media Source and the receiver share the setting's name
                    obs.obs_data_set_bool(settings, "hw_decode", True)
                if kind == MEDIA:
                    obs.obs_data_set_bool(settings, "is_local_file", False)
                    # Stay connected off air, as a receiver does.
                    obs.obs_data_set_bool(settings, "restart_on_activate", False)
                    # Don't log the URL, which can hold the play password.
                    obs.obs_data_set_bool(settings, "log_changes", False)
                source = obs.obs_source_create(kind, name, settings, None)
            if not source:
                warn(name, f'Could not create a source for "{stream}"')
                return None
            with data(obs.obs_source_get_private_settings(source)) as private:
                obs.obs_data_set_string(private, MARK, stream)
            obs.obs_source_set_volume(source, volume)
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
    url_key, _ = KINDS[obs.obs_source_get_unversioned_id(source)]
    with data(obs.obs_source_get_settings(source)) as settings:
        if obs.obs_data_get_string(settings, url_key) == url:
            return
    with data(obs.obs_data_create()) as update:
        obs.obs_data_set_string(update, url_key, url)
        obs.obs_source_update(source, update)


def aspect(item):
    source = obs.obs_sceneitem_get_source(item)
    w, h = obs.obs_source_get_width(source), obs.obs_source_get_height(source)
    return w / h if w and h else 16 / 9


def has_audio(source):
    """Whether OBS's audio mixer has a strip for the source, however quiet it is."""
    # AudioMixer::addSource's test, in OBS 33.0.3.
    return bool(
        obs.obs_source_get_output_flags(source) & obs.OBS_SOURCE_AUDIO
        and obs.obs_source_audio_active(source)
    )


def is_border(source):
    if source and obs.obs_source_get_unversioned_id(source) == "color_source":
        with data(obs.obs_source_get_private_settings(source)) as settings:
            return obs.obs_data_get_bool(settings, BORDER_MARK)
    return False


def add_border(scene):
    source = obs.obs_get_source_by_name(BORDER_NAME)
    try:
        if source:
            if not is_border(source):
                warn(BORDER_NAME, f'A source named "{BORDER_NAME}" already exists. No border.')
                return None
        else:
            kind = obs.obs_get_latest_input_type_id("color_source")
            source = obs.obs_source_create(kind, BORDER_NAME, None, None)
            if not source:
                warn(BORDER_NAME, "Could not create the border's color source")
                return None
            with data(obs.obs_source_get_private_settings(source)) as private:
                obs.obs_data_set_bool(private, BORDER_MARK, True)
        warnings.pop(BORDER_NAME, None)
        return obs.obs_scene_add(scene, source)
    finally:
        if source:
            obs.obs_source_release(source)


def place(item, x, y, width, height, bounds_type):
    pos, bounds = obs.vec2(), obs.vec2()
    obs.vec2_set(pos, x, y)
    obs.vec2_set(bounds, width, height)
    obs.obs_sceneitem_set_rot(item, 0)
    obs.obs_sceneitem_set_alignment(item, 5)  # OBS_ALIGN_LEFT | OBS_ALIGN_TOP
    obs.obs_sceneitem_set_pos(item, pos)
    obs.obs_sceneitem_set_bounds_type(item, bounds_type)
    obs.obs_sceneitem_set_bounds_alignment(item, 0)  # OBS_ALIGN_CENTER
    obs.obs_sceneitem_set_bounds(item, bounds)


def frame(border, tiles, playing, margin, color):
    """Put the border behind every tile, around the playing tile's pane and its margin."""
    source = obs.obs_sceneitem_get_source(border)
    with data(obs.obs_source_get_settings(source)) as settings:
        current = obs.obs_data_get_int(settings, "color")
    if current != color:
        with data(obs.obs_data_create()) as update:
            obs.obs_data_set_int(update, "color", color)
            obs.obs_source_update(source, update)
    pos, bounds = obs.vec2(), obs.vec2()
    obs.obs_sceneitem_get_pos(tiles[playing], pos)
    obs.obs_sceneitem_get_bounds(tiles[playing], bounds)
    x, y = pos.x - margin, pos.y - margin
    place(border, x, y, bounds.x + 2 * margin, bounds.y + 2 * margin, obs.OBS_BOUNDS_STRETCH)
    # Just under the lowest tile, so that a background stays under the border.
    lowest = min(obs.obs_sceneitem_get_order_position(item) for item in tiles.values())
    at = obs.obs_sceneitem_get_order_position(border)
    under = lowest - 1 if at < lowest else lowest
    if at != under:
        obs.obs_sceneitem_set_order_position(border, under)


def pixels(size):
    # OBS snaps scene transforms to half pixels. Round down so adjacent panes fit.
    return max(0.5, int(2 * size + 1e-7) / 2)


Plan = namedtuple("Plan", "area fairness weights sizes cuts")


def mixed_rows(width, height, ratios, tolerance, margin):
    """Search relative pane sizes. One weight per aspect ratio is the square root of area."""

    def fit(weights, required=0):
        boxes = [(weights[r] * sqrt(r), weights[r] / sqrt(r)) for r in ratios]
        area = sum(w * h for w, h in boxes)
        # A wider or taller layout cannot reach the required coverage even at best scale.
        limit = sqrt(area / required) if required > 0 else float("inf")
        # Margins are fixed pixels. A row of k panes needs k+1 gaps including the edges.
        best = [[(0, 0, ())]]
        for end in range(1, len(boxes) + 1):
            choices = []
            w = h = 0
            for start in reversed(range(end)):
                w += boxes[start][0]
                available = width - (end - start + 1) * margin
                if available <= 0 or w > available * limit:
                    break
                row_width = w * (width / available)
                h = max(h, boxes[start][1])
                choices.extend(
                    (max(row_width, x), h + y, cuts + (end,))
                    for x, y, cuts in best[start]
                    if h + y <= (height - (len(cuts) + 2) * margin) * limit
                )
            # A shorter layout can still need more vertical gaps.
            row = []
            for x, y, cuts in sorted(choices):
                if not any(
                    py <= y and (not margin or len(prev) <= len(cuts)) for _, py, prev in row
                ):
                    row.append((x, y, cuts))
            if not row:
                return None
            best.append(row)
        scale, cuts = max(
            (min(width / x, (height - (len(cuts) + 1) * margin) / y), cuts) for x, y, cuts in row
        )
        sizes = [(pixels(w * scale), pixels(h * scale)) for w, h in boxes]
        # SCALE_INNER fits the video uniformly within the rounded bounds.
        visible = [min(w / r, h) ** 2 * r for (w, h), r in zip(sizes, ratios)]
        total = sum(visible)
        if total >= required:
            return Plan(total, min(visible) / max(visible), weights, sizes, cuts)
        return None

    def refine(plan, floor=None):
        # First maximize coverage, then minimize the area spread within the allowance.
        def score(p):
            return (p.area, p.fairness) if floor is None else (p.fairness, p.area)

        # Halve the step in log space each pass to bound the work per aspect ratio.
        for i in range(1, 13):
            step = 2 ** (0.5**i)
            for ratio, size in plan.weights.items():
                for factor in (step, 1 / step):
                    weights = plan.weights | {ratio: size * factor}
                    trial = fit(weights, plan.area if floor is None else floor)
                    if trial and score(trial) > score(plan):
                        plan = trial
        return plan

    # Start from equal areas, equal heights and equal widths.
    seeds = [fit({r: r**k for r in ratios}) for k in (0, 0.5, -0.5)]
    plans = [refine(seed) for seed in seeds]
    peak = max(plans, key=lambda p: (p.area, p.fairness))
    if not tolerance:
        return peak
    floor = peak.area - width * height * tolerance / 100
    if seeds[0].area >= floor:
        return seeds[0]
    eligible = (p for p in plans + seeds if p.area >= floor)
    return max((refine(p, floor) for p in eligible), key=lambda p: (p.fairness, p.area))


def tile_area(canvas_width, canvas_height, x, y, width, height):
    """The part of the canvas to tile. A width or height of 0 reaches the canvas's edge."""
    x, y = min(x, canvas_width - 1), min(y, canvas_height - 1)
    right, bottom = canvas_width - x, canvas_height - y
    return x, y, min(width or right, right), min(height or bottom, bottom)


def shapes(n):
    """The columns and rows of each regular grid that holds n tiles."""
    return [(c, ceil(n / c)) for c in range(1, n + 1)]


def fit_margin(width, height, n, margin):
    # If the requested gaps cannot fit, leave at least one pixel per cell.
    most = max(min((width - c) // (c + 1), (height - k) // (k + 1)) for c, k in shapes(n))
    return max(0, min(margin, most))


def grid(width, height, ratios, tolerance, margin):
    """Fit ordered rows to the tile area, centering shorter panes in each row."""
    n = len(ratios)
    if not n:
        return []
    grids = shapes(n)
    margin = fit_margin(width, height, n, margin)
    if len(set(ratios)) == 1:
        r = ratios[0]
        h, cols = max(
            (min((width - (c + 1) * margin) / c / r, (height - (k + 1) * margin) / k), c)
            for c, k in grids
        )
        sizes = [(pixels(h * r), pixels(h))] * n
        cuts = (*range(cols, n, cols), n)
    else:
        plan = mixed_rows(width, height, ratios, tolerance, margin)
        sizes, cuts = plan.sizes, plan.cuts

    rows = [sizes[i:j] for i, j in zip((0, *cuts), cuts)]
    heights = [max(h for w, h in row) for row in rows]
    y = int(height - sum(heights) - (len(rows) - 1) * margin) / 2
    boxes = []
    for row, tallest in zip(rows, heights):
        x = int(width - sum(w for w, h in row) - (len(row) - 1) * margin) / 2
        for w, h in row:
            boxes.append((x, y + int(tallest - h) / 2, w, h))
            x += w + margin
        y += tallest + margin
    return boxes


def lay_out(tiles, streams, boxes, left, top):
    for stream, (x, y, w, h) in zip(streams, boxes):
        place(tiles[stream], left + x, top + y, w, h, obs.OBS_BOUNDS_SCALE_INNER)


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
        self.tolerance = obs.obs_data_get_int(settings, "tolerance")
        self.margin = obs.obs_data_get_int(settings, "margin")
        self.area = tuple(obs.obs_data_get_int(settings, key) for key in AREA_KEYS)
        self.scene = obs.obs_data_get_string(settings, "scene")
        self.interval = max(1, obs.obs_data_get_int(settings, "interval"))
        self.mute = obs.obs_data_get_bool(settings, "mute")
        self.volume = obs.obs_data_get_double(settings, "volume")
        self.hw_decode = obs.obs_data_get_bool(settings, "hw_decode")
        self.cycle = obs.obs_data_get_bool(settings, "cycle")
        self.cycle_length = max(1, obs.obs_data_get_int(settings, "cycle_length"))
        self.border_color = obs.obs_data_get_int(settings, "border_color")
        self.playing = None  # while cycling, the stream whose audio plays
        self.switch_at = self.gap = 0
        # Without ChronoTV the toggle is hidden, so its saved value can't apply.
        use_chronotv = obs.obs_data_get_bool(settings, "use_chronotv")
        self.kind = RECEIVER if use_chronotv and chronotv_loaded() else MEDIA
        self.missing = Counter()
        self.layout = self.request = self.plan = None
        self.next_poll = 0

    def url(self, stream):
        # FFmpeg decodes the query, including '+' as space. Keep the ID's slashes.
        stream_id = "play/" + stream
        if self.password:
            stream_id += "/" + self.password
        return f"srt://{self.srt}?streamid={quote(stream_id)}"

    def reconcile(self, streams=None, boxes=None):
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
            border = None
            changed = False
            for item in items:
                tile = obs.obs_sceneitem_get_source(item)
                if is_border(tile):
                    if border or not self.cycle:
                        obs.obs_sceneitem_remove(item)
                    else:
                        border = item
                    continue
                stream = tile_stream(tile)
                if not stream:
                    continue
                # A changed filter or kind takes effect without waiting for reconnects.
                if (
                    stream in tiles
                    or not stream.startswith(self.prefix)
                    or obs.obs_source_get_unversioned_id(tile) != self.kind
                ):
                    obs.obs_sceneitem_remove(item)
                    changed = True
                else:
                    tiles[stream] = item

            if streams is not None:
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
                        mute = self.mute or self.cycle
                        item = add_tile(
                            scene, stream, url, mute, self.volume, self.kind, self.hw_decode
                        )
                        if not item:
                            continue
                        tiles[stream] = item
                        changed = True
                    aim_tile(tiles[stream], url)

            self.arrange(tiles, changed, boxes)
            if self.cycle:
                self.spotlight(scene, tiles, border)

    def arrange(self, tiles, changed, boxes):
        # Recheck the scene after the worker finishes. Only plain numbers leave OBS.
        video = obs.obs_video_info()
        if not tiles or not obs.obs_get_video_info(video):
            return
        names = tuple(sorted(tiles))
        ratios = tuple(aspect(tiles[name]) for name in names)
        x, y, width, height = tile_area(video.base_width, video.base_height, *self.area)
        self.gap = fit_margin(width, height, len(names), self.margin)
        layout = x, y, width, height, names, ratios
        if changed or layout != self.layout:
            if self.plan:
                self.plan.cancel()
                self.plan = None
            self.layout = layout
            args = width, height, ratios, self.tolerance, self.margin
            if len(set(ratios)) > 1:
                self.plan = pool.submit(grid, *args)
                return
            boxes = grid(*args)
        if boxes is not None:
            lay_out(tiles, names, boxes, x, y)

    def spotlight(self, scene, tiles, border):
        """Play one stream's audio at a time, in turn, with a border around its tile."""
        audible = [
            name for name in sorted(tiles) if has_audio(obs.obs_sceneitem_get_source(tiles[name]))
        ]
        now = monotonic()
        if self.playing not in audible or now >= self.switch_at:
            # The next by name, wrapping round, which holds when the playing one has gone.
            later = [name for name in audible if self.playing is None or name > self.playing]
            self.playing = next(iter(later or audible), None)
            self.switch_at = now + self.cycle_length
        for name, item in tiles.items():
            source = obs.obs_sceneitem_get_source(item)
            obs.obs_source_set_muted(source, name != self.playing)
        if self.playing is None:
            if border:
                obs.obs_sceneitem_remove(border)
            return
        border = border or add_border(scene)
        if border:
            frame(border, tiles, self.playing, self.gap, self.border_color)

    def poll(self):
        if self.plan and self.plan.done():
            plan, self.plan = self.plan, None
            self.reconcile(boxes=plan.result())
        if self.cycle and monotonic() >= self.switch_at:
            self.reconcile()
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
        "<b>srtrelay tiler</b><br>Tiles srtrelay streams in the scene you pick."
        f'<p><a href="{SOURCE_URL}">Copyright (C) 2026 Parker Wahle. Licensed under the GNU '
        "AGPLv3 or later, with no warranty.</a></p>"
    )


def on_cycle_toggled(props, prop, settings):
    """Cycling decides what's muted, so "Mute new tiles" has no say then."""
    cycling = obs.obs_data_get_bool(settings, "cycle")
    obs.obs_property_set_enabled(obs.obs_properties_get(props, "mute"), not cycling)
    return True


def add_spacer(props, name):
    """A blank line between blocks of settings. OBS has no separator of its own."""
    # An info text with no value shows its description alone, here a space.
    obs.obs_properties_add_text(props, name, " ", obs.OBS_TEXT_INFO)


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
    obs.obs_properties_add_int(props, "interval", "Ask the relay every (s)", 1, 60, 1)
    add_spacer(props, "spacer_scene")
    scene = obs.obs_properties_add_list(
        props, "scene", "Scene", obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING
    )
    for name in obs.obs_frontend_get_scene_names() or []:
        obs.obs_property_list_add_string(scene, name, name)
    chronotv = obs.obs_properties_add_bool(props, "use_chronotv", "Use ChronoTV receiver")
    obs.obs_property_set_long_description(
        chronotv,
        "ChronoTV's clock slide sets how far behind real time the tiles are. "
        "Off: tile OBS's Media Source instead, without that alignment.",
    )
    obs.obs_property_set_visible(chronotv, chronotv_loaded())
    hw_decode = obs.obs_properties_add_bool(
        props, "hw_decode", "Set hardware acceleration to on for new sources"
    )
    obs.obs_property_set_long_description(
        hw_decode,
        'Turn on "Use hardware decoding when available" on new tiles, Media Sources and ChronoTV '
        "Receivers alike. Off leaves each source's own default.",
    )
    add_spacer(props, "spacer_layout")
    labels = (
        "Tile area X (px)",
        "Tile area Y (px)",
        "Tile area width (px)",
        "Tile area height (px)",
    )
    hints = (
        "Left edge of the part of the canvas to tile",
        "Top edge of the part of the canvas to tile",
        "0 reaches the canvas's right edge",
        "0 reaches the canvas's bottom edge",
    )
    for key, label, hint in zip(AREA_KEYS, labels, hints):
        prop = obs.obs_properties_add_int(props, key, label, 0, MAX_CANVAS, 1)
        obs.obs_property_set_long_description(prop, hint)
    margin = obs.obs_properties_add_int(props, "margin", "Margin (px)", 0, 4096, 1)
    obs.obs_property_set_long_description(
        margin, "Minimum space around each tile. Adjacent tiles share one margin."
    )
    tolerance = obs.obs_properties_add_int(props, "tolerance", "Coverage tolerance (%)", 0, 100, 1)
    obs.obs_property_set_long_description(
        tolerance,
        "Allow this many percentage points less coverage of the tile area for more equal panes.",
    )
    add_spacer(props, "spacer_audio")
    volume = obs.obs_properties_add_float(
        props, "volume", "Default volume (multiplier)", 0.0, MAX_VOLUME, 0.01
    )
    obs.obs_property_set_long_description(volume, "The volume of new tiles. 1 is -0.0 dB.")
    obs.obs_properties_add_bool(props, "mute", "Mute new tiles")
    add_spacer(props, "spacer_cycle")
    cycle = obs.obs_properties_add_bool(props, "cycle", "Cycle through stream audio")
    obs.obs_property_set_long_description(
        cycle, "Play one stream's audio at a time, in turn, with a border around its tile."
    )
    obs.obs_property_set_modified_callback(cycle, on_cycle_toggled)
    obs.obs_properties_add_int(props, "cycle_length", "Audio cycle length (s)", 1, 3600, 1)
    border = obs.obs_properties_add_color_alpha(props, "border_color", "Border color")
    obs.obs_property_set_long_description(border, "The border is as thick as the margin.")
    # OBS 33.0.3 opens a script's settings without running their callbacks.
    if script_settings is not None:
        obs.obs_properties_apply_settings(props, script_settings)
    return props


def script_defaults(settings):
    obs.obs_data_set_default_int(settings, "margin", 1)
    obs.obs_data_set_default_int(settings, "tolerance", 5)
    obs.obs_data_set_default_int(settings, "interval", 3)
    obs.obs_data_set_default_double(settings, "volume", 1.0)
    obs.obs_data_set_default_bool(settings, "mute", True)
    obs.obs_data_set_default_bool(settings, "cycle", False)
    obs.obs_data_set_default_int(settings, "cycle_length", DEFAULT_CYCLE)
    obs.obs_data_set_default_int(settings, "border_color", DEFAULT_BORDER)
    obs.obs_data_set_default_bool(settings, "use_chronotv", True)
    obs.obs_data_set_default_bool(settings, "hw_decode", True)


def script_update(settings):
    global relay, script_settings
    script_settings = settings
    # A running request can finish, but its old Relay can no longer be polled.
    if relay and relay.request:
        relay.request.cancel()
    if relay and relay.plan:
        relay.plan.cancel()
    previous, relay = relay, None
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
    if previous:  # A changed setting doesn't restart the audio cycle.
        relay.playing, relay.switch_at = previous.playing, previous.switch_at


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
