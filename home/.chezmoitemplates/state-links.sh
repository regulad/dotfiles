# The special cases of docs/containers.md's rule, .chezmoidata/state-links.toml's:
# for each entry, what a host has at its path moves to its target
# (once), what its carry names moves too, and its target, dirs, links and the
# symlink at its path are made, on every apply. Run before the files, as
# chezmoi would otherwise write through a path that's still a directory. An
# entry the move would break a running program for, or whose target already
# holds something, stops the apply before anything is written. Linux's alone,
# 00-linux/005-state-links': the state/config split is, in preparation for
# containers; macOS and Windows keep each tool's own path.

selinux=
if command -v selinuxenabled >/dev/null 2>&1 && selinuxenabled && command -v restorecon >/dev/null 2>&1; then
	selinux=1
fi

# The device a path is on.
state_device() {
	stat -c %d "$1"
}

# Whether a directory holds nothing but the .keep an earlier apply may have
# left.
state_empty() {
	[ -z "$(find "$1" -mindepth 1 -maxdepth 1 ! -name .keep 2>/dev/null | head -n 1)" ]
}

state_link() { # path target kind mode busy stop existing
	local path=$1 target="$HOME/$2" kind=$3 mode=$4 busy=$5 stop=$6 existing=$7
	mkdir -p "${target%/*}"
	# A path that only its being there makes a program use: the target alone,
	# where a host has none.
	if [ "$existing" = true ] && [ ! -e "$HOME/$path" ]; then
		path=
	fi
	if [ -n "$path" ]; then
		path="$HOME/$path"
		mkdir -p "${path%/*}"
	fi
	if [ -z "$path" ] || [ ! -e "$path" ]; then
		:
	elif [ -L "$path" ]; then
		if [ -e "$target" ] && [ "$path" -ef "$target" ]; then
			:
		else
			echo "error: $path is a symlink of this host's own, to $(readlink "$path"); move what it points at to $target, and remove it, then apply again" >&2
			exit 1
		fi
	elif [ "$kind" = file ]; then
		# A file of a tool's own bookkeeping, cargo's locks and last-use
		# database: the one already in target wins.
		if [ -e "$target" ]; then
			rm -f "$path"
			echo "notice: removed $path, as $target, which it is a symlink to now, has one" >&2
		else
			mv "$path" "$target"
			echo "notice: moved $path to $target, which $path is now a symlink to" >&2
		fi
	else
		if [ -e "$target" ] && ! state_empty "$target"; then
			echo "error: $path and $target both hold something; move what $path holds into $target, or delete one, then apply again" >&2
			exit 1
		fi
		# A rename, not a copy: across file systems, mv would copy what only
		# the tool itself copies correctly, as Podman's storage.
		if [ "$(state_device "$path")" != "$(state_device "${target%/*}")" ]; then
			echo "error: $path and ${target%/*} are on different file systems; move $path to $target by hand, then apply again" >&2
			exit 1
		fi
		if [ -n "$busy" ] && [ -n "$(sh -c "$busy" 2>/dev/null)" ]; then
			echo "error: $path is in use ($busy prints something); stop what uses it, then apply again" >&2
			exit 1
		fi
		[ -z "$stop" ] || sh -c "$stop" >/dev/null 2>&1 || true
		if [ -d "$target" ]; then
			rm -f "$target/.keep"
			rmdir "$target"
		fi
		mv "$path" "$target"
		echo "notice: moved $path to $target, which $path is now a symlink to" >&2
	fi
	if [ "$kind" != file ]; then
		mkdir -p "$target"
		chmod "$mode" "$target"
		# The label SELinux's policy gives path, which the system instance's
		# 093-state-link-labels has it give target too; what is made inside
		# takes it from there. A directory moved here has it already.
		if [ -n "$selinux" ]; then
			restorecon "$target" || echo "warning: could not label $target for SELinux" >&2
		fi
	fi
	if [ -n "$path" ] && [ "$(readlink "$path" 2>/dev/null || true)" != "$target" ]; then
		ln -sfn "$target" "$path"
	fi
}

# A file or directory inside a target that is a symlink to a managed copy
# elsewhere. A regular file in the link's place is the newer of the two: what
# a host had there before, moved with its directory, or the tool's own
# rewrite, as Claude Code and Codex save a file by renaming a new one over
# it, which replaces the symlink. So it becomes the managed copy, and chezmoi,
# which writes the files after this, merges dotfiles' part back into it (the
# modify_ scripts) or writes it again. A directory, which may hold something
# of the host's own, is kept beside the link.
state_link_file() { # target name source
	local link="$HOME/$1/$2" source="$HOME/$3"
	mkdir -p "${link%/*}"
	if [ -L "$link" ]; then
		[ "$(readlink "$link")" != "$source" ] || return 0
	elif [ -f "$link" ]; then
		mkdir -p "${source%/*}"
		mv -f "$link" "$source"
		echo "notice: moved $link to $source, which it is a symlink to again" >&2
	elif [ -d "$link" ]; then
		if [ -e "$link.before-link" ]; then
			echo "error: $link is a directory, and $link.before-link is taken; move one aside, then apply again" >&2
			exit 1
		fi
		mv "$link" "$link.before-link"
		echo "notice: kept the directory $link as $link.before-link; it is a symlink to $source now" >&2
	fi
	ln -sfn "$source" "$link"
}

# A file a tool writes, copied into a target from a managed starting point
# where there is none, as on a fresh host or in a fresh container's state.
state_seed() { # target name source
	local into="$HOME/$1/$2" source="$HOME/$3"
	if [ ! -e "$into" ] && [ -f "$source" ]; then
		mkdir -p "${into%/*}"
		cp "$source" "$into"
		echo "notice: made $into from $source" >&2
	fi
}

# Something a host kept elsewhere before, moved into a target once.
state_carry() { # target name old
	local into="$HOME/$1/$2" old="$HOME/$3"
	if [ -e "$old" ] && [ ! -L "$old" ] && [ ! -e "$into" ]; then
		mkdir -p "${into%/*}"
		mv "$old" "$into"
		echo "notice: moved $old to $into" >&2
	fi
}
{{  range includeTemplate "state-links.json" . | mustFromJson }}
{{-     $target := .target }}

state_link {{ squote (get . "path" | default "") }} {{ squote $target }} {{ squote (get . "kind" | default "dir") }} {{ squote (get . "mode" | default "0700") }} {{ squote (get . "busy" | default "") }} {{ squote (get . "stop" | default "") }} {{ get . "existing" | default false }}
{{-     range $name, $old := (get . "carry" | default dict) }}
state_carry {{ squote $target }} {{ squote $name }} {{ squote $old }}
{{-     end }}
{{-     range (get . "dirs" | default list) }}
mkdir -p "$HOME"/{{ squote (printf "%s/%s" $target .) }}
{{-     end }}
{{-     range $name, $source := (get . "seed" | default dict) }}
state_seed {{ squote $target }} {{ squote $name }} {{ squote $source }}
{{-     end }}
{{-     range $name, $source := (get . "links" | default dict) }}
state_link_file {{ squote $target }} {{ squote $name }} {{ squote $source }}
{{-     end }}
{{-     if get . "create" }}
[ -e "$HOME"/{{ squote $target }} ] || : >"$HOME"/{{ squote $target }}
{{-     end }}
{{- end }}
echo "debug: the state links of .chezmoidata/state-links.toml are in place" >&2
