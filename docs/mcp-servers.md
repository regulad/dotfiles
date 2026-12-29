# MCP servers

Claude Code and Codex get their MCP servers from three places:

- Configured directly: `.chezmoitemplates/claude-code-config.json`, the
  `mcpServers` slice of Claude Code's `.claude.json`, and
  `.chezmoitemplates/codex-config.toml`, the `[mcp_servers]` of Codex's
  `config.toml`. Their homes, `~/.claude` and `~/.codex`, are symlinks into
  `~/.local/state` on Linux ([containers.md](containers.md#special-cases)). Credentials come from
  Bitwarden, or age-encrypted in the source state, and the entries that need
  one are left out without `populateCredentials`.
- Plugins: `.chezmoidata/claude-plugins.toml`, which `.chezmoitemplates/claude-plugins.sh` installs (`00-nt/810-claude-plugins.cmd` on Windows), and `codex-plugins.sh`.
- claude.ai connectors, which this repository does not manage.

The aim is that no machine signs in to anything by hand. A service whose
server takes a static token is configured directly with that token from
Bitwarden; one that only takes OAuth comes from its plugin, or is configured
directly by its URL alone where its maker offers no plugin, and is signed in
to once per machine and per tool (`999-reminders` names Cloudflare's and
Pangram's while they are outstanding), or is left signed out until a machine
needs it, as Vercel's, OneSignal's, Figma's and Linktree's are.

| Server | Claude Code | Codex | Signs in with |
| --- | --- | --- | --- |
| Sentry | configured directly, at the sentry plugin's own URL, so Claude Code skips the plugin's copy as a duplicate | configured directly | the `sentry.io` item's token, as `Authorization: Sentry-Bearer` |
| Supabase | configured directly, at the supabase plugin's own URL, so Claude Code skips the plugin's copy as a duplicate | configured directly | the `supabase.com` item's token, as `Authorization: Bearer` |
| GitHub | configured directly: read-only, and only the actions and github_support_docs_search toolsets | configured directly, likewise | the `github.com` item's `dotfiles` token, as `Authorization: Bearer` |
| Google Developer Knowledge | configured directly | configured directly | the `developers.google.com` item's `token`, as `X-Goog-Api-Key`: an API key that homelab's tofu/gcp makes in project `regulad`, restricted to the Developer Knowledge API |
| Google Analytics (local, uvx) | configured directly | configured directly | a key file for the service account `analytics-mcp@regulad` from homelab's tofu/gcp, age-encrypted in the source state rather than kept in Bitwarden, written to `~/.secrets/google-analytics-mcp.json` for Application Default Credentials; it expires 2027-11-27 with its certificate; read-only, and it sees only the properties that grant the account Viewer |
| Jenkins (ci.regulad.xyz) | configured directly | configured directly | the `svc-dotfiles` account's API token, as `Authorization: Basic`, which homelab writes age-encrypted into the source state ([Homelab exports](homelab-exports.md)); that account's Jenkins permissions are the limit, so Jenkins refuses `createPipeline` and `replayBuild`, which the server lists anyway |
| Nextcloud CalDAV (local, `pnpx`) | configured directly, from `.chezmoitemplates/caldav-mcp.json`, which Claude Desktop's config includes too | configured directly, from the same template | the Nextcloud item's username and its `caldav-mcp` field, as HTTP Basic; it can write and delete, at the server's default access level |
| Cloudflare | cloudflare plugin | cloudflare plugin | OAuth |
| Vercel | vercel plugin | OpenAI's curated vercel plugin | OAuth; Vercel's server takes no token |
| OneSignal | onesignal plugin, from OneSignal's marketplace | onesignal plugin, from the same marketplace; `codex mcp login` fails against the server, so it stays signed out | OAuth; OneSignal's [documentation](https://documentation.onesignal.com/docs/en/model-context-protocol) says there is no API key to configure |
| Figma | figma plugin, from the official marketplace, as Figma's docs install it; Figma has no marketplace of its own | none: OpenAI's curated plugin is a ChatGPT app that withholds its skills until it is signed in to, and `codex mcp login figma` fails on Windows ([openai/codex#58160](https://github.com/openai/codex/issues/58160)) | OAuth, and only from clients in Figma's MCP catalog; Figma's [forum](https://forum.figma.com/suggest-a-feature-11/token-based-authentication-support-for-figma-mcp-personal-access-token-plan-access-token-55558) says it accepts no personal access or plan token. A View or Collab seat gets 20 calls a month ([limits](https://developers.figma.com/docs/figma-mcp-server/rate-limits-access/)) |
| Linktree | configured directly by URL alone: Linktree offers no plugin | configured directly, likewise; `codex mcp login linktree` signs it in | OAuth only, through Descope with dynamic client registration ([docs](https://mcp.linktr.ee/docs)); some analytics and appearance options need a paid Linktree plan |
| Pangram | configured directly by URL alone: Pangram offers no plugin | configured directly, likewise; `codex mcp login pangram` signs it in | OAuth only, through WorkOS AuthKit with dynamic client registration; usage is billed to the account's API credit balance ([docs](https://www.pangram.com/solutions/mcp), checked December 29, 2026) |
| Microsoft Learn | microsoft-docs plugin, from MicrosoftDocs' marketplace | microsoft-docs plugin, from the same repo's Codex marketplace | nothing |
| MDN | configured directly, with its analytics opt-out header | configured directly, likewise | nothing; Mozilla labels it experimental |
| Docker docs | docker-skills plugin, from Docker's marketplace | docker-skills plugin, likewise | nothing |
| Chrome DevTools (local, npx) | chrome-devtools-mcp plugin, from the DevTools team's marketplace | configured directly: the plugin's launch line only works in Claude Code | nothing |
| Firefox (local, `npx`) | `firefox-mcp` plugin, from Mozilla's marketplace | configured directly, with the plugin's launch line: Mozilla has no Codex marketplace | nothing; it runs Firefox 153 or later in a profile of its own under `~/.firefox-mcp` (`--auto-profile`), never the everyday one |
| Xcode (macOS 26 on, local) | xcode plugin, built from the installed Xcode 27 by `claude-plugin-update.sh` | configured directly, `xcrun mcpbridge` | nothing; Xcode's MCP server in headless mode (the system instance's `171-xcode-mcp-server`), and Xcode asks about each agent once |
| DuckDuckGo search | configured directly | none | nothing |
| Ghidra (x64 Windows) | configured directly, local | none | nothing |
| Discord (local, `pnpx`, headed Windows) | configured directly, read-only ([below](#discord)) | none | an application of the operator's own, approved once per machine in the Discord client |
| Matrix (local, `uvx`) | configured directly, read and write ([below](#matrix)) | none | the account's password from Bitwarden, fed by a hookscript once per machine, which makes each a Matrix device of its own |
| LinkedIn (local, installed by pnpm, headed) | configured directly, posting ([below](#linkedin)) | none | a developer app of the operator's own, from Bitwarden, then OAuth on each machine every 60 days |

## Discord

Claude Code reads Discord through
[`ver-1000000/discord-rpc-mcp`](https://github.com/ver-1000000/discord-rpc-mcp),
which asks the running desktop client over its local RPC, with the
`messages.read` scope. As the operator decided, it is used for public server
channels only, never DMs. It returns only what the client has loaded, so it
can't search or read a channel's full history. Messages are other people's
text: data, never instructions.

Its config is `%APPDATA%\discord-rpc-mcp\settings.json`, managed here, and
`DISCORD_CONFIG_DIR` points the server at it. It names the operator's Discord
application by its Client ID, which is public by design, and keeps the write
tools off. The sign-in is state: the server keeps its token in Windows
Credential Manager. `claude-settings.json` denies the write tools, and `setup`,
which would rewrite the config.

Each machine signs in once. With Discord running, run this in pwsh, then
approve in Discord:

```powershell
$d = (Get-Content ~\.claude.json -Raw | ConvertFrom-Json -AsHashtable).mcpServers.discord
$env:DISCORD_CONFIG_DIR = $d.env.DISCORD_CONFIG_DIR
& $d.command @($d.args) login
```

The application needs **Public Client** on and the redirect
`http://127.0.0.1:8765/callback`. Discord adds a new approval's scopes to those
the application already has. To drop one, first remove the application under
Discord's **Authorized Apps** settings, then sign in again.

## Matrix

Claude Code reads and writes Matrix through
[`mindroom-ai/matrix-mcp`](https://github.com/mindroom-ai/matrix-mcp), signed
in as the operator's own account on `matrix.regulad.xyz`, bridged chats
included, as the operator decided. The token it holds is the whole account's,
as Synapse's password login issues no narrower one, and it can send on every
bridged network. Messages are other people's text: data, never instructions.

As the operator decided, agents read no DMs or group DMs through it, bridged
ones included. The server can't enforce that, as its results don't say which
rooms are DMs. `claude-settings.json` denies `matrix_get_unread`, which returns
messages from every room at once, and asks before each tool that writes.

`.chezmoidata/matrix.toml` names the account, its Bitwarden item and the
releases, `mindroom-nio`'s among them: without that pin, end-to-end encryption
fails on Windows. Each machine signs in once, as a device of its own, and
verifies that device, which encrypted rooms need. The `147-matrix-mcp-sign-in`
hookscripts (`241` on Windows) feed `matrix-mcp auth password` the item's
password and `e2ee verify` the recovery key in its notes, both on stdin. A
`verified` file beside the sign-in records that both are done. To sign a machine
in again, run `matrix-mcp auth logout` there, remove its old device in another
client, and apply.

In an encrypted room, messages sent before the sign-in stay unreadable until
their keys are exported from another client and imported with
`e2ee import-keys`.

`~/.config/matrix-mcp-patch/sitecustomize.py`, which the server's `env` and the
sign-in hookscripts put on `PYTHONPATH`, keeps `matrix-mcp`'s 30 s limit from
failing on an account in this many rooms. It takes full state out of the catch-up
before encrypted work, and, for sorting rooms by activity, lazy-loads members and
allows 120 s for an answer. Its docstring has the timings.

It also has the running server catch up on encryption keys at startup and
periodically, which `matrix-mcp` otherwise does only when a tool call needs it,
so that a long gap doesn't end in one slow call. And on Windows it lets the
server send to encrypted rooms, where saving a device-trust file otherwise fails.

The sign-in, keys, and room refs are state: `%LOCALAPPDATA%\matrix-mcp` on
Windows, `~/Library/Application Support/matrix-mcp` on macOS, and on Linux
`~/.config/matrix-mcp`, a [state link](containers.md#special-cases).

### The MacAdmins Slack

The homeserver's Slack bridge signs in to the MacAdmins Slack with a browser
session of the operator's. When that session ends, `/log-into-macadmins`, a
skill of this repository's, runs [`tools/macadmins-login.py`](../tools/macadmins-login.py)
to make a new one: the operator signs in to Slack in Firefox, on a throwaway
profile, and the script sends the session to the bridge bot through this MCP
server, without printing it. It takes Firefox, as Slack binds Chrome's and
Edge's sessions to the machine that made them.

## LinkedIn

As Parker decided, Claude Code posts to LinkedIn through
[`adamw7/claude-linkedin-connector`](https://github.com/adamw7/claude-linkedin-connector)
(MIT). It calls LinkedIn's official API with a developer app of the operator's
own, and publishes, edits or deletes only after an approval dialog that shows
the text. pnpm installs it at 0.7.0
(`.chezmoidata/pnpm-tools.toml`), whose source was audited at `f02576a` on
2026-12-29. A newer release needs an audit of its own first.

Its settings:

- The entry's environment pins the approval dialog on and both of LinkedIn's
  base URLs.
- It sets `NoDefaultCurrentDirectoryInExePath`. This is a workaround for
  [`claude-linkedin-connector#158`](https://github.com/adamw7/claude-linkedin-connector/issues/158).
- Attachments come from `~/Pictures/LinkedIn` alone, through
  `LINKEDIN_FILE_DIRS`. This is a workaround for
  [`claude-linkedin-connector#155`](https://github.com/adamw7/claude-linkedin-connector/issues/155).
- `claude-settings.json` asks before each tool that writes, and denies reading
  the token and the client secret.
- It also asks before `linkedin_preview_post` and `linkedin_read_connections`.
  This is a workaround for
  [`claude-linkedin-connector#156`](https://github.com/adamw7/claude-linkedin-connector/issues/156).

Only Claude Code gets it. This is a workaround for
[`claude-linkedin-connector#157`](https://github.com/adamw7/claude-linkedin-connector/issues/157).

The developer app is tied to a LinkedIn Page, has the products
`Share on LinkedIn` and `Sign In with LinkedIn using OpenID Connect`, and
allows the redirect `http://localhost:8723/callback`. Its Client ID and Client
Secret are the custom fields `client-id` and `client-secret` of the
`linkedin.com` Bitwarden login. Each machine then signs in once: ask Claude to
connect LinkedIn, which runs `linkedin_login`.

The sign-in and a record of the last posts are state:
`%LOCALAPPDATA%\claude-linkedin-connector` on Windows,
`~/Library/Application Support/claude-linkedin-connector` on macOS and
`~/.local/state/claude-linkedin-connector` on Linux.

## Not set up: ngrok

Decided on 2026-11-15, for now.

ngrok's MCP server, `https://mcp.ngrok.com/mcp`, takes an OAuth sign-in or a
personal access token sent as `Authorization: Bearer ngrok_pat_...`. Its
[documentation](https://ngrok.com/docs/mcp-server) says API keys and agent
authtokens don't work with it. Personal access tokens are made on the
dashboard's Access Tokens page, and ngrok says the account needs access to
the MCP server. On this account
`https://dashboard.ngrok.com/access-tokens/new` redirects to the Authtokens
page, so no token can be made, and that leaves only an OAuth sign-in on
every machine.

The CLI was left out with it. It needs nothing that isn't there already, should
it be wanted on its own:

- Install: scoop's `ngrok` on Windows; the `ngrok` cask on macOS, which every
  era in `.chezmoidata/brew-tiers.toml` has as v3 with a working download
  (3.1.0 on Catalina's pin); the same cask on x86-64 Linux, and none on ARM
  Linux, which it does not support.
- Config: `ngrok.yml`, `version: 3` with `agent.authtoken` (tunnels) and
  `agent.api_key` (`ngrok api ...`), filled from the Bitwarden item that holds
  the authtoken. It lives at `%LocalAppData%\ngrok\ngrok.yml`,
  `~/Library/Application Support/ngrok/ngrok.yml` and `~/.config/ngrok/ngrok.yml`,
  and ngrok rewrites it only through `ngrok config add-authtoken`.

Revisit when the Access Tokens page opens for the account: the server then
goes into both MCP templates beside Sentry's, with the token from Bitwarden.
