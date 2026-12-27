{{- /* The body of 00-{linux,macos}/147-matrix-mcp-sign-in. The Windows twin is
       00-nt/241-matrix-mcp-sign-in.ps1.

       The template looks for the sign-in's config.json, so that the password
       is rendered only for a machine that has none, and stays out of
       `chezmoi diff` and chezmoi's temporary copies from then on. It probes
       for the sign-in this script itself makes, not for a tool another one
       installs. */ -}}
{{- $config := joinPath .chezmoi.homeDir ".config" "matrix-mcp" "config.json" }}
{{- if eq .chezmoi.os "darwin" }}
{{-   $config = joinPath .chezmoi.homeDir "Library" "Application Support" "matrix-mcp" "config.json" }}
{{- end }}
# Signs matrix-mcp, Claude Code's Matrix server (docs/mcp-servers.md), in with
# the account's password from Bitwarden (.chezmoidata/matrix.toml), as a Matrix
# device of this machine's own. Masked without populateCredentials in
# .chezmoiignore.
#
# run_after_, every apply, so a sign-in that failed, or was removed with
# `matrix-mcp auth logout`, is made by the next one. A failure is a warning:
# an unreachable homeserver mustn't stop an apply.
{{- if stat $config }}
echo "debug: matrix-mcp is already signed in" >&2
{{- else }}
{{- $password := (bitwarden "item" .matrix.bitwardenItem).login.password }}
# The password passes through chezmoi's temporary copy of this script, and
# reaches Python on stdin through printf, a builtin, never as an argument.
MATRIX_PASSWORD='{{ $password | replace "'" "'\\''" }}'
SIGN_IN="{{ includeTemplate "matrix-mcp-sign-in.py" . | trim }}"

if ! command -v uvx >/dev/null 2>&1; then
	echo "warning: uvx is not on PATH yet, so the Matrix sign-in waits for the next apply" >&2
	exit 0
fi
if ! printf '%s\n' "$MATRIX_PASSWORD" | uvx --with 'mindroom-nio=={{ .matrix.nioVersion }}' --from 'matrix-mcp=={{ .matrix.version }}' \
	python -c "$SIGN_IN" '{{ .matrix.homeserver }}' '{{ .matrix.user }}' --device-name 'matrix-mcp on {{ .chezmoi.hostname }}'; then
	echo "warning: the Matrix sign-in failed; the next apply tries again" >&2
	exit 0
fi
echo "notice: signed matrix-mcp in to {{ .matrix.homeserver }}. To read encrypted rooms, verify the device with your recovery key: uvx --with mindroom-nio=={{ .matrix.nioVersion }} matrix-mcp@{{ .matrix.version }} e2ee verify" >&2
{{- end }}
