# Whether this host's desktop apps come from Flatpak, the one check for every
# script that runs it. Flatpak is for headful, GUI use only, as Parker decided
# (AGENTS.md): never on a headless host, which keeps a Flatpak it already has
# and takes what it installs from apt, dnf or brew. Not in WSL either, whose
# Windows host runs the desktop apps. A container gets it where it was run so
# that Flatpak's sandbox works (docs/containers.md, "Flatpak in a desktop
# container"), and keeps its distribution's packages where it wasn't.
#
# runs_flatpak says whether this host can run Flatpak, installed or not, for the
# scripts that install it; has_flatpak that it can and flatpak is there.
runs_flatpak() {
{{- if .useHeadless }}
	return 1
{{- else }}
	[ "$IS_WSL" -ne 1 ] || return 1
	[ "$CONTAINERIZED" -eq 1 ] || return 0
	# What bubblewrap, the sandbox, does first: in a user namespace, write that
	# namespace's limit through the /proc it was given, then mount a /proc of its
	# own. Tried as the user, whom the apps run as.
	set -- unshare --user --map-root-user --mount --pid --fork \
		sh -c 'echo 1 >/proc/sys/user/max_user_namespaces && mount -t proc proc /proc'
	if [ "$(id -u)" -eq 0 ]; then
		set -- runuser -u "$TARGET_USER" -- "$@"
	fi
	"$@" >/dev/null 2>&1
{{- end }}
}
has_flatpak() {
	runs_flatpak && command -v flatpak >/dev/null 2>&1
}
# Adds Flathub to the system installation where it has no remote of that name:
# Ubuntu's flatpak comes with none, nor does Fedora's in a container. Fedora's
# desktops and Bluefin bring theirs. For root's scripts.
add_flathub() {
	flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
}
