---
name: log-into-macadmins
description: Log the Matrix Slack bridge in to the MacAdmins Slack again, when its session there has ended. Only the operator invokes it.
disable-model-invocation: true
---

# Log the Slack bridge in to MacAdmins

Slack can answer a login here by signing the operator out of MacAdmins on every
device, as suspicious activity: it mails them a `[Security Notice]`, and the
bridge bot reports `BAD_CREDENTIALS`. After such a sign-out, don't run this
again unless the operator asks for it.

1. Have the operator turn on the `tsexit` exit node
   (`tailscale set --exit-node=tsexit`), so that they sign in from the bridge's
   public address. `tailscale status --json` has `ExitNodeStatus` while one is
   on. They can turn it off once the window has closed. Whether the address is
   what Slack minds isn't established.
2. Tell the operator that a Firefox window will open, on a new profile, and to
   sign in to MacAdmins there. Firefox may first ask them to accept its terms.
   The window closes by itself once they're signed in. Tell them that Slack may
   sign them out afterward.
3. Run this from the repository's root, in the background, as it waits up to 15
   minutes for the sign-in:

   ```sh
   uv run tools/macadmins-login.py
   ```

4. Report what it printed. The bridge bot's answer says whether the login took,
   not whether it lasts.

The script never prints a cookie or a token. Don't read its temporary profile or
logs, or the bridge bot's chat.

- `--dry-run` signs in and picks the team, and sends nothing to the bridge.
- `--team` names the team or Enterprise Grid org, where the script can't choose.
- The `error:` line says why a run failed. After such a failure, running it
  again is safe: it deletes what an interrupted run left behind.
