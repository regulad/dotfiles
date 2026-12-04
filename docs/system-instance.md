# The system instance

A plan, not built yet: everything the POSIX hookscripts do as root moves into a second chezmoi instance, `system/`, applied as root to `/` on Linux and macOS. Windows keeps its hookscripts, since its system work is registry, services and scheduled tasks rather than files.

Parker decided it on 2026-11-27, in a Claude Code session on the Fedora machine (`adfb9c55`) that tested the mechanics below, and settled the open questions on 2026-12-04. The map of what moves was redone against `51e3e50` on 2026-12-04. The code waits on other work.

What it gets:

- **One elevation per apply,** in place of the `sudo` calls spread across scripts.
- **Drift outside dotfiles shows:** `chezmoi diff` and `verify` against `/etc`.
- **Smaller hookscripts,** left with packages and other work that is the user's.

## Design

- **The source** is `system/`, beside `home/` at the repository's top, which `.chezmoiroot` keeps out of the user apply. It shares `home/.chezmoidata` and `home/.chezmoitemplates` through symlinks of the same names, and reads the source files it needs from `home/` with `include`: the apt and RPM keys (Adoptium's included), `dot_x509/ca` and the rsa3072 public key.
- **`run_before_000-system`,** in `00-linux` and `00-macos` from one shared partial, applies it at the start of every user apply, unless `DOTFILES_SKIP_SYSTEM` is set:

  ```sh
  sudo env <data> "{{ .chezmoi.executable }}" apply --init \
    --source <workingTree>/system --destination / \
    --config <state dir>/chezmoi.toml --persistent-state <state dir>/chezmoistate.boltdb
  ```

- **Config and state** live in `/var/lib/dotfiles/` on Linux and `/var/db/dotfiles/` on macOS.
- **Its data:** `system/.chezmoi.toml.tmpl` takes the machine facts from a partial it shares with `home/.chezmoi.toml.tmpl` (that file's machine facts, which end before its two prompts), through `includeTemplate`. Under a `[data.system]` table, it adds what only the user apply knows, passed by the 000 script through `sudo env`:
  - the target user, home, UID and GID;
  - `useHeadless`, which is a prompt in the user's config;
  - `WSL_DISTRO_NAME`, which `sudo` strips, and which forces `useHeadless` off on WSL.
- **No secrets:** no system step uses Bitwarden or age.
- **The preamble splits** into a shared core of detection (the OS floors, `IS_WSL`, `CONTAINERIZED`, `IS_ATOMIC`), the user preamble (brew, the `$HOME` paths, `can_sudo` and `require_sudo`) and a system preamble. Today's refuses to run as root.
- **System work, in chezmoi's terms:**
  - A plain file is an ordinary entry, created as root. A `sudoers` drop-in is `private_readonly_` (0400), checked with `visudo -c`.
  - An edit to a file the OS owns (`/etc/shells`, `pam.d`, `/etc/environment`, `/etc/fstab`, `/etc/ssl/cert.pem`) is a `modify_` script.
  - An action (packages, repositories, trust stores, `chsh`, `rpm-ostree`) is a `run_onchange_` script that hashes what it depends on.
  - A systemd mask is a `symlink_` entry pointing at `/dev/null`.
  - An entry only images get (the `sshd` drop-ins, the host-key unit, the masks, the machine ID's symlink) is gated on `isImage` in the instance's `.chezmoiignore`.
- **Template gates apply here too:** a `system/` template never gates on whether something the user apply installs exists yet (AGENTS.md, "Template gates").

What was tested on 2026-11-27:

- Shared data and partials, through symlinks.
- `modify_`, `symlink_` and `run_onchange_` in the second instance.
- `apply --init` re-rendering its config.
- The nested apply from a `run_before` script, with separate state files, and its skip on `DOTFILES_SKIP_SYSTEM`.

## Images

- **The Dockerfiles get a system layer,** as root, before the user layer. It installs the bootstrap packages and chezmoi, then runs the system apply with `isImage` set, and pre-creates the brew prefix for UID 1000.
  - The layer gets chezmoi as README.md's install steps do: `dnf` on Fedora, and `get.chezmoi.io/lb` with `-t v<version>` on Ubuntu 26.04, which doesn't package it.
- **The user layer** installs brew without `sudo`, then runs `chezmoi init` and `apply` with `DOTFILES_SKIP_SYSTEM=1`.
- **`ENTRYPOINT ["/sbin/init"]`,** with no `CMD`.
- **The machine ID:** installing systemd writes one, so today's images probably all carry the same ID; only the WSL tarballs blank it.
  - `/etc/machine-id` becomes a symlink to an empty `/var/lib/machine-id/machine-id` on a named volume. systemd wrote the ID through it, and it survived recreating the container (tested 2026-11-27).
  - A bind mount works only if the empty file exists first.
- **The chroot apply in `wsl-package`** runs the system instance too, without the skip, since the WSL steps are system steps. It saves and restores the system state file as it does the user's.
- **No change** for `oobe.sh`, `wsl-update` and `macos-apply.yml`: each runs a full apply, which includes the system step.

## What moves

Script names are under `.chezmoiscripts/`.

**Linux**

- **Moves whole:**
  - `004-emudhra-distrust` and `140-ca-certs`. The latter reads the CA from the source (`dot_x509/ca`) instead of `~/.x509/ca`, which the user apply deploys only after it.
  - `020-dnf-packages` with its repositories (Adoptium included), and `010-fedora`'s RPM Fusion.
  - `011` and `012`, the VS Code repositories.
  - The WSL steps: `003` `tmp.mount`, `004` `binfmt` and `006` the GPU.
- **Splits** (what stays with the user is named):
  - `021-apt-packages`: `rustup` stays.
  - `024-sudo-ws`: its probe of the user's `sudo` stays, and the system half checks `sudoers` instead.
  - `025-pam-sudo-rssh`: the probes and the agent test stay.
  - `090-tailscale`: installing Tailscale and setting its operator move; the probe of its preferences stays.
  - `130-shell-setup`: `chsh` and `usermod` move, for the target user from data; `oh-my-zsh` stays.
  - `170-firefox-policies`: the flatpak `--user` path stays.
  - `005-homebrew`: the system pre-creates the prefix, owned by the user, and installing Homebrew stays.
  - `01-fedora/020-flatpak-packages`: its system list may move.

**Bluefin** (`02-bluefin`, besides the Linux scripts above that it runs)

- **Moves whole:**
  - `014` `networkd` off, its masks as `symlink_` entries, and `015` the boot details.
  - `020` the `rpm-ostree` packages.
  - `010` the `veracrypt` udev rule, `011` the bridge unit and `013` `tcrypt.conf`. `011` takes the user from data rather than `.chezmoi.username`, which is root there.
- **Stays with the user:** `012`.

**macOS**

<!-- LTeX: rules-=EN_REPEATEDWORDS -->

- **Moves whole:**
  - `003` the Command Line Tools, Xcode and Rosetta.
  - `004` `cert.pem` and `sitecustomize.py`.
  - `016` and `017`, MacPorts.
  - `171` Xcode's MCP server.
  - `170` the Firefox policies, which become `/Library/Preferences/org.mozilla.firefox` (decided 2026-12-04). Mozilla documents that location for Macs without MDM. It needs no Firefox installed, and cask upgrades no longer wipe the policies.
- **Splits:**
  - `005` and `006`: the prefix layout and `launchctl config` move; installing Homebrew stays.
  - `130`: `chsh` moves, reading the target user's shell with `dscl` rather than `$SHELL`.
  - `018` and `019`: `podman-mac-helper`, and Docker Desktop's leftovers outside `~`.

<!-- LTeX: rules#=EN_REPEATEDWORDS -->

## What keeps `sudo` on the user's side

- **Homebrew's `.pkg` casks:** `tailscale-app`, `parsec`, `temurin@8`, and `temurin@11`. Homebrew refuses to run as root and calls `sudo` itself.
- **Probes of the user's own `sudo` or environment,** in `024`, `025`, and `090`. As root, they would always pass.
- **Linux `125-theos`,** whose installer runs its own package transaction.
- **macOS `pam_rssh` (`025`) and the JDK links into `/Library/Java/JavaVirtualMachines` (decided 2026-12-04).**
  - Both need what the user apply builds or installs: brew's `pam_reattach.so`, the module cargo compiles, and the JDK kegs.
  - The system apply runs first. `025` exits 1 without `pam_reattach.so`, which would stop a fresh Mac's first apply.
- **macOS `140`'s trust in the System keychain.** Since Big Sur, root alone can't change trust settings: it takes the on-screen authorization prompt, so moving it gains nothing.

## Open questions

- **Bluefin `010`'s `udevadm trigger`:** on a fresh machine it runs before the user unit it feeds exists. A drive already attached is picked up only by a later trigger or by plugging it in again.
- **MacPorts' `postinstall` script** adds PATH lines to the installing user's shell profiles. As root, which home does it write to?
- **Xcode's MCP server status probe:** does it read the same state as root?

## Landing

One series of commits, in this order:

1. `system/` and the 000 script.
2. The preamble split.
3. The script moves, one area at a time.
4. The Dockerfile layers and the image-only entries.
5. What's left of the container work: checks that units are enabled, `known_hosts` in `~/.local/state`, the boot test, and these docs.

The macOS half first runs for real in `macos-apply.yml`, or on overture if Parker opens it for this.
