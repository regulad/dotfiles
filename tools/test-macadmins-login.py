"""Run tools/macadmins-login.py against stand-ins, with made-up secrets, and check
that none of them reaches its output. Firefox, the matrix server and Slack are
fakes; only the matrix server's fake is run as a real MCP server over stdio.

    uv run --with-requirements tools/macadmins-login.py tools/test-macadmins-login.py
"""

import asyncio
import contextlib
import importlib.util
import io
import json
import os
import sys
import tempfile
from pathlib import Path

import httpx
from fastmcp.client.transports import StdioTransport

SCRIPT = Path(__file__).with_name("macadmins-login.py")
TOKEN_E, TOKEN_T = "xoxc-111-EEESECRET", "xoxc-222-TTTSECRET"
COOKIE = "xoxd-abc%2Fdef%2Bghi%3DSECRET"
SECRETS = ("SECRET", "abc%2Fdef", "abc/def")

# Signs in by writing what Firefox writes, then stays open until it exits.
BROWSER = """
import os, sqlite3, sys, time
from pathlib import Path

profile = Path(sys.argv[sys.argv.index("--profile") + 1])
log = Path(os.environ["MOZ_LOG_FILE"] + ".moz_log")
database = sqlite3.connect(profile / "cookies.sqlite")
database.execute("CREATE TABLE moz_cookies (host, name, value, path, expiry, isSecure, originAttributes)")
if os.environ.get("FAKE_SIGN_IN") != "no":
    database.execute("INSERT INTO moz_cookies VALUES ('.slack.com', 'd', ?, '/', 4000000000, 1, '')", (os.environ["FAKE_COOKIE"],))
    database.execute("INSERT INTO moz_cookies VALUES ('.example.net', 'd', 'OTHERSECRET', '/', 4000000000, 1, '')")
database.execute("PRAGMA user_version = 15")
database.commit()
database.close()
if os.environ.get("FAKE_SIGN_IN") != "no":
    log.write_text("V/DocLoader DocLoader [1] calling 2->OnLocationChange to https://app.slack.com/client/E1 0\\n")
time.sleep(6)
"""

# A matrix server whose one chat is the bridge bot's, and whose bot answers.
SERVER = """
import json, os
from pathlib import Path
from fastmcp import FastMCP

ME, BOT = "@me:example.org", "@slackbot:example.org"
STATE = Path(os.environ["FAKE_STATE"])
mcp = FastMCP("fake-matrix")


def state():
    return json.loads(STATE.read_text()) if STATE.exists() else {"sent": None, "redacted": []}


@mcp.tool
def matrix_whoami() -> dict:
    return {"user_id": ME}


@mcp.tool
def matrix_create_dm(user_id: str, encrypted: bool = False) -> dict:
    return {"room_id": "!room:example.org", "created": False}


@mcp.tool
def matrix_list_room_members(room_id: str) -> dict:
    return {"members": [{"user_id": ME}, {"user_id": BOT}], "total": 2, "next_offset": None}


@mcp.tool
def matrix_send_message(room_id: str, body: str) -> dict:
    STATE.write_text(json.dumps({"sent": body, "redacted": []}))
    return {"event_id": "$sent"}


@mcp.tool
def matrix_read_room_recent(room_id: str, limit: int = 20) -> list[dict]:
    now = state()
    if now["sent"] is None:
        return []
    reply = os.environ["FAKE_REPLY"].replace("{command}", now["sent"])
    return [
        {"event_id": "$sent", "sender": ME, "body": None, "redacted": "$sent" in now["redacted"]},
        {"event_id": "$reply", "sender": BOT, "body": reply, "redacted": False},
    ]


@mcp.tool
def matrix_redact_event(room_id: str, event_id: str, reason: str | None = None) -> dict:
    now = state()
    now["redacted"].append(event_id)
    STATE.write_text(json.dumps(now))
    return {"event_id": event_id}


mcp.run(show_banner=False)
"""

results = []


def check(name, ok):
    results.append(ok)
    print(("pass: " if ok else "FAIL: ") + name)


def slack(request):
    url = str(request.url)
    assert f"d={COOKIE}" in request.headers.get("cookie", ""), "cookie not sent"
    assert "OTHERSECRET" not in request.headers.get("cookie", ""), "another site's cookie sent"
    if url.startswith("https://app.slack.com/auth"):
        return httpx.Response(200, json={"teams": {"T1": {"token": TOKEN_T}}})
    if url.startswith("https://macadmins.slack.com/"):
        return httpx.Response(200, text=f'{{"api_token":"{TOKEN_E}"}}')
    team = "E1" if "EEE" in request.content.decode() else "T1"
    return httpx.Response(200, json={"ok": True, "team": {"id": team, "name": "MacAdmins"}, "self": {"name": "me"}})


def run(work, *arguments, reply="Successfully logged into MacAdmins as me", sign_in=True):
    spec = importlib.util.spec_from_file_location("login", SCRIPT)
    login = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(login)
    case = Path(tempfile.mkdtemp(dir=work))
    profiles, state = case / "profiles", case / "state.json"
    env = {"FAKE_STATE": str(state), "FAKE_REPLY": reply}
    login.TRANSPORT = httpx.MockTransport(slack)
    login.firefox = lambda: ([sys.executable, str(work / "browser.py")], profiles, False)
    login.matrix_server = lambda: StdioTransport(
        sys.executable, [str(work / "server.py")], env=env, log_file=Path(os.devnull)
    )
    send = login.send_login

    async def quick(matrix, room, bot, command):
        return await send(matrix, room, bot, command, wait=5, quiet=0.5, poll=0.1)

    login.send_login = quick
    launch = login.launch

    def browse(command, flatpak, profile, log):
        os.environ["FAKE_COOKIE"], os.environ["FAKE_SIGN_IN"] = COOKIE, "yes" if sign_in else "no"
        return launch(command, flatpak, profile, log)

    login.launch = browse
    out = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(out):
        try:
            code = asyncio.run(login.main(list(arguments)))
        except SystemExit as exit_:
            print(exit_)
            code = 1
        except BaseException as error:  # noqa: BLE001 - as the script's handler does
            login.report(type(error), error, error.__traceback__)
            code = 2
    sent = json.loads(state.read_text()) if state.exists() else {"sent": None, "redacted": []}
    left = list(profiles.glob("*")) if profiles.exists() else []
    return code, out.getvalue(), sent, left


def leaks(text):
    return any(secret in text for secret in SECRETS)


with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as folder:
    work = Path(folder)
    (work / "browser.py").write_text(BROWSER, encoding="utf-8")
    (work / "server.py").write_text(SERVER, encoding="utf-8")

    code, out, sent, left = run(work)
    check(
        "logs in the Grid team with the cookie", code == 0 and sent["sent"] == f"!slack login token {TOKEN_E} {COOKIE}"
    )
    check("redacts its message", sent["redacted"] == ["$sent"] and "your message is redacted" in out)
    check("prints no secret", not leaks(out))
    check("deletes the profile", left == [])

    code, out, sent, left = run(work, "--dry-run")
    check("a dry run sends nothing", code == 0 and sent["sent"] is None and not leaks(out) and left == [])

    code, out, sent, left = run(work, reply="Invalid value: `{command}`")
    check(
        "a reply quoting the token is withheld and redacted",
        code == 1 and "$reply" in sent["redacted"] and not leaks(out),
    )

    code, out, sent, left = run(work, sign_in=False)
    check(
        "no sign-in sends nothing",
        code == 1 and "closed before you signed in" in out and sent["sent"] is None and left == [],
    )

print(f"{sum(results)} of {len(results)} passed")
sys.exit(0 if all(results) else 1)
