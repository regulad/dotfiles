# ~/.local/state is a symlink to %LOCALAPPDATA%, as Parker decided.
# registry-user.reg sets XDG_STATE_HOME to %LOCALAPPDATA%, and this gives what
# hard-codes ~/.local/state the same directory. Developer Mode
# (registry-system.reg) lets mklink make the link unelevated.
#
# What a real ~/.local/state holds moves over first, by rename, merging folders
# that exist on both sides and overwriting nothing. It is all or nothing: a file
# held open, or a name taken, moves everything back, so that no hard-coded path
# is left pointing at nothing, and the next apply tries again.
$ErrorActionPreference = 'Stop'

$Link = Join-Path $env:USERPROFILE '.local\state'
$Target = $env:LOCALAPPDATA

# ssh's known_hosts goes here (dot_ssh/config.tmpl), and ssh doesn't make the
# directory. chezmoi ignores .local/state on Windows, so it is made here.
New-Item -ItemType Directory -Force -Path (Join-Path $Target 'ssh') | Out-Null

$Item = Get-Item -LiteralPath $Link -Force -ErrorAction SilentlyContinue
if ($Item -and $Item.LinkType) {
    $Current = [string]@($Item.Target)[0]
    if ($Current.TrimEnd('\') -ieq $Target.TrimEnd('\')) {
        Write-Host "debug: $Link already links to $Target"
    }
    else {
        Write-Host "warning: $Link links to $Current, not $Target; leaving it"
    }
    exit 0
}

$Moved = New-Object System.Collections.Generic.List[object]
$Removed = New-Object System.Collections.Generic.List[string]

# A rename, never Move-Item, which falls back to copying and deleting a
# directory it can't rename, and so can leave it half moved.
function Move-Entry([string]$From, [string]$To) {
    if ([IO.Directory]::Exists($From)) { [IO.Directory]::Move($From, $To) }
    else { [IO.File]::Move($From, $To) }
}

function Move-Folder([string]$From, [string]$To) {
    foreach ($Child in @(Get-ChildItem -LiteralPath $From -Force)) {
        $Dest = Join-Path $To $Child.Name
        if (-not (Test-Path -LiteralPath $Dest)) {
            Move-Entry $Child.FullName $Dest
            $Moved.Add([pscustomobject]@{ From = $Child.FullName; To = $Dest })
        }
        elseif ($Child.PSIsContainer -and -not $Child.LinkType -and (Test-Path -LiteralPath $Dest -PathType Container)) {
            Move-Folder $Child.FullName $Dest
        }
        else { throw "$Dest already exists" }
    }
    # Not recursive: this fails on anything written here meanwhile.
    [IO.Directory]::Delete($From)
    $Removed.Add($From)
}

try {
    if ($Item) { Move-Folder $Link $Target }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Link) | Out-Null
    # mklink rather than New-Item, as in 070-repositories-dotfiles.
    cmd /d /c mklink /D "$Link" "$Target" | Out-Null
    if ($LASTEXITCODE) { throw "mklink failed (exit $LASTEXITCODE)" }
}
catch {
    $Reason = $_.Exception.Message
    foreach ($Dir in $Removed) { New-Item -ItemType Directory -Force -Path $Dir | Out-Null }
    for ($i = $Moved.Count - 1; $i -ge 0; $i--) { Move-Entry $Moved[$i].To $Moved[$i].From }
    Write-Host "warning: $Link is not yet a link to ${Target}: $Reason Stop what writes there, then apply again."
    exit 0
}
Write-Host "notice: $Link is now a link to $Target"
