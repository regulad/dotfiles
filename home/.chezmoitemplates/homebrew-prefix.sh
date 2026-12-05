{{ template "posix-preamble-system.sh" . }}
# The directories Homebrew lives in, made as root and given to the user the
# apply is for, so that the user apply's 005-homebrew (and, on Apple Silicon
# up to Tahoe 26, 006-homebrew-x86) can install brew without sudo
# (.chezmoitemplates/homebrew-install.sh). Shared by the system instance's
# 00-linux/005-homebrew-prefix and 00-macos/005-homebrew-prefix. It only lays
# directories down: which brew goes in them, mainline or an era's pin, stays
# the user's.
#
# What is made, and by whom, is what Homebrew's installer and the era-pinned
# install did with sudo before:
#  - Linux: /home/linuxbrew/.linuxbrew, the user's (their primary group), mode
#    0755, as install.sh's `install -d -o $USER -g $(id -gn) -m 0755`. Its
#    parent stays root's. The installer makes everything inside itself.
#  - Apple Silicon: /opt/homebrew, which is the brew repository itself, the
#    user's, group admin, ug=rwx.
#  - /usr/local, Intel's prefix and the Rosetta brew's (docs/rosetta-brew.md),
#    which other software shares: never the prefix, only the entries brew
#    uses, created or taken over (an existing one, often root's from some
#    other installer, is chowned, as upstream does: "The following existing
#    directories will have their owner set to"), and the Homebrew repository
#    beside them.
#  - On a Mac, the same entries under /opt/homebrew too, which the era-pinned
#    install made there and the installer would make itself.
#
# Group admin on a Mac, as the installer uses for an administrator, which a
# user who can sudo is. Nothing is chowned recursively: what brew put in these
# directories is the user's already.
#
# Atomic hosts are left alone: Bluefin lays brew down itself, via
# brew-setup.service on first boot, into /var/home/linuxbrew.
#
# run_after_, every apply, idempotently: a directory is only made or changed
# when it is missing or not the user's.

if [ "$IS_ATOMIC" -eq 1 ]; then
	echo "debug: atomic host, leaving brew's prefix to brew-setup.service" >&2
	exit 0
fi

{{ if eq .chezmoi.os "darwin" -}}
BREW_GROUP=admin
owner_of() { stat -f '%u:%Sg' "$1"; }
{{- else -}}
BREW_GROUP="$TARGET_GID"
owner_of() { stat -c '%u:%g' "$1"; }
{{- end }}
changed=0

# $1 a directory, made if missing and given to the user, with $2 the mode
# change chmod applies to it.
own_dir() {
	local dir=$1 mode=$2
	if [ -d "$dir" ] && [ "$(owner_of "$dir")" = "$TARGET_UID:$BREW_GROUP" ]; then
		chmod "$mode" "$dir"
		return 0
	fi
	mkdir -p "$dir"
	chown "$TARGET_UID:$BREW_GROUP" "$dir"
	chmod "$mode" "$dir"
	changed=$((changed + 1))
}

# The entries brew uses under a Mac prefix, as Homebrew's installer and the
# era-pinned install (homebrew-install.sh) list them; $2, when given, is the
# repository directory beside them (Intel's and the Rosetta brew's
# $prefix/Homebrew).
own_mac_layout() {
	local prefix=$1 repo=${2:-} d
	for d in bin etc include lib sbin share opt var Frameworks \
		etc/bash_completion.d lib/pkgconfig share/aclocal share/doc share/info \
		share/locale share/man share/man/man1 share/man/man2 share/man/man3 \
		share/man/man4 share/man/man5 share/man/man6 share/man/man7 \
		share/man/man8 var/log var/homebrew var/homebrew/linked \
		Cellar Caskroom; do
		own_dir "$prefix/$d" ug=rwx
	done
	# zsh refuses completion dirs that are group/other writable.
	for d in share/zsh share/zsh/site-functions; do
		own_dir "$prefix/$d" go-w
	done
	if [ -n "$repo" ]; then
		own_dir "$repo" ug=rwx
	fi
}

{{ if eq .chezmoi.os "darwin" -}}
{{-   if eq .chezmoi.arch "arm64" }}
own_dir {{ .homebrewPrefix | quote }} ug=rwx
own_mac_layout {{ .homebrewPrefix | quote }}
{{-     if le (int .macos.major) 26 }}
# The Rosetta brew (00-macos/006-homebrew-x86, which .chezmoiignore.tmpl keeps
# to Apple Silicon up to Tahoe 26).
own_mac_layout /usr/local /usr/local/Homebrew
{{-     end }}
{{-   else }}
own_mac_layout {{ .homebrewPrefix | quote }} {{ printf "%s/Homebrew" .homebrewPrefix | quote }}
{{-   end }}
{{- else -}}
mkdir -p {{ dir .homebrewPrefix | quote }}
own_dir {{ .homebrewPrefix | quote }} 0755
{{- end }}

if [ "$changed" -gt 0 ]; then
	echo "notice: made or took over $changed of brew's directories for $TARGET_USER" >&2
else
	echo "debug: brew's directories are $TARGET_USER's already" >&2
fi
