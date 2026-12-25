# Containers

No host runs Docker Desktop. Each one gets the native engine it can run, and the knobs live in [`.chezmoidata/containers.toml`](../home/.chezmoidata/containers.toml).

| Host | Engine | Docker Engine API | Installed / started by |
| --- | --- | --- | --- |
| Windows | `wslc` (WSL 3.0.1+) | none on the Windows side | `00-nt/115-wsl-update` |
| macOS 26+, Apple silicon | Apple's `container` | partial, via socktainer | `00-macos/020-brew-packages`, `035-container-runtime` |
| macOS 10.15–26 otherwise (Intel; Apple silicon up to 15) | colima (dockerd in a Lima VM) | full | `00-macos/020-brew-packages`, `035-container-runtime` |
| Linux, WSL distros | podman (`podman.socket`) | podman's compat API | `00-linux` package lists, `150-user-services` |

## Windows: wslc

`wslc` ships with WSL from 3.0.1 (stable since 2026-09-29). It runs containerd and dockerd inside a per-user VM and exposes its own CLI (`wslc run`, `wslc build`, `wslc image ...`). `115-wsl-update` runs `wsl --update` on every apply, then fails with `error:` if WSL is still older than `wslMinVersion` or `wslc.exe` is missing. `wsl --update` installs GitHub's latest release and cannot be pinned, so the repo checks the floor rather than fetching a particular release.

- `wslc` is not on the PATH of a shell opened before the update. It lives in `C:\Program Files\WSL\`.
- Its settings are `%LOCALAPPDATA%\wslc\settings.yaml` (`wslc settings`), not `.wslconfig`.
- Its disk, `%LOCALAPPDATA%\wslc\sessions\<session>\storage.vhdx`, isn't sparse, so it only grows, though ext4 inside discards what it frees. `00-nt/051-compact-wslc-disk` registers the `CompactWSLCDisk` task, which compacts every session's disk at boot with `Optimize-VHD -Mode Pretrimmed`, before anything can start `wslc`, once the Virtual Machine Management service is up, and leaves a disk that is in use alone. On 2026-12-05 that took one from 29.12 GB to 6.03 GB in six seconds.
- **Shortfall:** the dockerd stays inside wslc's VM. Windows gets no Docker Engine socket or pipe ([microsoft/WSL#40976](https://github.com/microsoft/WSL/issues/40976)), and wslc has no compose ([#40948](https://github.com/microsoft/WSL/issues/40948)). So `act` (dropped from scoop), testcontainers, `docker compose` and compose-based devcontainers have nothing to target on Windows. Single-container Dev Containers and the VS Code Containers extension support wslc directly. [#5](https://github.com/regulad/dotfiles/issues/5) tracks a fix.

## macOS: apple/container or colima

The split is `appleMinMacos`. Apple supports `container` on macOS 26 only, on Apple silicon only. It starts on 15, but containers cannot reach each other and `container network` is missing. The `container` and `socktainer` formulae both require arm64 and Tahoe.

- **apple/container hosts** run `container` and [socktainer](https://github.com/socktainer/socktainer) as brew services. socktainer serves a partial Docker Engine API, enough for the docker CLI, compose, buildx, Dev Containers and testcontainers in most cases. `035` installs container's recommended Linux kernel once, since the service starts it with `--disable-kernel-install`.
- **colima hosts** run colima as a brew service, using `vz` from Ventura on and QEMU before it. On the Catalina and Big Sur pins, colima predates its service block, so `035` starts the VM directly and it is not restarted at login. The VM defaults to 2 CPUs and 2 GiB; change that with `colima start --edit`.
- Both get the docker CLI, compose, buildx and `docker-credential-helper` from brew. `~/.docker/config.json` is merged by chezmoi: `credsStore` is `osxkeychain`, and `cliPluginsExtraDirs` points at the brew plugin directory. `035` creates and selects a docker context (`socktainer` or `colima`) for GUI apps. `.commonprofile` exports `DOCKER_HOST` at the same socket for tools that ignore contexts.
- podman is no longer installed on macOS: there it is only a client for a `podman machine` VM, and its client speaks podman's libpod API, which neither engine serves. `018-podman-remove` takes earlier installs off (below).

## Removing what came before

Docker Desktop goes from both platforms, and podman from macOS, each once and with its containers, images and volumes:

- `00-nt/105-retired-packages` (Windows) runs the uninstaller through `sudo` (one UAC prompt). It also unregisters the `docker-desktop` distros, deletes the leftover directories from [Docker's uninstall doc](https://docs.docker.com/desktop/uninstall/) including `~/.docker`, and uninstalls scoop's `act`. It runs before `115`, because WSL 3.0.1 is reported to break Docker Desktop ([microsoft/WSL#41759](https://github.com/microsoft/WSL/issues/41759)).
- `00-macos/019-docker-desktop-remove` (macOS) runs `Docker.app/Contents/MacOS/uninstall` and drops the `docker-desktop`/`docker` cask. It deletes the leftovers and any dangling links into the app in the user's own directories. It runs before `020`, so the docker formulae can link. `035` removes the stale `desktop-linux` context. The links only root can remove, the CLI's in `/usr/local/bin` and `/var/run/docker.sock`, are taken out once they dangle by the system instance's `00-macos/019-docker-desktop-leftovers`, which runs first: at the next apply.
- `00-macos/018-podman-remove` (macOS) removes any podman machines (`podman machine reset`, or one by one on the older pins' podman). Then it uninstalls `podman-compose`, and `podman` unless another installed formula still depends on it. Last, it deletes `~/.config/containers`, `~/.local/share/containers` and the old `~/.ssh/podman-machine-default` keys. A podman from Podman's own pkg installer is reported, not removed. `podman-mac-helper`, if it was ever installed, goes before any of that, in the system instance's `00-macos/018-podman-mac-helper-remove`, which runs first.

## The dotfiles image

`docker-publish.yml` builds `ghcr.io/regulad/dotfiles` from `Dockerfile.fedora` and `Dockerfile.ubuntu`: a host with the dotfiles applied, booted by systemd and reached over SSH. homelab runs it on aboriginal, read-only. It is built in layers ([below](#the-layered-build)), and its last layer applies the system instance as root and then runs the user apply ([system-instance.md](system-instance.md#images)); what follows is what running it takes.

- **systemd runs as the container's PID 1** (`ENTRYPOINT ["/sbin/init"]`, `STOPSIGNAL SIGRTMIN+3`). Arguments given to `run` go to systemd; `--entrypoint` runs a command without it. systemd needs a writable cgroup and tmpfs on `/run`, `/run/lock` and `/tmp`.
  - **Podman** takes nothing more. Its systemd mode, on by default for `/sbin/init`, mounts those, makes `/sys/fs/cgroup` writable on cgroup v2 and sets the stop signal ([`podman-run(1)`](https://docs.podman.io/en/latest/markdown/podman-run.1.html), `--systemd`).
  - **Docker** mounts the cgroup file system read-only in an unprivileged container, and has no option to make it alone writable ([`moby/moby#46763`](https://github.com/moby/moby/issues/46763)), so the container takes `--privileged`.
- **A volume on `/var/lib`** keeps what a container has to keep when it is recreated:
  - **The host keys,** in `/var/lib/sshd`. `sshd-hostkeys.service` makes any that are missing at boot, so each container has its own; the image carries none.
  - **The machine ID.** `/etc/machine-id` is a symlink to the empty file `/var/lib/machine-id/machine-id`, through which systemd writes the ID at the container's first boot. Podman's systemd mode passes systemd the container's ID as `container_uuid`, which it takes for the ID while the file is empty. The file has to be there as the container starts: since systemd 258 PID 1 opens `/etc/machine-id` with `chase()` and creates nothing behind a dangling symlink (`src/shared/machine-id-setup.c`), so it sets up no machine ID. A new named volume and Podman's tmpfs copy the image's `/var/lib` up, the file with it; a bind mount works only once the empty file exists, and Docker's tmpfs, which copies nothing up, not at all. A volume of its own on `/var/lib/machine-id`, as on `/var/lib/sshd`, works too.
- **SSH** is on port 22, with public keys only, from the `~/.ssh/authorized_keys` the user apply deploys, and only for the image's user (`regulad.linux`).
- **The user's services** are enabled in the image as on any Linux host, with no container gate: the sockets of tmux, Podman and `gpg-agent`, the manager's own `systemd-tmpfiles-setup.service`, which Fedora enables by preset and Ubuntu doesn't, and Syncthing (`150-user-services`), and LanguageTool (`030-brew-extras`). No systemd `--user` manager runs during the build, so they are enabled offline, and start with the manager, which `systemd-logind` starts at the first SSH login.
- **SSH's `known_hosts`** is `~/.local/state/ssh/known_hosts` (`dot_ssh/config.tmpl`, which the image gets though it has no credentials), as `~/.ssh` is read-only in a read-only container ([below](#writes-at-run-time)).
- **Cameras and OBS's virtual camera** are the host's, which provides them [below](#cameras-and-the-virtual-camera).
- **Read-only,** as aboriginal runs it: `--read-only`, with the mounts [below](#writes-at-run-time).
- **A boot test** (`.github/workflows/boot-test.yml`) boots each image `docker-publish.yml` builds, after its build, on both architectures: twice as is, then read-only. It checks systemd, `sshd` and an SSH login, the user's manager and every service enabled for the user, `known_hosts`, and the host keys and machine ID of each container, and audits what a container writes ([below](#writes-at-run-time)). The checks are `tools/boot-test.sh`, which runs anywhere with Podman: `sudo bash tools/boot-test.sh <image> regulad.linux`. Run by hand, `boot-test.yml` boots an image already published, with the test of the branch it runs on.
- **The WSL tarballs** are made from the same image, without its `sshd` and without the entries only an image gets (`wsl-package.yml`).
- **Flatpak only in a desktop container run for it.** The published images are headless and have none. A container with a desktop takes its apps from Flathub, as a desktop does, where it is run so that Flatpak's sandbox works ([below](#flatpak-in-a-desktop-container)), and goes on with `mpv`, VLC, OBS Studio and, on x86-64, Bitwarden from apt or `dnf` where it isn't.

```sh
podman run -d --name dotfiles -p 2222:22 -v dotfiles-var-lib:/var/lib \
  ghcr.io/regulad/dotfiles:latest-fedora
# read-only, as aboriginal runs it, with ~/.local/state and ~/.cache bound from the host
podman run -d --name dotfiles --read-only -p 2222:22 \
  -v dotfiles-var-lib:/var/lib --tmpfs /var/cache --tmpfs /var/log \
  --tmpfs /home/linuxbrew/.linuxbrew/var/log:mode=1777 \
  -v ~/.local/state:/home/regulad.linux/.local/state -v ~/.cache:/home/regulad.linux/.cache \
  ghcr.io/regulad/dotfiles:latest-fedora
docker run -d --name dotfiles --privileged --cgroupns=private \
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp -p 2222:22 -v dotfiles-var-lib:/var/lib \
  ghcr.io/regulad/dotfiles:latest-fedora
ssh -p 2222 regulad.linux@localhost
podman exec -it dotfiles su -l regulad.linux  # a login shell without SSH
```

### Flatpak in a desktop container

<!-- LTeX: rules-=A_INFINITIVE -->
An apply that answers `Headless` with `false` in a container takes its desktop apps from Flathub, as on a desktop, where the container was run so that Flatpak's sandbox works, as Parker decided. Where it wasn't, the apply takes them from apt or `dnf`: `has_flatpak` ([hookscripts.md](hookscripts.md#flatpak-apps)) tries what the sandbox needs. An apply installs one kind or the other, never both. dotfiles builds no desktop image: its images are headless and have neither.
<!-- LTeX: rules#=A_INFINITIVE -->

With rootless Podman 6.2.1 on WSL 2's kernel, on Fedora 45 (flatpak 1.18.6) and Ubuntu 26.04 (flatpak 1.16.6) base images, Flathub's Discord reaches its sign-in window in a GNOME session over RDP. It takes all of:

- **`--security-opt unmask=/proc/sys`.** Without it `flatpak run`, and installing an app with extra data, fail with `bwrap: cannot open /proc/sys/user/max_user_namespaces: Read-only file system`.
- **polkit without its sandbox, or `--cap-add SYS_ADMIN`.** Sandboxed, polkit fails with `Failed to keep CAP_SYS_ADMIN: Operation not permitted`, and flatpak can't then ask for parental controls. Without the capability, a drop-in for `polkit.service` in the container empties `CapabilityBoundingSet=`, `DeviceAllow=`, `DevicePolicy=`, `SystemCallFilter=`, `SystemCallArchitectures=` and `RestrictAddressFamilies=`, and sets every `Protect*=`, `Private*=`, `RestrictNamespaces=`, `RestrictRealtime=`, `RestrictSUIDSGID=`, `NoNewPrivileges=`, `MemoryDenyWriteExecute=`, `LockPersonality=` and `RemoveIPC=` to `no`. The dotfiles images mask polkit, so a container made from one has to take that mask away too.
- **More processes than Podman's limit of 2048** (`--pids-limit=-1`, on a 32-thread host): Discord crashed at it.

Also:

- The document portal needs `--cap-add SYS_ADMIN` with `--device /dev/fuse`. Without it Discord starts, and links still open.
- Docker's default seccomp profile stops bubblewrap from making namespaces.

Rootful Podman takes the same, but there unmasking `/proc/sys`, as `--privileged` does too, leaves the host's kernel settings, `kernel.core_pattern` among them, writable from the container. The images mask `systemd-sysctl`, which would write its own at boot, but anything else in the container could. A user namespace (`--uidmap 0:100000:65536 --gidmap 0:100000:65536`) keeps them read-only, and Discord runs under it on both distributions.

An AppArmor host takes more. Under rootful Podman 5.7.0 with runc 1.4.0 on aboriginal (Ubuntu 26.04, AppArmor 5.0.2), with that user namespace, an Ubuntu 26.10 image's Discord starts only with both of these:

- **`--security-opt 'unmask=/proc/*'`.** Unmasking `/proc/sys` alone isn't enough there.
- **A profile of its own.** Podman's default denies mounts, so bubblewrap fails with `Failed to make / slave: Permission denied`. The profile that works is Podman's default with `deny mount,` replaced by `mount,`, `pivot_root,` and `userns,`, and the two rules that also cover `/proc/sys/user`, which bubblewrap writes, rewritten to skip it:

  ```
  deny @{PROC}/{[^1-9s/],[^1-9s/][^0-9/]*,s[^y/]*,sy[^s/]*,sys?*}/** w,
  deny @{PROC}/sys/[^ku]** w,
  deny @{PROC}/sys/u[^s]** w,
  ```

With all that, `/proc/sys/kernel/core_pattern` and `/proc/sysrq-trigger` still can't be written from inside, nor `/proc/kcore` read.

Not tested: rootless Podman on an AppArmor host, SELinux's container policy, Docker itself, host bind mounts under a user namespace, a whole apply in a desktop container and Vencord's injection in one.

### Cameras and the virtual camera

A container's video devices are its host's, and so is the kernel module behind OBS's virtual camera: the images install no `v4l2loopback`. A host that runs them with cameras or OBS provides both, whether dotfiles sets the host up or not:

- **`v4l2loopback`,** installed and loaded on the host with `exclusive_caps=1 card_label="OBS Virtual Camera"`. A machine that dotfiles sets up has it: Ubuntu's generic kernel ships it, Fedora takes RPM Fusion's `kmod-v4l2loopback`, and Bluefin's and Bazzite's images carry it. Any other host installs it as its own distribution packages it ([OBS's install instructions](https://github.com/obsproject/obs-studio/wiki/install-instructions#prerequisites-for-all-versions)). OBS in a container can't load it.
- **The V4L2 devices,** each passed with `--device /dev/video<N>`: the loopback, and every camera the container uses. `grep . /sys/class/video4linux/video*/name` names them.
- **Access to them.** A device keeps the host's numeric group. The image's user is in the container's `video` group, 44 on the Ubuntu images and 39 on the Fedora ones, so it opens the devices of a host of its own family; on another host, it needs that host's `video` number too. A rootless engine gives the image's user none of the host's groups, so these devices take a rootful one.

```sh
podman run -d --name dotfiles -p 2222:22 -v dotfiles-var-lib:/var/lib \
  --device /dev/video0 ghcr.io/regulad/dotfiles:latest-ubuntu
```

### Writes at run time

At run time, a container made from a dotfiles image writes only to these, each on a volume or a tmpfs:

- `~/.local/state` and `~/.cache`;
- `/var/lib`, `/var/cache` and `/var/log`;
- `/tmp`, `/var/tmp` and `/run`;
- `/dev/shm`;
- the copies of those directories under the Homebrew prefix, as the tmpfs on `/home/linuxbrew/.linuxbrew/var/log` is.

`/dev` itself is the runtime's device file system, which the rule leaves to it, as are the files the runtime mounts in every container, `/etc/hostname`, `/etc/hosts` and `/etc/resolv.conf`. Everything else stays read-only: `~/.config`, `~/.local/share`, the rest of the home directory and the rest of the image. The exceptions are the rule's own [special cases](#special-cases), each a symlink into one of its directories.

Each of those directories but `/var/lib` can be empty when the container starts: a tmpfs, or a new volume or bind mount, hides the image's copy, and only Podman's tmpfs and a new named volume copy it up. So nothing the image needs at run time lives only in one of them: what a service or a tool writes there, it or something that runs before it makes again. `/var/lib` has to start with the image's copy, for the machine ID's empty file ([above](#the-dotfiles-image)), which PID 1 opens before anything could make it.

#### How the image keeps to it

- **The system:**
  - The machine ID's file in `/var/lib`, and the host keys' directory, which `sshd-hostkeys.service` makes with `StateDirectory=`, as `systemd-logind` and the other units that keep state there make theirs.
  - What systemd would do to `/etc` at a container's boot, done to the image at the end of its build instead, by the system instance's image-only `00-linux/999-etc-at-boot`: the files `tmpfiles.d` copies into `/etc` where they're missing, as systemd's `etc.conf` copies `/etc/vconsole.conf` on Fedora, and `/etc/.updated` and `/var/.updated`, which `systemd-update-done` stamps. Without them, `ConditionNeedsUpdate=` holds at every boot, and `ldconfig.service` rewrites `/etc/ld.so.cache` in a container whose `/etc` is writable.
  - Fedora's `selinux-autorelabel-mark.service` is masked in images: without SELinux, as in a container, it touches `/.autorelabel` at boot.
  - `dpkg-db-backup.timer` is masked too: Ubuntu's copies the package database into `/var/backups` daily, and a container's packages come from its image.
- **The user's tools** keep what they write as they run in `$XDG_STATE_HOME` and `$XDG_CACHE_HOME`, on every Linux host and not only in the image, each redirected by a setting of its own where its default is elsewhere:
  - ssh's `known_hosts`: `~/.local/state/ssh/known_hosts` (`dot_ssh/config.tmpl`). OpenSSH has no XDG mode of its own. The directory is managed, and a `user-tmpfiles.d` rule makes it again where a mount hides the image's.
  - The shells' histories: zsh's in `~/.local/state/zsh/history` and bash's in `~/.local/state/bash/history`, which `.zshrc` and `.bashrc` set as `HISTFILE`. oh-my-zsh's cache, its completion dump with it, in `~/.cache/oh-my-zsh` (`ZSH_CACHE_DIR`, set before it loads), which `.commonrc`'s `compinit` shares.
  - The REPLs' and less's histories, which `.commonprofile` exports: Python's (`PYTHON_HISTORY`, read from Python 3.13 on), Node's (`NODE_REPL_HISTORY`), and less's (`LESSHISTFILE`, the file less 608 and later use anyway).
  - Python's bytecode caches, in `~/.cache/python` (`PYTHONPYCACHEPREFIX`, from `.commonprofile`), rather than a `__pycache__` beside each module: brew's and uv's interpreters compile parts of their standard library as they first import them. Python then reads only that tree, so it compiles what it imports again, once.
  - Vim's viminfo, in `~/.local/state/vim/viminfo` (`dot_vimrc`). Neovim keeps its ShaDa file, swap files and undo files in its own state directory already.
  - Go's module cache, in `~/.cache/go/mod` (`GOMODCACHE`, which `.commonprofile` and `go-tooling.sh` both export), and Go's telemetry off (`go telemetry off`, from `go-tooling.sh`): in its default mode every `go` command and `gopls` count what they do into `~/.config/go/telemetry`.
  - Ansible's temporary files, in `~/.cache/ansible/tmp` (`ANSIBLE_LOCAL_TEMP`, from `.commonprofile`), and its control sockets in `~/.cache/ansible`, from `~/.ansible.cfg`, which Ansible reads only where a project has no `ansible.cfg` of its own, as homelab's has. `~/.ansible/tmp`, for a play on the host itself, and `~/.ansible/debug` are [special cases](#special-cases).
  - The files of keychain, and from keychain 3.0 its agent's socket, in `~/.local/state/keychain` (`--absolute --dir`, from `.commonprofile`), where a login with no agent forwarded starts one.
  - pnpm's store, in `~/.cache/pnpm/store` (`pnpm_config_store_dir`, and `npm_config_store_dir` for a pnpm before 11, from `.commonprofile` and `js-tooling.sh`). pnpm refuses global packages installed from another store, so `js-tooling.sh` installs them again, once, at the versions they had, and removes the old store. Global packages' files stay under `PNPM_HOME` (`pnpm_config_enable_global_virtual_store=false`): pnpm 11's global virtual store would put them in the store, where a container's empty `~/.cache` hides them.
  - npm's cache, in `~/.cache/npm` (`npm_config_cache`, from `.commonprofile`) rather than `~/.npm`, where the environment names none: `npx` fills it at every Claude Code start, for the plugins' MCP servers. An image's environment names `/var/cache/buildkit/npm` (`Dockerfile.*`), and keeps it.
  - IPython's directory, in `~/.local/state/ipython` (`IPYTHONDIR`, from `.commonprofile`), with the profiles linked in from `~/.ipython` ([below](#special-cases)): IPython falls back to a temporary directory, and drops the profiles, where its own isn't writable.
  - The GitHub CLI's configuration, `config.yml` and `hosts.yml`, in its own state directory, `~/.local/state/gh` (`GH_CONFIG_DIR`, from `.commonprofile`), as `gh` writes both when it signs in or a setting changes. A host's own files are moved there once (`.chezmoidata/state-links.toml`).
- **Installed files a tool only reads** stay out of the mounted directories: Puppeteer's browsers, `mermaid-cli`'s among them, in `~/.local/share/puppeteer` (`PUPPETEER_CACHE_DIR`, from `.commonprofile` and `js-tooling.sh`) rather than `~/.cache/puppeteer`, and coc.nvim's extensions in `~/.local/share/coc`, which the vimrc puts on `runtimepath`, where coc loads them from, while coc's own data home is `~/.local/state/coc` (`vim-plugins.sh`, `dot_vimrc`).

  None of the histories' tools makes its file's directory, and a mount over `~/.local/state` hides any chezmoi makes: `.zshrc`, `.bashrc` and `dot_vimrc` make theirs as they start, and `.commonprofile` the REPLs' and less's at each login. Go, Ansible and Python make theirs. A history found where its tool kept it before moves, once, while there is none in its place.
- **Neovim's plugins** are the image's, in a read-only `~/.local/share/nvim`. Its plugin manager, lazy.nvim, checks for plugin updates only where it can make them. The prebuilt fuzzy matcher that `blink.cmp` fetches into its plugin directory as it first loads is downloaded by the plugin update (`vim-plugin-update.sh`), in a bare Neovim of its own, so that Neovim doesn't fetch it at run time.
- **The mounts:** `/dev/shm` is a tmpfs in every container, and Podman's `--read-only` adds tmpfs on `/tmp`, `/run` and `/var/tmp`. Brew's `var/log` is where the units `brew services` writes, LanguageTool's, append their logs: a tmpfs with mode `1777`, sticky and writable by anyone as `/tmp` is. Podman's `--tmpfs` refuses `uid=` and `gid=` ([`podman-container-tools/podman#29979`](https://github.com/podman-container-tools/podman/issues/29979)), so it can't be a tmpfs of the user's.

#### Special cases

A special case is a path outside the rule's directories that a tool writes as it runs, where no setting of the tool's own can move it: the path becomes a symlink into `~/.local/state` or `~/.cache`, on every Linux host and not only in containers, as Parker decided. The design is one for every Linux deployment, which a read-only container is the strictest of. The config and state layout is every platform's (AGENTS.md, "Config and state"), but these links are Linux's alone, in preparation for containers. Each is listed here and in AGENTS.md.

##### The state links

<!-- LTeX: rules-=A_INFINITIVE -->
`.chezmoidata/state-links.toml` lists them, with why each is there: Podman's storage, WakaTime's, GnuPG's, Claude Code's and Codex's homes, NSS's certificates, VS Code's server, direnv's approvals, the user's timer stamps, Codebook's dictionaries, cargo's caches, two of Ansible's directories and the lock of uv's tool directory; and on a desktop, Flatpak's per-app directories (`~/.var`), Flatpak's user installation, Claude Desktop's, VS Code's, OBS's, VLC's, Chrome's and Firefox's directories, dconf's database, and GNOME's own directories. IPython and `gh` take a setting for their directories instead, `IPYTHONDIR` and `GH_CONFIG_DIR`, and have entries for their links and the files they carry alone. An entry names the path, its target, and what else goes in the target: managed configuration linked in from `~/.config` or the tool's old directory, files carried over from where a host kept them, and a starting point copied in where a tool's own file is missing. macOS and Windows keep each tool's own path.

- **The apply:** `005-state-links` (`00-linux`; `.chezmoitemplates/state-links.sh`) runs before any file is written, and for each entry moves what a host has at the path to the target, once, then makes the target, its links and the symlink. chezmoi would otherwise replace a directory with a symlink by deleting it. It stops the apply when both hold something, when the path is already a symlink of the host's own to somewhere else, when they are on different file systems, or while what the entry names as busy is running, as Podman's containers. The symlinks are the script's, not chezmoi's entries: chezmoi can't hold a symlink and a directory for one path, and macOS and Windows keep several of these as directories.
- **A mount:** the user's manager makes the targets, their links, and the symlinks again as it starts (`user-tmpfiles.d/state-links.conf`, from the same table), where a volume or a bind mount hides what the apply made. A tool can't make its directory behind a dangling symlink.
- **Podman's storage** is data by XDG's reading; it goes with state, as Parker decided, after rootful Podman, which keeps its storage in `/var/lib/containers`, the system's state directory, of which `~/.local/state` is the user's counterpart. Podman keeps the path it is configured with, the symlink's, so its database finds its storage where it was.
- **Flatpak** names each app's directory, `~/.var/app/<id>`, to it as all four of its XDG directories, and sets them after any override of the app's environment, so no setting moves them. It follows a symlinked `~/.var`, and from 1.18.1 refuses to start an app whose `config`, `data`, `cache` or `.local/state` is a symlink out of its directory, so `~/.var` moves whole, as Parker decided, apps' caches with it, into `~/.local/state/var`. Nothing but Flatpak uses `~/.var`. dotfiles manages Vencord's settings there, at the target. The user installation, `~/.local/share/flatpak`, which installs and updates write, the desktop's background ones and `vencord-discord-inject`'s included, moves whole into `~/.local/state/flatpak`, as Parker decided, the portals' permission store in it.
- **SELinux** labels files by their path, and all of `~/.local/state` as `gconf_home_t`. A directory keeps its labels as it moves, but one made at the target takes that one, and so would all of them if the host were relabeled, as a Fedora upgrade can do: `~/.gnupg` would lose `gpg_secret_t`, and Podman's volumes `container_file_t`, which a container has to have to read them. So on a host with SELinux on, the system instance's `00-linux/093-state-link-labels` has the policy label each target as its path (`semanage fcontext -a -e`), before `005-state-links` moves anything.
- **Desktop programs** (`gui = true`) are left out on a headless host. A setting that only a flag or an environment variable carries doesn't count for one, as a desktop starts it from desktop files, URL handlers and other programs: started without it, VS Code or Chrome opens a second instance with an empty profile, where a symlink holds for every start. dotfiles' files in these directories are managed at the target: VS Code's `settings.json`, Chrome's manifest for Mailvelope, and VLC's `vlcrc`, which is read-only, as VLC doesn't save its preferences over a file it can't write. OBS's scripts, which it only reads, are in `~/.local/share/obs-studio/scripts`, each linked in.
- **Firefox** from 147 on keeps its profiles in `~/.config/mozilla`, and goes on using `~/.mozilla` only where that is there. So `~/.mozilla` is linked only on a host that has it (`existing = true`): made on another, it would hide the profile Firefox has.
- **GNOME's own directories,** and its services', go to `~/.local/state/desktop` as one entry (`paths`), as Parker decided: Evolution Data Server's, GVfs's, IBus's, the keyrings, GNOME Shell's extensions and the rest. Two things stay where they are:
  - The files GNOME keeps in `~/.config` and `~/.local/share` themselves: `mimeapps.list`, `user-dirs.dirs`, `monitors.xml` and `recently-used.xbel`. GLib saves most of them by renaming a new file over the old, which would replace a symlink. In a read-only home GNOME runs without saving them.
  - The trash, `~/.local/share/Trash`, which holds a person's files. Behind a symlink GVfs still moves files into it, but it then shows an empty trash and restores nothing.
- **Claude Code** gets `CLAUDE_CONFIG_DIR` (`.commonprofile`, and the plugin scripts) as well as its symlink: that is what moves `.claude.json`, which it rewrites by renaming a temporary file beside it, into its home's target. dotfiles merges into it there, and seeds a fresh one, as a container's, from its slice in `~/.config/claude-code/claude.json`. Its plugins come from a seed, `~/.local/share/claude-code/plugins`, which the plugin hookscripts build and update at each apply, and which Claude Code reads without writing to (`CLAUDE_CODE_PLUGIN_SEED_DIR`), on every Linux host, as Parker decided. So a container's fresh state has every plugin, and Claude Code's own plugin directory, in its home, keeps only what it writes as it runs. `.chezmoidata/claude-plugins.toml` says how Claude Code takes the seed.
<!-- LTeX: rules#=A_INFINITIVE -->
##### Agents' sockets

OpenSSH 10.1 and later puts agents' sockets in `~/.ssh/agent`: ssh-agent's own, and those sshd makes for a forwarded agent. In a read-only home sshd can't, and turns forwarding off ("couldn't create listener socket"); on an atomic Fedora host its walk to `~/.ssh` through `/var/home` is what SELinux denied ([atomic-sshd-selinux.md](atomic-sshd-selinux.md)). So on every Linux host, as Parker decided, `~/.ssh/agent` is a symlink to `/run/user/<uid>/ssh-agent` (`dot_ssh/symlink_agent.tmpl`), and sshd puts forwarded agents' sockets there itself where it can: `AgentSocketPath user:/run/user/%U/ssh-agent`, which OpenSSH 10.6 added. The system instance's `00-linux/092-sshd-agent` writes it into `/etc/ssh/sshd_config.d/20-dotfiles-agent.conf` at each apply where `sshd -V` reads 10.6 or later, as an unknown option keeps sshd from starting, removes it where it reads older, and reloads sshd when either changes. Fedora 45 has 10.6p1; Ubuntu 26.04's 10.2p1 takes the symlink. A script and not a file of the instance's: a host without `openssh-server`, as WSL is, then gets nothing, and chezmoi doesn't take over `sshd_config.d`, which Fedora makes 0700 and Ubuntu 0755.

- **SELinux** needs no module for any of it. `sshd_t` and `sshd_session_t` are both `login_pgm`, which Fedora's policy lets read a symlink labeled `ssh_home_t`, as `~/.ssh/agent` is, and both manage `user_tmp_t`, the directory behind it and the sockets in it: `sesearch` on `selinux-policy` 44.13, whose OpenSSH 10.2p1 follows the symlink, and on 45.34.
- **The directory:** OpenSSH before 10.6 makes nothing behind the symlink, which only has to exist (it takes the `EEXIST` of its `mkdir` as success). The user's manager makes it as it starts (`user-tmpfiles.d/ssh-agent.conf`), which is before sshd sets up a session's forwarding, as logind answers `pam_systemd` only once the manager is up; `150-user-services` applies the rules again at each apply where a manager answers.
- **WSL** runs the user manager's `systemd-tmpfiles-setup.service` for it too, as Parker decided, though Microsoft's list of units known to cause issues in WSL names it for the user manager as well as the system's, with no reason given ([Build a Custom Linux Distribution for WSL](https://learn.microsoft.com/windows/wsl/build-custom-distro#wsl-custom-linux-distribution-recommendations)). The issue WSL documents is the system unit's: systemd's `x11.conf` emptied `/tmp/.X11-unix`, where WSL binds WSLg's X11 socket, which WSL now mounts read-only, with a `/run/tmpfiles.d/x11.conf` of its own over the distribution's (`src/linux/init/config.cpp`). The user manager's rules are the user's and `/usr/share/user-tmpfiles.d`'s, none of which touches a path WSL mounts. `wsl-package.yml` masks only its cleanup units, which delete what has aged, and the system instance's `00-linux/007-wsl-user-tmpfiles` unmasks it on an instance imported from a tarball that masked it.
<!-- LTeX: rules#=A_INFINITIVE -->

#### The boot test

`tools/boot-test.sh` holds every image build to the rule. Its read-only run mounts each of the rule's directories but `/var/lib` empty, as tmpfs that copy nothing up and directories of the user's bound over `~/.local/state` and `~/.cache`, and `/var/lib` as a tmpfs with the image's copy (`read_only_args`), and fails on each `Read-only file system` a session or the journal reports. Its first container is writable, and after a session's worth of use (`exercise`: an SSH login, the shells, editors and REPLs, the agents) `podman diff` must list nothing it wrote outside them (`writable_dirs`). A tool that writes somewhere new goes into `exercise`.

### The layered build

<!-- LTeX: rules-=A_INFINITIVE -->
Until 2026-12-05 the user apply was one `RUN` after a `COPY` of the whole repository, so every commit rebuilt everything: on fedora-45 amd64 (job 145574436899) the user apply took 1517 s, compressing 666 s, pushing 165 s, and writing a cache no later build could hit about 1490 s, for one layer holding 9.6 of the image's 9.68 GiB. Now each heavy hookscript runs in a stage of its own, keyed by its rendered text, and each toolchain's stage is a layer of its own. The Dockerfiles have the stages, with what each is built from; `tools/image-stages.tsv` says which scripts each runs; `tools/image-stage.sh` renders and runs them.

- **The chain:** the distribution's image, pinned by digest (`base-<release>`); `bootstrap`, the image's user, the cache directories, the bootstrap packages and chezmoi, all from the Dockerfile itself; `system`, the system instance's packages and trust store, as root; then, as the user, `theos`, `brew`, Homebrew with brew's own scripts, `js`, and `python`. Theos's installer installs distribution packages through `sudo`, outside `~/theos`, so it is in the chain, right after `system`, where its layer of several GB of toolchain and SDKs is rebuilt only with that stage or its own script. Brew's prefix is one directory, so everything that installs into it is in the chain: the JS and Python scripts too, as their tools are partly brew formulae. Each stage is built on the one before, so a change to one rebuilds those after it. `render` copies the repository in and renders the stages' scripts with the image's data, on every build, in seconds.
- **The stages the image copies directories from** write nothing else it needs: `rust` (`~/.cargo`, and `~/.rustup` on Ubuntu) and `go` (`~/go`), built on `brew`, and `ansible` (`~/.ansible`), built on `python`, as the Ansible collections need the Ansible the Python stage installs. The image takes each directory with `COPY --link`, so a change to one rebuilds and uploads its layer alone. `COPY --link` makes the parents of what it copies root's in its layer ([`docker/buildx#1855`](https://github.com/docker/buildx/issues/1855)), so the last layer gives the home back to the user, with the mode `useradd` gave it.
- **The image** is built on `python`, the end of the chain: those directories, then the repository, then both applies, on every build.
- **A stage's script is mounted from `render`** (`RUN --mount=type=bind,from=render,source=/render/<stage>`). BuildKit keys a read-only bind mount by the content of the path it mounts, so a commit that leaves a stage's rendered scripts as they were leaves the stage, and every stage built on it, cached. Anything in a rendered script that changed from build to build would defeat that; nothing does today, as the scripts render the data, the image's facts (fixed in a container) and the release's `/etc/os-release`.
- **The dotfiles a stage's tools read** come with its scripts, as `home-file` entries in `tools/image-stages.tsv`: an apply writes them before its scripts run. Only cargo's configuration and credentials are listed, for the crate mirror ([cargo-mirror.md](cargo-mirror.md)).
- **The final apply is a whole one,** the stages' scripts included, and finds what they installed: it and every stage but `system` and `brew` run with `DOTFILES_IMAGE_BUILD`, which makes them install what is missing and upgrade nothing ([hookscripts.md](hookscripts.md)), so that nothing in a later layer is a second copy of what is below it. `system` and `brew` install the distribution's packages and brew's, and upgrade them as an apply does, within their own layer. The scripts no stage runs install in the final layer on every build, and some of them take a while: the Vim and Neovim plugins (`165`, `166`), the Claude Code and Codex plugins (`167`, `169`) and oh my zsh (`130`). They read dotfiles the apply writes before them.
- **The caches:** the package managers' and the user's build caches (`/var/cache/buildkit`, and `~/.cache/go-build`, `~/.cache/go/mod`, `~/.cache/pnpm`, pnpm's store with them, and `~/.cache/dotfiles`, the bottle source a container picks for itself, and the rust stage's `~/.cargo/registry` and `~/.cargo/git`) are BuildKit cache mounts, which no layer holds. The rest of `~/.cache` stays in the image, though nothing needs it at run time, where a mount hides it ([above](#writes-at-run-time)): Puppeteer's browsers, which the build took from `mermaid-cli` until 2026-12-05 by emptying `~/.cache`, are in `~/.local/share/puppeteer`. The build's cache is GitHub Actions', one scope per release, with `cache-mode: max`, so that the stages not in the image are cached too.
- **Once a week the build starts cold.** `docker-publish.yml` passes `CACHE_EPOCH`, the date of the latest Tuesday (UTC), which `bootstrap` declares before its first `RUN`. The first build of a new week, normally Tuesday's scheduled one, matches nothing cached, rebuilds every stage, and so refreshes what a cached layer would hold back: date-versioned tools (AGENTS.md), the distributions' updates, brew. It exports its cache, and the week's later builds reuse it. A build argument does this because `docker/github-builder` v1.20.0 has no input for a build without cache.
<!-- LTeX: rules#=A_INFINITIVE -->

## Known upstream issues (2026-10)

- WSL 3.0.1: [#41739](https://github.com/microsoft/WSL/issues/41739) makes `binfmt_misc` read-only, so `systemd-binfmt` can fail in distros (compare the system instance's `00-linux/004-wsl-binfmt-interop`).
- apple/container on macOS 27: [#2275](https://github.com/apple/container/issues/2275) (every command hangs when `pfd` is unresponsive) and [#2335](https://github.com/apple/container/issues/2335) (starting a container can break host IPv4).
- socktainer: compose re-runs with `platform:` ([#399](https://github.com/socktainer/socktainer/issues/399)) and recreate ([#385](https://github.com/socktainer/socktainer/issues/385)).
