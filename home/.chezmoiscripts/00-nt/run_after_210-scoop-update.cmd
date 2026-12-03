@echo off
setlocal enabledelayedexpansion

REM Update half of the scoop setup; runs on every apply. Bootstrapping scoop,
REM adding buckets, installing packages and registering services all live in
REM 200-scoop-install.cmd, which is run_once.

call where scoop >nul 2>&1
if %errorLevel% neq 0 (
    echo error: scoop not on PATH; 200-scoop-install.cmd should have installed it 1>&2
    exit /b 1
)

REM Refreshes scoop itself and the bucket manifests.
echo debug: updating scoop and bucket manifests
call scoop update
if errorlevel 1 (
    echo error: scoop update failed 1>&2
    exit /b 1
)

REM Upgrades every installed package to the manifest version fetched above.
echo debug: updating installed scoop packages
call scoop update --all
if errorlevel 1 (
    echo error: scoop update --all failed 1>&2
    exit /b 1
)

REM regulad_patched's builds, which `scoop update --all` can leave behind. The
REM bucket holds one build of each app, versioned for the pull requests it
REM carries, and scoop's Compare-Version can't order two sets of them: for
REM 19.0.1-pr233.pr234-<time> against 19.0.1-pr233.pr234.pr237.pr238-<time>
REM it returns nothing, so the old build counts as current (2026-12-03). An app
REM installed from it whose version isn't the bucket's is updated with --force.
REM `scoop list`'s Source column names the bucket, as in 200-scoop-install,
REM and its header, which it writes with Write-Host, goes with the
REM information stream (6). An app still running can't be updated, so a
REM failure is a warning, and the next apply retries.
echo debug: updating regulad_patched's apps whose build has changed
for /f "usebackq delims=" %%a in (`powershell -NoProfile -NonInteractive -Command "$b = Join-Path $env:USERPROFILE 'scoop\buckets\regulad_patched\bucket'; foreach ($a in @(scoop list 6>$null | Where-Object { $_.Source -eq 'regulad_patched' })) { $m = Join-Path $b ($a.Name + '.json'); if ((Test-Path -LiteralPath $m) -and ((Get-Content -LiteralPath $m -Raw | ConvertFrom-Json).version -ne $a.Version)) { $a.Name } }"`) do (
    echo notice: updating %%a to the build in regulad_patched
    call scoop update --force %%a
    if errorlevel 1 echo warning: scoop update --force %%a failed, probably because it is running; the next apply retries 1>&2
)

REM Old versions. An update installs the new version beside the old one and
REM moves the `current` junction over, and never removes the old one: on
REM 2026-11-13 that was 340 old versions of 50 apps, 47 GiB, eleven Rust
REM toolchains of about 1.3 GiB each among them. `scoop cleanup --all` removes
REM every version but the current one; --cache drops the downloads of versions
REM no longer installed. Nothing points into a versioned directory: shims, the
REM nssm services and the environment all go through `current`, and persist\
REM is not touched. Every app is a per-user install, so no -g, which would
REM need elevation.
REM
REM Best-effort. A file still in use -- a program started before its update,
REM a shell extension Explorer has loaded -- keeps its old version on disk;
REM scoop says so and carries on, and the next apply tries again. Its exit
REM status says nothing either way (see :scoop_install in 200-scoop-install),
REM so what is left is counted afterwards.
echo debug: removing old versions of scoop packages and their downloads
call scoop cleanup --all --cache
powershell -NoProfile -NonInteractive -Command "$left = foreach ($d in Get-ChildItem (Join-Path $env:USERPROFILE 'scoop\apps') -Directory) { $c = Get-Item -LiteralPath (Join-Path $d.FullName 'current') -ErrorAction SilentlyContinue; if ($c -and $c.Target) { $t = Split-Path -Leaf @($c.Target)[0]; $old = @(Get-ChildItem -LiteralPath $d.FullName -Directory | Where-Object { $_.Name -ne 'current' -and $_.Name -ne $t }); if ($old.Count) { $d.Name + ' ' + ($old.Name -join ',') } } }; if ($left) { Write-Host ('warning: old scoop versions still on disk, probably in use; the next apply retries: ' + ($left -join '; ')) } else { Write-Host 'debug: no old scoop versions left' }"

call refreshenv >nul 2>&1
