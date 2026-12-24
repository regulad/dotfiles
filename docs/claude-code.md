# Claude Code API-key mode

[Claude Desktop](#claude-desktop), at the end, is the desktop app, which is set up separately.

`claudeCodeUseCliAsSdk` is a per-machine chezmoi data option, defaulting to
false. `chezmoi init` asks **Use Claude Code CLI as SDK** once and remembers
the answer, like **Headless** and **Populate credentials**.

With this option and `populateCredentials` enabled, the managed
`~/.claude/settings.json` sets `env.ANTHROPIC_API_KEY` from the `dotfiles`
custom field on the Bitwarden item named `platform.claude.com`. The launch
environment sets `CLAUDE_CODE_ENTRYPOINT=sdk-cli`: `.commonprofile` on POSIX,
the per-user registry on Windows. The key belongs only to Claude's
settings, never a global shell profile or the repository. Apply requires an
unlocked vault, or an interactive Bitwarden unlock through chezmoi.

The managed PowerShell profile provides `claude-mode` with one argument:

```powershell
claude-mode sdk-cli
claude-mode cli
```

It preserves the machine's Headless and Populate credentials choices,
updates `claudeCodeUseCliAsSdk` with `chezmoi init`, applies Claude's settings,
the launch environment and VS Code's wrapper configuration, and updates the
current shell's entrypoint. SDK mode deploys the wrapper before configuring
VS Code to use it; on Windows this builds a small native executable with Go.
Headless machines skip the wrapper build and do not configure VS Code to use it.
SDK mode requires Populate credentials to be on and syncs Bitwarden first;
the scoped settings apply can prompt to unlock the vault. CLI mode removes
the managed API key even when credential population is off. Running Claude
sessions keep their old mode until restarted; run **Developer: Reload Window**
in VS Code after switching. The command stops on a failed
sync, init or apply; rerun it if an apply failed after the choice was saved.

The equivalent manual Windows steps, when the managed parent directories
already exist, are:

```powershell
chezmoi init --prompt --promptBool "Populate credentials=true,Use Claude Code CLI as SDK=true"
chezmoi apply "$env:USERPROFILE\.claude\settings.json"
chezmoi apply "$env:USERPROFILE\.chezmoiscripts\00-nt\001-user-registry.cmd"
chezmoi apply "$env:USERPROFILE\.local\share\claude-code-wrapper"
chezmoi apply "$env:USERPROFILE\.chezmoiscripts\00-nt\805-claude-code-wrapper.ps1"
chezmoi apply "$env:USERPROFILE\.config\Code\User\settings.json"
# The registry import cannot change this already-running PowerShell.
$env:CLAUDE_CODE_ENTRYPOINT = [Environment]::GetEnvironmentVariable('CLAUDE_CODE_ENTRYPOINT', 'User')
```

On Linux, apply `~/.config/claude-code/settings.json`, which
`~/.claude/settings.json` is a symlink to there, and
`~/.local/state/Code/User/settings.json`, where `~/.config/Code` is one to
`~/.local/state/Code` ([containers.md](containers.md#special-cases)). The
macOS paths are `~/.claude/settings.json` and
`~/.config/Code/User/settings.json`. Both systems also need `~/.commonprofile`
and `~/.local/bin/claude-code-wrapper`, and then a fresh login shell. On
Windows, apply `~/.claude/settings.json`; future processes need an updated
parent environment, so sign out and back in if a restarted terminal still
inherits the old value. If the directory does not exist yet, apply it
instead (`~/.config/claude-code` on Linux, `~/.claude` elsewhere), so chezmoi
creates the parent. `--prompt` asks the other init questions again; retain
the machine's existing Headless choice. Restart Claude Code after applying,
and accept use of the custom API key if prompted.

To disable, run the same init command with
`Use Claude Code CLI as SDK=false`, then the same scoped apply. The settings
merge removes the managed API key and any settings-level entrypoint override,
while the registry import removes the launch label and `.commonprofile`
unsets an inherited `sdk-cli` label. Unrelated environment settings and
accumulated command approvals survive. Keep credential population on
for this apply: `.chezmoiignore.tmpl` skips Claude's settings entirely when
credentials are off. Refresh the current shell's environment as above too.

This is API-key authentication plus an entrypoint label, not an emulation
of `claude -p`. A local capture on Claude Code 2.1.332 verified that an
inherited entrypoint override changes the User-Agent and `cc_entrypoint` in
the request body's system attribution. Setting it in Claude's `env` settings
instead was also tested: the API key takes effect, but the entrypoint is
overwritten with `cli`. Interactive prompt text, tools and feature headers
still differ. The usage index was reported to continue
showing CLI; this option makes no guarantee about backend classification,
subscription limits or billing behavior.

## VS Code extension

The extension has a `claudeCode.environmentVariables` setting in VS Code's
user settings, an array of objects with `name` and `value` fields. It is a
machine-scoped setting, not a workspace setting or the integrated terminal's
environment. See [Anthropic's extension settings reference](https://code.claude.com/docs/en/vs-code-settings).

In the installed extension 2.1.340, `extension.js`'s `Fr` launch-environment
function copies the parent environment, applies `environmentVariables`, and
then unconditionally sets `CLAUDE_CODE_ENTRYPOINT` to `claude-vscode`.
Consequently neither the Windows user variable nor this extension setting
can change that label, even after restarting VS Code.

SDK mode sets `claudeCode.claudeProcessWrapper` to dotfiles' launcher, which
sets the entrypoint after the extension constructs the environment, before
executing the bundled Claude binary supplied as its first argument. It does
not replace that binary, fetch credentials, change the working directory,
or rewrite prompts or protocol messages. CLI mode removes the wrapper
setting, restoring the extension's normal `claude-vscode` launch label.

On macOS/Linux, the launcher uses `exec` to preserve the process's streams,
exit status and signal handling. On Windows, the extension spawns without
a shell, so a batch or PowerShell script would not work. The
`805-claude-code-wrapper` hook builds `launcher_windows.go` into a native
executable with the installed Go toolchain and no external dependencies.
Its filename includes the source hash, so upgrades never overwrite an
executable held open by a running chat. The launcher starts Claude suspended,
assigns it to a kill-on-close Windows job, and then resumes it: terminating
the wrapper terminates its child tree too. Stdin/stdout/stderr are inherited
without decoding, and Claude's exit code is returned unchanged.

The extension treats any configured wrapper as a custom execution
environment. In 2.1.340 this disables some extension features, including its
terminal-history tool and deleting sessions from its session list. The
wrapper changes request labels, but backend usage classification remains
unverified. Existing sessions need a VS Code window reload after a switch.

A local capture of the extension's bundled Claude 2.1.340 confirmed the
wrapper changes `User-Agent` from `(external, claude-vscode)` to
`(external, sdk-cli)` and the system attribution from
`cc_entrypoint=claude-vscode` to `cc_entrypoint=sdk-cli`. This used an isolated
configuration, a dummy key and a localhost server; it made no billed request.
`tools/test-claude-code-wrapper.py` checks argument and environment forwarding,
binary streams, exit codes, and Windows child-tree cleanup. The POSIX launcher
was exercised under Git Bash; native macOS/Linux execution was not tested here.

## Claude Desktop

Every desktop gets the app, from whichever source covers its system. On Linux,
`.chezmoitemplates/claude-desktop-host` says which hosts those are: not headless
ones, not WSL, whose Windows host has it, and not ARM64 Fedora, Bluefin or
Bazzite.

| Host | From |
|---|---|
| Windows | winget's `Anthropic.Claude` (`00-nt/100-winget`) |
| macOS | the `claude` cask (`00-macos/040-macos-casks`) |
| Ubuntu | Anthropic's apt repository (the system instance's `00-linux/021-apt-packages`, `.chezmoidata/apt-sources.toml`) |
| Fedora, Bluefin and Bazzite, x86_64 | ublue's `claude-desktop-linux` cask (`00-linux/050-linux-casks`) |

Anthropic ships the Linux app as a beta, for
[Debian and Ubuntu only](https://code.claude.com/docs/en/desktop-linux). The
cask is Anthropic's own `.deb`, unpacked by Homebrew, from
`ublue-os/experimental-tap`, whose packages may change or go without notice, so
a failed install only warns. Parker chose it over a community RPM and over a
cask of our own. `apt` upgrades the package at each apply; brew upgrades the cask
with its others, on Bluefin and Bazzite by the image's own schedule.

- **State:** `~/.config/Claude` is a [state link](containers.md#the-state-links),
  and dotfiles merges `claude_desktop_config.json` in at its target. `~/Claude`,
  where the app keeps artifacts, scheduled tasks' results and project files for a
  person to browse
  ([data storage](https://claude.com/docs/third-party/claude-desktop/data-storage)),
  stays in the home.
- **Sign-in** comes back by a `claude://` link. The `.deb` package claims it in the
  system's desktop database; the cask's block indexes
  `~/.local/share/applications` for it. The app also registers itself in
  `~/.config/mimeapps.list`, and in a read-only home does without.
- **The sign-in is kept in the desktop's keyring,** and the app says so where
  it can't reach one.
- **Cowork** runs its tasks in a QEMU/KVM virtual machine.
  `026-claude-cowork` loads `vhost_vsock` at boot, and on Ubuntu adds the user
  to `kvm`; Fedora opens `/dev/kvm` and `/dev/vhost-vsock` to
  everyone. `apt` installs QEMU as the package's recommends, Bluefin's `-dx`
  images carry it, Bazzite takes it layered, and package-mode Fedora's is in
  `.chezmoidata/fedora-packages.toml`.
- **It refuses to start** with a debugging or network-override switch on its
  command line, such as `--remote-debugging-port`.
