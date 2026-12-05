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
# each with its own volumes for the host keys and the machine ID; A again
# after a restart and after being recreated on its volumes; and C read-only,
# with the mounts that takes (read_only_args below). In each:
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
	podman volume rm -f "$tag-a-sshd" "$tag-a-mid" "$tag-b-sshd" "$tag-b-mid" \
		"$tag-c-sshd" "$tag-c-mid" >/dev/null 2>&1
	rm -rf "$work"
}
trap cleanup EXIT

# A key of the test's own, given to the user's sshd as its only authorized
# key by a read-only bind mount over ~/.ssh/authorized_keys: the image's
# holds Parker's, whose private halves CI doesn't have, and a read-only root
# can't take another.
ssh-keygen -q -t ed25519 -N '' -C boot-test -f "$work/key"
install -m 0644 "$work/key.pub" "$work/authorized_keys"

uid=$(podman run --rm --entrypoint id "$image" -u "$user" 2>/dev/null)
gid=$(podman run --rm --entrypoint id "$image" -g "$user" 2>/dev/null)
[ -n "$uid" ] && [ -n "$gid" ] || fail "$user is not in $image"

# The read-only run, as aboriginal's: podman's --read-only adds tmpfs on /tmp,
# /run and /var/tmp, and its systemd mode the rest of what systemd needs. On
# top of that:
#  - /var/lib/systemd, where logind keeps its state (and with it the user's
#    manager, which an SSH login starts), a tmpfs;
#  - /var/lib/sshd and /var/lib/machine-id, the volumes any container takes;
#  - ~/.local/state and ~/.cache, the user's writable state and caches, which
#    aboriginal binds from the host: here directories of the test's, empty
#    and the user's, which hide the image's as aboriginal's do. So the user's
#    manager makes ~/.local/state/ssh again (user-tmpfiles.d/ssh.conf), for
#    ssh's known_hosts, and Syncthing starts with no state;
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
read_only_args=(
	--read-only
	--tmpfs /var/lib/systemd
	-v "$tag-c-sshd:/var/lib/sshd"
	-v "$tag-c-mid:/var/lib/machine-id"
	-v "$work/state:$home/.local/state"
	-v "$work/cache:$home/.cache"
	--tmpfs /home/linuxbrew/.linuxbrew/var/log:mode=1777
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

boot "$tag-a" 2221 -v "$tag-a-sshd:/var/lib/sshd" -v "$tag-a-mid:/var/lib/machine-id"
check_container "$tag-a" 2221 "A"
id_a=$(machine_id "$tag-a")
keys_a=$(host_keys "$tag-a")

boot "$tag-b" 2222 -v "$tag-b-sshd:/var/lib/sshd" -v "$tag-b-mid:/var/lib/machine-id"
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
boot "$tag-a" 2221 -v "$tag-a-sshd:/var/lib/sshd" -v "$tag-a-mid:/var/lib/machine-id"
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

group "result"
if [ "$failures" -eq 0 ]; then
	say "ok: every check passed for $image"
	endgroup
	exit 0
fi
say "$failures check(s) failed for $image"
endgroup
exit 1
