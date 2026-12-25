# /// script
# requires-python = ">=3.12"
# # pywin32 doesn't follow SemVer: pinned exactly.
# dependencies = ["pywin32==312"]
# ///
"""Run the srtrelay tiler in an OBS that nothing shows, and check what it does there.

Windows: uv run tools/test-srtrelay-tiler.py

The installed OBS runs from a temporary folder of junctions to it, with a configuration of its
own, on a Win32 desktop of its own, so the screen and the OBS in use are left alone. A stand-in
relay lists three streams that never send, and the tiles are OBS's Media Sources. Where that
OBS loads the ChronoTV plugin, its receivers are checked for hardware decoding too.
tools/test-srtrelay-tiler-probe.py, loaded into that OBS beside the tiler, records the tiler's
scene and makes the changes this script asks for.
"""

import argparse
import configparser
import contextlib
import itertools
import json
import os
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

import pywintypes
import win32con
import win32event
import win32gui
import win32job
import win32process
import win32service

REPO = Path(__file__).resolve().parent.parent
TILER = REPO / "home/dot_config/obs-studio/scripts/chronotv-relay-tiles.py"
PROBE = REPO / "tools/test-srtrelay-tiler-probe.py"
# OBS 33.0.3's version as libobs's MAKE_SEMANTIC_VERSION packs it. It only has to keep OBS from
# taking the configuration below for a first run.
LAST_VERSION = 33 << 24 | 3
SCENE = "Tiles"
HARDWARE_SCENE = "Hardware"  # where the probe checks hardware decoding
STREAMS = ("cam-1", "cam-2", "cam-3")
CYCLE, MARGIN = 3, 10  # the tiler's settings here: seconds and pixels


def expect(condition, message):
    if not condition:
        raise AssertionError(message)


@contextlib.contextmanager
def fake_relay(streams):
    """Serve srtrelay's /streams, listing what the set holds at the time."""

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            body = json.dumps([{"name": name} for name in sorted(streams)]).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def log_message(self, format, *args):
            pass

    server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{server.server_port}"
    finally:
        server.shutdown()
        server.server_close()


@contextlib.contextmanager
def portable_obs(install):
    """A folder that runs the installed OBS with a configuration of its own."""
    root = Path(tempfile.mkdtemp(prefix="srtrelay-tiler-test-"))
    links = {root / name: install / name for name in ("bin", "core", "data", "obs-plugins")}
    # ChronoTV installs itself into %ProgramData%, which portable mode skips, and portable mode
    # loads the plugins in its own folder.
    chronotv = Path(os.environ["ProgramData"]) / "obs-studio/plugins/chronotv"
    if chronotv.is_dir():
        links[root / "plugins/chronotv"] = chronotv
    try:
        (root / "plugins").mkdir()
        for link, target in links.items():
            command = ["cmd", "/c", "mklink", "/J", str(link), str(target)]
            subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
        yield root
    finally:
        for link in links:
            if os.path.lexists(link):
                os.rmdir(link)  # the junction only, never what it leads to
        for _ in range(20):
            # A program can hold a file for a moment after it exits.
            with contextlib.suppress(OSError):
                shutil.rmtree(root)
                break
            time.sleep(0.5)
        else:
            shutil.rmtree(root)  # raises, naming what's still held


def python_path():
    """The Python that the installed OBS loads scripts with, from the settings in use."""
    user = configparser.ConfigParser(strict=False, interpolation=None, allow_no_value=True)
    user.read(Path(os.environ["APPDATA"]) / "obs-studio/user.ini", encoding="utf-8-sig")
    return user.get("Python", "Path64bit")


def configure(root, api):
    """Write the portable OBS's settings and its scene collection, with both scripts."""
    config = root / "config/obs-studio"
    (config / "basic/scenes").mkdir(parents=True)
    (root / "scripts").mkdir()
    # Copies, so that OBS's Python writes no __pycache__ into the repository.
    tiler = Path(shutil.copy(TILER, root / "scripts"))
    probe = Path(shutil.copy(PROBE, root / "scripts"))

    general = f"[General]\nFirstRun=true\nLastVersion={LAST_VERSION}\n"
    (config / "global.ini").write_text(general)
    (config / "user.ini").write_text(
        f"{general}EnableAutoUpdates=false\n"
        "[Basic]\nSceneCollection=test\nSceneCollectionFile=test.json\n"
        f"[Python]\nPath64bit={python_path()}\n"
    )

    settings = {
        "api": api,
        "srt": "127.0.0.1:9",  # nothing listens there
        "scene": SCENE,
        "cycle": True,
        "cycle_length": CYCLE,
        "margin": MARGIN,
        "interval": 1,
        "use_chronotv": False,
    }
    probe_settings = {
        "tiler": tiler.as_posix(),
        "records": (root / "records.jsonl").as_posix(),
        "commands": (root / "commands.txt").as_posix(),
        "scene": SCENE,
        "hardware_scene": HARDWARE_SCENE,
        "settings": json.dumps(settings),
    }
    names = (SCENE, HARDWARE_SCENE)
    collection = {
        "name": "test",
        "current_scene": SCENE,
        "current_program_scene": SCENE,
        "scene_order": [{"name": name} for name in names],
        "sources": [
            {"id": "scene", "versioned_id": "scene", "name": name}
            | {"settings": {"items": [], "id_counter": 0}}
            for name in names
        ],
        "modules": {
            "scripts-tool": [
                {"path": tiler.as_posix(), "settings": settings},
                {"path": probe.as_posix(), "settings": probe_settings},
            ]
        },
    }
    (config / "basic/scenes/test.json").write_text(json.dumps(collection))


def desktop_exists(name):
    try:
        win32service.OpenDesktop(name, 0, False, win32con.DESKTOP_READOBJECTS).CloseDesktop()
    except pywintypes.error:
        return False
    return True


def wait_until(condition, what, timeout=30):
    deadline = time.monotonic() + timeout
    while not condition():
        expect(time.monotonic() < deadline, f"still waiting for {what} after {timeout} s")
        time.sleep(0.1)


@contextlib.contextmanager
def hidden(name, exe, *arguments):
    """Run a program on a new Win32 desktop that nothing shows, in a job that dies with us.

    Closing the job's last handle kills every process in it, so that nothing outlives this
    process, however it ends.
    """
    desktop = win32service.CreateDesktop(name, 0, win32con.GENERIC_ALL, None)
    try:
        job = win32job.CreateJobObject(None, "")
        try:
            kind = win32job.JobObjectExtendedLimitInformation
            limits = win32job.QueryInformationJobObject(job, kind)
            flag = win32job.JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
            limits["BasicLimitInformation"]["LimitFlags"] |= flag
            win32job.SetInformationJobObject(job, kind, limits)

            startup = win32process.STARTUPINFO()
            startup.lpDesktop = rf"WinSta0\{name}"
            process, thread, *_ = win32process.CreateProcess(
                str(exe),
                subprocess.list2cmdline([str(exe), *arguments]),
                None,
                None,
                False,
                win32con.CREATE_SUSPENDED,
                None,
                str(exe.parent),
                startup,
            )
            try:
                win32job.AssignProcessToJobObject(job, process)
            except BaseException:
                win32process.TerminateProcess(process, 1)
                raise
            win32process.ResumeThread(thread)
            yield process, desktop
        finally:
            win32job.TerminateJobObject(job, 1)
            accounting = win32job.JobObjectBasicAccountingInformation
            wait_until(
                lambda: not win32job.QueryInformationJobObject(job, accounting)["ActiveProcesses"],
                "the job's processes to exit",
            )
            job.Close()
    finally:
        desktop.CloseDesktop()
        wait_until(lambda: not desktop_exists(name), rf"WinSta0\{name} to go")


def windows(desktop):
    """The desktop's visible windows."""
    try:
        found = desktop.EnumDesktopWindows()
    except pywintypes.error:  # what pywin32 raises for a desktop with no window
        return []
    return [window for window in found if win32gui.IsWindowVisible(window)]


def tiles(state):
    return {row["stream"]: row for row in state["items"] if row["stream"]}


def border(state):
    return next((row for row in state["items"] if row["border"]), None)


def playing(state):
    return [stream for stream, row in tiles(state).items() if not row["muted"]]


def turns(states):
    """(stream, start) for each turn: the stream that plays, and when it began to."""
    found = []
    for state in states:
        now = playing(state)
        if now and (not found or found[-1][0] != now[0]):
            found.append((now[0], state["t"]))
    return found


class Probe:
    """This side of test-srtrelay-tiler-probe.py. Times are the probe's clock."""

    def __init__(self, root, process, desktop):
        self.records = root / "records.jsonl"
        self.commands = root / "commands.txt"
        self.process, self.desktop = process, desktop

    def read(self):
        if not self.records.exists():
            return []
        # The last piece is empty, or a line still being written.
        return [json.loads(line) for line in self.records.read_text().split("\n")[:-1]]

    def states(self, since=0):
        return [record for record in self.read() if "items" in record and record["t"] > since]

    def wait(self, what, find, timeout=30):
        """Poll until find() returns something."""
        deadline = time.monotonic() + timeout
        while not (found := find()):
            exited = win32event.WaitForSingleObject(self.process, 200) != win32event.WAIT_TIMEOUT
            if exited or time.monotonic() > deadline:
                why = "OBS exited" if exited else f"timed out after {timeout} s"
                last = self.states()[-1:]
                # A dialog there is one that nobody can see.
                titles = [] if exited else map(win32gui.GetWindowText, windows(self.desktop))
                shown = f"; windows: {list(titles)}"
                raise AssertionError(f"{why}, waiting for {what}{shown}; last scene: {last}")
        return found

    def state(self, what, matches=lambda _: True, since=0, timeout=30):
        return self.wait(what, lambda: next(filter(matches, self.states(since)), None), timeout)

    def turns(self, count, since):
        def enough():
            found = turns(self.states(since))
            return found if len(found) >= count else None

        return self.wait(f"{count} turns", enough, timeout=count * CYCLE + 15)

    def run(self, command):
        """Have the probe run a command, and return its record."""
        with self.commands.open("a") as commands:
            commands.write(command + "\n")
        record = self.wait(
            f'the probe to run "{command}"',
            lambda: next((r for r in self.read() if r.get("done") == command), None),
        )
        expect("error" not in record, f'the probe\'s "{command}" raised: {record.get("error")}')
        return record


def check_frame(state, color):
    """One tile plays, and the border frames it and its margin, under every tile."""
    expect(len(playing(state)) == 1, f"not one stream playing: {state}")
    edge = border(state)
    expect(edge, f"no border: {state}")
    x, y, width, height = tiles(state)[playing(state)[0]]["box"]
    around = [x - MARGIN, y - MARGIN, width + 2 * MARGIN, height + 2 * MARGIN]
    expect(edge["box"] == around, f"the border is {edge['box']}, not {around}: {state}")
    expect(edge["stretched"] and edge["color"] == color, f"wrong border: {state}")
    lowest = min(state["items"].index(row) for row in tiles(state).values())
    expect(state["items"].index(edge) < lowest, f"the border covers a tile: {state}")


def check_turns(found, order):
    for (stream, _), (following, _) in itertools.pairwise(found):
        next_up = order[(order.index(stream) + 1) % len(order)]
        expect(following == next_up, f"{following} followed {stream}, not {next_up}: {found}")
    # The first turn was watched from partway through.
    for (_, start), (_, end) in itertools.pairwise(found[1:]):
        expect(CYCLE - 1 <= end - start <= CYCLE + 1.5, f"a turn took {end - start:.1f} s: {found}")


def scenario(probe, streams):
    color = probe.wait(
        "the probe to load",
        lambda: next((r["border_color"] for r in probe.read() if "border_color" in r), None),
        timeout=90,
    )
    first = probe.state(
        "a tile for each stream, one of them playing",
        lambda s: set(tiles(s)) == set(STREAMS) and border(s) and len(playing(s)) == 1,
    )
    check_frame(first, color)
    print("ok: a tile per stream, one playing, framed by the border")

    since = first["t"] - 0.1
    check_turns(probe.turns(len(STREAMS) + 2, since), STREAMS)
    for state in probe.states(since):
        check_frame(state, color)
    print(f"ok: the streams take turns of {CYCLE} s in name order, and the border follows")

    enabled = probe.run("toggle")["result"]
    expect(enabled == [False, True, True, False], f'"Mute new tiles" enabled: {enabled}')
    print('ok: "Mute new tiles" is grayed out while cycling, from the moment the settings open')

    done = probe.run("background")["t"]
    state = probe.state("the tiler to move its border", since=done + 2)
    check_frame(state, color)
    names = [row["name"] for row in state["items"]]
    expect(names[0] == "background" and state["items"][1]["border"], f"wrong order: {names}")
    print("ok: the border stays just under the tiles, over a background")

    record = probe.run("cycle-off")
    after = {"items": record["result"]}
    expect(not border(after) and set(tiles(after)) == set(STREAMS), f"cycling off left {after}")
    probe.state("the border to come back", border, since=record["t"])
    print("ok: turning cycling off removes the border")

    streams.remove("cam-3")
    left = ("cam-1", "cam-2")
    state = probe.state("cam-3's tile to go", lambda s: set(tiles(s)) == set(left))
    check_turns(probe.turns(3, state["t"] - 0.1), left)
    check_frame(probe.states()[-1], color)
    print("ok: a stream that's gone loses its tile and its turns")

    since = probe.run("strip cam-2")["t"] + 2
    probe.state("two turns' time", since=since + 2 * CYCLE)
    heard = {tuple(playing(state)) for state in probe.states(since)}
    expect(heard == {("cam-1",)}, f"played with cam-2 off the mixer: {heard}")
    check_frame(probe.states()[-1], color)
    print("ok: a tile without a mixer strip takes no turn")

    since = probe.run("strip cam-1")["t"] + 2
    state = probe.state("silence", since=since)
    expect(not playing(state) and not border(state), f"with no strip left: {state}")
    print("ok: with no strip left, nothing plays and there's no border")

    found = probe.run("hardware")["result"]
    wanted = {"None": True, "True": True, "False": None}  # the toggle's state: hw_decode
    kinds = sorted({key.split()[0] for key in found})
    expect(
        found == {f"{kind} {choice}": value for kind in kinds for choice, value in wanted.items()},
        f"hardware decoding on new tiles: {found}",
    )
    print(f"ok: hardware decoding is on for new tiles unless turned off: {', '.join(kinds)}")
    if "chronotv_receiver" not in kinds:
        print("skipped: ChronoTV Receivers, as this OBS doesn't load the plugin")


def log_lines(root):
    logs = (root / "config/obs-studio/logs").glob("*.txt")
    return [line for log in logs for line in log.read_text(errors="replace").splitlines()]


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--obs",
        type=Path,
        default=Path(os.environ["ProgramFiles"]) / "obs-studio",
        help="OBS's installation folder (default: %(default)s)",
    )
    install = parser.parse_args().obs
    if not (install / "bin/64bit/obs64.exe").is_file():
        parser.error(f"no OBS in {install}")

    streams = set(STREAMS)
    with fake_relay(streams) as api, portable_obs(install) as root:
        configure(root, api)
        exe = root / "bin/64bit/obs64.exe"
        try:
            with hidden(root.name, exe, "--portable", "--multi") as (process, desktop):
                scenario(Probe(root, process, desktop), streams)
            expect(not any("Traceback" in line for line in log_lines(root)), "a script raised")
        except AssertionError:
            wanted = ("tiler", "probe", "Traceback", "Error", "error")
            relevant = [line for line in log_lines(root) if any(w in line for w in wanted)]
            print("OBS's log:", *relevant[-40:], sep="\n", file=sys.stderr)
            raise
    print("PASS")


if __name__ == "__main__":
    main()
