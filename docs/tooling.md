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

OBS on Windows and macOS needs a [Python install path](https://docs.obsproject.com/scripting).
On desktop hosts, chezmoi updates only `[Python]` → `Path64bit` in the OBS
settings. Close OBS before applying so it can't overwrite the update on exit.
Check the loaded version under **Tools → Scripts → Python Settings**.

* Windows uses the native CPython 3.12 directory that `00-nt/501-python`
  provisions through uv. The directory follows patch updates. OBS 33.0.3
  [searches up to 3.12](https://github.com/obsproject/obs-studio/blob/33.0.3/shared/obs-scripting/obs-scripting-python-import.c#L26-L84).
* On macOS 13 and newer, the native Homebrew install adds `python@3.12` for
  OBS. The Catalina through Monterey casks use their existing Python formula
  and store the path in `global.ini`. OBS 31 and newer use `user.ini`.
* Linux uses the Python runtime linked into its OBS build.

The srtrelay tiler is a script, `chronotv-relay-tiles.py`. It keeps that
filename because existing collections load it by it. Load
`~/.config/obs-studio/scripts/chronotv-relay-tiles.py` from **Tools →
Scripts** in the collection that should show the relay. That path works in
every OBS on Linux too, the Flatpak included, though the script itself is in
`~/.local/share/obs-studio/scripts` there. It needs only Python's standard
library. The ChronoTV plugin is optional. On x86-64 Linux with Flatpak, it
comes as an add-on to OBS
([hookscripts.md](hookscripts.md#linux-obs-plugins)). Elsewhere on Linux, unpack
it into `~/.local/share/obs-studio/plugins`, as ChronoTV's README says. One worker polls
`/streams`. An OBS timer updates the scene after a successful response.
Leave **Stream prefix** blank for all streams, or enter a case-sensitive
prefix such as `cam-` to select `cam-1` and `cam-2`. The next successful poll
removes excluded tiles. Matching streams keep their tiles until three
consecutive misses. A failed request leaves the tiles alone.

Where OBS has loaded the ChronoTV plugin, the settings show **Use ChronoTV
receiver**, on by default, and the tiles are ChronoTV Receivers. With it off,
or without the plugin, each tile is OBS's Media Source, named
`<stream> (relay media)`, without ChronoTV's alignment. It stays connected
off-air, as a receiver does. Switching replaces the tiles at the next
successful poll, so filters and volume set on a tile are lost. That includes a
collection with receivers, opened where the plugin isn't loaded. OBS 33.0.3 can
[write a Media Source's URL](https://github.com/obsproject/obs-studio/blob/33.0.3/shared/media-playback/media-playback/media.c#L700),
play password included, to its log when a stream fails to open.

**Tile area X (px)**, **Y**, **width** and **height** confine the tiles to part
of the canvas of the scene they're in. A width or height of 0 reaches the
canvas's edge, so the defaults of 0 use the whole canvas.

Tiles keep their aspect ratios and stream order. Streams with the same
aspect ratio share one pane size. The script assumes 16:9 until a tile
reports dimensions, then checks for changes on each successful poll.
**Margin (px)** sets the minimum gap between tiles and around the tile area.
Adjacent tiles share a single gap. The default is 1 px. Set it to 0 for
no added spacing. Oversized margins shrink to keep every tile on screen.

For mixed ratios, the worker searches ordered rows for high coverage of the
tile area.
**Coverage tolerance (%)** lets it trade up to that many percentage points
of the best coverage found for more equal pane areas. The default is 5.
Set it to 0 to prioritize coverage or 100 to aim for equal areas.

To migrate an existing collection, close OBS, back up the collection JSON,
and change the script filename from `chronotv-relay-tiles.lua` to
`chronotv-relay-tiles.py` under `modules` → `scripts-tool`. This keeps the
settings and existing receivers. Keep collection files and backups local
because they can contain the play password.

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
