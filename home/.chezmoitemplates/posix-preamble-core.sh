#!/bin/bash -e

# =+= START CONFIGURATION =+=
FEDORA_MINIMUM_VERSION=44
MACOS_MINIMUM_VERSION=10.15  # Catalina. tested on 14 and 26; older hosts get era-pinned brew (see .chezmoidata/brew-tiers.toml)
UBUNTU_MINIMUM_VERSION=26.04
# =+= END CONFIGURATION =+=

# The core both POSIX preambles open with: posix-preamble.sh, for the user's
# hookscripts, and posix-preamble-system.sh, for the system instance's, which
# run as root (docs/system-instance.md). Shell setup and detection only, all
# of it as valid for root as for the user: the architecture the script runs
# as, the error trap, the platform guards and the OS floors.
# Exports: CONTAINERIZED, IS_WSL, IS_ATOMIC. Sets OS and VERSION_ID, with
# the rest of /etc/os-release on Linux.
#
# Rosetta brew. On an Apple Silicon Mac up to Tahoe 26, a second, x86_64
# Homebrew lives in /usr/local (docs/rosetta-brew.md). Its hookscripts
# (00-macos/006, 021, 031) render the same shared templates as the native
# ones, with brewArch=amd64 added to the template data; everything in the
# preambles that depends on the arch reads $brewArch instead of .chezmoi.arch.
# Such a script re-executes itself under Rosetta first, so that uname -m, brew
# and every formula it runs are x86_64 -- brew refuses a /usr/local prefix
# from a native process -- and drops the native brew from the environment it
# inherited from chezmoi. It does so here, before anything else runs. No
# script of the system instance's passes brewArch, so on a Mac it gets the
# check below that it runs natively, as every other script does.
{{- $brewArch := get . "brewArch" | default .chezmoi.arch }}
{{- $brewSecondary := and (eq .chezmoi.os "darwin") (eq .chezmoi.arch "arm64") (eq $brewArch "amd64") }}
{{- if $brewSecondary }}
if [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" != 1 ]; then
	if ! /usr/bin/arch -x86_64 /usr/bin/true 2>/dev/null; then
		echo "error: Rosetta 2 is not installed (003-macos-prereqs installs it)" >&2
		exit 1
	fi
	# `bash file` ignores the shebang, so -e is passed explicitly.
	exec /usr/bin/arch -x86_64 /bin/bash -e "$0" "$@"
fi
# Translated from here on. chezmoi was started from a native shell, so PATH
# leads with the native prefix and HOMEBREW_* describe the native brew.
_native_free_path=
_old_ifs="$IFS"
IFS=:
for _d in $PATH; do
	case "$_d" in
		{{ .homebrewPrefix }}|{{ .homebrewPrefix }}/*) ;;
		*) _native_free_path="${_native_free_path:+$_native_free_path:}$_d" ;;
	esac
done
IFS="$_old_ifs"
export PATH="/usr/local/bin:/usr/local/sbin:$_native_free_path"
unset _d _old_ifs _native_free_path HOMEBREW_PREFIX HOMEBREW_CELLAR HOMEBREW_REPOSITORY
{{- else if eq .chezmoi.os "darwin" }}
#
# Native hookscripts must not run translated: an x86_64 chezmoi (one started
# from an `intel` shell) would render every template for the wrong arch.
# .chezmoiignore.tmpl refuses that case before anything is written; this is
# the backstop for a script run by hand.
if [ "$(sysctl -n sysctl.proc_translated 2>/dev/null)" = 1 ]; then
	echo "error: running under Rosetta; run chezmoi from a native (arm) shell -- \`arm\`" >&2
	exit 1
fi
{{- end }}

echo "debug: entering hookscript" >&2
export DEBIAN_FRONTEND=noninteractive
# The failing command's first line only. A here-document's body follows it in
# $BASH_COMMAND, and the bodies here carry secrets (gpg-import.sh's passphrase,
# cargo-keychain-login.sh's tokens): printing the whole command put the GPG
# passphrase on the terminal when an import failed (wsl-update, 2026-12-02).
posix_preamble_nl='
'
trap 'echo "error: line $LINENO: Command was: ${BASH_COMMAND%%$posix_preamble_nl*}" >&2' ERR

# needed for Android native builds. `uname -o` is the one place it is
# needed (Android is only distinguishable there); BSD uname lacks -o before
# macOS 13, hence the silenced error -- everywhere else use `uname -s`.
if [ "$(uname -o 2>/dev/null)" = "Android" ]; then
  export ANDROID_API_LEVEL="$(getprop ro.build.version.sdk 2>/dev/null || true)"
fi

# Panic on a non-Unix platform
if [[ "$OSTYPE" == "msys" ]] || [[ "$OSTYPE" == "cygwin" ]]; then
	echo "error: this script does not support Windows/MINGW64/Cygwin environments" >&2
	exit 1
fi

# NOTE: WSL must be tested BEFORE systemd-detect-virt, not after. systemd
# classifies WSL as a container: `systemd-detect-virt --container` prints "wsl"
# and exits 0 inside a genuine WSL2 distro, so checking it first silently
# marked every WSL session CONTAINERIZED=1 and skipped all of the user-service
# setup that keys off it. (It also prints "wsl" inside a Docker container on a
# WSL2-backed host, which is why WSL_DISTRO_NAME -- set only by WSL's own
# session bootstrap -- is the one signal that actually separates the two.)
if [[ "$OSTYPE" == "darwin"* ]]; then
	CONTAINERIZED=0
	IS_WSL=0
elif [ -n "${WSL_DISTRO_NAME:-}" ]; then
	CONTAINERIZED=0
	IS_WSL=1
elif systemd-detect-virt --container &>/dev/null; then
	CONTAINERIZED=1
	IS_WSL=0
else
	CONTAINERIZED=0
	IS_WSL=0
fi

# Atomic/image-based hosts: Fedora Silverblue and its Universal Blue
# derivatives (Bluefin, Aurora, Bazzite). /run/ostree-booted is created by
# ostree-prepare-root during boot and is the canonical signal. Probing for the
# rpm-ostree binary is NOT equivalent -- a package-mode Fedora can have it
# installed without being booted from an ostree deployment.
if [ -f /run/ostree-booted ]; then
	IS_ATOMIC=1
else
	IS_ATOMIC=0
fi

# START CLAUDE (Claude Sonnet 4.5)
if [ -f /etc/os-release ]; then
    . /etc/os-release
    OS=$ID
    VERSION_ID=${VERSION_ID:-0}
elif [ "$(uname)" = "Darwin" ]; then
    OS="macos"
    # The release as Homebrew names it: "11".."27", or "10.15" -- the
    # major alone cannot tell Catalina from the 10.x releases before it.
    VERSION_ID=$(sw_vers -productVersion | cut -d. -f1)
    if [ "$VERSION_ID" = "10" ]; then
        VERSION_ID=$(sw_vers -productVersion | cut -d. -f1-2)
    fi
else
    echo "error: unable to detect the operating system" >&2
    exit 1
fi
case "$OS" in
    fedora)
        REQUIRED="$FEDORA_MINIMUM_VERSION"
        if [ "$VERSION_ID" -lt "$REQUIRED" ]; then
            echo "error: Fedora $REQUIRED or higher required (found $VERSION_ID)" >&2
            exit 1
        fi
        ;;
    bluefin)
        # Universal Blue rewrites ID in /usr/lib/os-release at build time
        # (ID=bluefin, ID_LIKE="fedora") but leaves VERSION_ID alone, so it is
        # still the Fedora major the image was built from and the Fedora floor
        # applies unchanged.
        #
        # NOTE: this deliberately rejects Bluefin LTS, which is CentOS Stream
        # based and reports VERSION_ID=10. Nothing in this repo is CentOS
        # tested, and 022-brew-packages.sh assumes the Fedora-derived image's
        # package set when it decides what to leave to the host.
        REQUIRED="$FEDORA_MINIMUM_VERSION"
        if [ "$VERSION_ID" -lt "$REQUIRED" ]; then
            echo "error: Bluefin built on Fedora $REQUIRED or higher required (found $VERSION_ID)" >&2
            exit 1
        fi
        # Only the -dx images are supported. Universal Blue stamps the image
        # flavour into IMAGE_ID (bluefin-dx, bluefin-dx-nvidia-open, ...);
        # the plain images lack the developer package set that
        # 022-brew-packages.sh and 030-brew-extras.sh assume is in /usr
        # when they decide what to leave to the host (and what to unlink).
        case "${IMAGE_ID:-${VARIANT_ID:-}}" in
            *-dx|*-dx-*) ;;
            *)
                echo "error: Bluefin -dx image required (found IMAGE_ID=${IMAGE_ID:-unset}); rebase with: sudo bootc switch ghcr.io/ublue-os/bluefin-dx:stable" >&2
                exit 1
                ;;
        esac
        ;;
    bazzite)
        # Universal Blue's, as bluefin: ID is rewritten and VERSION_ID is still
        # the Fedora major, so the Fedora floor applies. No developer image is
        # asked for: what Bluefin's -dx images carry and these don't is layered
        # or installed with brew.
        REQUIRED="$FEDORA_MINIMUM_VERSION"
        if [ "$VERSION_ID" -lt "$REQUIRED" ]; then
            echo "error: Bazzite built on Fedora $REQUIRED or higher required (found $VERSION_ID)" >&2
            exit 1
        fi
        # GNOME images alone. VARIANT_ID names the image (bazzite-gnome,
        # bazzite-gnome-nvidia-open, ...); IMAGE_ID carries the build's date too.
        case "${VARIANT_ID:-}" in
            bazzite-gnome | bazzite-gnome-*) ;;
            *)
                echo "error: a Bazzite GNOME image required (found VARIANT_ID=${VARIANT_ID:-unset})" >&2
                exit 1
                ;;
        esac
        ;;
    macos)
        REQUIRED="$MACOS_MINIMUM_VERSION"
        # Numeric major.minor compare in bash: 10.14 < 10.15 < 11 < 26.
        # (Not `sort -V`: BSD sort's support for it varies by macOS release.)
        macos_version_ge() {
            local a_major="${1%%.*}" a_minor="${1#*.}" b_major="${2%%.*}" b_minor="${2#*.}"
            [ "$a_minor" = "$1" ] && a_minor=0
            [ "$b_minor" = "$2" ] && b_minor=0
            [ "$a_major" -gt "$b_major" ] || { [ "$a_major" -eq "$b_major" ] && [ "$a_minor" -ge "$b_minor" ]; }
        }
        if ! macos_version_ge "$VERSION_ID" "$REQUIRED"; then
            echo "error: macOS $REQUIRED or higher required (found $VERSION_ID)" >&2
            exit 1
        fi
        ;;
    ubuntu)
        REQUIRED="$UBUNTU_MINIMUM_VERSION"
        if [ "$(echo -e "$VERSION_ID\n$REQUIRED" | sort -V | head -n1)" != "$REQUIRED" ]; then
            echo "error: Ubuntu $REQUIRED or higher required (found $VERSION_ID)" >&2
            exit 1
        fi
        ;;
    *)
        echo "error: unsupported operating system: $OS" >&2
        exit 1
        ;;
esac
# END CLAUDE
