# Puts ~/.local/bin on the user PATH, as macOS's and Linux's shells have it
# (.commonprofile), so the scripts dotfiles keeps there run by name here too.
# The one that needs it is exec.ps1, the `exec` for psmux's PowerShell panes
# that Claude Code's agent-team teammates start through (dot_psmux.conf); the
# others, such as wsl-update.ps1, become runnable by name as a side effect.
# cmd doesn't run a .ps1 by name (.PS1 isn't in PATHEXT), and Git Bash's exec
# is a builtin, so neither is affected.
#
# As 224-gpgme-path: [Environment]::SetEnvironmentVariable, which broadcasts
# WM_SETTINGCHANGE so Explorer passes the new PATH to what it starts next; a
# running process keeps the PATH it started with, psmux's server included.
# User scope, so no elevation. run_after_ on every apply, so it puts the entry
# back if something takes it out. 066: after 065-tool-homes, the other per-user
# directory setup.
$LocalBin = Join-Path $HOME '.local\bin'

$CurrentPath = [Environment]::GetEnvironmentVariable('Path', 'User')
$Entries = @()
if ($CurrentPath) { $Entries = $CurrentPath -split ';' | Where-Object { $_ -ne '' } }

if ($Entries | Where-Object { $_.TrimEnd('\') -ieq $LocalBin }) {
    Write-Host 'debug: ~\.local\bin already on the user PATH'
    exit 0
}

[Environment]::SetEnvironmentVariable('Path', (($Entries + $LocalBin) -join ';'), 'User')
Write-Host "notice: added $LocalBin to the user PATH; programs started from now on see it, psmux's server after a restart"
