# The PowerShell profile regulad/dotfiles manages. PowerShell reads it from
# here by itself on macOS and Linux, as its CurrentUserAllHosts profile. On
# Windows the profile lives under the Documents folder, wherever that has been
# moved to, so a one-line trampoline there loads this file, for PowerShell 7
# and Windows PowerShell 5.1 alike (.chezmoiscripts/00-nt/067-powershell-profile).
# So it keeps to what 5.1 can run. psmux's PowerShell panes source it too.
#
# Per-user environment that every program needs comes from registry-user.reg
# on Windows and .commonprofile elsewhere, not from here.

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
