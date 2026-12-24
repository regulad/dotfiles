# The system instance

Everything the POSIX hookscripts did as root is in a second chezmoi instance, `system/`, applied as root to `/` on Linux and macOS. Windows keeps its hookscripts, since its system work is registry, services and scheduled tasks rather than files.

Parker decided it on 2026-11-27, in a Claude Code session on the Fedora machine (`adfb9c55`) that tested the mechanics below, and settled the open questions on 2026-12-04. The map of what moves was redone against `51e3e50` on 2026-12-04. All five steps of the [landing](#landing) were built on the `system-instance` branch on 2026-12-04. It lands on `master` once CI has run on the branch: the image builds, their boot test and `wsl-package`, which no local test ran in full, and `macos-apply.yml`, the macOS half's first real run.

What it gets:

- **One elevation per apply,** in place of the `sudo` calls spread across scripts.
- **Drift outside dotfiles shows:** `chezmoi diff` and `verify` against `/etc`.
- **Smaller hookscripts,** left with packages and other work that is the user's.

## Design

- **The source** is `system/`, beside `home/` at the repository's top, which `.chezmoiroot` keeps out of the user apply. It shares `home/.chezmoidata` and `home/.chezmoitemplates` through git symlinks of the same names (a Windows checkout, with `core.symlinks` off, has them as text files, which nothing there reads), and reads the source files it needs from `home/` with `include`: the apt and RPM keys (Adoptium's included), `dot_x509/ca` and the rsa3072 public key.
- **`run_before_000-system`,** in `00-linux` and `00-macos`, both from `.chezmoitemplates/system-apply.sh`, applies it at the start of every user apply, before any of the user's files are written. It takes one `sudo`, in which `sh` makes the state directory and becomes `chezmoi apply --init` with `--source <workingTree>/system --destination /` and the instance's own `--config` and `--persistent-state`. A failed system apply stops the user apply. It steps aside:
  - with a `debug:` line when `DOTFILES_SKIP_SYSTEM` is set to anything;
  - with a `warning:` when the user can't `sudo`, so that such a machine still gets its user apply.
- **Its flags,** as tested on 2026-12-04:
  - No `--working-tree`: chezmoi looks for `.chezmoiroot` in the `--source` directory itself, so the top's, which names `home/`, doesn't redirect `system/`.
  - No `--cache`: root's chezmoi made no cache directory while applying the empty instance.
  - `HOME` is root's, set through `env`, as macOS's `sudo` keeps the user's.
  - `--force` only where no one could answer chezmoi's question about a target changed outside it: when `CI` is set (GitHub Actions sets `CI=true`), and when standard input is not a terminal, as in an image build or `wsl-package`'s chroot. Elsewhere, chezmoi asks on the user's terminal, which `sudo` hands on, as the user apply does (Parker's decision, 2026-12-04).
- **Config and state** live in `/var/lib/dotfiles/` on Linux and `/var/db/dotfiles/` on macOS: `chezmoi.toml` and `chezmoistate.boltdb`, root's alone. A `chezmoi diff` or `verify` of the instance takes the same `--source`, `--destination`, `--config` and `--persistent-state`, under `sudo`.
- **Its data:** `.chezmoitemplates/machine-facts.json` prints the machine facts as a JSON object, which both `home/.chezmoi.toml.tmpl` and `system/.chezmoi.toml.tmpl` read with `includeTemplate` and write under `[data]` by the same names. The system config asks nothing. What only the user apply knows comes from the 000 script, through `sudo env`:
  - the target user, home, UID and GID, as `.system.user`, `.system.home`, `.system.uid` and `.system.gid`;
  - `useHeadless`, a prompt in the user's config, which keeps its name at the top of `[data]`, where the partials both instances share look for it;
  - `WSL_DISTRO_NAME`, which `sudo` strips, and which forces `useHeadless` off on WSL;
  - `.system.isImage`, which only the image builds' system layer sets.

  The config template names the variables and fails without them: applying the instance by hand takes the 000 script's environment.
- **No secrets:** no system step uses Bitwarden or age.
- **The preambles** share a core, `.chezmoitemplates/posix-preamble-core.sh`: the shell setup and detection that hold for root too (the native-architecture check on a Mac, the error trap, the platform guards and OS floors, `IS_WSL`, `CONTAINERIZED` and `IS_ATOMIC`). The user's `posix-preamble.sh` adds its refusal of root, `can_sudo` and `require_sudo`, brew, the `$HOME` paths and `MANAGER`. `posix-preamble-system.sh`, which every script in `system/` opens with, refuses to run as anyone but root, and exports the user the instance is applied for, from `.system`, for a script that acts for them:
  - `TARGET_USER` and `TARGET_HOME`, their login name and home;
  - `TARGET_UID` and `TARGET_GID`, their numeric user ID and primary group's ID.

  It has no `sudo` helpers, since it runs as root, and no brew, which refuses to run as root.
- **System work, in chezmoi's terms:**
  - A plain file is an ordinary entry, created as root. A `sudoers` drop-in is `private_readonly_` (0400), checked with `visudo -c`.
  - A directory is an entry too, and chezmoi sets an existing one's mode to its own: 0755, or 0700 with `private_`. A 0750 directory became 0755 in the 2026-12-04 test. Fedora's `/etc/sudoers.d` is 0750: the directory that holds the drop-ins takes `private_`, which makes it 0700, or it opens to 0755.
  - An edit to a file the OS owns (`/etc/shells`, `pam.d`, `/etc/environment`, `/etc/fstab`, `/etc/ssl/cert.pem`) is a `modify_` script.
  - An action (packages, repositories, trust stores, `chsh`, `rpm-ostree`) is a `run_onchange_` script that hashes what it depends on.
  - A systemd mask is a `symlink_` entry pointing at `/dev/null`.
  - An entry only images get (the `sshd` drop-ins, the host-key unit, the masks, the machine ID's symlink) is gated on `.system.isImage` in `system/.chezmoiignore.tmpl`.
- **Template gates apply here too:** a `system/` template never gates on whether something the user apply installs exists yet (AGENTS.md, "Template gates").

What was tested on 2026-11-27:

- Shared data and partials, through symlinks.
- `modify_`, `symlink_` and `run_onchange_` in the second instance.
- `apply --init` re-rendering its config.
- The nested apply from a `run_before` script, with separate state files, and its skip on `DOTFILES_SKIP_SYSTEM`.

What was tested on 2026-12-04, with the first step built, in throwaway `fedora:45` (`sudo` 1.9.17, chezmoi 2.73.0) and `ubuntu:26.04` (`sudo-rs` 0.2.13, chezmoi 2.74.2) containers, as a user with passwordless `sudo`:

- The 000 script, with and without a `.git` directory in the source, and its skip.
- No prompt, with no TTY and standard input from `/dev/null`; the user's config and state untouched.
- The shared data and partials from an entry in `system/`.
- The config's refusals of a missing or malformed variable, and `WSL_DISTRO_NAME` turning `useHeadless` off.
- The directory modes above.

## Images

Built on 2026-12-04, for the image run as a systemd container reached over SSH ([containers.md](containers.md#the-dotfiles-image)):

- **The Dockerfiles had a system layer,** a `RUN` as root before the user layer's. It installed the bootstrap packages and chezmoi, then applied the system instance with `--force`, `DOTFILES_SYSTEM_IMAGE=true` and the other `DOTFILES_SYSTEM_*` variables, for the image's user from the `USERNAME`, `UID` and `GID` build arguments. It needs none of the user's config. Its `005-homebrew-prefix` makes brew's prefix the user's. Since the layered build ([containers.md](containers.md#the-layered-build), 2026-12-05), the bootstrap is a stage of its own, the system instance's package scripts run in the `system` stage, and the image's last layer applies the whole instance the same way, those scripts included.
  - The bootstrap gets chezmoi as README.md's install steps do: `dnf` on Fedora, and `get.chezmoi.io/lb` with `-t v2.74.2` on Ubuntu 26.04, which doesn't package it.
  - The image's `sshd` (`openssh-server`) is in the bootstrap's package list, which no `.chezmoidata` list has.
- **The user layer** installed brew without `sudo` (`HOMEBREW_NO_SUDO=1`) into that prefix, then brew's chezmoi, then ran `chezmoi init` and `apply` with `DOTFILES_SKIP_SYSTEM=1`. The layered build installs brew in the `brew` stage and runs the user apply in the last layer, as before.
- **The image-only entries,** under `isImage` in `system/.chezmoiignore.tmpl`, which says why each is there:
  - a drop-in for `sshd`, with the host keys in `/var/lib/sshd`, a volume, and only the image's user allowed in;
  - `sshd-hostkeys.service`, which makes the keys at boot. The image carries none: `.chezmoiremove` takes the package's out of `/etc/ssh`;
  - the masks a systemd container needs: `systemd-resolved`, `systemd-oomd`, `systemd-homed`, `systemd-sysctl` (which would write the host's kernel settings where `/proc/sys` is writable), `rtkit-daemon` (which `pipewire` brings, and which fails without `CAP_SYS_NICE`), `polkit` (which `upower` asks for at every boot on Fedora, and which since systemd 255 can't start without `CAP_SYS_ADMIN`, [systemd/systemd#34565](https://github.com/systemd/systemd/issues/34565)), `upower` and Ubuntu's `tpm-udev` (for power supplies and a TPM a container doesn't have), and the distributions' own host-key generators;
  - `tailscaled` skipped in a container (`ConditionVirtualization=!container`, a drop-in rather than a mask, which Tailscale's `install.sh` would fail to enable), as it needs `CAP_NET_ADMIN` and `/dev/net/tun`: the container is reached over SSH from a host on the tailnet instead;
  - the machine ID: `/etc/machine-id` a symlink to an empty `/var/lib/machine-id/machine-id`, meant for a named volume. systemd writes the ID through it and finds it again when the container is recreated (tested 2026-11-27). A bind mount works only if the empty file exists first. Installing systemd writes an ID, which nothing took out before, so every container made from an image built until now shared its image's ID. `00-linux/999-dbus-machine-id` makes `/var/lib/dbus/machine-id` a symlink to `/etc/machine-id` too, after the packages: Ubuntu's `dbus-daemon` package writes an ID there (`dbus-uuidgen --ensure`, in its `postinst`), which systemd copied into every container's empty `/etc/machine-id` in the 2026-12-04 test builds, and which replaced a symlink entry tried in its place.
- **`ENTRYPOINT ["/sbin/init"]`,** with no `CMD`, and `STOPSIGNAL SIGRTMIN+3`. The run commands for Podman and Docker are in [containers.md](containers.md#the-dotfiles-image).
- **The chroot apply in `wsl-package`** runs the system instance too, without the skip, since the WSL steps are system steps. It saves and restores the system state file as it does the user's, so that they run for real at the instance's first boot. A WSL instance is no container, so the step also takes out `openssh-server` and the image-only entries: what the instance manages with the image's config and not with the one the WSL apply writes, which ran with `isImage` false and left them where they were.
- **No change** for `oobe.sh`, `wsl-update` and `macos-apply.yml`: each runs a full apply, which includes the system step.

What was tested on 2026-12-04, with both images built from the worktree by `wslc` (WSL 3.0.5). The user layer's `chezmoi apply` ran with `--exclude encrypted,scripts`, which writes every one of the user's files and runs none of their hookscripts. `wslc` has no `--privileged`, so the test containers got `CAP_SYS_ADMIN` and remounted the cgroup file system writable before starting `/sbin/init`.

- Both system layers applied with `isImage`; brew installed without `sudo` into the prefix they made, with nothing under it owned by root; the user's `000-system` stepped aside on `DOTFILES_SKIP_SYSTEM`.
- systemd reached `running` on both, Fedora once `rtkit-daemon` was masked.
- The host keys were made at first boot, different in two containers from one image, and the same after a restart and after recreating a container with its volumes.
- The machine ID was new in each container, kept by its volume across a restart and a recreation, and new again without the volume.
- An SSH login as the image's user worked with a key; root, and the user without a key, were refused.
- `wsl-package`'s new chroot code, run in a container from each image, took out `openssh-server` and every image-only entry.

Not tested: a full user layer, a read-only root, Podman and Docker themselves, and a real `wsl-package` run.

## What moves

Script names are under `.chezmoiscripts/`.

**Linux**

- **Moves whole:**
  - `004-emudhra-distrust` and `140-ca-certs`. The latter reads the CA from the source (`dot_x509/ca`) instead of `~/.x509/ca`, which the user apply deploys only after it. Moved.
  - `020-dnf-packages` with its repositories (Adoptium included), and `010-fedora`'s RPM Fusion. Moved.
  - `011` and `012`, the VS Code repositories. Moved.
  - The WSL steps: `003` `tmp.mount`, `004` `binfmt` and `006` the GPU. Moved.
- **Splits** (what stays with the user is named):
  - `021-apt-packages`: `rustup` stays, as `021-rustup`. Moved.
  - `024-sudo-ws`: all of it. Its probe of the user's `sudo` runs as the user, from root (`runuser`, in a session with no terminal and no agent), where `sudo -n` passes only on a `NOPASSWD` rule rather than always. Moved.
  - `025-pam-sudo-rssh`: the agent test stays, as it needs the user's session; the probes run as the user from root, as `024`'s does. Moved.
  - `090-tailscale`: installing Tailscale and setting its operator move. Nothing stays: root reads the operator from `tailscaled`'s preferences itself, where the user-side probe inferred it from being allowed to read them. Moved.
  - `130-shell-setup`: `chsh` and `usermod` move, for the target user from data, after the packages that install zsh; `oh-my-zsh` stays. Moved.
  - `170-firefox-policies`: `/etc/firefox/policies` and the system flatpak's path move; the flatpak `--user` path stays. Moved.
  - `005-homebrew`: the system pre-creates the prefix, owned by the user (`005-homebrew-prefix`), and installing Homebrew stays, with no `sudo`: Homebrew's installer, told `HOMEBREW_NO_SUDO=1`, tries each change without `sudo` first, and requires none in a prefix the user owns (read at Homebrew/install `1ab2a262`). Moved.
  - `01-fedora/020-flatpak-packages`: the system list moved, into `00-linux/027-flatpak-packages`; the user's flatpaks are `00-linux/090-flatpak-user-packages`. Moved.

**Atomic Fedora** (`02-atomic`) and **Universal Blue** (`03-ublue`), besides the Linux scripts above that they run

- **Moves whole:**
  - `014` `networkd` off, its masks as `symlink_` entries, with a `run_before_` script that disables the units first and a `run_after_` one that reloads systemd, and `015` the boot details. Moved.
  - `020` the `rpm-ostree` packages, and with it the repository functions, now `fedora-sources.sh`, which only the system instance's scripts include; the lists stay in `fedora-packages.sh`, data alone, which the user's `022-brew-packages` takes too. Moved.
  - `010` the `veracrypt` udev rule, `011` the bridge unit and `013` `tcrypt.conf`. `011` takes the user from data rather than `.chezmoi.username`, which is root there. Moved.
- **Stays with the user:** `012`, which only reloads the user's systemd.

**macOS**

<!-- LTeX: rules-=EN_REPEATEDWORDS -->

- **Moves whole:**
  - `003` the Command Line Tools, Xcode and Rosetta. Moved.
  - `004` `cert.pem` and `sitecustomize.py`. Moved.
  - `016` and `017`, MacPorts. Moved.
  - `171` Xcode's MCP server. Moved.
  - `170` the Firefox policies, which become `/Library/Preferences/org.mozilla.firefox` (decided 2026-12-04). Mozilla documents that location for Macs without MDM. It needs no Firefox installed, and cask upgrades no longer wipe the policies. The property list is a file in `system/`, rendered from the same policy document as the JSON; a change to it restarts `cfprefsd`, which caches preference domains, and `170-firefox-bundle-policies` takes the old `policies.json` out of the app bundle. Moved.
- **Splits:**
  - `005` and `006`: the prefix layout, `/etc/paths.d/homebrew` and `launchctl config` move; installing Homebrew stays, with no `sudo`, mainline or era-pinned. Moved.
  - `130`: `chsh` moves, reading the target user's shell with `dscl` rather than `$SHELL`; `oh-my-zsh` stays. Moved.
  - `125-theos`: the switch of the active developer directory from the Command Line Tools to Xcode.app moves into `003`, under `125`'s own gate (macOS 12 on), so that a Mac without Theos keeps its developer directory; `125` checks it, and skips Theos with a notice when Xcode isn't active (Parker's decision, 2026-12-04). Moved.
  - `018` and `019`: `podman-mac-helper` (`018-podman-mac-helper-remove`), and Docker Desktop's dangling links in `/usr/local/bin` and `/var/run` (`019-docker-desktop-leftovers`). Moved.

<!-- LTeX: rules#=EN_REPEATEDWORDS -->

## What keeps `sudo` on the user's side

- **Homebrew's `.pkg` casks:** `tailscale-app`, `parsec`, `temurin@8`, and `temurin@11`. Homebrew refuses to run as root and calls `sudo` itself.
- **Probes of the user's own environment:** the agent test in `025`, which needs the session's `SSH_AUTH_SOCK`.
- **Linux `125-theos`,** whose installer runs its own package transaction.
- **macOS `pam_rssh` (`025`) and the JDK links into `/Library/Java/JavaVirtualMachines` (decided 2026-12-04).**
  - Both need what the user apply builds or installs: brew's `pam_reattach.so`, the module cargo compiles, and the JDK kegs.
  - The system apply runs first. `025` exits 1 without `pam_reattach.so`, which would stop a fresh Mac's first apply.
- **macOS `140`'s trust in the System keychain.** Since Big Sur, root alone can't change trust settings: it takes the on-screen authorization prompt, so moving it gains nothing.

## Open questions

- **Bluefin `010`'s `udevadm trigger`:** on a fresh machine it runs before the bridge unit (`011`) and the user unit it feeds exist. A drive already attached is picked up only by a later trigger or by plugging it in again. The user's `012` cannot trigger udev, and starting the user unit for attached drives from there would copy the rule's match into shell, so it does neither (decided 2026-12-04).
- **MacPorts' `postinstall` script** adds PATH lines to the profile of `$USER`'s login shell in `$HOME` (`postflight.in` at `v2.12.7`). `016` runs the installer with `USER=root`, whose shell is `/bin/sh`, which it leaves alone, and a throwaway `HOME`: nothing lands in the user's profiles, where `.commonprofile` has the PATH entry already (settled 2026-12-04).
- **Xcode's MCP server status probe:** does it read the same state as root?
- **The machine ID of Ubuntu WSL instances made before this:** their tarballs carried the image's `/var/lib/dbus/machine-id`, which systemd copies into the empty `/etc/machine-id` that `wsl-package` ships, as the 2026-12-04 test builds showed in containers. So instances imported from one such tarball probably share an ID. Unconfirmed until someone checks `regulad-ubuntu`.

## Landing

One series of commits, in this order:

1. `system/` and the 000 script. Done.
2. The preamble split. Done.
3. The script moves, one area at a time. Done.
4. The Dockerfile layers and the image-only entries. Done.
5. The loose ends: the macOS switch to Xcode for Theos, the Fedora package lists apart from the root-only repositories, the core preamble's `error:` lines, `tools/apply-targets.py` for `system/`, Codebook's words, these docs, and the rest of the 2026-11-27 container work: the user's services enabled in containers too, `known_hosts` in `~/.local/state`, and a boot test of the images in CI ([containers.md](containers.md#the-dotfiles-image)). Done.

The macOS half first runs for real in `macos-apply.yml`, or on overture if Parker opens it for this.
