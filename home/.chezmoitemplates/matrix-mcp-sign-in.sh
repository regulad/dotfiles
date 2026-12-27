{{- /* The body of 00-{linux,macos}/147-matrix-mcp-sign-in. The Windows twin is
       00-nt/241-matrix-mcp-sign-in.ps1.

       The template looks for the sign-in's config.json and for `verified`,
       which this script leaves beside it, so that the password and the
       recovery key are rendered only on a machine that still needs them, and
       stay out of `chezmoi diff` and chezmoi's temporary copies from then on.
       It probes for what this script itself makes, not for a tool another one
       installs. */ -}}
{{- $dir := joinPath .chezmoi.homeDir ".config" "matrix-mcp" }}
{{- if eq .chezmoi.os "darwin" }}
{{-   $dir = joinPath .chezmoi.homeDir "Library" "Application Support" "matrix-mcp" }}
{{- end }}
{{- $signedIn := stat (joinPath $dir "config.json") }}
# Signs matrix-mcp, Claude Code's Matrix server (docs/mcp-servers.md), in as a
# Matrix device of this machine's own, and verifies that device, with the
# account's password and recovery key from Bitwarden (.chezmoidata/matrix.toml).
# Masked without populateCredentials in .chezmoiignore.
#
# run_after_, every apply, so a sign-in or verification that failed is made by
# the next one, as is a sign-in removed with `matrix-mcp auth logout`. A failure
# is a warning: an unreachable homeserver mustn't stop an apply.
{{- if and $signedIn (stat (joinPath $dir "verified")) }}
echo "debug: matrix-mcp is already signed in and verified" >&2
{{- else }}
{{- $item := bitwarden "item" .matrix.bitwardenItem }}
# The secrets rendered here pass through chezmoi's temporary copy of this
# script, and reach Python on stdin through printf, a builtin, never as
# arguments.
VERIFIED='{{ joinPath $dir "verified" | replace "'" "'\\''" }}'

# PYTHONPATH brings in ~/.config/matrix-mcp-patch/sitecustomize.py, without
# which verification times out on a large account.
matrix_python() {
	PYTHONPATH='{{ joinPath .chezmoi.homeDir ".config" "matrix-mcp-patch" | replace "'" "'\\''" }}' \
		uvx --with 'mindroom-nio=={{ .matrix.nioVersion }}' --from 'matrix-mcp=={{ .matrix.version }}' python -c "$@"
}

if ! command -v uvx >/dev/null 2>&1; then
	echo "warning: uvx is not on PATH yet, so the Matrix sign-in waits for the next apply" >&2
	exit 0
fi
{{- if not $signedIn }}

MATRIX_PASSWORD='{{ $item.login.password | replace "'" "'\\''" }}'
SIGN_IN="{{ includeTemplate "matrix-mcp-sign-in.py" . | trim }}"
rm -f "$VERIFIED"
if ! printf '%s\n' "$MATRIX_PASSWORD" | matrix_python "$SIGN_IN" '{{ .matrix.homeserver }}' '{{ .matrix.user }}' \
	--device-name 'matrix-mcp on {{ .chezmoi.hostname }}'; then
	echo "warning: the Matrix sign-in failed; the next apply tries again" >&2
	exit 0
fi
echo "notice: signed matrix-mcp in to {{ .matrix.homeserver }}" >&2
{{- end }}

MATRIX_NOTES='{{ $item.notes | default "" | replace "'" "'\\''" }}'
VERIFY="{{ includeTemplate "matrix-mcp-verify.py" . | trim }}"
if ! printf '%s\n' "$MATRIX_NOTES" | matrix_python "$VERIFY"; then
	echo "warning: verifying this machine's Matrix device failed; the next apply tries again" >&2
	exit 0
fi
: >"$VERIFIED"
echo "notice: this machine's Matrix device is verified" >&2
{{- end }}
