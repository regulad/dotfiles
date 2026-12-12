# Rust on Windows: rustup, with the stable toolchain and its standard library
# for both Windows architectures, x86_64-pc-windows-msvc and
# aarch64-pc-windows-msvc, whichever the host is. ChronoTV (regulad/ChronoTV)
# builds for Windows on x64 and on ARM64, each cross-compiled on the other,
# with the MSVC tools for both that 103-visual-studio-components adds.
#
# rustup comes from winget's Rustlang.Rustup, which is rustup's own
# rustup-init.exe and sets nothing else. Not from scoop:
#   - scoop's rust, which this replaces (105-retired-packages uninstalls it),
#     is one toolchain with its host's standard library alone, and can't take
#     another target's;
#   - scoop's rustup sets a per-user CARGO_HOME and RUSTUP_HOME into scoop's
#     persist directory (its manifest's env_set, on every install and
#     update). A per-user CARGO_HOME would shadow the machine one, which keeps
#     Cargo's home on the D: Dev Drive with the crate mirror's config and the
#     tools 550-cargo installs (registry-system.reg, 065-tool-homes), as
#     scoop's gradle once shadowed GRADLE_USER_HOME (200-scoop-install).
# rustup puts itself and its proxies (cargo, rustc and the rest) in
# %CARGO_HOME%\bin, which 550-cargo puts on PATH, and the toolchains in
# RUSTUP_HOME, which is unset, so rustup's default, ~\.rustup.
#
# A script of its own rather than an entry in 100-winget's list:
#   - rustup-init has to see the machine CARGO_HOME, which this chezmoi
#     predates on a first apply (000-registry's import reaches only processes
#     started after it), so the variable is read from the registry, as
#     065-tool-homes and 551-cargo-keychain read it. Without it rustup would
#     install into ~\.cargo, which Windows doesn't use;
#   - it takes its own arguments: --no-modify-path, since PATH is 550-cargo's
#     to keep, and the stable toolchain with the default profile, as
#     00-linux/021-rustup installs it;
#   - rustup, not winget, keeps the toolchain current, as `scoop update --all`
#     kept scoop's rust, and itself with it. With --no-modify-path,
#     rustup-init registers no uninstall entry either (none under HKCU or
#     HKLM after it, 2026-12-11), so winget never lists the package as
#     installed, and leaves it to rustup.
#
# On every apply, so nothing here needs elevation: rustup is installed where
# %CARGO_HOME%\bin has no rustup.exe, with --force, which installs even where
# another rustup's uninstall entry (the package's ProductCode, Rustup) makes
# winget take the package for installed. Then `rustup update stable`, which
# updates the toolchain, its targets and rustup itself, and `rustup target
# add`, which adds whichever target is missing. Both do nothing when there is
# nothing to do.
#
# 104: ahead of 105-retired-packages, which takes scoop's rust off only once
# rustup.exe is in place. A script that fails stops the apply, so with this
# after 105 a machine with scoop's rust would never get this far.

$Targets = @('x86_64-pc-windows-msvc', 'aarch64-pc-windows-msvc')

$CargoHome = [Environment]::GetEnvironmentVariable('CARGO_HOME', 'Machine')
if (-not $CargoHome) {
    Write-Host 'error: CARGO_HOME is not set machine-wide; 000-registry imports it from registry-system.reg'
    exit 1
}
$env:CARGO_HOME = $CargoHome
$Rustup = Join-Path $CargoHome 'bin\rustup.exe'

if (-not (Test-Path -LiteralPath $Rustup)) {
    Write-Host "notice: installing rustup into $CargoHome, with the stable toolchain"
    & winget install --id Rustlang.Rustup --exact --silent --force --accept-source-agreements --accept-package-agreements --disable-interactivity --override '-y -q --no-modify-path --default-toolchain stable --profile default'
    if (-not (Test-Path -LiteralPath $Rustup)) {
        Write-Host "error: winget's Rustlang.Rustup left no $Rustup (winget exited $LASTEXITCODE)"
        exit 1
    }
}

# Windows won't replace a file that is in use, so an update fails while a
# build or an editor runs something from the toolchain. That is a warning:
# the toolchain there still works, and the next apply updates it.
Write-Host 'debug: updating the stable toolchain and rustup'
& $Rustup update stable
if ($LASTEXITCODE -ne 0) {
    Write-Host "warning: rustup update stable exited $LASTEXITCODE, probably because something of the toolchain is running; the next apply tries again"
}

Write-Host "debug: adding the targets $($Targets -join ', ') where missing"
& $Rustup target add --toolchain stable @Targets
if ($LASTEXITCODE -ne 0) {
    Write-Host "error: rustup target add $($Targets -join ' ') exited $LASTEXITCODE"
    exit 1
}
