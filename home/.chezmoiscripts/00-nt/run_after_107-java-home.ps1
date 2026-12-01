# Keeps the newest Temurin JDK installed -- Temurin 25, from 100-winget -- as
# the machine's Java: the machine-wide JAVA_HOME, the Temurin on PATH, and the
# .jar association, with no per-user JAVA_HOME shadowing it.
#
# Each Temurin MSI has a feature apiece for those three (FeatureJavaHome,
# FeatureEnvironment, FeatureJarFileRunWith). 100-winget installs Temurin 25
# with all of them and the older LTS JDKs without ($InstallerOverrides). An
# older Temurin installed with them anyway -- by an earlier version of this
# repo, or by hand -- has them removed here, so it no longer moves JAVA_HOME,
# the .jar association, or itself up PATH, whenever it is upgraded.
#
# Removing a Temurin, or just its JAVA_HOME feature, deletes JAVA_HOME,
# whatever it names by then: the MSI's Environment row is =-*JAVA_HOME. The
# .jar association goes the same way. So after that, and whenever JAVA_HOME
# does not name the newest Temurin's directory, the newest Temurin is
# repaired (msiexec /fomus, Windows Installer's default repair mode), which
# writes its JAVA_HOME, PATH entry, .jar association and JavaSoft keys again.
#
# Not SOFTWARE\JavaSoft\JDK's CurrentVersion, the JDK that programs reading
# the JavaSoft keys take for the current one. Each Temurin writes it only if
# it is absent or names an older major at install time (the MSI's
# SetOracleJavaSoftKeysCurrentVersion condition), and a repair does not
# reconsider that. So an older Temurin installed after a while without one
# keeps it: on 2026-11-30 Temurin 11 and then 17 did here, after Oracle's
# Java 8 came off. It is set to the newest Temurin's major here, whenever that
# major has its JavaSoft key.
#
# Each major keeps one build, its newest. A Temurin respin (25.0.5+8, then
# 25.0.5.1+2) installs beside the build it replaces instead of over it, so
# winget's upgrade leaves the old build installed; on 2026-11-30 a 21 and a 25
# had stayed behind here. The superseded build is uninstalled. That deletes
# JAVA_HOME, as above, and can take its major's JavaSoft key with it
# (JDK\<major>, which the kept build writes too), so the kept build of that
# major is repaired as well. Empty folders under Eclipse Adoptium that no
# installed Temurin owns, which upgrades leave behind, are removed, and so
# are JavaSoft version keys whose JavaHome no longer exists: 25.0.5+8's
# uninstall left its JDK\25.0.5.8 behind, which a program listing the keys
# would take for an installed JDK. A build whose files were in use goes at
# the next restart, and its emptied folder at the apply after.
#
# A user-scope JAVA_HOME shadows the machine one. A JDK 8 installed by hand
# once left one here, and with it ltex-cli-plus and anything else that goes
# by JAVA_HOME ran on Java 8. It is deleted, unelevated, whenever there is one.
#
# run_after_: registry reads only, unelevated, on every apply, and one sudo
# when something is off. 107: after 100-winget, which installs the Temurins.
# sudo is inline (registry-system.reg), so it waits for the elevated half and
# returns its exit code.

$UserValue = [Environment]::GetEnvironmentVariable('JAVA_HOME', 'User')
if ($UserValue) {
    # SetEnvironmentVariable broadcasts the change, as setx does.
    [Environment]::SetEnvironmentVariable('JAVA_HOME', $null, 'User')
    Write-Host "notice: deleted the per-user JAVA_HOME ($UserValue), which shadowed the machine-wide one"
}

# Every Temurin JDK in Programs and Features, newest first by its four-part
# version.
$Uninstall = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'
function Get-Temurins {
    Get-ChildItem -LiteralPath $Uninstall -ErrorAction SilentlyContinue |
        ForEach-Object { Get-ItemProperty -LiteralPath $_.PSPath } |
        Where-Object { $_.DisplayName -like 'Eclipse Temurin JDK with Hotspot *' -and $_.InstallLocation -and ($_.DisplayVersion -as [version]) } |
        Sort-Object -Descending { [version]$_.DisplayVersion }
}
function Get-Major($Temurin) { ([version]$Temurin.DisplayVersion).Major }
# Of a newest-first list, every build that is not the newest of its major.
function Get-Superseded($All) {
    $Seen = @{}
    foreach ($T in $All) {
        $M = Get-Major $T
        if ($Seen.ContainsKey($M)) { $T } else { $Seen[$M] = $true }
    }
}

$Temurins = @(Get-Temurins)
if ($Temurins.Count -eq 0) {
    Write-Host 'debug: no Temurin JDK is installed, so the machine JAVA_HOME is left as it is'
    exit 0
}
$Superseded = @(Get-Superseded $Temurins)
$Kept = @($Temurins | Where-Object { $_.PSChildName -notin $Superseded.PSChildName })
$Newest = $Kept[0]
# The installer writes both with a trailing backslash; -eq ignores case.
$Want = $Newest.InstallLocation.TrimEnd('\')
$Root = Split-Path -Parent $Want
# The older kept builds whose major has a superseded build to uninstall.
$SupersededMajors = @($Superseded | ForEach-Object { Get-Major $_ })
$Rekey = @($Kept | Select-Object -Skip 1 | Where-Object { (Get-Major $_) -in $SupersededMajors })

# Folders under Eclipse Adoptium that none of $Owned is, and that hold no file.
function Get-Leftover($Owned) {
    foreach ($Dir in Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue) {
        if ($Dir.FullName.TrimEnd('\') -in $Owned) { continue }
        if (Get-ChildItem -LiteralPath $Dir.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Select-Object -First 1) { continue }
        $Dir.FullName
    }
}
$Leftover = @(Get-Leftover @($Temurins | ForEach-Object { $_.InstallLocation.TrimEnd('\') }))

# JavaSoft version keys, JDK 9 and later's and 8's, whose JavaHome is gone.
function Get-Orphan {
    foreach ($Parent in 'HKLM:\SOFTWARE\JavaSoft\JDK', 'HKLM:\SOFTWARE\JavaSoft\Java Development Kit') {
        foreach ($Key in Get-ChildItem -LiteralPath $Parent -ErrorAction SilentlyContinue) {
            $JavaHome = (Get-ItemProperty -LiteralPath $Key.PSPath -ErrorAction SilentlyContinue).JavaHome
            if ($JavaHome -and -not (Test-Path -LiteralPath $JavaHome)) { "$($Key.Name)|$JavaHome" }
        }
    }
}
$Orphans = @(Get-Orphan)

$Installer = New-Object -ComObject WindowsInstaller.Installer
# The features of $Older that only the newest should have, installed locally
# (msiInstallStateLocal, 3), as "<product code>|<feature,...>". A feature a
# product lacks throws, and counts as absent.
function Get-Extra($Older) {
    foreach ($T in $Older) {
        $Local = @(foreach ($Feature in 'FeatureJavaHome', 'FeatureEnvironment', 'FeatureJarFileRunWith') {
                $State = try { [System.__ComObject].InvokeMember('FeatureState', [Reflection.BindingFlags]::GetProperty, $null, $Installer, @($T.PSChildName, $Feature)) } catch { -1 }
                if ($State -eq 3) { $Feature }
            })
        if ($Local.Count) { "$($T.PSChildName)|$($Local -join ',')" }
    }
}
function Test-MachineValue {
    ([string][Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine')).TrimEnd('\') -eq $Want
}
# JDK 9 and later register under SOFTWARE\JavaSoft\JDK\<major>.
$JavaSoft = 'HKLM:\SOFTWARE\JavaSoft\JDK'
$Major = [string](Get-Major $Newest)
function Test-CurrentVersion {
    -not (Test-Path -LiteralPath (Join-Path $JavaSoft $Major)) -or
        (Get-ItemProperty -LiteralPath $JavaSoft -ErrorAction SilentlyContinue).CurrentVersion -eq $Major
}

$Extra = @(Get-Extra ($Kept | Select-Object -Skip 1))
$Repair = $Superseded.Count -gt 0 -or $Extra.Count -gt 0 -or -not (Test-MachineValue)
$SetCurrent = -not (Test-CurrentVersion)
if (-not $Repair -and -not $SetCurrent -and $Leftover.Count -eq 0 -and $Orphans.Count -eq 0) {
    Write-Host "debug: the machine JAVA_HOME is $Want, the JavaSoft CurrentVersion is $Major, each major has one Temurin build, no older one has a JAVA_HOME, PATH or .jar feature, no JavaSoft key names a missing JavaHome, and no empty folder is left in $Root"
    exit 0
}
foreach ($T in $Superseded) {
    $By = $Kept | Where-Object { (Get-Major $_) -eq (Get-Major $T) }
    Write-Host "notice: uninstalling $($T.DisplayName), superseded by $($By.DisplayName)"
}
foreach ($Line in $Extra) {
    $Code, $Features = $Line -split '\|'
    $Name = ($Temurins | Where-Object PSChildName -eq $Code).DisplayName
    Write-Host "notice: removing $Features from $Name, which only $($Newest.DisplayName) should have"
}
foreach ($T in $Rekey) {
    Write-Host "notice: repairing $($T.DisplayName) afterwards, for the JavaSoft key its superseded build can take with it"
}
if ($Repair) {
    Write-Host "notice: repairing $($Newest.DisplayName), so JAVA_HOME (now '$([Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine'))') and the .jar association are its"
}
if ($SetCurrent) {
    Write-Host "notice: setting the JavaSoft CurrentVersion to $Major (now '$((Get-ItemProperty -LiteralPath $JavaSoft -ErrorAction SilentlyContinue).CurrentVersion)')"
}
foreach ($Dir in $Leftover) {
    Write-Host "notice: removing $Dir, an empty folder no installed Temurin owns"
}
foreach ($Line in $Orphans) {
    $Name, $JavaHome = $Line -split '\|'
    Write-Host "notice: deleting $Name, whose JavaHome $JavaHome no longer exists"
}

# The elevated half: one script handed to sudo as -EncodedCommand, so one UAC
# prompt, exiting with how many steps failed. Uninstalls first, since each
# deletes JAVA_HOME; the repairs then write it and the JavaSoft keys again;
# then the keys whose JavaHome is gone, and the folders last, once the
# uninstalls have emptied theirs. Its effect is read back unelevated below.
$Body = @'
$Failed = 0
foreach ($Code in $Superseded) {
    $Msi = Start-Process -FilePath msiexec.exe -ArgumentList '/x', $Code, '/qn', '/norestart' -Wait -PassThru
    if ($Msi.ExitCode -notin 0, 3010) { $Failed++ }
}
foreach ($Line in $Extra) {
    $Code, $Features = $Line -split '\|'
    $Msi = Start-Process -FilePath msiexec.exe -ArgumentList '/i', $Code, "REMOVE=$Features", '/qn', '/norestart' -Wait -PassThru
    if ($Msi.ExitCode -notin 0, 3010) { $Failed++ }
}
foreach ($Code in $Rekey) {
    $Msi = Start-Process -FilePath msiexec.exe -ArgumentList '/fomus', $Code, '/qn', '/norestart' -Wait -PassThru
    if ($Msi.ExitCode -notin 0, 3010) { $Failed++ }
}
if ($Repair) {
    $Msi = Start-Process -FilePath msiexec.exe -ArgumentList '/fomus', $Newest, '/qn', '/norestart' -Wait -PassThru
    if ($Msi.ExitCode -notin 0, 3010) { $Failed++ }
}
if (Test-Path -LiteralPath (Join-Path $JavaSoft $Major)) {
    try { Set-ItemProperty -LiteralPath $JavaSoft -Name CurrentVersion -Value $Major -Type String -ErrorAction Stop } catch { $Failed++ }
}
foreach ($Line in $Orphans) {
    $Name, $JavaHome = $Line -split '\|'
    if (Test-Path -LiteralPath $JavaHome) { continue }
    try { Remove-Item -LiteralPath "Registry::$Name" -Recurse -Force -ErrorAction Stop } catch { $Failed++ }
}
foreach ($Dir in Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue) {
    if ($Dir.FullName.TrimEnd('\') -in $Keep) { continue }
    if (Get-ChildItem -LiteralPath $Dir.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Select-Object -First 1) { continue }
    try { Remove-Item -LiteralPath $Dir.FullName -Recurse -Force -ErrorAction Stop } catch { $Failed++ }
}
exit $Failed
'@
function Format-Literal([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }
# foreach, not a pipeline: piping an empty result runs the block once, with $null.
function Format-Array($Values) { '@(' + (@(foreach ($V in $Values) { Format-Literal $V }) -join ', ') + ')' }
$Elevated = @(
    "`$Superseded = $(Format-Array ($Superseded | ForEach-Object PSChildName))"
    "`$Extra = $(Format-Array $Extra)"
    "`$Rekey = $(Format-Array ($Rekey | ForEach-Object PSChildName))"
    "`$Newest = $(Format-Literal $Newest.PSChildName)"
    "`$Repair = `$$Repair"
    "`$JavaSoft = $(Format-Literal $JavaSoft)"
    "`$Major = $(Format-Literal $Major)"
    "`$Root = $(Format-Literal $Root)"
    "`$Keep = $(Format-Array ($Kept | ForEach-Object { $_.InstallLocation.TrimEnd('\') }))"
    "`$Orphans = $(Format-Array $Orphans)"
    $Body
) -join "`r`n"
$Encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Elevated))
& sudo powershell -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $Encoded
$Code = $LASTEXITCODE

$After = @(Get-Temurins)
$LeftSuperseded = @(Get-Superseded $After)
$LeftExtra = @(Get-Extra ($After | Where-Object { $_.PSChildName -notin $LeftSuperseded.PSChildName } | Select-Object -Skip 1))
$LeftDirs = @(Get-Leftover @($After | ForEach-Object { $_.InstallLocation.TrimEnd('\') }))
$LeftOrphans = @(Get-Orphan)
if ($LeftSuperseded.Count -or $LeftExtra.Count -or $LeftDirs.Count -or $LeftOrphans.Count -or -not (Test-MachineValue) -or -not (Test-CurrentVersion)) {
    Write-Host "error: the machine JAVA_HOME is '$([Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine'))' (want $Want), the JavaSoft CurrentVersion '$((Get-ItemProperty -LiteralPath $JavaSoft -ErrorAction SilentlyContinue).CurrentVersion)' (want $Major), $($LeftSuperseded.Count) superseded Temurin build(s) are still installed, $($LeftExtra.Count) older Temurin(s) still have a JAVA_HOME, PATH or .jar feature, $($LeftOrphans.Count) JavaSoft key(s) name a missing JavaHome, and $($LeftDirs.Count) empty folder(s) are left in $Root ($Code step(s) failed) -- was the elevation prompt declined?"
    exit 1
}
Write-Host "notice: the machine JAVA_HOME is $Want, the JavaSoft CurrentVersion is $Major, each major has one Temurin build, no older one has a JAVA_HOME, PATH or .jar feature, no JavaSoft key names a missing JavaHome, and no empty folder is left in $Root"
