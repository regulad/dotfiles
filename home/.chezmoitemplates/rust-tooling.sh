# Attempt the source installs on pinned hosts too; failures propagate.
# The list is .chezmoidata/cargo-tools.toml, shared with 00-nt/550-cargo.
{{- range .cargoTools.crates }}
{{-   $crate := . }}
{{-   $os := get . "os" }}
{{-   if or (not $os) (has $.chezmoi.os $os) }}
{{-     range (get . "replaces" | default list) }}
# Not `grep -q`: an early exit would leave cargo writing into a closed pipe.
if cargo install --list | grep '^{{ . }} v' >/dev/null; then
	echo "notice: uninstalling {{ . }}, which {{ $crate.name }} replaces" >&2
	cargo uninstall {{ . }}
fi
{{-     end }}
{{-     if get . "git" }}
cargo install --locked --git {{ .git }} --rev {{ .rev }} {{ .name }}{{ with get . "features" }} --features '{{ join "," . }}'{{ end }}
{{-     else }}
cargo install --locked {{ .name }}{{ with get . "version" }} --version '{{ . }}'{{ end }}{{ with get . "features" }} --features '{{ join "," . }}'{{ end }}
{{-     end }}
{{-   end }}
{{- end }}
