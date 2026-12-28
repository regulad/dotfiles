"""Keep matrix-mcp working on a large account, and synced.

matrix-mcp 0.13.1 gives a request 30 s, with no setting, and two kinds of /sync
take longer on matrix.regulad.xyz, whose account is in over 800 rooms:

- Before it reads or sends in an encrypted room, or verifies the device, it
  catches up with a /sync asking for full_state, only because mindroom-nio drops
  timeout=0 from a request and full_state makes Synapse answer at once. With a
  `since` token, Synapse then works through every room: about 20 s, and over 30 s
  with cold caches. A 1 ms poll without full_state takes 0.3 s.
- Sorting rooms by activity syncs every room: 40 s as shipped, and about 22 s
  with members lazy-loaded. So members are lazy-loaded, and every request of
  matrix-mcp's own HTTP client gets 120 s to be answered.

It also syncs only when a tool call needs it, so the keys queued for this device
pile up until the next encrypted read, which then fetches them all. So a running
`serve` does what `matrix-mcp e2ee setup` does, at startup and periodically. Each
round holds the encryption store's lock, which a tool call waits up to 60 s for.

On Windows, sending to an encrypted room with an unverified device fails. nio
names its device-trust files after the user ID, whose ':' makes each an NTFS
alternate data stream, and saves them by renaming a file over that name. So
there they are written in place.

This file is not on the default path. The matrix server's `env`
(claude-code-config.json) and the sign-in hookscripts put this directory on
PYTHONPATH for matrix-mcp alone, and CPython imports `sitecustomize` from it at
startup. Recheck it when bumping the version in .chezmoidata/matrix.toml.

Anything printed goes to stderr, as stdout is the MCP server's protocol.
"""

import asyncio
import os
import sys

# Seconds between the background syncs, as the operator decided.
_SYNC_SECONDS = 600


def _unpatched(what, exc):
    print(f"warning: matrix-mcp's {what} is unpatched ({type(exc).__name__})", file=sys.stderr)


# This is a workaround for https://github.com/mindroom-ai/matrix-mcp/issues/38
try:
    from nio.store import file_trustdb  # ty: ignore[import-not-found]

    def _save_in_place(self):
        with open(self._filename, "w") as store:
            store.writelines(entry.to_line() for entry in self._entries)

    if os.name == "nt":
        file_trustdb.KeyStore._save = _save_in_place
except Exception as exc:  # noqa: BLE001 - a renamed internal must not stop matrix-mcp
    _unpatched("trust file save", exc)

# This is a workaround for https://github.com/mindroom-ai/matrix-mcp/issues/34
try:
    from matrix_mcp import e2ee  # ty: ignore[import-not-found]

    _sync_to_device = e2ee.sync_to_device

    async def _without_full_state(client, since, *, poll_milliseconds, full_state):
        if since and full_state:
            poll_milliseconds, full_state = 1, False
        return await _sync_to_device(
            client, since, poll_milliseconds=poll_milliseconds, full_state=full_state
        )

    e2ee.sync_to_device = _without_full_state
except Exception as exc:  # noqa: BLE001 - a renamed internal must not stop matrix-mcp
    _unpatched("encryption catch-up", exc)

# This is a workaround for https://github.com/mindroom-ai/matrix-mcp/issues/35
try:
    import httpx  # ty: ignore[import-not-found]
    from matrix_mcp.matrix_http import MatrixHTTP  # ty: ignore[import-not-found]
    from matrix_mcp.matrix_rooms import MatrixRooms  # ty: ignore[import-not-found]

    _client = MatrixHTTP.client
    _filtered_sync = MatrixRooms._filtered_sync

    def _patient_client(self):
        client = _client(self)
        client.timeout = httpx.Timeout(30, read=120)
        return client

    async def _lazy_filtered_sync(self, sync_filter):
        room = sync_filter.get("room", {})
        state = {**room.get("state", {}), "lazy_load_members": True}
        return await _filtered_sync(self, {**sync_filter, "room": {**room, "state": state}})

    MatrixHTTP.client = _patient_client
    MatrixRooms._filtered_sync = _lazy_filtered_sync
except Exception as exc:  # noqa: BLE001 - as above
    _unpatched("room sync", exc)

try:
    from fastmcp import FastMCP  # ty: ignore[import-not-found]
    from matrix_mcp.config import MatrixMCPConfig  # ty: ignore[import-not-found]
    from matrix_mcp.e2ee import MatrixE2EE  # ty: ignore[import-not-found]

    # Only `serve` runs this, so the sign-in's commands start no background sync.
    _run_stdio = FastMCP.run_stdio_async

    async def _keep_synced():
        while True:
            try:
                await MatrixE2EE(MatrixMCPConfig.load()).setup()
            except Exception as exc:  # noqa: BLE001 - the next round tries again
                print(
                    f"warning: matrix-mcp's background sync failed ({type(exc).__name__})",
                    file=sys.stderr,
                )
            await asyncio.sleep(_SYNC_SECONDS)

    async def _run_stdio_synced(self, *args, **kwargs):
        task = asyncio.create_task(_keep_synced())
        try:
            return await _run_stdio(self, *args, **kwargs)
        finally:
            task.cancel()

    FastMCP.run_stdio_async = _run_stdio_synced
except Exception as exc:  # noqa: BLE001 - as above
    _unpatched("background sync", exc)
