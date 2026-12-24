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

import sys
import tempfile
import time
from datetime import UTC, datetime
from pathlib import Path

import obspython as obs

sys.path.append(str(Path(__file__).resolve().parent))  # archipelago_client, beside this script

import archipelago_client as ap

SOURCE_KIND = "livesplit-one"  # obs-livesplit-one's source
CLIENT_GOAL = 30  # ClientStatus.CLIENT_GOAL, in Archipelago's network protocol
RELOAD = 1  # seconds at least between loads of the splits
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
pending = ap.Settled()  # settings that changed
problem = None  # the last thing wrong with the settings, logged once


class Watcher(ap.Client):
    """Follow every slot's goal."""

    def __init__(self, *server):
        super().__init__(*server)
        self.done = None  # whether every slot has reached its goal, once the server has said
        self.goals = {}
        self.retrieved = False
        self.start()

    def handle(self, socket, command, packet):
        if command == "Connected":
            self.goals = {
                f"_read_client_status_{player['team']}_{player['slot']}": None
                for player in packet["players"]
            }
            self.retrieved = False
            keys = list(self.goals)
            # Ask to be told first, so that no goal falls between the two.
            ap.send(socket, {"cmd": "SetNotify", "keys": keys}, {"cmd": "Get", "keys": keys})
            return
        if command == "Retrieved":
            self.goals.update((k, v) for k, v in packet["keys"].items() if k in self.goals)
            self.retrieved = True
        elif command == "SetReply" and packet["key"] in self.goals:
            self.goals[packet["key"]] = packet["value"]
        else:
            return
        if self.retrieved:
            reached = sum(value == CLIENT_GOAL for value in self.goals.values())
            self.say(obs.LOG_INFO, f"{reached} of {len(self.goals)} slots have reached the goal")
            self.done = reached == len(self.goals)
            # A goal can't be undone, so there is nothing to follow once all are reached.
            self.finished = self.done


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
        self.watcher.log()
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
        with ap.data(obs.obs_data_create()) as update:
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
    config = pending.take()
    if config:
        apply(config)
    if session:
        session.tick()


def script_update(settings):
    pending.set(
        (
            obs.obs_data_get_string(settings, "source"),
            obs.obs_data_get_string(settings, "epoch").strip(),
            *ap.server_settings(settings),
        )
    )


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


def script_properties():
    props = obs.obs_properties_create()
    ap.add_source_list(props, "source", "LiveSplit One source", SOURCE_KIND)
    epoch = obs.obs_properties_add_text(props, "epoch", "Epoch", obs.OBS_TEXT_DEFAULT)
    obs.obs_property_set_long_description(
        epoch, "When the run started, or will, as ISO 8601 in UTC, such as 2026-12-24T18:00:00Z"
    )
    ap.add_server_properties(props)
    return props


def script_defaults(settings):
    ap.set_server_defaults(settings)
