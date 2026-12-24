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
"""Archipelago timer: time an Archipelago multiworld on a LiveSplit One source."""

import json
import ssl
import sys
import tempfile
import threading
import time
import uuid
from collections import deque
from contextlib import contextmanager
from datetime import UTC, datetime
from pathlib import Path

import obspython as obs

# websockets is the distribution's where OBS uses the system's Python, and elsewhere it is in
# this folder, which dotfiles' hookscripts fill. Appended, so that an installed one comes first.
sys.path.append(str(Path(__file__).resolve().parent / "lib"))

from websockets.exceptions import WebSocketException
from websockets.sync.client import connect

SOURCE_KIND = "livesplit-one"  # obs-livesplit-one's source
CLIENT_GOAL = 30  # ClientStatus.CLIENT_GOAL, in Archipelago's network protocol
SETTLE = 1  # seconds after the last change to a setting before it applies
RETRY = 10  # seconds between tries to reach the server
RELOAD = 1  # seconds at least between loads of the splits
MAX_MESSAGE = 16 * 1024 * 1024  # "Connected" lists every player
# One segment, ended by the goal. The offset is how far along the timer is when it starts, in
# seconds, and negative before the epoch, which LiveSplit counts down.
SPLITS = """<?xml version="1.0" encoding="UTF-8"?>
<Run version="1.8.0">
  <GameIcon />
  <GameName>Archipelago</GameName>
  <CategoryName>All goals</CategoryName>
  <Offset>{offset:.7f}</Offset>
  <AttemptCount>0</AttemptCount>
  <AttemptHistory />
  <Segments>
    <Segment>
      <Name>Goal</Name>
      <Icon />
      <SplitTimes />
      <BestSegmentTime />
      <SegmentHistory />
    </Segment>
  </Segments>
</Run>
"""
SOURCE_URL = (
    "https://github.com/regulad/dotfiles/blob/master/"
    "home/dot_config/obs-studio/scripts/archipelago-timer.py"
)

session = None  # the run being timed, once the settings are complete
pending = None  # settings that changed, and when they apply
problem = None  # the last thing wrong with the settings, logged once


def send(socket, *packets):
    socket.send(json.dumps(packets))


class Watcher:
    """Follow every slot's goal, on a thread that touches no OBS object."""

    def __init__(self, host, port, slot, password):
        if ":" in host and "://" not in host and not host.startswith("["):
            host = f"[{host}]"  # an IPv6 address
        self.host, self.port, self.slot, self.password = host, port, slot, password
        self.done = None  # whether every slot has reached its goal, once the server has said
        self.messages = deque()  # (level, text), for OBS's thread to log
        self.said = None
        self.socket = None
        self.stopping = threading.Event()
        threading.Thread(target=self.run, daemon=True).start()

    def say(self, level, text):
        if text != self.said:
            self.said = text
            self.messages.append((level, text))

    def open(self):
        options = {"max_size": MAX_MESSAGE, "open_timeout": 10, "close_timeout": 1}
        if "://" in self.host:
            return connect(f"{self.host}:{self.port}", **options)
        try:
            return connect(f"wss://{self.host}:{self.port}", **options)
        except ssl.SSLError:  # A server without TLS, as one on a home network.
            return connect(f"ws://{self.host}:{self.port}", **options)

    def run(self):
        # A goal can't be undone, so there is nothing to follow once all are reached.
        while not self.stopping.is_set() and not self.done:
            try:
                with self.open() as socket:
                    self.socket = socket
                    if not self.stopping.is_set():
                        self.follow(socket)
            except (OSError, WebSocketException, ValueError, KeyError, TypeError) as error:
                if not self.stopping.is_set():
                    self.say(obs.LOG_WARNING, f"Archipelago: {type(error).__name__}: {error}")
            self.stopping.wait(RETRY)

    def follow(self, socket):
        goals = {}
        retrieved = False
        for message in socket:
            for packet in json.loads(message):
                command = packet["cmd"]
                if command == "RoomInfo":
                    # A tracker: it sends no checks and needs no game. The server's own
                    # version is never too old for it.
                    send(
                        socket,
                        {
                            "cmd": "Connect",
                            "game": "",
                            "name": self.slot,
                            "password": self.password,
                            "uuid": str(uuid.uuid4()),
                            "version": packet["version"],
                            "items_handling": 0,
                            "tags": ["Tracker", "NoText"],
                            "slot_data": False,
                        },
                    )
                elif command == "ConnectionRefused":
                    raise ValueError(f"refused: {', '.join(packet.get('errors', []))}")
                elif command == "Connected":
                    goals = {
                        f"_read_client_status_{player['team']}_{player['slot']}": None
                        for player in packet["players"]
                    }
                    # Ask to be told first, so that no goal falls between the two.
                    send(
                        socket,
                        {"cmd": "SetNotify", "keys": list(goals)},
                        {"cmd": "Get", "keys": list(goals)},
                    )
                elif command == "Retrieved":
                    goals.update((k, v) for k, v in packet["keys"].items() if k in goals)
                    retrieved = True
                elif command == "SetReply" and packet["key"] in goals:
                    goals[packet["key"]] = packet["value"]
                else:
                    continue
                if retrieved:
                    reached = sum(value == CLIENT_GOAL for value in goals.values())
                    self.say(obs.LOG_INFO, f"{reached} of {len(goals)} slots have reached the goal")
                    self.done = reached == len(goals)
                    if self.done:
                        return

    def stop(self):
        self.stopping.set()
        if self.socket:
            # Closing waits for the server, so not on OBS's thread.
            threading.Thread(target=self.socket.close, daemon=True).start()


@contextmanager
def data(settings):
    try:
        yield settings
    finally:
        obs.obs_data_release(settings)


class Session:
    """One start time on one source, driven on OBS's thread."""

    def __init__(self, config):
        self.config = config
        self.source, epoch, *server = config
        moment = datetime.fromisoformat(epoch)
        if not moment.tzinfo:
            moment = moment.replace(tzinfo=UTC)
        self.epoch = moment.timestamp()
        self.watcher = Watcher(*server)
        self.splits = None  # the temporary file the source was last given
        self.step = None
        self.finished = False
        self.loaded_at = 0

    def tick(self):
        while self.watcher.messages:
            obs.script_log(*self.watcher.messages.popleft())
        done = self.watcher.done
        if done is None:  # Nothing starts before it's known whether the run is over.
            return
        source = obs.obs_get_source_by_name(self.source)
        if not source:
            self.step = None
            return
        try:
            if obs.obs_source_get_unversioned_id(source) == SOURCE_KIND:
                self.drive(source, done)
        finally:
            obs.obs_source_release(source)

    def drive(self, source, done):
        if self.step == "run":
            # Reset, or made again with its scene collection: set it up once more.
            if obs.obs_source_media_get_state(source) == obs.OBS_MEDIA_STATE_STOPPED:
                self.step = None
            elif done and not self.finished:
                obs.obs_source_media_next(source)
                self.finished = True
        elif self.step == "start":
            obs.obs_source_media_restart(source)
            if self.finished:  # Over before the timer started: split at once, at 0.
                obs.obs_source_media_next(source)
            self.step = "run"
        elif time.monotonic() >= self.loaded_at + RELOAD:
            self.finished = done
            self.load(source, 0 if done else time.time() - self.epoch)
            self.step = "start"  # The source loads the splits after this tick.

    def load(self, source, offset):
        """Point the source at new splits. It reads a file again only under a new name."""
        previous = self.splits
        handle, self.splits = tempfile.mkstemp(prefix="archipelago-timer-", suffix=".lss")
        with open(handle, "w", encoding="utf-8") as file:
            file.write(SPLITS.format(offset=offset))
        with data(obs.obs_data_create()) as update:
            obs.obs_data_set_string(update, "splits_path", self.splits)
            obs.obs_data_set_bool(update, "auto_save", False)
            obs.obs_source_update(source, update)
        if previous:
            Path(previous).unlink(missing_ok=True)
        self.loaded_at = time.monotonic()

    def close(self):
        self.watcher.stop()
        if self.splits:
            Path(self.splits).unlink(missing_ok=True)


def warn(message):
    global problem
    if message and message != problem:
        obs.script_log(obs.LOG_WARNING, message)
    problem = message


def apply(config):
    """Time what the settings describe, once they describe a run."""
    global session
    if session and session.config == config:
        return
    if session:
        session.close()
        session = None
    source, epoch, host, _, slot, _ = config
    if not (source and epoch and host and slot):
        return
    try:
        session = Session(config)
    except ValueError:
        warn("Enter the epoch as an ISO 8601 date and time, such as 2026-12-24T18:00:00Z")
    else:
        warn(None)


def script_tick(_seconds):
    global pending
    if pending and time.monotonic() >= pending[1]:
        config, pending = pending[0], None
        apply(config)
    if session:
        session.tick()


def script_update(settings):
    global pending
    config = (
        obs.obs_data_get_string(settings, "source"),
        obs.obs_data_get_string(settings, "epoch").strip(),
        obs.obs_data_get_string(settings, "host").strip().rstrip("/"),
        obs.obs_data_get_int(settings, "port"),
        obs.obs_data_get_string(settings, "slot"),
        obs.obs_data_get_string(settings, "password"),
    )
    pending = (config, time.monotonic() + SETTLE)  # Not at every keystroke.


def script_unload():
    global session
    if session:
        session.close()
        session = None


def script_description():
    return (
        "<b>Archipelago timer</b><br>Times a multiworld on a LiveSplit One source, from the "
        "epoch until every slot has reached its goal."
        f'<p><a href="{SOURCE_URL}">Copyright (C) 2026 Parker Wahle. Licensed under the GNU '
        "AGPLv3 or later, with no warranty.</a></p>"
    )


def livesplit_sources():
    sources = obs.obs_enum_sources() or []
    names = [
        obs.obs_source_get_name(source)
        for source in sources
        if obs.obs_source_get_unversioned_id(source) == SOURCE_KIND
    ]
    obs.source_list_release(sources)
    return sorted(names)


def add_spacer(props, name):
    """A blank line between blocks of settings. OBS has no separator of its own."""
    # An info text with no value shows its description alone, here a space.
    obs.obs_properties_add_text(props, name, " ", obs.OBS_TEXT_INFO)


def script_properties():
    props = obs.obs_properties_create()
    source = obs.obs_properties_add_list(
        props,
        "source",
        "LiveSplit One source",
        obs.OBS_COMBO_TYPE_LIST,
        obs.OBS_COMBO_FORMAT_STRING,
    )
    for name in livesplit_sources():
        obs.obs_property_list_add_string(source, name, name)
    epoch = obs.obs_properties_add_text(props, "epoch", "Epoch", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(
        epoch, "When the run started, or will, as ISO 8601 in UTC, such as 2026-12-24T18:00:00Z"
    )
    add_spacer(props, "spacer_server")
    host = obs.obs_properties_add_text(props, "host", "Server hostname", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(host, "The Archipelago server, such as archipelago.gg")
    obs.obs_properties_add_int(props, "port", "Server port", 1, 65535, 1)
    obs.obs_properties_add_text(props, "slot", "Slot name", obs.OBS_TEXT_DEFAULT)
    password = obs.obs_properties_add_text(props, "password", "Password", obs.OBS_TEXT_PASSWORD)
    obs.obs_property_set_long_description(password, "Leave empty for a room without one")
    return props


def script_defaults(settings):
    obs.obs_data_set_default_int(settings, "port", 38281)  # Archipelago's default
