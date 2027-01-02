# Tooling providers

The Python, JavaScript, Rust and Go tools are listed once, in
`.chezmoidata/python-tools.toml`, `pnpm-tools.toml`, `cargo-tools.toml` and
`go-tools.toml`, and every platform's hooks read them: the Linux and macOS
`070-js-tooling`, `100-python-tooling`, `110-rust-tooling` and
`120-go-tooling` through the shared `js-tooling.sh`, `python-tooling.sh`,
`rust-tooling.sh` and `go-tooling.sh` templates, and Windows' `500-python`,
`550-cargo`, `560-go-tooling` and `570-pnpm-tooling`. Each file's header
describes its fields; an `os` list keeps an entry to some platforms. A Cargo
entry with `git` and `rev` installs a crate that isn't on crates.io straight
from its repository, pinned to a full commit SHA: terminal_polyfill, which
`.zshrc`, Terminal.app's `~/.bootstrap.sh` and Windows Terminal's profiles
wrap the shell in.

## Versions

Every entry says which release it takes, with the reason and the date it was
checked beside it, by the rules in AGENTS.md's "Tool versions": a major
version followed where SemVer is confirmed, the newest release for
date-versioned tools and their kin, and otherwise one exact release, bumped
by hand. Each list's header gives its syntax for these. Where Homebrew supplies a tool
on macOS and Linux, Homebrew's version is the one there; the pin holds
wherever cargo, Go, pnpm or uv installs it, which is always the case on
Windows.

On Windows, Go's workspace and build cache are on the D: Dev Drive with the
other package caches: `GOPATH` is `D:\packages\go` (tools in its `bin`, which
`560-go-tooling` puts on the user PATH; modules in `pkg\mod`) and `GOCACHE` is
`D:\packages\go-build`. They are set in Go's own settings file,
`AppData/Roaming/go/env`, rather than in the machine environment like the
other caches, so they hold from the first apply on without elevation;
`060-dev-caches` moves anything already in Go's default locations across.

On Linux and macOS Homebrew supplies equivalent packaged tools, where an
entry's `brew` (or `brewCask`) field names one for the host's brew era; uv
and pnpm supply tools absent from the host's snapshot, disabled there, or
requiring a particular version, fork or extras. Windows takes every entry
from uv or pnpm, with the interpreter a Python entry's `python` or
`pythonWindows` pins. `.chezmoitemplates/tool-brew-provider` resolves an
entry's brew provider for both the Python and JavaScript templates.

Every pinned era attempts the remaining language-manager installs, including
Cargo and Go. Vencord and VS Code extensions are attempted on non-headless
machines too. These attempts can expose an upstream OS or compiler requirement;
the hooks report failures instead of silently skipping the entire tool set.

## Finding coding sessions

Run [`agf`](https://github.com/subinium/agf) in any directory. Type part of a
project name, path, branch or recent prompt. `Ctrl+L` shows the session
details and `Enter` opens the actions, including resuming in the original
agent. Check the directory if you've since removed a worktree.

The picker searches up to ten summaries per session and shows Claude Code's
recap when available. The summaries come from local history. For Cline they
cover the title and initial prompt. Claude Code sessions need a local
`history.jsonl` entry as well as a transcript, so a session that arrived
through [Syncthing](syncthing.md#claude-codes-state) alone can be missing
from `agf`. Claude Code's `/resume` with `Ctrl+A` also lists those sessions.

An apply merges these settings into `agf/config.toml` under `%APPDATA%` on
Windows, `~/Library/Application Support` on macOS and `~/.config` on Linux.
It keeps pinned sessions. On Linux the directory is one of the
[state links](containers.md#the-state-links), since agf replaces the file
when you pin a session. A fresh state volume gets its initial copy from
`~/.config/agf.toml`.

## Python runtimes

`.chezmoidata/tooling.toml` records explicit versioned formulae. Both the native
and Rosetta package lists use the appropriate era, without probing installed
binaries while rendering templates:

| Homebrew era | Python formulae |
| --- | --- |
| Mainline, including Linux | `python@3.15`, `python@3.14` |
| Catalina | `python@3.10` |
| Big Sur | `python@3.11` |
| Monterey | `python@3.12` |
| Ventura | `python@3.13` |
| Sonoma / current Intel | `python@3.14` |

The remaining 3.14 tools receive `$(brew --prefix python@3.14)/bin/python3.14`
where that formula exists. This prevents uv from choosing Rosetta's Python on
Apple Silicon or Fedora's interpreter without development headers.

On snapshots before 3.14, the system instance's `017-macports-packages` supplies `python314` and the
tooling script selects `/opt/local/bin/python3.14`. It also supplies `python313`
through Monterey and `python312` through Big Sur for the existing RenderCV and
Frida runtime requirements. MacPorts uv is used through Monterey: it is absent
from the two oldest core snapshots, and Monterey's uv 0.1.21 predates `uv tool`.
The installer explicitly invokes that uv even if an older Homebrew uv remains.
MacPorts publishes [uv](https://packages.macports.org/uv/) and
[Python 3.14](https://packages.macports.org/python314/) builds for older macOS.

### OBS scripting

The Python that OBS runs its scripts with, and the scripts themselves, are in
[obs-scripts.md](obs-scripts.md).

## Provider audit, 2026-10-17

The audit inspected Homebrew/core's Git trees and formula definitions at every
`core_commit` in `.chezmoidata/brew-tiers.toml`, plus mainline and the Vercel
cask. A name match alone does not establish equivalent functionality.

| Tool previously installed through uv or pnpm | Provider |
| --- | --- |
| Ruff | `ruff` formula; uv on Catalina, where it is absent |
| ty | `ty` formula on mainline and the 2026 pins; uv on earlier pins |
| pre-commit | `pre-commit` formula on every era |
| ansible-core | `ansible` formula, which includes ansible-core, on every era |
| ansible-lint, yamllint, OCI CLI | `ansible-lint`, `yamllint`, `oci-cli` formulae on every era |
| Poetry, Hatch, autopep8 | Homebrew on Linux and macOS |
| Mermaid CLI | `mermaid-cli`; pnpm on Big Sur (disabled formula) and Monterey (absent) |
| Vercel | `vercel-cli` on older pins, `vercel` formula on Sonoma, `vercel` CLI cask on mainline Linux/macOS |
| Cline | `cline` formula on the 2026 pins and mainline through macOS 26; pnpm on earlier snapshots and macOS 27 |
| TypeScript and language servers, Bitwarden CLI | Existing Homebrew providers; Catalina uses pnpm for the missing TypeScript language server |
| Wrangler | `cloudflare-wrangler` on Ventura and later pins/mainline; pnpm on older pins whose formula is the legacy v1 CLI |
| go-ios, Cloudflare cf | pnpm; no equivalent core formula (`cf` is an unrelated timestamp filter) |
| Sentry CLI (`sentry`, added 2026-11-15) | pnpm; no core formula, only Sentry's `getsentry/tools` tap |
| Supabase CLI (`supabase`, added 2026-11-16) | `supabase` formula on mainline, where it is the 3.x CLI with bottles; pnpm on the pins, whose formula is older; none before macOS 13, which its Bun-built binaries need |
| keydive, mangadex-downloader, pymobiledevice3, claude-swap, patatt | uv; no matching core formula |
| yt-dlp | uv to preserve its pinned extras and `bgutil-ytdlp-pot-provider` |
| keymap-renderer | uv to preserve the `regulad/keymap-renderer` fork |
| Frida | uv with `frida==16.7.0`, `frida-tools==13.7.1`, matching the roothide device server |
| RenderCV | uv with `rendercv[full]@2.2` to preserve the schema, plus the existing dependency caps |

Cline's formula is frozen at 3.0.3, deprecated, and scheduled for disablement on
2027-05-18. Mainline explicitly excludes macOS 27, so that host uses pnpm.
Revisit the provider when the formula becomes disabled. Vercel's current
[CLI cask](https://formulae.brew.sh/cask/vercel) supports Linux as well as macOS;
it is unrelated to GUI-only cask gating.

Homebrew's Mermaid formula omits Puppeteer's browser download. The hook runs
the formula's bundled Puppeteer installer (`install.mjs`, or `install.js` on
older releases) before removing the pnpm copy, preserving diagram rendering.
That download uses Puppeteer's normal user cache and is reused on later applies.

Pinned Brew snapshots keep their existing formula versions. That can mean an
older CLI and, for newly selected formulae, a source build when a suitable
bottle is unavailable. These changes do not move the Homebrew pins.

## Migration and verification

After installing the selected Homebrew replacements, the hooks remove only
their matching uv/pnpm global packages. This prevents user-local executables
from continuing to shadow Homebrew. Frida, RenderCV, yt-dlp and other retained
packages are not removed. A failed Homebrew install stops before cleanup.

Run `python tools/test-tooling.py` with chezmoi and Bash available. On Windows,
pass Git Bash using `--bash C:/Users/<user>/scoop/apps/git/current/bin/bash.exe`.
The checks render every configured era plus current macOS/Linux, check shell
syntax and provider choices, and run mocked migrations, including failure and
repeat-apply cases. They install no packages and do not apply host dotfiles.
They do not prove that current registry packages run on every older OS; the
macOS and Docker apply workflows provide the real installation checks.
