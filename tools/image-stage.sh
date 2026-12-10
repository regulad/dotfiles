#!/usr/bin/env bash
# The steps of the layered image build (Dockerfile.fedora, Dockerfile.ubuntu;
# docs/containers.md, "The layered build"). Each Dockerfile mounts this file
# into the RUNs that need it, so a change to it, and not to the rest of the
# repository, invalidates those RUNs. It runs in the build alone, on Linux, as
# root:
#
#   image-stage.sh render <out>
#     In the render stage, with the repository copied in: renders every
#     hookscript tools/image-stages.tsv names, with the image's data (no
#     credentials, headless; DOTFILES_SYSTEM_* for system/), to
#     <out>/<stage>/<NN>-<instance>-<name>, NN its place in the stage, and
#     the dotfiles it names for a stage to <out>/<stage>/files/. A script
#     chezmoi doesn't run here (ignored on this distribution, or on a
#     headless host) is left out.
#
#   image-stage.sh run <dir>
#     In an install stage, with <dir> its rendered scripts, bind-mounted from
#     the render stage: puts the stage's dotfiles in place, then runs each
#     script, in order, as root for the system instance's and as the image's
#     user for the user's, as their applies would.
#
# The image's user is TARGET_USER, TARGET_HOME, TARGET_UID and TARGET_GID,
# which the Dockerfiles set from their build arguments, as the system
# instance's preamble names them. They set DOTFILES_IMAGE_BUILD too, which the
# hookscripts get (docs/hookscripts.md). Not bash 3.2: it runs on Linux alone.
set -euo pipefail

: "${TARGET_USER:?}" "${TARGET_HOME:?}" "${TARGET_UID:?}" "${TARGET_GID:?}"
source_dir="$TARGET_HOME/.local/share/chezmoi"

# As the image's user, in a login environment that keeps what the build hands
# the apply, as the Dockerfiles' apply always ran.
as_user() { # command...
	su -l -w RUNNER_ENVIRONMENT,DOTFILES_GITHUB_TOKEN,DOTFILES_IMAGE_BUILD "$TARGET_USER" \
		-c "$(printf '%q ' "$@")"
}

# The system instance's chezmoi, as the final stage runs it, with the config
# and state in the directory given.
system_chezmoi() { # dir command...
	local dir=$1
	shift
	env DOTFILES_SYSTEM_IMAGE=true \
		DOTFILES_SYSTEM_USER="$TARGET_USER" \
		DOTFILES_SYSTEM_HOME="$TARGET_HOME" \
		DOTFILES_SYSTEM_UID="$TARGET_UID" \
		DOTFILES_SYSTEM_GID="$TARGET_GID" \
		DOTFILES_SYSTEM_HEADLESS=true \
		chezmoi "$@" \
		--source "$source_dir/system" \
		--destination / \
		--config "$dir/chezmoi.toml" \
		--persistent-state "$dir/chezmoistate.boltdb"
}

render() {
	local out=$1 table="$source_dir/tools/image-stages.tsv" system_dir
	local stage instance script name n=0 prev='' target file
	local -a home_managed system_managed
	install -d -m 0755 "$out"

	# Each instance's config, as the final stage's init makes it, and what it
	# manages here.
	as_user chezmoi init --promptBool 'Populate credentials=false,Headless=true,Use Claude Code CLI as SDK=false'
	mapfile -t home_managed < <(as_user chezmoi managed --include files,scripts --path-style relative)
	system_dir=$(mktemp -d)
	system_chezmoi "$system_dir" init
	mapfile -t system_managed < <(system_chezmoi "$system_dir" managed --include scripts --path-style relative)

	while IFS=$'\t' read -r stage instance script; do
		case $stage in '' | '#'*) continue ;; esac
		if [ "$stage" != "$prev" ]; then
			n=0
			prev=$stage
		fi
		target=".chezmoiscripts/$script"
		name=${script##*/}
		# Every stage's directory, even one left empty here, which the
		# Dockerfiles mount.
		install -d -m 0755 "$out/$stage"
		case $instance in
		home-file)
			# A dotfile the stage's tools read, which an apply writes before
			# its scripts run: here `script` is its path under the home.
			if ! printf '%s\n' "${home_managed[@]}" | grep -Fxq -- "$script"; then
				echo "debug: $stage: the user's apply doesn't write ~/$script here" >&2
				continue
			fi
			install -d -m 0755 "$(dirname "$out/$stage/files/$script")"
			as_user chezmoi cat "$TARGET_HOME/$script" >"$out/$stage/files/$script"
			echo "debug: $stage: rendered ~/$script" >&2
			continue
			;;
		home)
			if ! printf '%s\n' "${home_managed[@]}" | grep -Fxq -- "$target"; then
				echo "debug: $stage: the user's apply doesn't run $script here" >&2
				continue
			fi
			n=$((n + 1))
			file=$(printf '%s/%s/%02d-home-%s' "$out" "$stage" "$n" "$name")
			as_user chezmoi cat "$TARGET_HOME/$target" >"$file"
			;;
		system)
			if ! printf '%s\n' "${system_managed[@]}" | grep -Fxq -- "$target"; then
				echo "debug: $stage: the system instance doesn't run $script here" >&2
				continue
			fi
			n=$((n + 1))
			file=$(printf '%s/%s/%02d-system-%s' "$out" "$stage" "$n" "$name")
			system_chezmoi "$system_dir" cat "/$target" >"$file"
			;;
		*)
			echo "error: $table: unknown instance '$instance' for $script" >&2
			exit 1
			;;
		esac
		chmod 0755 "$file"
		echo "debug: $stage: rendered $script" >&2
	done <"$table"
	rm -rf "$system_dir"
}

run() {
	local dir=$1 f
	# The dotfiles the stage's tools read, put where the apply puts them, as
	# the image's user; the final apply writes them itself.
	if [ -d "$dir/files" ]; then
		# shellcheck disable=SC2016 # expanded by the user's sh
		as_user sh -c 'cd "$1" && find . -type f | while IFS= read -r f; do
			mkdir -p "$HOME/$(dirname "$f")" && cp "$f" "$HOME/$f" && chmod 0600 "$HOME/$f"
		done' sh "$dir/files"
	fi

	# Each script on its own, as chezmoi runs them, and executed rather than
	# handed to bash, for its shebang's -e.
	# shellcheck disable=SC2016 # expanded by the user's sh
	for f in "$dir"/*; do
		[ -f "$f" ] || continue
		echo "debug: running ${f##*/}" >&2
		case ${f##*/} in
		[0-9][0-9]-system-*) (cd / && "$f") ;;
		[0-9][0-9]-home-*) as_user sh -c 'cd && exec "$1"' sh "$f" ;;
		*)
			echo "error: ${f##*/}: not a rendered script" >&2
			exit 1
			;;
		esac
	done
}

case ${1:-} in
render) render "${2:?usage: image-stage.sh render <out>}" ;;
run) run "${2:?usage: image-stage.sh run <dir>}" ;;
*)
	echo "usage: image-stage.sh render <out> | run <dir>" >&2
	exit 2
	;;
esac
