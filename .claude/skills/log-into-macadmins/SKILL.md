---
name: log-into-macadmins
description: Log the Matrix Slack bridge in to the MacAdmins Slack again, when its session there has ended. Only the operator invokes it.
disable-model-invocation: true
---

# Log the Slack bridge in to MacAdmins

1. Tell the operator that a Firefox window will open, on a new profile, and to
   sign in to MacAdmins there. Firefox may first ask them to accept its terms.
   The window closes by itself once they're signed in.
2. Run this from the repository's root, in the background, as it waits up to 15
   minutes for the sign-in:

   ```sh
   uv run tools/macadmins-login.py
   ```

3. Report what it printed. The bridge bot's answer says whether the login took.

The script never prints a cookie or a token. Don't read its temporary profile or
logs, or the bridge bot's chat.

- `--dry-run` signs in and picks the team, and sends nothing to the bridge.
- `--team` names the team or Enterprise Grid org, where the script can't choose.
- The `error:` line says why a run failed. After a failure, running it again is
  safe: it deletes what an interrupted run left behind.
