#!/usr/bin/env bash
# Boots a dotfiles image (docs/containers.md) with rootful podman, as homelab
# runs it, and checks that it comes up usable. .github/workflows/boot-test.yml
# runs it in CI after each image build; it runs anywhere with podman, as
# root:
#
#   sudo bash tools/boot-test.sh <image[@digest]> [user]
#
# user is the image's (the Dockerfiles' USERNAME build argument). The image
# has to be pulled already. It boots the image four times: A and B as is,
# each with a volume of its own on /var/lib, which keeps the host keys and the
# machine ID; A again after a restart and after being recreated on its
# volume; and C read-only, where only the directories a container may write
# to are writable, each empty (read_only_args below). In each:
#  - systemd: `is-system-running` reaches `running`, with no failed unit;
#  - sshd: sshd-hostkeys.service made the host keys in /var/lib/sshd, sshd
#    (Fedora's sshd.service, Ubuntu's ssh.socket) is up, and a key login as
#    the user works, while root and a login without a key are refused;
#  - the user's manager, which that login starts: `running`, with no failed
#    unit, and every unit the apply enabled for the user active (those in
#    ~/.config/systemd/user/*.wants: tmux, podman, gpg-agent, Syncthing,
#    LanguageTool, the manager's tmpfiles);
#  - ssh's known_hosts: a host key the user accepts lands in
#    ~/.local/state/ssh/known_hosts;
#  - the machine ID: 32 hex digits.
# A and C also get a session's worth of use (exercise below): the image's
# shells, editors, REPLs and agents, run as the user. Then A's writes are
# audited: `podman diff` lists every path its container wrote, and each one
# outside the directories a container may write to (writable_dirs below,
# docs/containers.md) is an error. In C, each `Read-only file system` in what
# the session printed or the journal holds is one.
# Across them: the image carries no host key and no machine ID; A and B have
# different ones; A keeps both across a restart and a recreation, and its
# keys aren't made again.
#
# Every check runs, and each failure prints an error, with the failed units'
# journals; the exit status is 1 if any failed. Not bash 3.2: it runs on
# Linux alone.
set -uo pipefail

image=${1:?usage: boot-test.sh <image[@digest]> [user]}
user=${2:-regulad.linux}
home=/home/$user
work=$(mktemp -d "${TMPDIR:-/tmp}/boot-test.XXXXXX")
tag=bt-$$
failures=0

say() { printf '%s\n' "$*"; }
group() { if [ -n "${GITHUB_ACTIONS:-}" ]; then say "::group::$*"; else say "== $*"; fi; }
endgroup() { if [ -n "${GITHUB_ACTIONS:-}" ]; then say "::endgroup::"; fi; }
fail() {
	failures=$((failures + 1))
	if [ -n "${GITHUB_ACTIONS:-}" ]; then say "::error::$*"; else say "error: $*" >&2; fi
}
pass() { say "ok: $*"; }

# shellcheck disable=SC2329 # run by the EXIT trap
cleanup() {
	podman rm -f -t 0 "$tag-a" "$tag-b" "$tag-c" >/dev/null 2>&1
	podman volume rm -f "$tag-a-var-lib" "$tag-b-var-lib" >/dev/null 2>&1
	[ -z "${SSH_AGENT_PID:-}" ] || ssh-agent -k >/dev/null 2>&1
	rm -rf "$work"
}
trap cleanup EXIT

# A key of the test's own, given to the user's sshd as its only authorized
# key by a read-only bind mount over ~/.ssh/authorized_keys: the image's
# holds Parker's, whose private halves CI doesn't have, and a read-only root
# can't take another.
ssh-keygen -q -t ed25519 -N '' -C boot-test -f "$work/key"
install -m 0644 "$work/key.pub" "$work/authorized_keys"
# An agent of the test's own, holding that key, for the agent forwarding
# check (check_container).
eval "$(ssh-agent -s -a "$work/agent.sock")" >/dev/null
ssh-add -q "$work/key" 2>/dev/null || fail "the test's key couldn't be added to its agent"

uid=$(podman run --rm --entrypoint id "$image" -u "$user" 2>/dev/null)
gid=$(podman run --rm --entrypoint id "$image" -g "$user" 2>/dev/null)
[ -n "$uid" ] && [ -n "$gid" ] || fail "$user is not in $image"

# Where a container may write as it runs (docs/containers.md), each on a
# volume or a tmpfs; everything else is the image's, and read-only. /dev is
# the runtime's. Under the Homebrew prefix, the same directories again.
brew_prefix=/home/linuxbrew/.linuxbrew
writable_dirs=(
	"$home/.local/state" "$home/.cache"
	/var/lib /var/cache /var/log
	/tmp /var/tmp /run
	/dev
)
for d in /var/lib /var/cache /var/log /tmp /var/tmp /run; do
	writable_dirs+=("$brew_prefix$d")
done
# The files the runtime itself mounts in every container, which podman diff
# lists as written.
runtime_files=(/etc/hostname /etc/hosts /etc/resolv.conf)

# The read-only run: only writable_dirs can be written, and each but /var/lib
# is empty as the container starts, which is the hardest case: a fresh tmpfs,
# or a new volume or bind mount that hides the image's directory, as
# aboriginal binds ~/.local/state and ~/.cache from the host. So the image's
# own copy of them isn't there to be read, and whatever a service or a tool
# needs in them has to be made again, as the user's manager's tmpfiles make
# ~/.local/state/ssh (user-tmpfiles.d/ssh.conf). /var/lib starts with the
# image's copy, for the machine ID's empty file, which PID 1 opens before
# anything could make it, and which it doesn't make behind the symlink
# (docs/containers.md); the host keys' directory in it is made anyway, by
# sshd-hostkeys.service's StateDirectory=, where a volume hides it.
#  - podman's --read-only adds tmpfs on /tmp, /run and /var/tmp, and its
#    systemd mode the rest of what systemd needs; /dev/shm is a tmpfs of its
#    own;
#  - /var/lib: a tmpfs, which copies the image's directory up, as podman's
#    do by default;
#  - /var/cache and /var/log: tmpfs that copy nothing up from the image
#    (notmpcopyup), as Docker's don't;
#  - ~/.local/state and ~/.cache: directories of the test's, empty and the
#    user's, bound over the image's;
#  - brew's var/log, where the units `brew services` writes (LanguageTool's)
#    append their logs: a tmpfs anyone may write to, sticky as /tmp is.
# Not tmpfs of the user's: podman's --tmpfs refuses uid= and gid=
# (podman-container-tools/podman#29979), the runners' 4.9.3 and the 5.7.0 of
# ubuntu-26.04's image alike; the fix (#29987) reached podman's main branch
# on 2026-11-08, after 6.2's.
if ! install -d -m 0755 -o "$uid" -g "$gid" "$work/state" \
	|| ! install -d -m 0700 -o "$uid" -g "$gid" "$work/cache"; then
	fail "the directories C binds couldn't be made for $user"
fi
# shellcheck disable=SC2054 # the commas are --mount's own
read_only_args=(
	--read-only
	--mount type=tmpfs,destination=/var/lib,tmpfs-mode=0755,tmpcopyup
	--mount type=tmpfs,destination=/var/cache,tmpfs-mode=0755,notmpcopyup
	--mount type=tmpfs,destination=/var/log,tmpfs-mode=0755,notmpcopyup
	-v "$work/state:$home/.local/state"
	-v "$work/cache:$home/.cache"
	--tmpfs "$brew_prefix/var/log:mode=1777"
)

boot() { # name port podman-run-args...
	local name=$1 port=$2
	shift 2
	podman run -d --name "$name" -p "127.0.0.1:$port:22" \
		-v "$work/authorized_keys:$home/.ssh/authorized_keys:ro" "$@" "$image" >/dev/null \
		|| fail "$name: podman run failed"
}

ssh_user() { # port command...
	local port=$1
	shift
	ssh -F /dev/null -i "$work/key" -p "$port" -o BatchMode=yes -o ConnectTimeout=20 \
		-o StrictHostKeyChecking=accept-new -o "UserKnownHostsFile=$work/known_hosts" \
		"$user@127.0.0.1" "$@"
}

# As ssh_user, with the test's agent forwarded; SSH_FLAGS, if set, are more
# options for ssh (as -v), which can't follow the destination.
ssh_agent_user() { # port command...
	local port=$1
	shift
	# shellcheck disable=SC2086 # SSH_FLAGS is a list of options
	ssh -A ${SSH_FLAGS:-} -F /dev/null -i "$work/key" -p "$port" -o BatchMode=yes -o ConnectTimeout=20 \
		-o "UserKnownHostsFile=$work/known_hosts" "$user@127.0.0.1" "$@"
}

# As ssh_user, with a terminal: what's on standard input reaches the remote
# side as typing.
ssh_tty() { # port [command]
	local port=$1
	shift
	TERM=xterm-256color timeout 300 ssh -tt -F /dev/null -i "$work/key" -p "$port" -o BatchMode=yes \
		-o ConnectTimeout=20 -o "UserKnownHostsFile=$work/known_hosts" "$user@127.0.0.1" "$@"
}

# A session's worth of use, run as the user, so that what the image's tools
# write as they run is written while the test watches: an interactive login
# over SSH, then the REPLs and editors, each in an interactive login shell of
# its own on a terminal, given its way out as typing; then the agents, each
# of whose first requests fails without credentials once it has started.
# Every command has a time limit. Prints what the session printed, for C's
# check; whether each command worked is not this test's business.
exercise() { # port
	local port=$1
	ssh_tty "$port" <<'EOF'
cd /tmp
git --version
go version
gpg --list-keys
tmux -V
nvim --headless '+lua vim.defer_fn(function() vim.cmd("qa!") end, 5000)'
exit
EOF
	ssh_tty "$port" "zsh -lic 'python3 -q'" <<<'exit()'
	ssh_tty "$port" "zsh -lic node" <<<'.exit'
	ssh_tty "$port" "zsh -lic 'less /etc/os-release'" <<<'q'
	ssh_tty "$port" "zsh -lic \"vim -c 'sleep 5' -c 'qa!'\"" </dev/null
	ssh_tty "$port" "zsh -lic \"bash -i -c 'history -s exercise; history -w'\"" </dev/null
	# shellcheck disable=SC2016 # expanded by the remote shell
	ssh_user "$port" 'zsh -lc '\''
		cd /tmp
		timeout 60 claude -p "Reply with ok." </dev/null
		timeout 60 codex exec --skip-git-repo-check "Reply with ok." </dev/null
		timeout 60 agf list >/dev/null
		timeout 120 ansible localhost -c local -m ping </dev/null 2>&1 | cat
		timeout 120 podman info >/dev/null
		timeout 60 gh auth status
		timeout 60 gh config set prompt disabled
		timeout 300 chezmoi status
	'\''' 2>&1
}

# The paths podman diff lists for a container that lie outside writable_dirs:
# added, changed or deleted. A directory on the way to one of writable_dirs
# (/, /home, ~, ~/.local, /var, ...) shows as changed whenever something under
# it does, so it is passed over; so are runtime_files, and /etc, which holds
# them and shows as changed when the runtime rewrites them. A file made in
# /etc is listed itself.
writes_outside() { # name
	local name=$1 type path d ok
	podman diff "$name" 2>/dev/null | while read -r type path; do
		ok=
		for d in "${writable_dirs[@]}"; do
			if [ "$path" = "$d" ] || [[ $path == "$d"/* ]]; then
				ok=1
				break
			fi
			if [ "$type" = C ] && { [ "$path" = / ] || [[ $d == "$path"/* ]]; }; then
				ok=1
				break
			fi
		done
		for d in "${runtime_files[@]}"; do
			[ "$path" = "$d" ] && ok=1
			[ "$type" = C ] && [ "$path" = "${d%/*}" ] && ok=1
		done
		[ -n "$ok" ] || printf '%s %s\n' "$type" "$path"
	done
}

journal_of_failed() { # name
	local name=$1 units u
	units=$(podman exec "$name" systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}')
	for u in $units; do
		say "--- journal of $u in $name"
		podman exec "$name" journalctl -b -u "$u" --no-pager -n 25 -o cat 2>/dev/null
	done
}

machine_id() { podman exec "$1" cat /etc/machine-id 2>/dev/null; }
host_keys() { podman exec "$1" sh -c 'for k in /var/lib/sshd/ssh_host_*_key.pub; do ssh-keygen -lf "$k"; done' 2>/dev/null | awk '{print $2}' | sort | tr '\n' ' '; }
running() { [ "$(podman container inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = true ]; }

# The state systemd settles in once the container has booted, within 5
# minutes. `is-system-running --wait` waits only while the manager it reaches
# says initializing or starting: just after `podman run` or `restart`, PID 1
# may not have made /run/systemd/system yet, and it prints offline, or its
# bus, and it prints nothing; either way it returns at once. So it is asked
# again until it answers otherwise, or the container stops.
boot_state() { # name
	local name=$1 state='' deadline=$((SECONDS + 300))
	while [ "$SECONDS" -lt "$deadline" ] && running "$name"; do
		state=$(timeout "$((deadline - SECONDS))" podman exec "$name" systemctl is-system-running --wait 2>/dev/null)
		case $state in
		'' | offline) sleep 1 ;;
		*) break ;;
		esac
	done
	printf '%s\n' "$state"
}

# The checks every booted container takes; $3 names the run in messages.
check_container() { # name port label
	local name=$1 port=$2 label=$3 state out wants
	group "$label: boot"
	state=$(boot_state "$name")
	if [ "$state" = running ]; then
		pass "$label: systemd is running, with no failed unit"
	elif ! running "$name"; then
		# Nothing else can be checked in it.
		fail "$label: the container isn't running"
		podman logs --tail 25 "$name" 2>&1
		endgroup
		return
	else
		fail "$label: systemd is '${state:-unreachable}', not running; failed units: $(podman exec "$name" systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
		journal_of_failed "$name"
	fi
	if podman exec "$name" systemctl is-active --quiet sshd-hostkeys.service \
		&& [ "$(podman exec "$name" sh -c 'ls /var/lib/sshd/ssh_host_*_key | wc -l')" -eq 3 ]; then
		pass "$label: sshd-hostkeys.service made the three host keys in /var/lib/sshd"
	else
		fail "$label: no host keys from sshd-hostkeys.service in /var/lib/sshd"
	fi
	if podman exec "$name" sh -c 'systemctl is-active --quiet sshd.service || systemctl is-active --quiet ssh.socket'; then
		pass "$label: sshd is up"
	else
		fail "$label: neither sshd.service nor ssh.socket is active"
	fi
	if [[ "$(machine_id "$name")" =~ ^[0-9a-f]{32}$ ]]; then
		pass "$label: machine ID $(machine_id "$name")"
	else
		fail "$label: no machine ID in /etc/machine-id"
	fi
	endgroup

	group "$label: SSH and the user's manager"
	# The last line: the user's shell may print something of its own first.
	out=$(ssh_user "$port" 'id -un' 2>&1 | tail -n 1)
	if [ "$out" = "$user" ]; then
		pass "$label: an SSH login as $user"
	else
		fail "$label: no SSH login as $user: $out"
	fi
	if ssh -F /dev/null -i "$work/key" -p "$port" -o BatchMode=yes -o ConnectTimeout=20 \
		-o "UserKnownHostsFile=$work/known_hosts" root@127.0.0.1 true >/dev/null 2>&1; then
		fail "$label: root logged in over SSH"
	else
		pass "$label: root is refused"
	fi
	if ssh -F /dev/null -p "$port" -o BatchMode=yes -o PubkeyAuthentication=no -o ConnectTimeout=20 \
		-o "UserKnownHostsFile=$work/known_hosts" "$user@127.0.0.1" true >/dev/null 2>&1; then
		fail "$label: $user logged in without a key"
	else
		pass "$label: a login without a key is refused"
	fi
	# Agent forwarding: sshd's socket for the agent goes to ssh-agent/ in the
	# user's runtime directory, as the home may be read-only
	# (docs/containers.md, "Special cases"), and the session's ssh-add reaches
	# the test's agent through it.
	# shellcheck disable=SC2016 # expanded by the remote shell
	out=$(ssh_agent_user "$port" 'echo "$SSH_AUTH_SOCK"; ssh-add -l' 2>/dev/null)
	if printf '%s\n' "$out" | grep -q 'boot-test'; then
		pass "$label: the forwarded agent answers, at $(printf '%s\n' "$out" | grep '^/' | tail -n 1)"
	else
		fail "$label: the forwarded agent doesn't answer in a session: $(printf '%s\n' "$out" | tail -n 2 | tr '\n' ' ')"
		SSH_FLAGS=-v ssh_agent_user "$port" true 2>&1 | grep -i 'agent' | tail -n 5
	fi
	state=$(ssh_user "$port" 'timeout 120 systemctl --user is-system-running --wait' 2>/dev/null | tail -n 1)
	if [ "$state" = running ]; then
		pass "$label: $user's systemd --user manager is running, with no failed unit"
	else
		fail "$label: $user's systemd --user manager is '${state:-unreachable}'; failed: $(ssh_user "$port" 'systemctl --user --failed --no-legend --plain' 2>/dev/null | awk '{print $1}' | tr '\n' ' ')"
		# shellcheck disable=SC2016 # expanded by the remote shell
		ssh_user "$port" 'for u in $(systemctl --user --failed --no-legend --plain | awk "{print \$1}"); do echo "--- journal of $u"; journalctl --user -b -u "$u" --no-pager -n 25 -o cat; done' 2>&1
	fi
	# Every unit the apply enabled for the user, by the links enabling made;
	# through bash, as the user's shell (zsh) fails a glob that matches nothing.
	wants=$(ssh_user "$port" bash -c "'for l in ~/.config/systemd/user/*.wants/*; do if [ -L \"\$l\" ]; then basename \"\$l\"; fi; done'" 2>/dev/null | sort -u)
	if [ -z "$wants" ]; then
		fail "$label: the apply enabled no unit for $user (~/.config/systemd/user/*.wants is empty)"
	fi
	for u in $wants; do
		if ssh_user "$port" "systemctl --user is-active --quiet $u" 2>/dev/null; then
			pass "$label: $u is active"
		else
			fail "$label: $u, which the apply enabled, is $(ssh_user "$port" "systemctl --user is-active $u" 2>/dev/null)"
			ssh_user "$port" "journalctl --user -b -u $u --no-pager -n 25 -o cat" 2>&1
		fi
	done
	# A host key the user accepts goes to ~/.local/state/ssh/known_hosts
	# (dot_ssh/config.tmpl); the login after it fails, which doesn't matter.
	out=$(ssh_user "$port" 'ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10 localhost true' 2>&1)
	if ssh_user "$port" 'test -s ~/.local/state/ssh/known_hosts' 2>/dev/null; then
		pass "$label: ssh wrote the host key $user accepted to ~/.local/state/ssh/known_hosts"
	else
		fail "$label: no ~/.local/state/ssh/known_hosts after $user accepted a host key"
		say "--- what ssh printed, then ssh's files"
		say "$out"
		ssh_user "$port" 'ls -la ~/.ssh ~/.local/state ~/.local/state/ssh' 2>&1
	fi
	# A unit can fail after the boot state was read: one that systemd restarts
	# a few times within a second, as it did polkit (run 47554705304), may be
	# between attempts when the boot finishes, and the state then reads
	# running. So the system's failed units are read again once everything
	# above has run.
	out=$(podman exec "$name" systemctl --failed --no-legend --plain 2>/dev/null | awk '{print $1}' | tr '\n' ' ')
	if [ -z "${out// /}" ]; then
		pass "$label: no system unit has failed since the boot"
	else
		fail "$label: system units failed after the boot: $out"
		journal_of_failed "$name"
	fi
	endgroup
}

group "the image"
podman image exists "$image" || fail "$image is not pulled"
out=$(podman run --rm --entrypoint sh "$image" -c \
	'n=0; for f in /etc/ssh/ssh_host_* /var/lib/sshd/*; do [ -e "$f" ] && n=$((n + 1)); done; printf "%s %s %s" "$(readlink /etc/machine-id)" "$(wc -c </var/lib/machine-id/machine-id)" "$n"' 2>&1)
if [ "$out" = "/var/lib/machine-id/machine-id 0 0" ]; then
	pass "the image carries no machine ID (an empty file behind the symlink) and no host key"
else
	fail "the image's machine ID and host keys aren't as built: $out (expected '/var/lib/machine-id/machine-id 0 0')"
fi
endgroup

boot "$tag-a" 2221 -v "$tag-a-var-lib:/var/lib"
check_container "$tag-a" 2221 "A"
id_a=$(machine_id "$tag-a")
keys_a=$(host_keys "$tag-a")
group "A: writes outside the writable directories"
exercise 2221 >"$work/exercise-a.txt" 2>&1
out=$(writes_outside "$tag-a")
if [ -z "$out" ]; then
	pass "A wrote nothing outside ${writable_dirs[*]}"
else
	fail "A wrote $(printf '%s\n' "$out" | wc -l) path(s) outside the directories a container may write to (docs/containers.md):"
	printf '%s\n' "$out" | head -n 300
	# A directory named alone (/etc, say) says little, so: what changed under
	# each path since podman wrote /etc/hostname, as it made the container.
	say "--- what changed under them since A was made"
	printf '%s\n' "$out" | while read -r _ path; do
		podman exec "$tag-a" find "$path" -xdev -cnewer /etc/hostname -exec ls -ld --time-style=full-iso {} + 2>/dev/null
	done | sort -u | head -n 100
	# blink.cmp downloads its matcher again where the version it records isn't
	# the plugin's tag, or a checksum fails. Some boots do, for a reason not
	# known, so: both sides of each.
	if [[ $out == *blink.cmp* ]]; then
		say "--- blink.cmp's matcher: its version file, the plugin's tag, the checksums"
		ssh_user 2221 'cd ~/.local/share/nvim/lazy/blink.cmp &&
			cat target/release/version; echo; git describe --tags --exact-match;
			cd target/release && cat ./*.sha256; echo; sha256sum ./*.so' 2>&1
	fi
	say "--- the end of what A's session printed"
	tr -d '\r' <"$work/exercise-a.txt" | tail -n 150
fi
endgroup

boot "$tag-b" 2222 -v "$tag-b-var-lib:/var/lib"
check_container "$tag-b" 2222 "B"
group "A and B"
if [ -n "$id_a" ] && [ "$id_a" != "$(machine_id "$tag-b")" ]; then
	pass "A and B have machine IDs of their own"
else
	fail "A and B share the machine ID '$id_a'"
fi
if [ -z "$keys_a" ]; then
	fail "A's host keys couldn't be read, to compare with B's"
elif [ "$keys_a" != "$(host_keys "$tag-b")" ]; then
	pass "A and B have host keys of their own"
else
	fail "A and B share their host keys"
fi
endgroup
podman rm -f -t 10 "$tag-b" >/dev/null

group "A restarted"
podman restart -t 30 "$tag-a" >/dev/null || fail "A: podman restart failed"
endgroup
check_container "$tag-a" 2221 "A restarted"
group "A restarted: kept"
if [ "$(machine_id "$tag-a")" = "$id_a" ]; then pass "A kept its machine ID"; else fail "A's machine ID changed across a restart"; fi
if [ "$(host_keys "$tag-a")" = "$keys_a" ]; then pass "A kept its host keys"; else fail "A's host keys changed across a restart"; fi
endgroup

group "A recreated on its volumes"
podman rm -f -t 30 "$tag-a" >/dev/null
endgroup
boot "$tag-a" 2221 -v "$tag-a-var-lib:/var/lib"
check_container "$tag-a" 2221 "A recreated"
group "A recreated: kept"
if [ "$(machine_id "$tag-a")" = "$id_a" ]; then pass "A's volume kept its machine ID"; else fail "A's machine ID changed when it was recreated on its volume"; fi
if [ "$(host_keys "$tag-a")" = "$keys_a" ]; then pass "A's volume kept its host keys"; else fail "A's host keys changed when it was recreated on its volume"; fi
if podman exec "$tag-a" journalctl -b -u sshd-hostkeys.service -o cat --no-pager 2>/dev/null | grep -q 'generating'; then
	fail "A recreated made host keys again"
else
	pass "A recreated made no host key: they came from its volume"
fi
endgroup
podman rm -f -t 10 "$tag-a" >/dev/null

boot "$tag-c" 2223 "${read_only_args[@]}"
group "C: read-only"
if podman exec "$tag-c" touch /etc/boot-test 2>/dev/null; then
	fail "C's root file system is writable"
else
	pass "C's root file system is read-only"
fi
endgroup
check_container "$tag-c" 2223 "C (read-only)"
# C's ~/.cache starts empty: a tool that keeps part of itself there fails.
group "C: a pnpm global package without ~/.cache"
if ssh_user 2223 'zsh -lc "timeout 60 ios --version"' >/dev/null 2>&1; then
	pass "C: go-ios, a pnpm global package, runs"
else
	fail "C: go-ios, a pnpm global package, doesn't run"
fi
endgroup
group "C: writes the read-only file system refused"
exercise 2223 >"$work/exercise-c.txt" 2>&1
# What the session printed, then the journal, every unit's and the user's.
out=$( {
	grep -a 'Read-only file system' "$work/exercise-c.txt"
	podman exec "$tag-c" journalctl -b --no-pager -o short --grep 'Read-only file system' 2>/dev/null \
		| grep -v '^-- No entries --$'
} | tr -d '\r' | sort -u)
if [ -z "$out" ]; then
	pass "C: nothing the session ran, and no unit, met a read-only file system"
else
	fail "C: $(printf '%s\n' "$out" | wc -l) line(s) name a read-only file system:"
	printf '%s\n' "$out" | head -n 200
	say "--- the end of what C's session printed"
	tr -d '\r' <"$work/exercise-c.txt" | tail -n 150
fi
endgroup

group "result"
if [ "$failures" -eq 0 ]; then
	say "ok: every check passed for $image"
	endgroup
	exit 0
fi
say "$failures check(s) failed for $image"
endgroup
exit 1
