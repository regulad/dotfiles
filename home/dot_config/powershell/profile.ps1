# The PowerShell profile regulad/dotfiles manages. PowerShell reads it from
# here by itself on macOS and Linux, as its CurrentUserAllHosts profile. On
# Windows the profile lives under the Documents folder, wherever that has been
# moved to, so a one-line trampoline there loads this file, for PowerShell 7
# and Windows PowerShell 5.1 alike (.chezmoiscripts/00-nt/067-powershell-profile).
# So it keeps to what 5.1 can run. psmux's PowerShell panes source it too.
#
# Per-user environment that every program needs comes from registry-user.reg
# on Windows and .commonprofile elsewhere, not from here.

# Switch the persisted chezmoi choice, apply Claude's settings, VS Code's
# launcher and the launch environment, then refresh this shell.
# Keep this compatible with Windows PowerShell 5.1 as well as PowerShell 7.
# Drop the old name when an already-running shell reloads this profile.
Remove-Item Function:claudemode -ErrorAction SilentlyContinue
function claude-mode {
    [CmdletBinding(PositionalBinding = $false)]
    param(
        [Parameter(Mandatory = $true, Position = 0)]
        [ValidateSet('cli', 'sdk-cli')]
        [string] $Mode
    )

    $ErrorActionPreference = 'Stop'
    $Mode = $Mode.ToLowerInvariant()
    $UseSdk = $Mode -eq 'sdk-cli'
    # Send the template on stdin: PowerShell 5.1 strips its embedded quotes
    # when it is passed as a native command argument.
    $MachineJson = '{{ dict "home" .chezmoi.homeDir "os" .chezmoi.os "headless" .useHeadless "credentials" .populateCredentials | toJson }}' | & chezmoi execute-template
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the chezmoi configuration.' }
    $Machine = ($MachineJson -join "`n") | ConvertFrom-Json
    if ($UseSdk -and -not $Machine.credentials) {
        throw 'Enable Populate credentials with chezmoi init before using claude-mode sdk-cli.'
    }
    if ($UseSdk) {
        & bw sync
        if ($LASTEXITCODE -ne 0) { throw 'Bitwarden sync failed; Claude mode was not changed.' }
    }

    $Prompts = 'Headless={0},Populate credentials={1},Use Claude Code CLI as SDK={2}' -f (
        ([bool] $Machine.headless).ToString().ToLowerInvariant()), (
        ([bool] $Machine.credentials).ToString().ToLowerInvariant()), (
        $UseSdk.ToString().ToLowerInvariant())
    & chezmoi init --prompt --promptBool $Prompts
    if ($LASTEXITCODE -ne 0) { throw 'Could not save the Claude mode in chezmoi.' }

    # On Linux both are managed elsewhere than on macOS and Windows: ~/.claude
    # and ~/.config/Code are symlinks there (.chezmoidata/state-links.toml).
    $ClaudeDir = Join-Path $Machine.home $(if ($Machine.os -eq 'linux') { '.config/claude-code' } else { '.claude' })
    $ClaudeTarget = $ClaudeDir
    if (Test-Path -LiteralPath $ClaudeDir -PathType Container) {
        $ClaudeTarget = Join-Path $ClaudeDir 'settings.json'
    }
    # Even with credential population off, cli must remove a previously
    # installed API key. Override that gate for this one target only; the
    # disabled SDK option means its template never reads Bitwarden.
    $CredentialOverride = Join-Path ([IO.Path]::GetTempPath()) ('claude-mode-' + [guid]::NewGuid().ToString() + '.toml')
    try {
        # A file avoids native argument quote stripping in PowerShell 5.1.
        [IO.File]::WriteAllText($CredentialOverride, "populateCredentials = true`n")
        & chezmoi apply --override-data-file $CredentialOverride $ClaudeTarget
        if ($LASTEXITCODE -ne 0) { throw 'Claude settings apply failed; rerun claude-mode to finish switching.' }
    } finally {
        if (Test-Path -LiteralPath $CredentialOverride) {
            Remove-Item -LiteralPath $CredentialOverride -Force
        }
    }

    if ($Machine.os -eq 'windows') {
        $EnvironmentTarget = Join-Path $Machine.home '.chezmoiscripts/00-nt/001-user-registry.cmd'
    } else {
        $EnvironmentTarget = Join-Path $Machine.home '.commonprofile'
    }
    & chezmoi apply $EnvironmentTarget
    if ($LASTEXITCODE -ne 0) { throw 'Launch environment apply failed; rerun claude-mode to finish switching.' }

    # Install/build before VS Code sees the wrapper path. Windows cannot
    # spawn a .cmd/.ps1 directly here; the extension uses shell:false.
    if ($UseSdk -and -not $Machine.headless) {
        if ($Machine.os -eq 'windows') {
            & chezmoi apply (Join-Path $Machine.home '.local/share/claude-code-wrapper')
            if ($LASTEXITCODE -ne 0) { throw 'Wrapper source apply failed; rerun claude-mode.' }
            & chezmoi apply (Join-Path $Machine.home '.chezmoiscripts/00-nt/805-claude-code-wrapper.ps1')
            if ($LASTEXITCODE -ne 0) { throw 'Wrapper build failed; rerun claude-mode.' }
        } else {
            $BinDirectory = Join-Path $Machine.home '.local/bin'
            $WrapperTarget = Join-Path $BinDirectory 'claude-code-wrapper'
            if (-not (Test-Path -LiteralPath $BinDirectory -PathType Container)) { $WrapperTarget = $BinDirectory }
            & chezmoi apply $WrapperTarget
            if ($LASTEXITCODE -ne 0) { throw 'Wrapper apply failed; rerun claude-mode.' }
        }
    }
    $CodeDirectory = Join-Path $Machine.home $(if ($Machine.os -eq 'linux') { '.local/state/Code/User' } else { '.config/Code/User' })
    $CodeTarget = $CodeDirectory
    if (Test-Path -LiteralPath $CodeDirectory -PathType Container) {
        $CodeTarget = Join-Path $CodeDirectory 'settings.json'
    }
    & chezmoi apply $CodeTarget
    if ($LASTEXITCODE -ne 0) { throw 'VS Code settings apply failed; rerun claude-mode.' }

    if ($UseSdk) {
        $env:CLAUDE_CODE_ENTRYPOINT = 'sdk-cli'
    } else {
        Remove-Item Env:CLAUDE_CODE_ENTRYPOINT -ErrorAction SilentlyContinue
    }
    Write-Host "notice: Claude mode is $Mode; restart Claude Code and reload the VS Code window to use it."
}

# VISUAL, for chezmoi and others: the first of nvim and vim on PATH, as
# .commonprofile sets it for POSIX shells and autorun.cmd for cmd.
foreach ($Editor in 'nvim', 'vim') {
    $Found = Get-Command $Editor -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($Found) {
        $env:VISUAL = $Found.Source
        break
    }
}

# A psmux pane offers cmd, the interactive shell otherwise used on Windows
# (autorun.cmd): psmux's panes run PowerShell only so that Claude Code's
# agent-team teammates start (dot_psmux.conf). psmux starts a pane it opens
# for you with -NoExit, and loads this profile in it; automation (a teammate's
# launch line, its placeholder) runs with -Command alone and must never wait on
# a question, and a pwsh started by hand has no -NoExit either. psmux's TMUX is
# /tmp/psmux-<pid>/... The answer defaults to cmd. cmd runs as this
# PowerShell's child, and its exit closes the pane, as exec would: through
# [Environment]::Exit, since -NoExit keeps PowerShell running past `exit`, and
# in a finally block, since a Ctrl+C pressed in cmd stops this PowerShell's
# script once cmd exits (cmd itself keeps running through it).
if ($env:TMUX -like '*/psmux-*' -and @([Environment]::GetCommandLineArgs()) -contains '-NoExit') {
    $Esc = [char]27
    # The default, y, in bold: SGR 1 turns bold on, and SGR 22 turns only that
    # off again, where SGR 0 would reset every attribute.
    Write-Host -NoNewline "Switch to cmd? [$Esc[1my$Esc[22m/n] "
    do {
        $Choice = switch ([Console]::ReadKey($true).Key) {
            'Enter' { 'y' }
            'Y' { 'y' }
            'N' { 'n' }
            default { $null }
        }
    } until ($Choice)
    Write-Host $Choice
    Remove-Variable Esc
    if ($Choice -eq 'y') {
        try {
            & $env:ComSpec
        } finally {
            [Environment]::Exit([int]$LASTEXITCODE)
        }
    }
    Remove-Variable Choice
}
