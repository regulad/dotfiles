# Puts Cargo's registry tokens into the system keychain where it has one
# (.chezmoitemplates/cargo-credential-provider: macOS's Keychain, the Secret
# Service on a Linux desktop), so no token sits in ~/.cargo/credentials.toml:
# the crate mirror's, signing in to repo.regulad.xyz as nx-dotfiles
# (.chezmoidata/nexus.toml), and crates.io's, from Bitwarden. Each goes to
# `cargo login` on stdin through a quoted here-document, never as an
# argument, which other processes could read. Shared by
# 00-{linux,macos}/111-cargo-keychain; run_onchange_, since the tokens are
# rendered in, so they run again when one changes. 111: after 110-rust-tooling.
{{- $provider := includeTemplate "cargo-credential-provider" . }}
{{- if eq $provider "cargo:token" }}
echo "debug: Cargo keeps its tokens in credentials.toml here ({{ $provider }}), so none go to a keychain" >&2
{{- else }}
{{-   $nexus := include .nexus.secret | decrypt | fromJson }}
{{-   if includeTemplate "cargo-mirror-enabled" . }}
cargo login --registry {{ .cargoMirror.name }} <<'CARGO_TOKEN' >/dev/null
{{ printf "Basic %s" (printf "%s:%s" $nexus.username $nexus.password | b64enc) }}
CARGO_TOKEN
echo "notice: put the {{ .cargoMirror.name }} token into the keychain ({{ $provider }})" >&2
{{-   end }}
cargo login --registry crates-io <<'CARGO_TOKEN' >/dev/null
{{ (bitwardenFields "item" "crates.io").chezmoi.value }}
CARGO_TOKEN
echo "notice: put the crates-io token into the keychain ({{ $provider }})" >&2
{{- end }}
