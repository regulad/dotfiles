# Fedora defaults GOTOOLCHAIN=local. Allow Go to fetch a newer toolchain
# when a tool requires one, including on era-pinned Macs.
export GOTOOLCHAIN=auto
# The list is .chezmoidata/go-tools.toml, shared with 00-nt/560-go-tooling.
# Each install fetches from the module proxy and checks the checksum database,
# either of which has the occasional bad minute (sum.golang.org's TLS handshake
# timed out on a macOS runner, 2026-10-18), so it gets three tries, 10 and 30
# seconds apart. retry replays stdin on each try; go install wants none.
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
GOTOOLCHAIN={{ $toolchain }} retry -t 3 -d 10,30 -- go install {{ .module }} </dev/null
{{-   else }}
retry -t 3 -d 10,30 -- go install {{ .module }} </dev/null
{{-   end }}
{{- end }}
