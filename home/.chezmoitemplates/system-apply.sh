{{ template "posix-preamble.sh" . }}
# Applies the system instance, system/ at the repository's top, as root to /
# (docs/system-instance.md). Shared by 00-linux/000-system and
# 00-macos/000-system, which run it at the start of every user apply, before
# any of the user's own files are written.

# DOTFILES_SKIP_SYSTEM, set to anything, skips it: for an apply whose system
# half has run already, or is run by other means, such as an image's.
if [ -n "${DOTFILES_SKIP_SYSTEM:-}" ]; then
	echo "debug: DOTFILES_SKIP_SYSTEM is set; not applying the system instance" >&2
	exit 0
fi

# A user who can't sudo still gets the user apply.
if ! can_sudo; then
	echo "warning: not applying the system instance (system/), which needs sudo" >&2
	exit 0
fi

# Root's config and persistent state, apart from the user's: re-rendered and
# kept by `apply --init` below, and read by a `chezmoi diff` or `verify` of
# the instance run with the same flags (docs/system-instance.md).
state='{{ if eq .chezmoi.os "darwin" }}/var/db/dotfiles{{ else }}/var/lib/dotfiles{{ end }}'
# system/ is at the repository's top, beside home/. chezmoi looks for
# .chezmoiroot in the --source directory itself, so the top's, which names
# home/, doesn't redirect this one, and no --working-tree is needed.
source={{ joinPath .chezmoi.workingTree "system" | quote }}
# macOS's sudo keeps the user's HOME (env_keep in its default sudoers), and
# root's chezmoi would take that for its own home.
root_home=~root
# A target changed outside chezmoi makes chezmoi ask what to do with it, as
# the user apply does, on the terminal this apply runs in, which sudo hands
# on. Only where no one could answer does it overwrite instead (--force,
# Parker's decision of 2026-12-04): in CI/CD, which sets CI (GitHub Actions
# sets CI=true), and when standard input is not a terminal.
force=
if [ -n "${CI:-}" ]; then
	force=--force
	echo "debug: CI is set, so the system instance's apply overwrites what changed outside chezmoi" >&2
elif [ ! -t 0 ]; then
	force=--force
	echo "debug: standard input is not a terminal, so the system instance's apply overwrites what changed outside chezmoi" >&2
fi

# DOTFILES_GITHUB_TOKEN, which only CI sets (.github/workflows/macos-apply.yml,
# the runner's own GITHUB_TOKEN), for 00-macos/016-macports' GitHub API
# request, which the shared runner IPs would otherwise exhaust: sudo strips
# it, and --preserve-env hands it on without putting it on a command line.
# macOS only, where sudo is sudo.ws and the one script that reads it runs.
preserve=
{{- if eq .chezmoi.os "darwin" }}
if [ -n "${DOTFILES_GITHUB_TOKEN:-}" ]; then
	preserve=--preserve-env=DOTFILES_GITHUB_TOKEN
fi
{{- end }}

echo "debug: applying the system instance from $source as root, with its state in $state" >&2
# One sudo for all of it: sh makes the state directory and becomes chezmoi.
# sudo resets the environment, so env passes what system/.chezmoi.toml.tmpl
# reads, WSL_DISTRO_NAME included, which sudo would strip.
if ! sudo $preserve env \
	HOME="$root_home" \
	DOTFILES_SYSTEM_USER="$(id -un)" \
	DOTFILES_SYSTEM_HOME="$HOME" \
	DOTFILES_SYSTEM_UID="$(id -u)" \
	DOTFILES_SYSTEM_GID="$(id -g)" \
	DOTFILES_SYSTEM_HEADLESS={{ .useHeadless }} \
	WSL_DISTRO_NAME="${WSL_DISTRO_NAME:-}" \
	/bin/sh -c 'mkdir -p "$1" && shift && exec "$@"' sh "$state" \
	{{ .chezmoi.executable | quote }} apply --init $force \
		--source "$source" \
		--destination / \
		--config "$state/chezmoi.toml" \
		--persistent-state "$state/chezmoistate.boltdb"
then
	echo "error: the system instance's apply failed; DOTFILES_SKIP_SYSTEM=1 runs the user apply without it" >&2
	exit 1
fi
echo "debug: applied the system instance" >&2
