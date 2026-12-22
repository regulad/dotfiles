# Whether this host's desktop apps come from Flatpak, the one check for every
# script that runs it. Flatpak is for headful, GUI use only, as Parker decided
# (AGENTS.md): never on a headless host, which keeps a Flatpak it already has
# and takes what it installs from apt, dnf or brew. Not in a container either,
# WSL among them, whose Windows host runs the desktop apps. Otherwise where
# flatpak is: Fedora and Bluefin ship it, and 021-apt-packages installs it on
# Ubuntu.
has_flatpak() {
{{- if .useHeadless }}
	return 1
{{- else }}
	[ "$CONTAINERIZED" -ne 1 ] && [ "$IS_WSL" -ne 1 ] && command -v flatpak >/dev/null 2>&1
{{- end }}
}
