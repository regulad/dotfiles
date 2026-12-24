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
"""DeathLink counter: add one to a text source for each DeathLink in an Archipelago room."""

import re
import sys
from collections import deque
from pathlib import Path

import obspython as obs

sys.path.append(str(Path(__file__).resolve().parent))  # archipelago_client, beside this script

import archipelago_client as ap

TEXT_KINDS = ("text_gdiplus", "text_ft2_source")  # OBS's text sources, on Windows and elsewhere
MAX_WIDTH = 18
SEEN = 100  # deaths remembered, so that one relayed twice counts once
SOURCE_URL = (
    "https://github.com/regulad/dotfiles/blob/master/"
    "home/dot_config/obs-studio/scripts/deathlink-counter.py"
)

counter = None
pending = ap.Settled()  # settings that changed


def count_text(text, more, width):
    """The count in text and more: zero-padded to width, all 9s past it, ?s if unreadable."""
    number = re.fullmatch(rf"\s*([0-9]{{1,{MAX_WIDTH}}})\s*", text)
    if not number:
        return "?" * width
    return str(min(int(number[1]) + more, 10**width - 1)).zfill(width)


class Listener(ap.Client):
    """Hear the room's DeathLinks."""

    tags = ("Tracker", "DeathLink", "NoText")

    def __init__(self, *server):
        super().__init__(*server)
        self.deaths = deque()  # who died, for OBS's thread to count
        self.seen = deque(maxlen=SEEN)
        self.start()

    def handle(self, socket, command, packet):
        if command == "Connected":
            self.say(obs.LOG_INFO, "Listening for DeathLinks")
        elif command == "Bounced" and "DeathLink" in packet.get("tags", ()):
            data = packet.get("data", {})
            death = (data.get("time"), data.get("source"))
            if death not in self.seen:
                self.seen.append(death)
                self.deaths.append(data.get("source"))


class Counter:
    """One text source and the deaths still to be added to it, on OBS's thread."""

    def __init__(self, source, width, server):
        self.source, self.width, self.server = source, width, server
        host, _, slot, _ = server
        self.listener = Listener(*server) if host and slot else None
        self.more = 0  # deaths not yet written
        self.written = False  # whether the source has been put in this width

    def aim(self, source, width):
        """Change the source or the width, without dropping the connection."""
        self.source, self.width, self.written = source, width, False

    def tick(self):
        if self.listener:
            self.listener.log()
            while self.listener.deaths:
                obs.script_log(obs.LOG_INFO, f"DeathLink from {self.listener.deaths.popleft()}")
                self.more += 1
        if (self.more or not self.written) and write(self.source, self.more, self.width):
            self.more, self.written = 0, True

    def close(self):
        if self.listener:
            self.listener.stop()


def write(name, more, width):
    """Add more to the number the text source shows. False while there's no such source."""
    source = obs.obs_get_source_by_name(name)
    if not source:
        return False
    try:
        if obs.obs_source_get_unversioned_id(source) not in TEXT_KINDS:
            return False
        with ap.data(obs.obs_source_get_settings(source)) as settings:
            text = obs.obs_data_get_string(settings, "text")
            # A source that reads a file doesn't show its text, so there's nothing to read.
            from_file = obs.obs_data_get_bool(settings, "read_from_file") or obs.obs_data_get_bool(
                settings, "from_file"
            )
        new = "?" * width if from_file else count_text(text, more, width)
        if new != text:
            with ap.data(obs.obs_data_create()) as update:
                obs.obs_data_set_string(update, "text", new)
                obs.obs_source_update(source, update)
        return True
    finally:
        obs.obs_source_release(source)


def apply(source, width, server):
    global counter
    if counter and counter.server == server:
        counter.aim(source, width)
        return
    if counter:
        counter.close()
    counter = Counter(source, width, server)


def script_tick(_seconds):
    config = pending.take()
    if config:
        apply(*config)
    if counter:
        counter.tick()


def script_update(settings):
    pending.set(
        (
            obs.obs_data_get_string(settings, "source"),
            max(1, min(obs.obs_data_get_int(settings, "width"), MAX_WIDTH)),
            ap.server_settings(settings),
        )
    )


def script_unload():
    global counter
    if counter:
        counter.close()
        counter = None


def script_description():
    return (
        "<b>DeathLink counter</b><br>Adds one to a text source for each DeathLink in an "
        "Archipelago room."
        f'<p><a href="{SOURCE_URL}">Copyright (C) 2026 Parker Wahle. Licensed under the GNU '
        "AGPLv3 or later, with no warranty.</a></p>"
    )


def script_properties():
    props = obs.obs_properties_create()
    ap.add_source_list(props, "source", "Text source", *TEXT_KINDS)
    width = obs.obs_properties_add_int(props, "width", "Width (digits)", 1, MAX_WIDTH, 1)
    obs.obs_property_set_long_description(
        width, "The count is padded with zeros to this, and shows all 9s if it's too big for it."
    )
    ap.add_server_properties(props)
    return props


def script_defaults(settings):
    obs.obs_data_set_default_int(settings, "width", 3)
    ap.set_server_defaults(settings)
