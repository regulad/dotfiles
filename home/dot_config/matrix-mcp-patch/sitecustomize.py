"""Keep matrix-mcp's encryption catch-up from timing out on a large account.

Before matrix-mcp 0.13.1 reads or sends in an encrypted room, or verifies the
device, it catches up with a /sync asking for full_state, only because
mindroom-nio drops timeout=0 from a request and full_state makes Synapse answer
at once. With a `since` token, Synapse then works through every room: about 20 s
on matrix.regulad.xyz, and over 30 s with cold caches, past matrix-mcp's fixed
30 s limit. A 1 ms poll without full_state takes 0.3 s.

This file is not on the default path. The matrix server's `env`
(claude-code-config.json) and the sign-in hookscripts put this directory on
PYTHONPATH for matrix-mcp alone, and CPython imports `sitecustomize` from it at
startup. Recheck it when bumping the version in .chezmoidata/matrix.toml.

Anything printed goes to stderr, as stdout is the MCP server's protocol.
"""

import sys

try:
    from matrix_mcp import e2ee  # ty: ignore[import-not-found]

    _sync_to_device = e2ee.sync_to_device

    async def _patched(client, since, *, poll_milliseconds, full_state):
        if since and full_state:
            poll_milliseconds, full_state = 1, False
        return await _sync_to_device(
            client, since, poll_milliseconds=poll_milliseconds, full_state=full_state
        )

    e2ee.sync_to_device = _patched
except Exception as exc:  # noqa: BLE001 - a renamed internal must not stop matrix-mcp
    print(f"warning: matrix-mcp's catch-up is unpatched ({type(exc).__name__})", file=sys.stderr)
