# .chezmoidata/fedora-packages.toml's repositories ([fedoraPackages.sources]),
# for the system instance's 00-linux/020-dnf-packages, 025-pam-sudo-rssh and
# 02-atomic/020-rpm-ostree-packages, after .chezmoitemplates/
# fedora-packages.sh and its lists: enable_fedora_sources writes the ones the
# given packages come from, before the transaction that reads them. Runs as
# root, so no user-side script includes it; the user's 022-brew-packages takes
# fedora-packages.sh's lists alone. The apt side is apt-sources.sh.
{{- $sourceOf := dict }}
{{- range .fedoraPackages.packages }}
{{-   $pkg := . }}
{{-   with get $pkg "source" }}
{{-     $_ := set $sourceOf $pkg.name . }}
{{-   end }}
{{- end }}

# The source each package comes from, when it is not Fedora's own repos.
fedora_package_source() {
	case "$1" in
{{- range $name, $src := $sourceOf }}
	{{ $name }}) echo {{ $src | quote }} ;;
{{- end }}
	esac
}

# Enables every source the given packages come from, each once. An optional
# source that has published nothing for this release goes into
# FEDORA_UNPUBLISHED_SOURCES instead (" <name> <name> "), and its packages are
# to be left out: fedora_package_published says which.
FEDORA_UNPUBLISHED_SOURCES=" "
enable_fedora_sources() {
	local pkg src seen=" "
	for pkg in "$@"; do
		src=$(fedora_package_source "$pkg")
		[ -n "$src" ] || continue
		case "$seen" in
		*" $src "*) continue ;;
		esac
		seen="$seen$src "
		enable_fedora_source "$src" || return 1
	done
}

# Whether package $1 can be installed here: false only for one whose source
# enable_fedora_sources found nothing in for this release.
fedora_package_published() {
	local src
	src=$(fedora_package_source "$1")
	if [ -z "$src" ]; then
		return 0
	fi
	case "$FEDORA_UNPUBLISHED_SOURCES" in
	*" $src "*) return 1 ;;
	esac
	return 0
}

enable_fedora_source() {
	local key channels
	case "$1" in
{{- range $name, $src := .fedoraPackages.sources }}
{{-   if not (has $src.signed (list "packages" "metadata")) }}
{{-     fail (printf "fedora-packages.toml: source %s has signed = %q; it is \"packages\" or \"metadata\"" $name (toString $src.signed)) }}
{{-   end }}
	{{ $name }})
		# (read -d '' returns 1 at the heredoc's end, having no NUL to stop at.)
		IFS= read -r -d '' key <<'CHEZMOI_FEDORA_SOURCE_KEY' || true
{{ include (joinPath $.chezmoi.sourceDir ".chezmoitemplates" "keys" $src.key) | trim }}
CHEZMOI_FEDORA_SOURCE_KEY
		IFS= read -r -d '' channels <<'CHEZMOI_FEDORA_SOURCE_CHANNELS' || true
{{ range $src.channels }}{{ .id }} {{ .url }}
{{ end -}}
CHEZMOI_FEDORA_SOURCE_CHANNELS
		write_fedora_repo {{ $name | quote }} {{ $src.description | quote }} {{ $src.signed }} {{ if get $src "optional" }}optional{{ else }}required{{ end }} "$key" "$channels"{{ range (get $src "replaces" | default list) }} {{ . | quote }}{{ end }}
		;;
{{- end }}
	*)
		echo "error: $1 is not a source in .chezmoidata/fedora-packages.toml" >&2
		return 1
		;;
	esac
}

# One source: $1 its name, $2 its description, $3 what its key signs
# ("packages" or "metadata"), $4 "optional" or "required", $5 the key, $6 its
# channels, one "<id> <baseurl>" per line, then any .repo files it replaces.
# Installs the key to /etc/pki/rpm-gpg/RPM-GPG-KEY-<name> and writes
# /etc/yum.repos.d/<name>.repo with a section for each channel whose metadata
# exists for this release ($releasever) and architecture ($basearch). A
# channel that answers 404 has published nothing for them yet and is left out;
# any other answer, or none, is an error, and changes nothing. The files it
# replaces go once it is written. A source none of whose channels has
# published anything is an error too, unless it is optional: then it goes into
# FEDORA_UNPUBLISHED_SOURCES, and a .repo file an earlier release had for it is
# removed, as its 404 would fail every dnf command.
write_fedora_repo() {
	local name=$1 description=$2 signed=$3 optional=$4 key=$5 channels=$6
	shift 6
	local key_file="/etc/pki/rpm-gpg/RPM-GPG-KEY-$name" repo_file="/etc/yum.repos.d/$name.repo"
	local arch wanted="" id url probe status checks old
	if [ "$signed" = packages ]; then
		checks="gpgcheck=1
repo_gpgcheck=0"
	else
		checks="gpgcheck=0
repo_gpgcheck=1"
	fi
	arch=$(uname -m)
	while read -r id url; do
		[ -n "$id" ] || continue
		probe=${url//\$releasever/$VERSION_ID}
		probe=${probe//\$basearch/$arch}
		# -L, as dnf follows redirects too: COPR's downloads answer 301 to
		# its CDN. The status is the one at the end of them.
		status=$(curl -sSL -o /dev/null -w '%{http_code}' "${probe}repodata/repomd.xml") || status=000
		case "$status" in
		200)
			wanted="$wanted[$id]
name=$description ($id)
baseurl=$url
enabled=1
$checks
gpgkey=file://$key_file

"
			;;
		404)
			echo "debug: $id has published nothing for Fedora $VERSION_ID $arch yet, so it is left out of $repo_file" >&2
			;;
		*)
			echo "error: $id answered HTTP $status for ${probe}repodata/repomd.xml" >&2
			return 1
			;;
		esac
	done <<EOF
$channels
EOF
	if [ -z "$wanted" ]; then
		if [ "$optional" != optional ]; then
			echo "error: no channel of $name has published packages for Fedora $VERSION_ID $arch" >&2
			return 1
		fi
		FEDORA_UNPUBLISHED_SOURCES="$FEDORA_UNPUBLISHED_SOURCES$name "
		if [ -e "$repo_file" ]; then
			rm -f "$repo_file"
			echo "notice: removed $repo_file, as no channel of $name has published anything for Fedora $VERSION_ID $arch" >&2
		fi
		echo "notice: no channel of $name has published packages for Fedora $VERSION_ID $arch, so this host goes without them" >&2
		return 0
	fi
	wanted="# Written by chezmoi from .chezmoidata/fedora-packages.toml; edits here are lost.
$wanted"
	if [ "$(cat "$key_file" 2>/dev/null)" != "$(printf '%s' "$key")" ]; then
		printf '%s' "$key" | tee "$key_file" >/dev/null
		chmod 644 "$key_file"
		echo "notice: installed $name's signing key ($key_file)" >&2
	fi
	if [ "$(cat "$repo_file" 2>/dev/null)" = "$(printf '%s' "$wanted")" ]; then
		echo "debug: $repo_file is up to date" >&2
	else
		printf '%s' "$wanted" | tee "$repo_file" >/dev/null
		chmod 644 "$repo_file"
		echo "notice: wrote $repo_file ($(printf '%s' "$wanted" | sed -n 's/^\[\(.*\)\]$/\1/p' | tr '\n' ' ' | sed 's/ $//'))" >&2
	fi
	for old in "$@"; do
		if [ -e "/etc/yum.repos.d/$old" ]; then
			rm -f "/etc/yum.repos.d/$old"
			echo "notice: removed /etc/yum.repos.d/$old, which $repo_file replaces" >&2
		fi
	done
}
