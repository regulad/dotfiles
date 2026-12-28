#!/usr/bin/env python3
# /// script
# requires-python = ">=3.12"
# dependencies = [
#     # Neither fastmcp nor httpx states SemVer, so each is pinned exactly (checked
#     # 2026-12-28), fastmcp to the release the pinned matrix-mcp resolves.
#     "fastmcp==3.2.4",
#     "httpx==0.29.0",
#     # To find Firefox's processes on Windows; pinned, as it states no SemVer.
#     "psutil==7.2.2; sys_platform == 'win32'",
#     # Date-versioned, as the browser it reads is: the newest.
#     "yt-dlp",
# ]
# ///
"""Log the Matrix Slack bridge in to the MacAdmins Slack, without showing a token.

    uv run tools/macadmins-login.py [--dry-run]

Opens Firefox on a throwaway profile at MacAdmins' sign-in. Once you have signed in,
it closes Firefox, takes the session from that profile, and sends the bridge bot
`login token` through the matrix MCP server that Claude Code runs (its
.claude.json), end-to-end encrypted. Then it prints the bot's answer and redacts
the message. The profile is deleted, but the session isn't signed out: the bridge
goes on using it.

It never prints a cookie or a token. A failure after the sign-in prints only the
exception's type, as its text can quote one. It takes Firefox because Slack binds
Chrome's and Edge's sessions to the machine (rusq/slackdump#802), so a bridge
can't use them.
"""

import argparse
import asyncio
import contextlib
import http.cookiejar
import json
import logging
import os
import re
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import traceback
from pathlib import Path
from typing import NoReturn
from urllib.parse import unquote

import httpx
from fastmcp import Client
from fastmcp.client.transports import StdioTransport

WORKSPACE = "macadmins"
START_URL = f"https://{WORKSPACE}.slack.com/"
# DocLoader logs each page's address as a window arrives on it. Slack's client, and
# its /ssb/redirect, load only for a signed-in session. It's the only module turned
# on: nsHttp would write cookies and headers to disk too.
MOZ_LOG = "sync,DocLoader:5"
SIGNED_IN = re.compile(r"OnLocationChange to https://(app\.slack\.com/client/|[a-z0-9.-]+\.slack\.com/ssb/redirect)")
# regulad/homelab's mautrix-slack config: the bot's user name and command prefix.
BOT_LOCALPART = "slackbot"
PREFIX = "!slack"
# The bridge's own patterns (mautrix/slack, pkg/connector/login-cookie.go). The bot
# quotes a value back when it fails one.
TOKEN_PATTERN = re.compile(r"xoxc-[A-Za-z0-9-]+")
COOKIE_PATTERN = re.compile(r"xoxd-[A-Za-z0-9/+=%]+")
# The bridge's own (beeper/slackgo's BrowserUserAgent), so Slack sees one browser.
USER_AGENT = "Mozilla/5.0 (X11; Linux x86_64; rv:152.0) Gecko/20100101 Firefox/152.0"
PREFERENCES = {
    # A first run's pages and questions would sit in front of Slack's sign-in.
    "browser.aboutwelcome.enabled": False,
    "browser.shell.checkDefaultBrowser": False,
    "browser.startup.homepage_override.mstone": "ignore",
    "datareporting.healthreport.uploadEnabled": False,
    "datareporting.policy.dataSubmissionEnabled": False,
    "toolkit.telemetry.reportingpolicy.firstRun": False,
    # Nothing is kept: the profile is deleted.
    "signon.rememberSignons": False,
    "browser.tabs.warnOnClose": False,
    "browser.warnOnQuit": False,
}
# Replaced by the test.
TRANSPORT = None

secrets_loaded = False


def say(text):
    print(text, flush=True)


def stop(text) -> NoReturn:
    sys.exit(f"error: {text}")


# Firefox


def firefox():
    """Firefox's command, the folder its throwaway profile goes in (None for the
    temporary folder), and whether it takes its environment as `flatpak run`'s flags."""
    if sys.platform == "win32":
        for root in ("ProgramFiles", "LOCALAPPDATA"):
            exe = Path(os.environ.get(root, ""), "Mozilla Firefox", "firefox.exe")
            if exe.is_file():
                # Without it, the launcher process exits at once.
                return [str(exe), "--wait-for-browser"], None, False
    elif sys.platform == "darwin":
        for applications in (Path("/Applications"), Path.home() / "Applications"):
            exe = applications / "Firefox.app/Contents/MacOS/firefox"
            if exe.is_file():
                return [str(exe)], None, False
    if found := shutil.which("firefox"):
        # Ubuntu's Firefox is a snap, with a /tmp of its own.
        snap = sys.platform == "linux" and Path("/snap/firefox").is_dir()
        return [found], Path.home() / "snap/firefox/common" if snap else None, False
    if sys.platform == "linux" and shutil.which("flatpak"):
        if not subprocess.run(["flatpak", "info", "org.mozilla.firefox"], check=False, capture_output=True).returncode:
            return ["flatpak", "run"], Path.home() / ".var/app/org.mozilla.firefox", True
    stop("Firefox isn't installed")


def launch(command, flatpak, profile, log):
    environment = {"MOZ_LOG": MOZ_LOG, "MOZ_LOG_FILE": str(log)}
    if flatpak:
        flags = [f"--env={name}={value}" for name, value in environment.items()]
        command, environment = [*command, *flags, "org.mozilla.firefox"], {}
    return subprocess.Popen(
        [*command, "-no-remote", "--profile", str(profile), START_URL],
        env={**os.environ, **environment},
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )


def has_session(profile):
    """Whether the profile's cookie database holds a Slack `d` cookie yet."""
    with tempfile.TemporaryDirectory(dir=profile.parent) as copy:
        try:
            for name in ("cookies.sqlite", "cookies.sqlite-wal"):
                if (profile / name).exists():
                    shutil.copy(profile / name, Path(copy) / name)
            with contextlib.closing(sqlite3.connect(Path(copy) / "cookies.sqlite")) as database:
                query = "SELECT 1 FROM moz_cookies WHERE name = 'd' AND (host = 'slack.com' OR host LIKE '%.slack.com')"
                return database.execute(query).fetchone() is not None
        except (OSError, sqlite3.Error):
            return False


def wait_for_sign_in(process, profile, logs, seconds):
    deadline = time.monotonic() + seconds
    read, signed_in = {}, False
    while time.monotonic() < deadline:
        for log in logs.iterdir():
            with log.open("rb") as stream:
                stream.seek(read.get(log, 0))
                chunk = stream.read()
            end = chunk.rfind(b"\n") + 1  # a partial line waits for the next read
            read[log] = read.get(log, 0) + end
            signed_in = signed_in or bool(SIGNED_IN.search(chunk[:end].decode("utf-8", "replace")))
        closed = process.poll() is not None
        if (signed_in or closed) and has_session(profile):
            return
        if closed:
            stop("Firefox closed before you signed in")
        time.sleep(1)
    stop(f"no sign-in within {seconds // 60} minutes")


def close_windows(process):
    """Post WM_CLOSE, as a window's close button does, to Firefox's windows: taskkill
    without /F didn't reach them (Firefox 162)."""
    import ctypes
    from ctypes import wintypes

    import psutil

    pids = {process.pid}  # the launcher, whose child is the browser
    with contextlib.suppress(psutil.Error):
        pids |= {child.pid for child in psutil.Process(process.pid).children(recursive=True)}
    user32 = ctypes.WinDLL("user32")
    enum_callback = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    user32.EnumWindows.argtypes = [enum_callback, wintypes.LPARAM]
    user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    user32.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    user32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]

    def post(window, _):
        pid, name = wintypes.DWORD(), ctypes.create_unicode_buffer(64)
        user32.GetWindowThreadProcessId(window, ctypes.byref(pid))
        user32.GetClassNameW(window, name, len(name))
        if pid.value in pids and name.value == "MozillaWindowClass":
            user32.PostMessageW(window, 0x0010, 0, 0)  # WM_CLOSE
        return True

    user32.EnumWindows(enum_callback(post), 0)


def close_firefox(process):
    """Ask Firefox to quit, as closing its window does, so that it saves its cookies."""
    if process.poll() is None:
        if sys.platform == "win32":
            close_windows(process)
        else:
            process.terminate()
    try:
        process.wait(20)
    except subprocess.TimeoutExpired:
        say("notice: close the Firefox window to go on")
        process.wait()


def kill_firefox(process):
    if process.poll() is None:
        if sys.platform == "win32":
            subprocess.run(["taskkill", "/F", "/T", "/PID", str(process.pid)], check=False, capture_output=True)
        else:
            process.kill()
        with contextlib.suppress(subprocess.TimeoutExpired):
            process.wait(30)


def remove(folder):
    """Delete the throwaway profile and logs, which hold the session."""
    for _ in range(20):
        shutil.rmtree(folder, ignore_errors=True)
        if not folder.exists():
            return
        time.sleep(1)
    say(f"warning: couldn't delete {folder}, which holds your Slack session: delete it")


def read_session(profile):
    """Slack's cookies from the profile, and the `d` cookie among them."""
    global secrets_loaded
    from yt_dlp.cookies import extract_cookies_from_browser

    secrets_loaded = True
    jar = http.cookiejar.CookieJar()
    for cookie in extract_cookies_from_browser("firefox", profile=str(profile)):
        host = cookie.domain.lstrip(".")
        if host == "slack.com" or host.endswith(".slack.com"):
            jar.set_cookie(cookie)
    if any(cookie.name == "dbd" for cookie in jar):
        stop("Slack bound this session to the browser (a `dbd` cookie), which a bridge can't use")
    values = {cookie.value for cookie in jar if cookie.name == "d"}
    if len(values) != 1:
        stop("Firefox's profile holds no Slack session: sign in again")
    value = values.pop() or ""
    if not COOKIE_PATTERN.fullmatch(unquote(value)):
        stop("the `d` cookie doesn't look like an xoxd- token")
    return jar, value


def sign_in(seconds):
    """Have the operator sign in, and return the session's cookies."""
    command, parent, flatpak = firefox()
    if parent:
        parent.mkdir(parents=True, exist_ok=True)
    for stale in Path(parent or tempfile.gettempdir()).glob("macadmins-login-*"):
        remove(stale)  # a run that was killed left its session there
    work = Path(tempfile.mkdtemp(prefix="macadmins-login-", dir=parent))
    try:
        profile, logs = work / "profile", work / "logs"
        profile.mkdir()
        logs.mkdir()
        preferences = (f"user_pref({json.dumps(k)}, {json.dumps(v)});\n" for k, v in PREFERENCES.items())
        (profile / "user.js").write_text("".join(preferences), encoding="utf-8")
        process = launch(command, flatpak, profile, logs / "firefox")
        try:
            say("notice: sign in to MacAdmins in the Firefox window that opened; it closes by itself")
            wait_for_sign_in(process, profile, logs, seconds)
            say("notice: signed in; closing Firefox")
            time.sleep(3)  # Slack may still be setting cookies
            close_firefox(process)
        finally:
            kill_firefox(process)
        return read_session(profile)
    finally:
        remove(work)


# Slack


def find_tokens(slack, team):
    """Every xoxc- token the session can get, from the places Slack puts one."""
    found = set()
    # As the bridge's own email login asks for it (mautrix/slack, login-email-api.go).
    query = {"app": "client", "response_type": "json", "return_to": "/client"}
    if team:
        query["return_to"], query["teams"] = f"/client/{team}", team
    response = slack.get("https://app.slack.com/auth", params=query)
    with contextlib.suppress(ValueError, KeyError, TypeError, AttributeError):
        found.update(entry.get("token", "") for entry in response.json()["teams"].values())
    for page in ("/", "/ssb/redirect"):
        found.update(TOKEN_PATTERN.findall(slack.get(f"https://{WORKSPACE}.slack.com{page}").text))
    return sorted(token for token in found if TOKEN_PATTERN.fullmatch(token))


def slack_token(jar, wanted):
    """The token of the team to log in: the one wanted, or the Enterprise Grid org."""
    teams = {}
    client = httpx.Client(
        cookies=jar,
        follow_redirects=True,
        timeout=60,
        headers={"User-Agent": USER_AGENT},
        transport=TRANSPORT,
    )
    with client as slack:
        for token in find_tokens(slack, wanted):
            # client.userBoot is what the bridge asks, so it names the bridge's team.
            body = slack.post("https://slack.com/api/client.userBoot", data={"token": token}).json()
            if not body.get("ok"):
                say(f"notice: Slack refused a token: {body.get('error')}")
                continue
            team = body["team"]
            say(f"notice: team {team['id']} ({team['name']}), signed in as {body['self']['name']}")
            teams[team["id"]] = token
    grid = [team for team in teams if team.startswith("E")]
    chosen = wanted or (grid[0] if len(grid) == 1 else next(iter(teams)) if len(teams) == 1 else None)
    if chosen not in teams:
        stop("no single team to log in: pass --team" if teams else "Slack refused the session")
    if not chosen.startswith("E"):
        say("warning: the bridge handles Enterprise Grid only for team IDs that start with E")
    return teams[chosen]


# Matrix


def matrix_server():
    """The matrix MCP server, as Claude Code runs it."""
    config = Path(os.environ.get("CLAUDE_CONFIG_DIR") or Path.home()) / ".claude.json"
    entry = json.loads(config.read_text(encoding="utf-8")).get("mcpServers", {}).get("matrix")
    if not entry:
        stop(f"no matrix MCP server in {config}: apply the dotfiles first")
    return StdioTransport(
        entry["command"],
        entry.get("args", []),
        env={**os.environ, **entry.get("env", {})},
        log_file=Path(os.devnull),  # its errors can quote the command
    )


async def tool(matrix, name, **arguments):
    result = await matrix.call_tool(name, arguments)
    data = result.structured_content
    return data["result"] if isinstance(data, dict) and set(data) == {"result"} else data


async def bot_room(matrix):
    """The chat with the bridge bot, which must hold only the operator and the bot."""
    me = (await tool(matrix, "matrix_whoami"))["user_id"]
    bot = f"@{BOT_LOCALPART}:{me.split(':', 1)[1]}"
    # Reuses the encrypted chat there is, and makes one only if there's none.
    room = (await tool(matrix, "matrix_create_dm", user_id=bot, encrypted=True))["room_id"]
    for _ in range(30):  # a new chat waits for the bot to join
        listed = (await tool(matrix, "matrix_list_room_members", room_id=room))["members"]
        if {member["user_id"] for member in listed} == {me, bot}:
            return room, bot
        await asyncio.sleep(1)
    stop(f"the chat with {bot} doesn't hold just the two of you")


async def send_login(matrix, room, bot, command, wait=90, quiet=10, poll=3):
    """Send the login, print the bot's answers, and redact the message."""

    async def recent():
        return await tool(matrix, "matrix_read_room_recent", room_id=room, limit=20)

    async def redact(event_id, reason):
        await tool(matrix, "matrix_redact_event", room_id=room, event_id=event_id, reason=reason)

    seen = {event["event_id"] for event in await recent()}
    sent = (await tool(matrix, "matrix_send_message", room_id=room, body=command))["event_id"]
    say("notice: login sent to the bridge bot")
    replies, last, deadline = [], None, time.monotonic() + wait
    try:
        while time.monotonic() < deadline and (last is None or time.monotonic() - last < quiet):
            await asyncio.sleep(poll)
            for event in await recent():
                body = event.get("body")
                # A reply with no body yet can't be decrypted until its key arrives.
                if event["sender"] != bot or event["event_id"] in seen or body is None:
                    continue
                seen.add(event["event_id"])
                last = time.monotonic()
                if "xox" in body:
                    await redact(event["event_id"], "quotes a token")
                    body = "(a reply that quoted a token, withheld and redacted)"
                replies.append(body)
                say(f"bridge bot: {body}")
        if not replies:
            say(f"warning: no readable reply from the bridge bot within {wait} s")
    finally:
        await redact(sent, "login token")
        left = [e for e in await recent() if e["event_id"] == sent and not e.get("redacted")]
        if left:
            say("warning: your message is NOT redacted: redact it in a Matrix client")
        else:
            say("notice: your message is redacted")
    return replies


async def main(arguments=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--dry-run", action="store_true", help="sign in and pick the team, send nothing")
    parser.add_argument("--team", help="the team or Enterprise Grid org ID, such as E0123ABCD")
    parser.add_argument("--minutes", type=int, default=15, help="how long to wait for the sign-in")
    options = parser.parse_args(arguments)

    # Matrix first, so that a broken server is found before anyone signs in.
    async with Client(matrix_server()) as matrix:
        room, bot = await bot_room(matrix)
    say("notice: the bridge bot's chat is ready")
    jar, cookie = sign_in(options.minutes * 60)
    token = slack_token(jar, options.team)
    if options.dry_run:
        say("notice: dry run, nothing sent")
        return 0
    async with Client(matrix_server()) as matrix:
        replies = await send_login(matrix, room, bot, f"{PREFIX} login token {token} {cookie}")
    # The connector's msgStepCompleteInstructions (mautrix/slack, l10n.go).
    return 0 if any(reply.startswith("Successfully logged into") for reply in replies) else 1


def report(kind, value=None, trace=None):
    detail = " (message withheld, as it can quote a token)" if secrets_loaded else f": {value}"
    print(f"error: {kind.__name__}{detail}", file=sys.stderr)
    for frame in traceback.extract_tb(trace)[-6:]:  # source lines hold no values
        print(f"    {Path(frame.filename).name}:{frame.lineno} {frame.name}: {frame.line}", file=sys.stderr)


if __name__ == "__main__":
    logging.disable(logging.CRITICAL)
    sys.excepthook = report
    sys.unraisablehook = lambda unraisable: report(unraisable.exc_type)
    try:
        sys.exit(asyncio.run(main()))
    except SystemExit:
        raise
    except BaseException as error:  # noqa: BLE001 - its text can quote a token
        report(type(error), error, error.__traceback__)
        sys.exit(1)
