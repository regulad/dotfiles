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
- **Two named volumes** keep what a container has to keep when it is recreated:
  - `/var/lib/sshd`, the host keys. `sshd-hostkeys.service` makes any that are missing at boot, so each container has its own; the image carries none.
  - `/var/lib/machine-id`, the machine ID. `/etc/machine-id` is a symlink to the empty file there, through which systemd writes the ID at the container's first boot. A bind mount works only once that empty file exists.
- **SSH** is on port 22, with public keys only, from the `~/.ssh/authorized_keys` the user apply deploys, and only for the image's user (`regulad.linux`).
- **The user's services** are enabled in the image as on any Linux host, with no container gate: the sockets of tmux, Podman and `gpg-agent`, the manager's own `systemd-tmpfiles-setup.service`, which Fedora enables by preset and Ubuntu doesn't, and Syncthing (`150-user-services`), and LanguageTool (`030-brew-extras`). No systemd `--user` manager runs during the build, so they are enabled offline, and start with the manager, which `systemd-logind` starts at the first SSH login.
- **SSH's `known_hosts`** is `~/.local/state/ssh/known_hosts` (`dot_ssh/config.tmpl`, which the image gets though it has no credentials): `~/.ssh` is read-only in a read-only container, `~/.local/state` is not, and OpenSSH has no XDG mode of its own. A `user-tmpfiles.d` rule makes the directory again where a mount hides the image's.
- **Read-only,** as aboriginal runs it: `--read-only`, to which Podman adds tmpfs on `/tmp`, `/run` and `/var/tmp`, and besides the two volumes:
  - a tmpfs on `/var/lib/systemd`, where `systemd-logind` keeps its state: without it `systemd-logind` fails, and the user's manager and services with it (tested on 2026-11-27);
  - `~/.local/state` and `~/.cache`, writable by the user, which aboriginal binds from the host: Syncthing's state, ssh's `known_hosts`, the caches;
  - `/home/linuxbrew/.linuxbrew/var/log`, where the units `brew services` writes, LanguageTool's, append their logs: a tmpfs with mode `1777`, sticky and writable by anyone as `/tmp` is. Podman's `--tmpfs` refuses `uid=` and `gid=` ([`podman-container-tools/podman#29979`](https://github.com/podman-container-tools/podman/issues/29979)), so it can't be a tmpfs of the user's.

  That is `read_only_args` in `tools/boot-test.sh`, which binds empty directories of the user's there, as aboriginal does, and has run it with the full image only in CI.
- **A boot test** (`.github/workflows/boot-test.yml`) boots each image `docker-publish.yml` builds, after its build, on both architectures: twice as is, then read-only. It checks systemd, `sshd` and an SSH login, the user's manager and every service enabled for the user, `known_hosts`, and the host keys and machine ID of each container. The checks are `tools/boot-test.sh`, which runs anywhere with Podman: `sudo bash tools/boot-test.sh <image> regulad.linux`.
- **The WSL tarballs** are made from the same image, without its `sshd` and without the entries only an image gets (`wsl-package.yml`).

```sh
podman run -d --name dotfiles -p 2222:22 \
  -v dotfiles-sshd:/var/lib/sshd -v dotfiles-machine-id:/var/lib/machine-id \
  ghcr.io/regulad/dotfiles:latest-fedora
# read-only, as aboriginal runs it, with ~/.local/state and ~/.cache bound from the host
podman run -d --name dotfiles --read-only -p 2222:22 \
  --tmpfs /var/lib/systemd --tmpfs /home/linuxbrew/.linuxbrew/var/log:mode=1777 \
  -v dotfiles-sshd:/var/lib/sshd -v dotfiles-machine-id:/var/lib/machine-id \
  -v ~/.local/state:/home/regulad.linux/.local/state -v ~/.cache:/home/regulad.linux/.cache \
  ghcr.io/regulad/dotfiles:latest-fedora
docker run -d --name dotfiles --privileged --cgroupns=private \
  --tmpfs /run --tmpfs /run/lock --tmpfs /tmp -p 2222:22 \
  -v dotfiles-sshd:/var/lib/sshd -v dotfiles-machine-id:/var/lib/machine-id \
  ghcr.io/regulad/dotfiles:latest-fedora
ssh -p 2222 regulad.linux@localhost
podman exec -it dotfiles su -l regulad.linux  # a login shell without SSH
```

### The layered build

<!-- LTeX: rules-=A_INFINITIVE -->
Until 2026-12-05 the user apply was one `RUN` after a `COPY` of the whole repository, so every commit rebuilt everything: on fedora-45 amd64 (job 145574436899) the user apply took 1517 s, compressing 666 s, pushing 165 s, and writing a cache no later build could hit about 1490 s, for one layer holding 9.6 of the image's 9.68 GiB. Now each heavy hookscript runs in a stage of its own, keyed by its rendered text, and each toolchain's stage is a layer of its own. The Dockerfiles have the stages, with what each is built from; `tools/image-stages.tsv` says which scripts each runs; `tools/image-stage.sh` renders and runs them.

- **The chain:** the distribution's image, pinned by digest (`base-<release>`); `bootstrap`, the image's user, the cache directories, the bootstrap packages and chezmoi, all from the Dockerfile itself; `system`, the system instance's packages and trust store, as root; then, as the user, `theos`, `brew`, Homebrew with brew's own scripts, `js`, and `python`. Theos's installer installs distribution packages through `sudo`, outside `~/theos`, so it is in the chain, right after `system`, where its layer of several GB of toolchain and SDKs is rebuilt only with that stage or its own script. Brew's prefix is one directory, so everything that installs into it is in the chain: the JS and Python scripts too, as their tools are partly brew formulae. Each stage is built on the one before, so a change to one rebuilds those after it. `render` copies the repository in and renders the stages' scripts with the image's data, on every build, in seconds.
- **The stages the image copies directories from** write nothing else it needs: `rust` (`~/.cargo`, and `~/.rustup` on Ubuntu) and `go` (`~/go`), built on `brew`, and `ansible` (`~/.ansible`), built on `python`, as the Ansible collections need the Ansible the Python stage installs. The image takes each directory with `COPY --link`, so a change to one rebuilds and uploads its layer alone. `COPY --link` makes the parents of what it copies root's in its layer ([`docker/buildx#1855`](https://github.com/docker/buildx/issues/1855)), so the last layer gives the home back to the user, with the mode `useradd` gave it.
- **The image** is built on `python`, the end of the chain: those directories, then the repository, then both applies, on every build.
- **A stage's script is mounted from `render`** (`RUN --mount=type=bind,from=render,source=/render/<stage>`). BuildKit keys a read-only bind mount by the content of the path it mounts, so a commit that leaves a stage's rendered scripts as they were leaves the stage, and every stage built on it, cached. Anything in a rendered script that changed from build to build would defeat that; nothing does today, as the scripts render the data, the image's facts (fixed in a container) and the release's `/etc/os-release`.
- **The dotfiles a stage's tools read** come with its scripts, as `home-file` entries in `tools/image-stages.tsv`: an apply writes them before its scripts run. Only cargo's configuration and credentials are listed, for the crate mirror ([cargo-mirror.md](cargo-mirror.md)).
- **The final apply is a whole one,** the stages' scripts included, and finds what they installed: it and every stage but `system` and `brew` run with `DOTFILES_IMAGE_BUILD`, which makes them install what is missing and upgrade nothing ([hookscripts.md](hookscripts.md)), so that nothing in a later layer is a second copy of what is below it. `system` and `brew` install the distribution's packages and brew's, and upgrade them as an apply does, within their own layer. The scripts no stage runs install in the final layer on every build, and some of them take a while: the Vim and Neovim plugins (`165`, `166`), the Claude Code and Codex plugins (`167`, `169`) and oh my zsh (`130`). They read dotfiles the apply writes before them.
- **The caches:** the package managers' and the user's build caches (`/var/cache/buildkit`, and `~/.cache/go-build`, `~/.cache/pnpm` and `~/.cache/dotfiles`, the bottle source a container picks for itself) are BuildKit cache mounts, which no layer holds. The rest of `~/.cache` stays, as tools need it at runtime: until 2026-12-05 the build emptied it, and the published images had no browser for `mermaid-cli`. The build's cache is GitHub Actions', one scope per release, with `cache-mode: max`, so that the stages not in the image are cached too.
- **Once a week the build starts cold.** `docker-publish.yml` passes `CACHE_EPOCH`, the date of the latest Tuesday (UTC), which `bootstrap` declares before its first `RUN`. The first build of a new week, normally Tuesday's scheduled one, matches nothing cached, rebuilds every stage, and so refreshes what a cached layer would hold back: date-versioned tools (AGENTS.md), the distributions' updates, brew. It exports its cache, and the week's later builds reuse it. A build argument does this because `docker/github-builder` v1.20.0 has no input for a build without cache.
<!-- LTeX: rules#=A_INFINITIVE -->

## Known upstream issues (2026-10)

- WSL 3.0.1: [#41739](https://github.com/microsoft/WSL/issues/41739) makes `binfmt_misc` read-only, so `systemd-binfmt` can fail in distros (compare the system instance's `00-linux/004-wsl-binfmt-interop`).
- apple/container on macOS 27: [#2275](https://github.com/apple/container/issues/2275) (every command hangs when `pfd` is unresponsive) and [#2335](https://github.com/apple/container/issues/2335) (starting a container can break host IPv4).
- socktainer: compose re-runs with `platform:` ([#399](https://github.com/socktainer/socktainer/issues/399)) and recreate ([#385](https://github.com/socktainer/socktainer/issues/385)).
