# Points PowerShell's own profile on Windows at the one dotfiles manages,
# ~/.config/powershell/profile.ps1 (dot_config/powershell), which PowerShell
# reads from there by itself on macOS and Linux. On Windows the profile is
# <Documents>\PowerShell\profile.ps1 for PowerShell 7 and
# <Documents>\WindowsPowerShell\profile.ps1 for Windows PowerShell 5.1 (each
# one's CurrentUserAllHosts), and Documents goes wherever the known folder has
# been moved: Nextcloud\Documents on regulad's machine. No template can see
# that, so this writes a trampoline there, a few lines that load the managed
# profile.
#
# Each profile file is made the trampoline whole: written over, never appended
# to. One that is missing or empty is written; one that holds an earlier
# version of the trampoline (its first line marks it) is rewritten; one that
# holds anything else, a profile of its own, stops the apply with an error
# rather than being lost. The other profile files (Microsoft.PowerShell_profile.ps1
# and the like) are left alone.
#
# run_after_ on every apply, unelevated: the files are the user's, and an edit
# made to one is caught at the next apply. 067: after 066-local-bin-path.
$Marker = '# regulad/dotfiles: PowerShell profile trampoline.'
$Trampoline = @'
# regulad/dotfiles: PowerShell profile trampoline. It loads the profile
# dotfiles manages, ~/.config/powershell/profile.ps1; the hookscript
# 00-nt/067-powershell-profile rewrites this file whole on every apply.
$DotfilesProfile = Join-Path $HOME '.config\powershell\profile.ps1'
if (Test-Path -LiteralPath $DotfilesProfile) { . $DotfilesProfile }
Remove-Variable DotfilesProfile
'@

function ConvertTo-Comparable([string]$Text) { ($Text -replace "`r`n", "`n").TrimEnd() }
$Wanted = ConvertTo-Comparable $Trampoline
$Utf8NoBom = New-Object System.Text.UTF8Encoding $false

$Documents = [Environment]::GetFolderPath('MyDocuments')
if (-not $Documents) {
    Write-Host 'error: Windows reports no Documents folder, so there is nowhere to write the PowerShell profile trampoline'
    exit 1
}

$Failed = $false
foreach ($Target in @(
        (Join-Path $Documents 'PowerShell\profile.ps1'),
        (Join-Path $Documents 'WindowsPowerShell\profile.ps1'))) {
    if (Test-Path -LiteralPath $Target) {
        $Current = ConvertTo-Comparable ([IO.File]::ReadAllText($Target))
        if ($Current -ceq $Wanted) {
            Write-Host "debug: $Target is the trampoline already"
            continue
        }
        if ($Current -ne '' -and -not $Current.StartsWith($Marker)) {
            Write-Host "warning: $Target holds a profile of its own: move what it does into ~/.config/powershell/profile.ps1 (dot_config/powershell), empty the file, and apply again"
            $Failed = $true
            continue
        }
    } else {
        New-Item -ItemType Directory -Force -Path (Split-Path $Target) | Out-Null
    }
    [IO.File]::WriteAllText($Target, (($Wanted -split "`n") -join "`r`n") + "`r`n", $Utf8NoBom)
    Write-Host "notice: wrote the PowerShell profile trampoline to $Target"
}

if ($Failed) {
    Write-Host 'error: a PowerShell profile holds something other than the trampoline; left as it is'
    exit 1
}
