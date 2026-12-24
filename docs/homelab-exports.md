# Homelab exports

regulad/homelab generates the SSH client configuration and the host keys for
the homelab hosts reached by SSH directly: its `exported` inventory groups.
This repository deploys them and doesn't define those hosts itself. It also
exports the credentials of accounts it makes for this repository's tools
(Credentials, below).

## How they get here

homelab renders `ssh_config` and `known_hosts` from its inventories,
age-encrypts both to the recipient in `.chezmoi.toml.tmpl`, and commits them
straight to this repository's master through GitHub's API, as regubot
(`bot@regulad.net`), so GitHub signs the commit:

- `dot_ssh/config.d/encrypted_private_98-homelab.age`, deployed to
  `~/.ssh/config.d/98-homelab`;
- `dot_ssh/known_hosts.d/encrypted_private_homelab.age`, deployed to
  `~/.ssh/known_hosts.d/homelab`.

The commit is `[no ci]`: CI holds no age key to decrypt the files with, and
its applies run with `--exclude encrypted`, so the commit can't change what
CI checks. Machines without credentials apply the same way and get neither
file. Master's ruleset (`.github/settings.yml`) lets regubot's write role
past the required check.

`dot_ssh/config.tmpl` reads the second file through `UserKnownHostsFile` and
tags every host `rsa3072` by default, so the generated blocks carry no `Tag`.
`98-` sorts before the hand-written `99-*` files, so its values win.

`~/.local/state/ssh/known_hosts` isn't managed: it is each machine's state,
where ssh records the keys accepted there, first in `UserKnownHostsFile`. It
lives there rather than in `~/.ssh`, which the dotfiles image run read-only
can't write ([containers.md](containers.md#the-dotfiles-image)). The
`~/.ssh/known_hosts` that held them before is still read, and
`.chezmoiignore.tmpl` keeps both out of this repository. github.com's keys
come from the managed `known_hosts.d/github` beside homelab's, and those of
hosts defined in this repository from `known_hosts.d/dotfiles`.

To pick up a new export on a machine: `git pull` the source, then
`chezmoi apply ~/.ssh/config.d/98-homelab ~/.ssh/known_hosts.d/homelab`.

## Credentials

homelab exports the credentials of the accounts it makes for this
repository's tools the same way: age-encrypted, and committed by regubot as
`[no ci]`.

- `.chezmoitemplates/secrets/jenkins-svc-dotfiles.json.age`: the Jenkins
  account `svc-dotfiles` on ci.regulad.xyz, as JSON with `username` and
  `token`. `.chezmoidata/jenkins.toml` names it, and the Jenkins MCP server's
  entries read it ([MCP servers](mcp-servers.md)).

homelab rewrites the file whenever the token rotates, so it is never edited
here. To pick up a new token on a machine: `git pull` the source, then
`chezmoi apply ~/.local/state/claude/.claude.json ~/.config/codex/config.toml`
on Linux ([containers.md](containers.md#special-cases)), or
`chezmoi apply ~/.claude.json ~/.codex/config.toml` on macOS and Windows.

## What stays here

Hosts homelab doesn't define keep their hand-written `config.d/99-*` file:
the forges, NC State's hosts, the iOS devices, longitude, minilith, minintosh,
winlite, u5g-us, the JetKVM, and Forgejo's SSH behind Cloudflare Access.
