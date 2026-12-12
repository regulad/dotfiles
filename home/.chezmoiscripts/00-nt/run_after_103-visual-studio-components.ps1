# MSVC for both Windows architectures in Visual Studio 2026: the latest x64
# and ARM64 build tools, added to the 2026 instance already installed, so
# either architecture builds on either. ChronoTV (regulad/ChronoTV) builds for
# Windows on x64 and on ARM64, each cross-compiled on the other, through
# CMake's `Visual Studio 18 2026` generator (-A x64, -A ARM64) and Rust's
# x86_64- and aarch64-pc-windows-msvc targets (104-rustup), which link with
# MSVC's tools.
#
# This repo doesn't install Visual Studio itself. On a machine without a 2026
# instance, Community, Professional, Enterprise or Build Tools, this does
# nothing; with several, it takes the newest, as `vswhere -latest` does.
#
# The IDs are Visual Studio 2026's own, from Microsoft Learn's Community
# component directory (workload-component-id-vs-community, checked
# 2026-12-11), and the same as Visual Studio 2022's:
#   Microsoft.VisualStudio.Component.VC.Tools.x86.x64  MSVC Build Tools for x64/x86 (Latest)
#   Microsoft.VisualStudio.Component.VC.Tools.ARM64    MSVC Build Tools for ARM64/ARM64EC (Latest)
# Each brings its target's compilers hosted on x64 and on ARM64 alike: the
# 18.5 catalog's VC.Tools.ARM64 depends on VisualCpp.Tools.HostX64.TargetARM64
# and HostARM64.TargetARM64, among others.
#
# run_after_, and it checks before it elevates: with every component in
# place, vswhere says so unelevated and there is no UAC prompt. Otherwise one
# sudo, so one prompt, runs the installer already on the machine, as Learn's
# "Use command-line parameters to install Visual Studio" describes it:
# `setup.exe modify --installPath <instance> --add <id>... --quiet --norestart`.
# --quiet is refused to anyone not elevated. The installer has to be started
# from a folder other than its own, so it starts in the user's home.
# setup.exe is a GUI program, which the elevated PowerShell starts with
# Start-Process -Wait, so the elevated half returns once the installer has
# finished, with its exit code: Learn's 0 done, 3010 done with a restart
# pending. That code can't be relied on, so the result is read back with
# vswhere: an installer that updates itself first relaunches from a staging
# copy (Installer.<id>\setup.exe ... --continue), and on 2026-12-11 that
# exited 0 although its modify had failed its pre-check with 0x1f46, 8006 in
# Learn's table. The installer writes its logs, dd_installer_*.log and
# dd_setup_*.log, with an _errors.log beside each, to %TEMP%.
#
# A modify refuses to run while anything runs from the instance's folder
# (pre-check VSProcessesRunning), the IDE or not: on 2026-12-11 it was two
# idle MSBuild worker nodes (/nodeReuse:true) and vctip.exe that a build
# minutes before had left behind. The MSBuild nodes ended by themselves
# within a quarter of an hour; vctip.exe, the compiler's telemetry uploader,
# which cl and link start, was still there after 17 minutes. It holds no
# work, so it is stopped. While anything else runs from there, this leaves
# the components for the next apply, before it asks for elevation.
#
# 103: after 000-registry, which puts sudo in inline mode, where it waits for
# the elevated half and returns its exit code. Before 104-rustup, whose
# rustup-init looks for MSVC.

$Components = @(
    'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
    'Microsoft.VisualStudio.Component.VC.Tools.ARM64'
)
# Visual Studio 2026 is major version 18.
$Versions = '[18.0,19.0)'

# The installer's own folder, which holds both: "The Visual Studio Installer
# directory is always located at %ProgramFiles(x86)%\Microsoft Visual Studio"
# (Learn's "Uninstall or remove Visual Studio"), and vswhere.exe comes with
# every Visual Studio from 2017 on ("Tools for detecting and managing Visual
# Studio instances").
$VsWhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$Setup = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\setup.exe'

# The newest 2026 instance, with the IDs of everything installed in it.
function Get-Instance {
    $Json = & $VsWhere -products * -version $Versions -latest -include packages -format json -utf8 | Out-String
    # Windows PowerShell's ConvertFrom-Json emits a JSON array as one object,
    # pwsh's its elements; ForEach-Object enumerates either.
    $Found = @(($Json | ConvertFrom-Json) | ForEach-Object { $_ })
    if ($Found.Count -eq 0) { return $null }
    return $Found[0]
}

function Get-Missing($Instance) {
    $Have = @($Instance.packages | ForEach-Object { $_.id })
    # -notcontains compares case-insensitively, as the installer's IDs are.
    @($Components | Where-Object { $Have -notcontains $_ })
}

# A string as a single-quoted PowerShell literal.
function Format-Literal {
    param([string]$Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

if (-not (Test-Path -LiteralPath $VsWhere)) {
    Write-Host 'debug: Visual Studio is not installed'
    exit 0
}
$Instance = Get-Instance
if (-not $Instance) {
    Write-Host 'debug: no Visual Studio 2026 instance is installed'
    exit 0
}
$Path = $Instance.installationPath
$Missing = @(Get-Missing $Instance)
if ($Missing.Count -eq 0) {
    Write-Host "debug: $($Instance.displayName) has MSVC for x64 and ARM64"
    exit 0
}

$Prefix = $Path.TrimEnd('\') + '\'
function Get-Running {
    @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue |
            Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($Prefix, [StringComparison]::OrdinalIgnoreCase) })
}
$Telemetry = @(Get-Running | Where-Object { $_.Name -eq 'vctip.exe' })
if ($Telemetry.Count) {
    Write-Host "notice: stopping vctip.exe (PID $(($Telemetry | ForEach-Object ProcessId) -join ', ')), the compiler's telemetry uploader, which the installer would refuse to run beside"
    foreach ($Process in $Telemetry) { Stop-Process -Id $Process.ProcessId -Force -ErrorAction SilentlyContinue }
    foreach ($Process in $Telemetry) { Wait-Process -Id $Process.ProcessId -Timeout 10 -ErrorAction SilentlyContinue }
}
$Running = @(Get-Running)
if ($Running.Count) {
    $Names = ($Running | ForEach-Object { "$($_.Name) (PID $($_.ProcessId))" }) -join ', '
    Write-Host "warning: not adding $($Missing -join ', ') to $($Instance.displayName) while $Names runs from it, which the installer refuses; close Visual Studio, or let a build's leftover MSBuild nodes exit, and apply again"
    exit 0
}

Write-Host "notice: adding $($Missing -join ', ') to $($Instance.displayName) in $Path"

# The elevated half: one script handed to sudo as -EncodedCommand, exiting
# with the installer's exit code. Start-Process joins an argument list with
# spaces and quotes nothing, so the path is quoted here.
$Body = @'
$ProgressPreference = 'SilentlyContinue'
$Arguments = @('modify', '--installPath', ('"' + $Path + '"')) + @($Add | ForEach-Object { '--add', $_ }) + @('--quiet', '--norestart')
$Installer = Start-Process -FilePath $Setup -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory -Wait -PassThru
exit $Installer.ExitCode
'@
$Elevated = @(
    "`$Setup = $(Format-Literal $Setup)"
    "`$Path = $(Format-Literal $Path)"
    "`$WorkingDirectory = $(Format-Literal $HOME)"
    "`$Add = @($(($Missing | ForEach-Object { Format-Literal $_ }) -join ', '))"
    $Body
) -join "`r`n"
$Encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Elevated))

& sudo powershell -NoProfile -NonInteractive -OutputFormat Text -EncodedCommand $Encoded
$Code = $LASTEXITCODE

$After = Get-Instance
$Left = if ($After) { @(Get-Missing $After) } else { $Missing }
if ($Left.Count) {
    Write-Host "error: $($Instance.displayName) still lacks $($Left -join ', ') (exit $Code) -- was the elevation prompt declined? The installer's logs are %TEMP%\dd_setup_*.log, with an _errors.log beside each"
    exit 1
}
if ($Code -eq 3010) {
    Write-Host "notice: added $($Missing -join ', '); the installer asks for a restart before they are used"
}
else {
    Write-Host "notice: added $($Missing -join ', ')"
}
