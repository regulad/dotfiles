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
"""What dotfiles' Archipelago scripts share: the connection to the server and its settings.

Not a script to add in OBS. websockets is the distribution's where OBS uses the system's
Python, and elsewhere it is in lib beside this file, which dotfiles' hookscripts fill.
"""

import json
import ssl
import sys
import threading
import time
import uuid
from collections import deque
from contextlib import contextmanager
from pathlib import Path

import obspython as obs

# Appended, so that an installed websockets comes first.
sys.path.append(str(Path(__file__).resolve().parent / "lib"))

from websockets.exceptions import WebSocketException
from websockets.sync.client import connect

DEFAULT_PORT = 38281  # Archipelago's default
SETTLE = 1  # seconds after the last change to a setting before it applies
RETRY = 10  # seconds between tries to reach the server
MAX_MESSAGE = 16 * 1024 * 1024  # "Connected" lists every player


def send(socket, *packets):
    socket.send(json.dumps(packets))


class Client:
    """Follow a server as a tracker, on a thread that touches no OBS object.

    A subclass reads the server's packets in handle(), and calls start() once it's set up.
    """

    tags = ("Tracker", "NoText")  # A tracker sends no checks.

    def __init__(self, host, port, slot, password):
        if ":" in host and "://" not in host and not host.startswith("["):
            host = f"[{host}]"  # an IPv6 address
        self.host, self.port, self.slot, self.password = host, port, slot, password
        self.finished = False  # whether nothing is left to follow
        self.messages = deque()  # (level, text), for OBS's thread to log
        self.said = None
        self.socket = None
        self.stopping = threading.Event()

    def start(self):
        threading.Thread(target=self.run, daemon=True).start()

    def say(self, level, text):
        if text != self.said:
            self.said = text
            self.messages.append((level, text))

    def log(self):
        """Write what the thread had to say to the script log. For OBS's thread."""
        while self.messages:
            obs.script_log(*self.messages.popleft())

    def open(self):
        options = {"max_size": MAX_MESSAGE, "open_timeout": 10, "close_timeout": 1}
        if "://" in self.host:
            return connect(f"{self.host}:{self.port}", **options)
        try:
            return connect(f"wss://{self.host}:{self.port}", **options)
        except ssl.SSLError:  # A server without TLS, as one on a home network.
            return connect(f"ws://{self.host}:{self.port}", **options)

    def run(self):
        while not self.stopping.is_set() and not self.finished:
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
        for message in socket:
            for packet in json.loads(message):
                command = packet["cmd"]
                if command == "RoomInfo":
                    # A tracker needs no game. The server's own version is never too
                    # old for it.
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
                            "tags": list(self.tags),
                            "slot_data": False,
                        },
                    )
                elif command == "ConnectionRefused":
                    raise ValueError(f"refused: {', '.join(packet.get('errors', []))}")
                else:
                    self.handle(socket, command, packet)
            if self.finished:
                return

    def handle(self, socket, command, packet):
        raise NotImplementedError

    def stop(self):
        self.stopping.set()
        if self.socket:
            # Closing waits for the server, so not on OBS's thread.
            threading.Thread(target=self.socket.close, daemon=True).start()


class Settled:
    """Settings that apply once they stop changing, rather than at every keystroke."""

    def __init__(self):
        self.value = None
        self.at = 0

    def set(self, value):
        self.value, self.at = value, time.monotonic() + SETTLE

    def take(self):
        """The settings, once, when they've held still; else None."""
        if self.value is None or time.monotonic() < self.at:
            return None
        value, self.value = self.value, None
        return value


@contextmanager
def data(settings):
    try:
        yield settings
    finally:
        obs.obs_data_release(settings)


def source_names(*kinds):
    """The names of the sources of the given unversioned IDs."""
    sources = obs.obs_enum_sources() or []
    names = [
        obs.obs_source_get_name(source)
        for source in sources
        if obs.obs_source_get_unversioned_id(source) in kinds
    ]
    obs.source_list_release(sources)
    return sorted(names)


def add_source_list(props, key, label, *kinds):
    source = obs.obs_properties_add_list(
        props, key, label, obs.OBS_COMBO_TYPE_LIST, obs.OBS_COMBO_FORMAT_STRING
    )
    for name in source_names(*kinds):
        obs.obs_property_list_add_string(source, name, name)


def add_spacer(props, name):
    """A blank line between blocks of settings. OBS has no separator of its own."""
    # An info text with no value shows its description alone, here a space.
    obs.obs_properties_add_text(props, name, " ", obs.OBS_TEXT_INFO)


def add_server_properties(props):
    add_spacer(props, "spacer_server")
    host = obs.obs_properties_add_text(props, "host", "Server hostname", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(host, "The Archipelago server, such as archipelago.gg")
    obs.obs_properties_add_int(props, "port", "Server port", 1, 65535, 1)
    obs.obs_properties_add_text(props, "slot", "Slot name", obs.OBS_TEXT_DEFAULT)
    password = obs.obs_properties_add_text(props, "password", "Password", obs.OBS_TEXT_PASSWORD)
    obs.obs_property_set_long_description(password, "Leave empty for a room without one")


def server_settings(settings):
    """(host, port, slot, password), as add_server_properties() takes them."""
    return (
        obs.obs_data_get_string(settings, "host").strip().rstrip("/"),
        obs.obs_data_get_int(settings, "port"),
        obs.obs_data_get_string(settings, "slot"),
        obs.obs_data_get_string(settings, "password"),
    )


def set_server_defaults(settings):
    obs.obs_data_set_default_int(settings, "port", DEFAULT_PORT)
