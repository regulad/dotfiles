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
$Temurins = @(Get-ChildItem -LiteralPath $Uninstall -ErrorAction SilentlyContinue |
    ForEach-Object { Get-ItemProperty -LiteralPath $_.PSPath } |
    Where-Object { $_.DisplayName -like 'Eclipse Temurin JDK with Hotspot *' -and $_.InstallLocation -and ($_.DisplayVersion -as [version]) } |
    Sort-Object -Descending { [version]$_.DisplayVersion })
if ($Temurins.Count -eq 0) {
    Write-Host 'debug: no Temurin JDK is installed, so the machine JAVA_HOME is left as it is'
    exit 0
}
$Newest = $Temurins[0]
# The installer writes both with a trailing backslash; -eq ignores case.
$Want = $Newest.InstallLocation.TrimEnd('\')

$Installer = New-Object -ComObject WindowsInstaller.Installer
# The older Temurins' features that only the newest should have, installed
# locally (msiInstallStateLocal, 3), as "<product code>|<feature,...>". A
# feature a product lacks throws, and counts as absent.
function Get-Extra {
    foreach ($T in $Temurins | Select-Object -Skip 1) {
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
$Major = [string]([version]$Newest.DisplayVersion).Major
function Test-CurrentVersion {
    -not (Test-Path -LiteralPath (Join-Path $JavaSoft $Major)) -or
        (Get-ItemProperty -LiteralPath $JavaSoft -ErrorAction SilentlyContinue).CurrentVersion -eq $Major
}

$Extra = @(Get-Extra)
$Repair = $Extra.Count -gt 0 -or -not (Test-MachineValue)
$SetCurrent = -not (Test-CurrentVersion)
if (-not $Repair -and -not $SetCurrent) {
    Write-Host "debug: the machine JAVA_HOME is $Want, the JavaSoft CurrentVersion is $Major, and no older Temurin has a JAVA_HOME, PATH or .jar feature"
    exit 0
}
foreach ($Line in $Extra) {
    $Code, $Features = $Line -split '\|'
    $Name = ($Temurins | Where-Object PSChildName -eq $Code).DisplayName
    Write-Host "notice: removing $Features from $Name, which only $($Newest.DisplayName) should have"
}
if ($Repair) {
    Write-Host "notice: repairing $($Newest.DisplayName), so JAVA_HOME (now '$([Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine'))') and the .jar association are its"
}
if ($SetCurrent) {
    Write-Host "notice: setting the JavaSoft CurrentVersion to $Major (now '$((Get-ItemProperty -LiteralPath $JavaSoft -ErrorAction SilentlyContinue).CurrentVersion)')"
}

# The elevated half: one script handed to sudo as -EncodedCommand, so one UAC
# prompt, exiting with how many steps failed. Its effect is read back
# unelevated below.
$Body = @'
$Failed = 0
foreach ($Line in $Extra) {
    $Code, $Features = $Line -split '\|'
    $Msi = Start-Process -FilePath msiexec.exe -ArgumentList '/i', $Code, "REMOVE=$Features", '/qn', '/norestart' -Wait -PassThru
    if ($Msi.ExitCode -notin 0, 3010) { $Failed++ }
}
if ($Repair) {
    $Msi = Start-Process -FilePath msiexec.exe -ArgumentList '/fomus', $Newest, '/qn', '/norestart' -Wait -PassThru
    if ($Msi.ExitCode -notin 0, 3010) { $Failed++ }
}
if ($Major) {
    try { Set-ItemProperty -LiteralPath $JavaSoft -Name CurrentVersion -Value $Major -Type String -ErrorAction Stop } catch { $Failed++ }
}
exit $Failed
'@
function Format-Literal([string]$Value) { "'" + $Value.Replace("'", "''") + "'" }
$Elevated = @(
    "`$Extra = @($(($Extra | ForEach-Object { Format-Literal $_ }) -join ', '))"
    "`$Newest = $(Format-Literal $Newest.PSChildName)"
    "`$Repair = `$$Repair"
    "`$JavaSoft = $(Format-Literal $JavaSoft)"
    "`$Major = $(if ($SetCurrent) { Format-Literal $Major } else { "''" })"
    $Body
) -join "`r`n"
$Encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Elevated))
& sudo powershell -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $Encoded
$Code = $LASTEXITCODE

$Left = @(Get-Extra)
if ($Left.Count -or -not (Test-MachineValue) -or -not (Test-CurrentVersion)) {
    Write-Host "error: the machine JAVA_HOME is '$([Environment]::GetEnvironmentVariable('JAVA_HOME', 'Machine'))' (want $Want), the JavaSoft CurrentVersion '$((Get-ItemProperty -LiteralPath $JavaSoft -ErrorAction SilentlyContinue).CurrentVersion)' (want $Major), and $($Left.Count) older Temurin(s) still have a JAVA_HOME, PATH or .jar feature ($Code step(s) failed) -- was the elevation prompt declined?"
    exit 1
}
Write-Host "notice: the machine JAVA_HOME is $Want, the JavaSoft CurrentVersion is $Major, and no older Temurin has a JAVA_HOME, PATH or .jar feature"
