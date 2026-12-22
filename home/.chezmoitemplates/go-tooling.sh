# Fedora defaults GOTOOLCHAIN=local. Allow Go to fetch a newer toolchain
# when a tool requires one, including on era-pinned Macs.
export GOTOOLCHAIN=auto
{{- if eq .chezmoi.os "linux" }}
# Go's module cache, in the XDG cache directory rather than GOPATH's pkg/mod:
# every build writes it, and a dotfiles container keeps ~/go read-only
# (docs/containers.md), on Linux alone, as the state/config split is. .commonprofile exports the same for every shell; keep
# the two together. The cache kept in GOPATH before goes, once, as `go clean`
# takes it (its files are read-only).
export GOMODCACHE="${XDG_CACHE_HOME:-$HOME/.cache}/go/mod"
old_mod_cache="$(go env GOPATH | cut -d: -f1)/pkg/mod"
if [ -d "$old_mod_cache" ] && [ "$old_mod_cache" != "$GOMODCACHE" ]; then
	echo "notice: removing Go's old module cache, $old_mod_cache; it is $GOMODCACHE now" >&2
	GOMODCACHE="$old_mod_cache" go clean -modcache
fi
{{- end }}
# The list is .chezmoidata/go-tools.toml, shared with 00-nt/560-go-tooling.
# Each install fetches from the module proxy and checks the checksum database,
# either of which has the occasional bad minute (sum.golang.org's TLS handshake
# timed out on a macOS runner, 2026-10-18), so it gets three tries, 10 and 30
# seconds apart. retry replays stdin on each try; go install wants none.
#
# An image build installs what is missing and upgrades nothing
# (DOTFILES_IMAGE_BUILD, docs/hookscripts.md): a tool whose binary is in Go's
# bin directory already keeps its version, @latest included. The binary is
# named for the package path's last element, or the one before a major
# version suffix (/v3), as go install names it.
go_bin_dir="$(go env GOBIN)"
[ -n "$go_bin_dir" ] || go_bin_dir="$(go env GOPATH | cut -d: -f1)/bin"
go_tool_install() { # module@version
	local path="${1%@*}" name
	name="${path##*/}"
	if [ "${name#v}" != "$name" ] && [ -n "${name#v}" ] && [ -z "$(printf '%s' "${name#v}" | tr -d 0-9)" ]; then
		path="${path%/*}"
		name="${path##*/}"
	fi
	if [ -n "${DOTFILES_IMAGE_BUILD:-}" ] && [ -x "$go_bin_dir/$name" ]; then
		echo "debug: $name is installed already" >&2
		return 0
	fi
	retry -t 3 -d 10,30 -- go install "$1" </dev/null
}
{{- range .goTools.packages }}
{{-   $os := get . "os" }}
{{-   $macosMin := get . "macosMin" | default 0 }}
{{-   $macosMax := get . "macosMax" | default 0 }}
{{-   $toolchain := get . "toolchain" | default "" }}
{{-   if not (or (not $os) (has $.chezmoi.os $os)) }}
{{-   else if and (eq $.chezmoi.os "darwin") (lt (int $.macos.major) (int $macosMin)) }}
echo "notice: not installing {{ .module }}, which needs macOS {{ $macosMin }} or later (macosMin in .chezmoidata/go-tools.toml)" >&2
{{-   else if and (eq $.chezmoi.os "darwin") (gt (int $macosMax) 0) (gt (int $.macos.major) (int $macosMax)) }}
{{-   else if $toolchain }}
GOTOOLCHAIN={{ $toolchain }} go_tool_install {{ .module }}
{{-   else }}
go_tool_install {{ .module }}
{{-   end }}
{{- end }}

{{- if eq .chezmoi.os "linux" }}
# Go's telemetry off, as .commonprofile's opt-outs turn off every other
# tool's. In its default mode, local, every go command and gopls count what
# they do into telemetry/ in Go's configuration directory, ~/.config/go here,
# which a dotfiles container keeps read-only (docs/containers.md); off, they
# only read its mode file, which this writes there. From Go 1.23, which an
# era-pinned Mac's may predate. On Linux alone, as the state/config split is.
if go help telemetry >/dev/null 2>&1; then
	go telemetry off
else
	echo "debug: this Go ($(go env GOVERSION)) has no telemetry to turn off" >&2
fi
{{- end }}
