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
