# Agent notes for this repo

Operational conventions for any agent working in this repository. chezmoi's source state is `home/`, which `.chezmoiroot` names; nothing outside it is deployed to `$HOME`. Source paths here and in `docs/` are relative to `home/`, as chezmoi's own are; `docs/`, `tools/`, `.github/` and `system/`, the system instance's source applied as root to `/` (`docs/system-instance.md`), are at the repository's top.

<!-- LTeX: rules-=KEY_WORDS rules-=CUSTOM_PERIOD_COMMA_INSIDE_QUOTE -->
The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT",
"SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and
"OPTIONAL" in this document are to be interpreted as described in BCP 14
[RFC2119] [RFC8174] when, and only when, they appear in all capitals, as
shown here.
<!-- LTeX: rules#=KEY_WORDS rules#=CUSTOM_PERIOD_COMMA_INSIDE_QUOTE -->

## Hardware

- x86-64 machines are expected to support x86-64-v3, as Parker decided and README.md says, so nothing checks the CPU. Intel Macs on a macOS older than Tahoe 26 are the exception: what they get can't assume v3.

## Worktrees

- Worktrees go in `.claude/worktrees/`, where Claude Code makes them. chezmoi reads only `home/` (`.chezmoiroot`), so a nested worktree's copy of the source state is never loaded in place of the main one's; git and Docker ignore the directory.

## Applying changes

- Never run a command that writes the source state against this checkout or a worktree (`chezmoi add`, `re-add`, `forget`, `chattr`), `--dry-run` included. `autoCommit` and `autoPush` (`.chezmoi.toml.tmpl`) then commit whatever is staged, under a generic "Chezmoi auto-commit" message, and push the branch that is checked out: a `chezmoi add --dry-run` committed and pushed `homelab-exports` on 2026-11-26. Edit the source files instead.
- After changing a file in this source directory, if the current system is chezmoi-managed, you may run a scoped apply for just that file: `chezmoi apply <target-path>` (e.g. `chezmoi apply "$env:USERPROFILE\.config\vlc\vlcrc"`). This avoids rendering unrelated templates -- a full `chezmoi apply` requires the Bitwarden vault to be unlocked, which only the user can do.
- Scripts can be scoped too, addressed by their *stripped* target name (no `run_*_` prefix, no `.tmpl` suffix), which lives under the destination dir: `chezmoi apply "$env:USERPROFILE\.chezmoiscripts\00-nt\230-projectm-presets.cmd"`. Run-once state is recorded normally. Do NOT pipe such a command through `Select-Object -First N`: pipeline stopping kills chezmoi before it records script state.
- A scoped apply doesn't create a target's missing parent directory, even a managed one: it fails with "The system cannot find the path specified" on Windows (terminal_polyfill's config and the age identity, 2026-12-02). Apply the directory instead, which applies everything in it.
- A scoped apply runs its targets in sorted path order (`.chezmoiscripts/…` before `.x509/…`), whatever `run_after_` says. Apply a file and the script that reads it separately, file first, then verify the result itself (e.g. the thumbprint in `Cert:\LocalMachine\Root`), not chezmoi's exit code. To re-run a `run_onchange_` script that was recorded wrongly: `chezmoi state delete --bucket=entryState --key=<target>`.
- After a commit, the `PostToolUse` hook in `.claude/settings.json` runs `tools/apply-targets.py --hook`. When `git reflog` shows a commit moved HEAD, it hands the agent the scoped apply for what the commits change on this machine, in the order to run it; a commit made in a script or a background command shows at the next shell call. It applies nothing: relay the commands when the user should apply the change here. `tools/apply-targets.py <rev|A..B> --format command` gives the same for any commit or range, such as everything since a machine's last apply. Re-encrypted `.age` files are listed even when what they decrypt to is unchanged.
- A change to `system/`, or to a shared partial or data file its templates use, has no scoped apply of its own. `000-system`, the user's hookscript that applies all of `system/` as root with one `sudo`, is what `apply-targets.py` hands over for it: `chezmoi apply ~/.chezmoiscripts/00-linux/000-system.sh` (`00-macos` on a Mac).
- When writing `chezmoi execute-template` output to a file from PowerShell, use `[IO.File]::WriteAllText($p, ($out -join "`n") + "`n")`, never `Set-Content -NoNewline`, which makes a one-line render that `bash -n` passes vacuously. Check the line count before trusting `bash -n`.

## WSL instances

- A running WSL instance (`regulad-fedora`, `regulad-ubuntu`) is updated only by the user, interactively, with `wsl-update <flavor>` from Windows (`dot_local/bin/wsl-update.ps1`). It patches the instance's own chezmoi source from the commit in its `/etc/dotfiles-commit` to this clone's committed HEAD, records that commit there, re-renders the chezmoi config and runs the full `chezmoi apply`, which can ask for the Bitwarden master password. The scoped applies above are for the system you run on, not for the instances on it. Never update one yourself, scoped or not: no `chezmoi apply` inside it, no `chezmoi --source /mnt/c/...` pointed at the Windows working tree, and no edits to its chezmoi source, its persistent state (the user's, or the system instance's in `/var/lib/dotfiles`) or `/etc/dotfiles-commit`. Each of those leaves the instance in a state its recorded commit does not describe. Reading is fine (files, logs, `chezmoi diff`, `cat`, `managed`, `execute-template`). To get a change into an instance, commit it and ask the user to run `wsl-update`, which takes committed work only, pushed or not. This was done once with `chezmoi --source`, on 2026-10-22.

## Template gates

- Never gate a file's template on whether a tool the hookscripts install is present yet (`lookPath`, `stat`, `output`, `env` probing for it). chezmoi applies files before `run_after_` scripts, and every package install here is one, so on a fresh machine the probe sees the pre-install state: the file renders wrong on its first apply and only corrects itself on the next, and it flips back on any apply where the tool is off PATH. Gate on the data the installing script itself branches on (`.chezmoi.os`, `.populateCredentials`, the `.chezmoidata` tables such as the brew era) and point the two at each other in comments. Example: `dot_gitconfig.tmpl` turns on patatt signing from `.brewTiers.legacy`, the lookup `00-macos/100-python-tooling` uses to decide whether it installs patatt, not from `lookPath "patatt"`. This has been proposed more than once.

## Headless gates

- Anything GUI-only that a hookscript installs or configures goes behind `.useHeadless`, as a whole script in `.chezmoiignore.tmpl`'s Head block, as `{{ if not .useHeadless }}` around its entry in a hookscript's package list, or as `gui = true` on its entry in a `.chezmoidata` list (winget's, Fedora's, the state links'); see "Headless hosts" in `docs/hookscripts.md`. WSL is always headful, as Parker decided: the config template says so, and `wsl-package`'s apply answers so. Don't special-case it in a headless gate. Discord is left out of WSL all the same, as Parker decided: it serves the Rich Presence (RPC) socket, which programs expect on Windows, where the host's Discord has it.
- Flatpak is for headful, GUI use only, as Parker decided. A headless host runs no Flatpak tooling and installs no flatpak: what it installs comes from apt, `dnf` or brew, and a Flatpak it already has stays. A WSL instance has none either. A desktop container has it where it was run so that Flatpak's sandbox works (`docs/containers.md`, "Flatpak in a desktop container"). `has_flatpak` (`.chezmoitemplates/has-flatpak.sh`) is the one check: every script that runs `flatpak` includes it rather than looking for the command itself, and one that installs flatpak asks its `runs_flatpak` (`docs/hookscripts.md`, "Flatpak apps"). No image carries both an app's Flatpak and its distribution's package, as Parker decided: the images are headless, and carry neither.

## Linux feature parity

- Ubuntu and Fedora, Bluefin and Bazzite's GNOME images included, get the same features, and so do hosts with Flatpak and without it (WSL, and containers not set up for it), as Parker decided: what a desktop with Flatpak gets from Flathub, one without gets from its distribution's packages or Homebrew. A tool or app goes in for all of them at once. Discord is the one possible exception: it comes only from Flathub, which a container has only when set up for it (`docs/containers.md`, "Flatpak in a desktop container"). A WSL instance leaving out what its Windows host runs, as Claude Desktop, Discord and Bitwarden, is not a gap.
- OBS plugins have rules of their own about gaps: see [OBS plugins](#obs-plugins).
- Parity need not be one to one between distributions, or between architectures of one, where a proprietary program's policy is the cause, as Parker decided. Claude Desktop isn't built for Fedora, and ublue's cask of its `.deb`, which stays all the same, is x86_64 only. Flathub has no ARM64 build of Discord. And an ARM64 host without Flatpak goes without Bitwarden desktop, whose deb and RPM upstream builds for x86-64 alone, as Parker accepted.
- A package that drives hardware a container doesn't have, as `hostapd` and `linux-wifi-hotspot` a Wi-Fi card and `ufiformat` a floppy drive, goes on a machine of its own only, as Parker decided: not into a container of any kind. WSL is one too, a special one, which runs in a constrained cgroup2 above the WSL kernel. In `fedora-packages.toml` that is `native = true`, and `021-apt-packages` gates the same way.

## Atomic Fedora layers

- `02-atomic` holds what any atomic Fedora takes, and `03-ublue` what relies on Universal Blue's images, as Parker decided, so that Silverblue and what is built on it can join the first later. Silverblue isn't supported. `.chezmoitemplates/atomic-fedora` says which hosts are atomic and `.chezmoidata/distros.toml` which IDs are Universal Blue's; gate on those, not on a distribution's ID alone. A script in `03-ublue` for one image, as VeraCrypt's for Bluefin, is masked by name.
- Silverblue reports `ID=fedora`, so supporting it would take the `dnf` scripts' gates checking for ostree too.

## Config and state

Config and state are split on every platform, as Parker decided: a tool's config goes in the platform's config folder and its state in its state folder, following the conventions of [`platformdirs`](https://platformdirs.readthedocs.io/en/latest/explanation.html) where possible.

| Platform | Config (`XDG_CONFIG_HOME`) | State (`XDG_STATE_HOME`) |
| --- | --- | --- |
| Linux | `~/.config` | `~/.local/state` |
| Windows | `%APPDATA%` | `%LOCALAPPDATA%` |
| macOS | `~/.config` | `~/Library/Application Support` |

- `platformdirs` calls the state folder `user_state_dir`, and the config folder `user_config_dir`, with `roaming=True` on Windows. On macOS its `user_config_dir` is the state folder here, unless `XDG_CONFIG_HOME` is set, which it honors. Config doesn't go in `~/Library/Preferences` either: Apple's File System Programming Guide says never to create files there yourself.
- Linux has this layout, and so does Windows' state folder: `XDG_STATE_HOME` is `%LOCALAPPDATA%` (`registry-user.reg`), and `~/.local/state` is a symlink to it (`00-nt/002-state-home`), so what hard-codes that path writes to the same place. Config on Windows, and both on macOS, are at each tool's own paths.
- chezmoi ignores `.local/state` on Windows: managing a file under it would turn the link back into a directory.

## Writes at run time

- A container made from a dotfiles image writes only to a few directories, each on a volume or a tmpfs (`docs/containers.md`, "Writes at run time"). They are `~/.local/state`, `~/.cache`, `/var/lib`, `/var/cache`, `/var/log`, `/tmp`, `/var/tmp`, `/run`, `/dev/shm`, and the copies of those under the Homebrew prefix. Everything else is read-only. Anything the image carries, a tool, a service or a dotfile, needs to write nowhere else as it runs.
- Every Linux host follows [Config and state](#config-and-state), not only the image. Where a tool writes elsewhere by default, move that write with the tool's own setting, as `known_hosts` is (`dot_ssh/config.tmpl`): history and other state into `$XDG_STATE_HOME`, caches into `$XDG_CACHE_HOME`, sockets and scratch files into `$XDG_RUNTIME_DIR` or `/tmp`. Never make another directory writable for it instead.
- A special case is a path a tool writes outside those directories, where no setting of the tool's own can move it: it becomes a symlink into one of them, on every Linux host, not only in containers. Each is an entry of `.chezmoidata/state-links.toml`, which `005-state-links` and `user-tmpfiles.d/state-links.conf` make from it, and which says why each is there (`docs/containers.md`, "Special cases"). Add a tool there rather than a symlink of its own. Agents' sockets are the one that isn't a table entry: on every Linux host `~/.ssh/agent` is a symlink to `/run/user/<uid>/ssh-agent`, a runtime directory, which `user-tmpfiles.d/ssh-agent.conf` makes and the system instance's `092-sshd-agent` names to sshd as `AgentSocketPath` where sshd is 10.6 or later.
- Each of those directories but `/var/lib` can be empty when a container starts. So what a tool writes into one is made again by the tool itself, a `user-tmpfiles.d` entry or a unit's `StateDirectory=`, and nothing the image needs at run time lives only there.
- `tools/boot-test.sh` holds every image build to it: its writable container's `podman diff` must show nothing outside them after a session's worth of use, and its read-only one mounts them empty. A tool that writes somewhere new goes into its `exercise`.

## Tool versions

- Every entry in `.chezmoidata/{cargo,go,pnpm,python}-tools.toml` names the release it takes, with the finding and the date it was checked beside it; each list's header gives the syntax. A tool whose project says it follows SemVer, and whose release history agrees, follows its current major (a 0.x tool, its minor). A project that says in its own words that its 0.x minors may break and its patches only fix is SemVer by another name and counts, as ruff and gopls do. Any other tool is pinned to one exact release, bumped by hand when a newer one is wanted; a security fix is handled case by case. There is no Renovate.
- A date-versioned tool stays on its newest release, and so do its kin, whatever their numbers look like: the CLI of an online service, which like any program that only makes outgoing connections is date-versioned in substance, and a tool that keeps pace with another platform's releases while keeping its support for older ones, as pymobiledevice3 and go-ios do with iOS.
- A source from git is pinned to a full commit SHA, with the branch and date it was taken from.

## Packaging

- Use an existing package when one is available. Package missing tools in a manager the platform already uses. For Homebrew, add a formula to `regulad/homebrew-tap`, or a cask for a prebuilt binary; on Linux, only for a bare tarball with no assets for a package manager. Never write a hookscript that installs straight from a binary distribution site such as SourceForge, a GitHub release or a GitHub Actions artifact unless the user asks for exactly that.
- No build scripting for a FOSS project goes into this repository, as Parker decided: nothing here clones one and compiles or packages it, as a fallback either. Where the package managers here lack a build, it comes from one that others publish, such as the unofficial builds OBS's wiki lists, or as a package definition where those live: a brew formula in `regulad/homebrew-tap`, or what plays that part elsewhere, as an AUR script does on Arch, which nothing here targets. Vencord is the exception, as Parker decided: it is built from source, as its userplugins are compiled into it.
- We don't mix our own builds with upstream builds, as Parker decided. `obs-vkcapture` is a case: neither Ubuntu nor Debian packages it and upstream releases no binaries, and building it ourselves to sit beside the OBS project's OBS is out. So Ubuntu has no native capture plugin or capture tools, and a game outside Flatpak can't be captured there. It is a known sore spot; don't propose a build for it.
- On Windows, an installer that writes a proper Add/Remove Programs entry belongs in WinGet, whether it's an MSI, an Inno Setup `.exe` or another kind. Verify that the entry reports the installed name and version. Commit the manifests to `regulad/winget-regulad`, list them in `packages.jsonc` and check that WinGet recognizes an existing installation. Reserve the `regulad/scoop-regulad` Scoop bucket for tools without such an installer, such as portable archives.
- Consider each new or corrected WinGet manifest for submission to [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs). Check existing packages and pull requests first. Track outstanding submissions in [winget-regulad#2](https://github.com/regulad/winget-regulad/issues/2).
- Parker's own Windows programs that ship WinGet manifests on their releases are listed by repository in `packages.jsonc`. For both release and locally maintained manifests, `00-nt/100-winget` adds the explicit source `regulad` and selects it with `source = "regulad"` in `.chezmoidata/winget-packages.toml`.
- Windows on ARM runs x64 OBS and x64 plugins, as Parker decided, because WinGet carries no ARM64 OBS. `.chezmoidata/winget-packages.toml` pins OBS and ChronoTV with `architecture = "x64"`.

## Language servers

- Every filetype handled regularly has a language server configured, filetypes that hold prose included. Prose is checked by LanguageTool, through the front end suited to its markup, such as LTeX+ (`ltex-ls-plus`) for Markdown, MDX and LaTeX.
- Each language server is configured in four places: the LLM harnesses (Claude Code and Codex), Vim through coc.nvim, Neovim, and VS Code.
- `docs/language-servers.md` says what each server is set up with, and where its settings come from.

## OBS plugins

What adding an OBS plugin takes, as Parker decided. [Packaging](#packaging), [Headless gates](#headless-gates) and [Writes at run time](#writes-at-run-time) apply too.

### Platforms

- A plugin MUST be declared in dotfiles rather than installed by hand, and SHOULD reach every headful platform: Windows, macOS, Linux with Flatpak and Linux without it.
- A plugin MAY be missing on some platforms or architectures, as when macOS or Linux without Flatpak lacks one that Linux with Flatpak has. This is an exception to [Linux feature parity](#linux-feature-parity).
- An agent SHOULD close a gap where a package definition or a mirror job is enough: a cask, a WinGet or Flatpak manifest, or a `regulad/jobs` job. It MUST NOT force in an upstream package that doesn't fit the platform's OBS, such as one that would remove it.
- Each gap, and why it's there, MUST be recorded in `docs/hookscripts.md` with that platform's plugins.
- On Linux without Flatpak, ChronoTV and Composite Blur go on x86-64 Ubuntu with the OBS project's OBS, and Shaderfilter on x86-64 Ubuntu and Fedora. Audio Monitor, Background Removal and DistroAV MUST NOT be installed there. LiveSplit One goes wherever OBS is the system's, ARM64 included.

### Sources

- **Windows:** WinGet, where upstream ships an installer that writes a proper Add/Remove Programs entry, as [Packaging](#packaging) describes. Where a plugin is wanted but has no such installer, an agent MUST open a dialogue with the user before adding it. A stale community manifest SHOULD be copied into `regulad/winget-regulad` and corrected.
- **macOS:** the project's own cask where it has one. Otherwise, a `regulad/tap` cask SHOULD run the project's package, which installs into `/Library`, and link the plugin into the user's plugins directory. That cask MUST say in a comment that it isn't to be submitted to `homebrew-cask`, because of where OBS loads plugins from. This route hasn't had much exercise, so don't take it as proven.
- **Linux with Flatpak:** Flathub's add-on to OBS, or where Flathub has none, one in `regulad/flatpak-regulad`. One of Parker's own plugins served from there SHOULD also get an issue on its repository about submitting it to Flathub.
- **Linux without Flatpak:** an upstream `.deb` or `.rpm` MUST go into a Nexus apt or yum repository that a `regulad/jobs` job fills. A `regulad/tap` cask makes sense only where upstream's build is a bare tarball, with no assets for a package manager. A cask MUST put the plugin where every OBS it's for loads it, as OBS 32 and 33 differ (`docs/hookscripts.md`, "Linux OBS plugins").

### Checks

- A runtime the plugin needs, as DistroAV needs NDI, MUST be installed with it, except where its Flatpak add-on brings its own.
- A package SHOULD be checked to contain the plugin, and OBS to load it: OBS's log names what it loaded. On Linux, OBS under `xvfb-run` in a container does this without a desktop.
- A report of plugin work SHOULD include a table of plugins by platform, with each package manager and package name, what wasn't checked, and any plugin installed on this machine that dotfiles doesn't declare.

## OBS sources

- A scene collection or a script MUST NOT use OBS's VLC Video Source, as Parker decided: it is inconsistently available. Flathub's OBS is built without it, and elsewhere it works only with a VLC that OBS can load.
- To loop audio or video files, use a Media Source on a list in FFmpeg's `ffconcat` format, as Parker decided, with `Loop` on and `safe=0` in `FFmpeg Options`. For a single file, `Loop` is enough.
- The list sits beside its files and names them relatively. Its first line is `ffconcat version 1.0`, then each file gets a `file` line and a `duration` line, in seconds. The files in one list MUST share their codecs and stream parameters.
- In OBS 33.0.3, a list without durations plays once and doesn't loop. So does a list of MP4 or M4A files with AAC audio, unless each `file` line is followed by `option ignore_editlist 1`, which also ignores any trim that a file's edit list makes. MPEG-TS files with AAC audio don't loop either: remux them to MKV with `ffmpeg -c copy`.

## OBS scripts

- [`docs/obs-scripts.md`](docs/obs-scripts.md) says where OBS's Python scripts live and how to write, license and apply one. Read it before adding or changing a script.

## Terminals in hookscripts

- A program that behaves differently when it has a terminal runs in a hookscript cut off from it, as Parker decided: a local apply and `wsl-update`'s have one, and CI's have none, so CI never runs the other path.
- On Linux and macOS it runs under `without_tty` (`.chezmoitemplates/without-tty.sh`), as `</dev/null` alone leaves `/dev/tty` open to it and its children. On Windows it gets no console on stdin: `<nul` in a batch script, `$null |` in PowerShell. A C program's `isatty` takes `nul` for a terminal, though pnpm doesn't, so such a program reads from `type nul |` instead.

These programs are known to change their behavior in ways that aren't obvious. The list isn't exhaustive: add to it as more is seen.

- **pnpm:** a global install or update asks to approve builds and agent skills, `dangerouslyAllowAllBuilds` or not (12.30.1).

## POSIX hookscripts

- A new `.chezmoiscripts/00-{macos,linux}` script opens with `{{ template "posix-preamble-brew.sh" . }}` if its job needs brew (or `$HOMEBREW_PREFIX`), else `{{ template "posix-preamble.sh" . }}`. Never hardcode `/opt/homebrew`: hookscripts use `$HOMEBREW_PREFIX`, static config templates use `{{ .homebrewPrefix }}`. Use `brew_trust` rather than `brew trust`. See `docs/hookscripts.md` and `docs/homebrew-older-macos.md`. Longer documentation goes in `docs/` (chezmoi-ignored), linked from README.md; keep README.md to the overview and install steps.
- A script in `system/` runs as root and opens with `{{ template "posix-preamble-system.sh" . }}`. It takes the user it acts for from `$TARGET_USER`, `$TARGET_HOME`, `$TARGET_UID` and `$TARGET_GID`, never from `$HOME`, `id` or `.chezmoi.username`, which are root's there (`docs/system-instance.md`).
- A script `tools/image-stages.tsv` names runs in a stage of the image build of its own, rendered beforehand, outside chezmoi (`docs/containers.md`, "The layered build"). No file an apply writes is there unless the table names it as a `home-file`. The image's final apply runs it again.
- A hookscript that upgrades, updates or refreshes on every run skips that when `DOTFILES_IMAGE_BUILD` is set: an image build installs what is missing and upgrades nothing (`docs/hookscripts.md`), and the gate's comment points there.

## PowerShell hookscripts

- `.ps1` hookscripts run under both Windows PowerShell 5.1 and pwsh 7, and which one chezmoi uses isn't reliable. Render one with `chezmoi cat <target>` to a temp file, then run it with both `powershell -File` and `pwsh -File`. Prefer `Get-CimInstance Win32_Service` to ServiceController-only properties such as `BinaryPathName`.

## Credentials

- Credentials come from Bitwarden through `chezmoi apply`, into each tool's own credential file or `~/.secrets/`, not global environment variables. A per-machine login (`vercel login`, `wrangler login`, MCP OAuth) is the fallback only where a service offers nothing else.

## Commits

- `.pre-commit-config.yaml`, at the root where pre-commit looks for it, holds one hook, regulad/pre-commit-hooks' `ai-usage-disclosure`, which checks at each commit that `README.md` keeps its LLM disclosure. A clone without the hooks in `.git/hooks` gets them from `pre-commit install` (`docs/git-hooks.md`).
- A commit that cannot change what CI checks (documentation, this file) starts its subject with `[no ci]`, which GitHub Actions skips: a push to `master` otherwise starts all three workflows, Docker's WSL packaging included.
- Push a batch in one `git push`. If a `[no ci]` commit would be the tip, put a code commit on top. Never split a push to steer CI: each push is another Bitwarden approval.
- Never hold a commit back to save a CI run. Every workflow's `concurrency` group has `cancel-in-progress` (`docker-publish-<ref>`, `macos-apply`, `windows-apply`), so a newer push cancels the runs still going and only its own finish: GitHub Actions does the consolidating.

## CI after a push

- CI is a regression test that runs asynchronously, not a gate: a task is done once its commits are pushed, and applied where the user wants them, not once its runs pass. The runs take from about 45 minutes (macOS) to well over an hour (Docker), so waiting on them would make every change that slow. Never hold a task open, end a turn, or put off the next step, such as `wsl-update`, to wait for one.
- After pushing, attach to every workflow run the push started in the background, and carry on: `gh run list --commit <sha>` finds them, and `gh run watch <id> --exit-status --compact --interval 60` follows each. Report each run to the user as it returns, not all of them at the end.
- `macos-apply`'s job has `continue-on-error`, as GitHub's macOS runners have been unreliable since November 2026, so a job that runs and fails leaves the run `success`. A job GitHub never gives a runner is canceled after about 15 minutes, with the annotation `The job was not acquired by Runner of type hosted even after multiple attempts`, and that fails the run anyway (47378507342, 2026-12-04). Read the job's own conclusion and annotations (`gh run view <id> --json jobs`), not the run's, and don't wait on a job that sits queued.
- `macos-apply` and `windows-apply` each have one `concurrency` group for every ref, where Docker's is per ref (`docker-publish-<ref>`), so a run on one ref cancels the one in progress on any other. A push to master canceled the runs dispatched on `system-instance` on 2026-12-05 (47483594730, 47483597076). Dispatch a branch's runs once those on master have finished, and dispatch them again if a push to master cancels them.
- Use `--interval 120` alongside other heavy `gh api` use, and stop a superseded run's watcher before attaching to the next one. The default 3 s watchers hit GitHub's 403 on 2026-10-20, 2026-10-27 and 2026-11-17; check `gh api rate_limit` before blaming a run.
- When one fails, read the failing job's log (`gh run view <id> --job <job-id> --log-failed`) and find the cause before saying anything about it. Then tell the user what failed and whether the change caused it or something outside it did: an upstream outage, a flaky network, a runner image. Compare the previous run of the same workflow before calling a failure either way. Propose the fix, and commit and push it only once the user agrees, then attach to the runs that push starts. A failure is a regression found after the fact: follow each one up as its run returns, alongside whatever work is going on then, until everything is green, or the user calls it. Do not re-run a job or push a fix on your own: each push starts the whole matrix again.
- Windows skips Linux- and macOS-only targets, so an apply there doesn't exercise them: before adding a source file, look for its `empty_`/`private_`/`modify_` siblings.

## Test hosts

- overture (Apple silicon, macOS 27) has been read-only since 2026-10-04, temp files included. Pull, apply or switch its source branch only when the user asks, and check `git branch --show-current` first.
- Script it with `ssh -o BatchMode=yes -o RemoteCommand=none -o RequestTTY=no overture '…'` (from Windows, `C:\Windows\System32\OpenSSH\ssh.exe`). Its zsh aborts on an unmatched glob, so wrap loops in `bash -c`. brew (`/opt/homebrew`) isn't on that PATH, and `brew uses` writes its API cache.

## Hookscript messages

- Every line a hookscript prints to the user carries one of four prefixes, on every platform (`echo ... >&2`, `echo ... 1>&2`, `Write-Host`): `debug:` for progress and idempotency chatter (installing X, already present, up to date, entering the script); `notice:` for a decision or a result the user should register (skipping something and why, wrote or deployed a file, the shell was changed, a follow-up they must do); `warning:` for something that is off but not fatal (a fallback taken, a service not up yet, a missing profile); `error:` right before a non-zero exit. There is no `note:`.

## Portability of shell code

- Everything under `.chezmoiscripts/00-{macos,linux}` (`system/`'s too), `.chezmoitemplates/*.sh` and the dotfiles sourced by shells runs on macOS `/bin/bash` 3.2 and BSD userland as far back as macOS 10.15, as well as GNU. Detect the platform with `uname -s` (`Darwin`/`Linux`), never `uname -o` (BSD only grew it in macOS 13; before that the substitution is empty and the test silently fails). `uname -o 2>/dev/null` is acceptable only for the Android check. No bash 4 features (`declare -A`, `${var,,}`, `mapfile`/`readarray` -- use a `while IFS= read -r` loop, `|&`), no `sed -i` without an argument, no `readlink -f`, `date -d`, `stat -c` or `sort -V` outside Linux-only branches.

## Shell snippets given to the user

- Never use `read -p "prompt" var`. Use a separate `read -rs var` line (see conversation history for the exact pattern) -- `-p` breaks in this user's interactive session.
- Never use `chezmoi apply --verbose` in commands given to the user to run themselves -- it's broken in interactive sessions. Plain `chezmoi apply` is fine.
