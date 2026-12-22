# OBS's minimum version on Linux (.chezmoidata/obs.toml), for the system
# instance's 00-linux/022-obs-studio, which holds OBS to it, and
# 028-retired-packages, which takes a package's OBS off only for a Flatpak that
# meets it.
minimum={{ .obs.linuxMinimum }}

# Compare upstream versions, ignoring a distro epoch and packaging suffix.
# A release candidate of the minimum itself is still too old.
obs_version_ok() {
	local value="${1#*:}" release
	[[ "$value" =~ ^([0-9]+\.[0-9]+\.[0-9]+)($|[-+.~[:space:]]) ]] || return 1
	release="${BASH_REMATCH[1]}"
	case "$value" in
		"$minimum"~* | "$minimum"-alpha* | "$minimum"-beta* | "$minimum"-rc*) return 1 ;;
	esac
	[ "$(printf '%s\n' "$minimum" "$release" | sort -V | head -n 1)" = "$minimum" ]
}

# The version of the system installation's OBS Flatpak, or nothing.
obs_flatpak_version() {
	flatpak list --system --app --columns=application,branch,version |
		awk '$1 == "com.obsproject.Studio" && $2 == "stable" {print $3; exit}'
}
