# Parker Edward "regulad" Wahle's Configuromicon

[![wakatime](https://wakatime.com/badge/github/regulad/dotfiles.svg)](https://wakatime.com/badge/github/regulad/dotfiles)

Welcome to my configuromicon. This monolithic repository contains the configurations for most of the tools that I use on an everyday basis. 

It's currently backed by `chezmoi`. 
Running `chezmoi apply` after a proper setup will enable deterministic restoration of my environment.

Additionally, it includes a couple custom tools that I use; for example, a `pycalc3` command is provided that brings up an ephemeral IPython environment for quick CPE & physics calculations.

The default keyboard layout is of my [Keychron Q6 Max](https://www.keychron.com/products/keychron-q6-max-qmk-via-wireless-custom-mechanical-keyboard?variant=40799762972761). You should be able to replace the `base.json` with your keyboard's layout, but no guarantees are made. 

My Tailscale configuration is part of [`homelab`](https://github.com/regulad/homelab), in `tofu/tailscale`.

*This project is AGPL-3.0 licensed. Small request: if you choose to contribute, please do so on the GitHub fork network. This is only a request, AGPL-3.0 does not obligate you to share private modifications unless they are used through a network (i.e. shell account).*

***PLEASE NOTE**: While all files provided in this repository are AGPL-3.0 licensed, the final compiled docker image and workspace contain non-libre assets like the Android SDK.*

## Shell configurations

Supported environments:

- macOS 10.15 (Catalina) and newer, Apple Silicon and Intel (w/ `brew`; releases Homebrew no longer bottles for get an era-pinned brew that still installs bottles, see [docs/homebrew-older-macos.md](docs/homebrew-older-macos.md))
- Bluefin's `-dx` images and Bazzite's GNOME images (Universal Blue's atomic Fedora desktops)
- Ubuntu GNU/Linux >= 25.10
- Fedora GNU/Linux >= 44
- Windows 11 `cmd`

An x86-64 machine is expected to support x86-64-v3 (AVX2 and the rest of that level), and nothing checks for it. An Intel Mac on a macOS older than Tahoe 26 is the exception.

Brew will be installed on macOS and Linux if it is not already installed. This needs sudo: brew goes to its standard prefix, and the rootless install mode Homebrew itself does not support is not offered here.

Linux environments are preferred in the following order:

1. Fedora
    - Why? DNF5 is fast, deterministic, and RHEL is the industry standard.
    - I trust Red Hat more to ship reliable and efficient software more than I trust Canonical.
    - Bluefin and Bazzite count here: they are atomic Fedora. `/usr` belongs to the bootc image and is read-only, and rpm-ostree layering is an explicit anti-pattern on those images, so CLI tooling comes from `brew` rather than `dnf`. That split is what `.chezmoiscripts/00-linux/run_after_022-brew-packages.sh.tmpl` exists for, and it tracks which packages the image already provides so they aren't shadowed by a second copy earlier on `PATH`.
2. Ubuntu
    - Why? Homebrew builds against Ubuntu, and not base Debian.

The Ubuntu and Fedora environments are available in Docker pours (see the packages menu on the right). Using `latest` will get you the newest Ubuntu image since fedora-based Docker images are pretty rare. Bluefin and Bazzite are not built here — they are hosts you apply onto, not images this repo produces.

> The Debian setup has been migrated to Ubuntu to follow software that tests against Ubuntu.

> Simialrly, RHEL is no longer supported in a first-class fashion. This setup is for desktop use.

Supported shells:

- `zsh` (Preferred)
- `bash`
- `cmd` (NT-only)

I have no intent to support PowerShell: I don't want to spend half of the time in my shell wrestling with different eras of features and aliases that do not have the same signature as the builtins they shadow.

### *nix Install

```bash
# Preferred: install with native package manager. apt has chezmoi only from
# Debian forky (testing) on, so not on Debian 13 trixie or Ubuntu 26.04
# (checked 2026-12-04): use the alternative there.
apt/pkg/dnf/brew install chezmoi
# Alternative: install to .local/bin
sh -c "$(curl -fsLS get.chezmoi.io/lb)"
export PATH="$PATH:$HOME/.local/bin"
# run this instead on a macOS release older than 13 Ventura: chezmoi is a Go
# program, and each Go release drops old macOS (the symptom is dyld dying on a
# missing Security.framework symbol). Last chezmoi built before each cutoff:
# sh -c "$(curl -fsLS get.chezmoi.io/lb)" -- -t v2.72.0   # macOS 12 Monterey
# sh -c "$(curl -fsLS get.chezmoi.io/lb)" -- -t v2.64.0   # macOS 11 Big Sur
# sh -c "$(curl -fsLS get.chezmoi.io/lb)" -- -t v2.52.0   # macOS 10.15 Catalina

# Initalize & run first-time dependency install, without credentials: init
# asks its questions once and keeps the answers, and --promptBool answers
# one here. The apply leaves out the encrypted files.
chezmoi init regulad --promptBool "Populate credentials=false"
chezmoi apply --exclude encrypted

# Configure bw for templating (bw is brew's bitwarden-cli, installed by the apply above;
# on an era-pinned macOS it is that era's version)
bw config server https://vw.regulad.xyz  # this is my server, obviously. replace w/ yours
bw login --apikey  # stdio needed

# Final apply, with credentials: --prompt asks the questions again
chezmoi init --prompt --promptBool "Populate credentials=true"
chezmoi apply ~/.local/share/age_secrets  # bootstraps age
chezmoi apply
```

### NT Install

```cmd
# Install dependencies via scoop
scoop install chezmoi git

# Initalize & run first-time dependency install, without credentials: init
# asks its questions once and keeps the answers, and --promptBool answers
# one here. The apply leaves out the encrypted files.
chezmoi init regulad --promptBool "Populate credentials=false"
chezmoi apply --exclude encrypted

# Configure bw for templating
bw config server https://vw.regulad.xyz  # this is my server, obviously. replace w/ yours
bw login --apikey  # stdio needed

# Final apply, with credentials: --prompt asks the questions again
chezmoi init --prompt --promptBool "Populate credentials=true"
chezmoi apply %USERPROFILE%\.local\share\age_secrets  # bootstraps age
chezmoi apply
```

The `autorun.cmd` will automatically set up Clink and doskey macros (`pipx`, `vi`, `chezmoi-cd`, `ssh-privpub`) on each shell startup.

## Notes

### VSCode

Make sure you add any extensions you'd like to download to `.chezmoidata/vscode.toml`. The newest version of every extension listed there is installed whenever the list changes, and any installed extension not listed is uninstalled. The extensions a listed one brings in (extension pack members and `extensionDependencies`) are kept, and an install or uninstall that still fails after its retries fails the apply. Copilot needs no entry: VS Code ships GitHub Copilot Chat built in.

### Packages

Remember to define the package in the correct hookscript under `.chezmoiscripts/00-macos/`, `.chezmoiscripts/00-linux/` or `.chezmoiscripts/00-nt/`. Python, JavaScript, Rust and Go tools are shared by every platform instead, in `.chezmoidata/{python,pnpm,cargo,go}-tools.toml`, and Fedora's packages by both kinds of Fedora, in `.chezmoidata/fedora-packages.toml`. How the hookscripts fit together is in [docs/hookscripts.md](docs/hookscripts.md).

## Docs

Longer write-ups live in `docs/`. chezmoi's source state is `home/`, which `.chezmoiroot` names, and nothing outside it is deployed to `$HOME`; source paths in the docs, like `.chezmoidata/vscode.toml` above, are relative to `home/`. The write-ups:

- [Hookscripts](docs/hookscripts.md) -- the preambles, script order, the brew prefix, C/C++ language support.
- [System instance](docs/system-instance.md) -- a second chezmoi instance, `system/`, which every apply on Linux and macOS applies as root to `/` first, for the work that takes root.
- [Tooling](docs/tooling.md) -- Homebrew versus uv/pnpm, explicit Python versions, pinned-era fallbacks and validation.
- [OBS scripts](docs/obs-scripts.md) -- how OBS's Python scripts are laid out, written, licensed and applied, and the srtrelay tiler.
- [Homebrew on older macOS](docs/homebrew-older-macos.md) -- era-pinned brew for releases Homebrew no longer bottles for, the Catalina floor, `brew update`, MacPorts, bootstrapping 10.x.
- [Rosetta brew](docs/rosetta-brew.md) -- the x86_64 brew in `/usr/local` on Apple Silicon up to Tahoe 26, `intel`/`arm`, and `nativeArch`.
- [Bottle mirror](docs/brew-mirror.md) -- every brew fetches bottles through a Nexus proxy of ghcr.io, except on GitHub-hosted runners.
- [Crate mirror](docs/cargo-mirror.md) -- cargo fetches crates through a cache of crates.io at `repo.regulad.xyz`, except on Catalina and Big Sur.
- [Theos](docs/theos.md)
- [SSH server on Windows](docs/windows-sshd.md) -- the user-session `sshd`.
- [Dev Drive](docs/dev-drive.md) -- `D:`, a ReFS volume in a dynamic VHDX on `C:`, and why that VHDX never gives space back or passes TRIM to the SSD.
- [Agent forwarding on Universal Blue](docs/atomic-sshd-selinux.md) -- `ssh -A` failing with "couldn't create listener socket" on an atomic Fedora host: an SELinux denial for `sshd-session`, and the one-line fix.
- [Homelab exports](docs/homelab-exports.md) -- the homelab hosts' SSH configuration and host keys, generated by regulad/homelab.
- [Remote access](docs/remote-access.md) -- Sunshine and Moonlight, desktops that don't suspend, and a virtual display for a host whose monitors can be away.
- [WSL](docs/wsl.md) -- `wsl-deploy`, `wsl-enter` and `wsl-update`.
- [git send-email](docs/git-send-email.md) -- SMTP passwords from the OS keychain, and patch signing with patatt through `init.templateDir`.
- [Git hooks](docs/git-hooks.md) -- the hooks `init.templateDir` copies into every new repository: pre-commit's, Git LFS's pre-push, and patatt's.
- [Containers](docs/containers.md) -- which engine each host runs (wslc, apple/container, colima, podman) and the Docker Desktop and macOS podman removal.
- [MCP servers](docs/mcp-servers.md) -- where Claude Code's and Codex's MCP servers come from, how each signs in, and why ngrok's isn't set up.
- [Claude Code](docs/claude-code.md) -- opt-in API-key authentication and SDK entrypoint labeling, and where each system's Claude Desktop comes from.
- [Language servers](docs/language-servers.md) -- what each language server is set up with, and LTeX+'s shared settings, MDX included.
- [Syncthing](docs/syncthing.md) -- the declarative mesh around aboriginal, how a machine joins, and which of Claude Code's state it carries.

## LLM usage

<!-- LTeX: rules-=TOO_LONG_SENTENCE -->
<!--AI_USAGE_DISCLOSED-->
Anthropic's Claude Code using the models Claude Sonnet 5, Claude Opus 5, Claude Fable 5.1, Claude Opus 5.5, Claude Fable 5.2, Claude Opus 5.6, and Claude Sonnet 5.6, and OpenAI's Codex using the models GPT-6 Astra and GPT-6.3 Astra, were used to accelerate the iteration of this project.
<!-- LTeX: rules#=TOO_LONG_SENTENCE -->
