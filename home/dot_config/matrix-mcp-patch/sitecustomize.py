"""Keep matrix-mcp from timing out on a large account.

matrix-mcp 0.13.1 gives a request 30 s, with no setting, and two kinds of /sync
take longer on matrix.regulad.xyz, whose account is in over 800 rooms:

- Before it reads or sends in an encrypted room, or verifies the device, it
  catches up with a /sync asking for full_state, only because mindroom-nio drops
  timeout=0 from a request and full_state makes Synapse answer at once. With a
  `since` token, Synapse then works through every room: about 20 s, and over 30 s
  with cold caches. A 1 ms poll without full_state takes 0.3 s.
- Sorting rooms by activity, and listing invitations, sync every room: 40 s as
  shipped, and about 22 s with members lazy-loaded. So those are lazy-loaded,
  and every request of matrix-mcp's own HTTP client gets 120 s to be answered.

This file is not on the default path. The matrix server's `env`
(claude-code-config.json) and the sign-in hookscripts put this directory on
PYTHONPATH for matrix-mcp alone, and CPython imports `sitecustomize` from it at
startup. Recheck it when bumping the version in .chezmoidata/matrix.toml.

Anything printed goes to stderr, as stdout is the MCP server's protocol.
"""

import sys


def _unpatched(what, exc):
    print(f"warning: matrix-mcp's {what} is unpatched ({type(exc).__name__})", file=sys.stderr)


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
