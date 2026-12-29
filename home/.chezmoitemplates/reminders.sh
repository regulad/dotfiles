# Reminders for the per-machine sign-ins chezmoi cannot do itself, shared by
# the linux and macos hooks; Windows half:
# .chezmoiscripts/00-nt/run_after_999-reminders.cmd. Numbered last so they are
# the final lines of an apply. Each is checked first and only mentioned while
# still outstanding. Every probe reads /dev/null: none of them needs input, and
# a `cf` that is brew's unrelated timestamp filter would otherwise sit on stdin.

if command -v claude &>/dev/null; then
	if claude auth status >/dev/null 2>&1 </dev/null; then
		echo "debug: Claude Code is signed in" >&2
	else
		echo "notice: Claude Code is not signed in; start claude and run /login" >&2
	fi
else
	echo "debug: claude is not installed, skipping its sign-in reminder" >&2
fi

# The cloudflare plugin's MCP server signs in with OAuth, once per machine and
# per tool, so Claude Code and Codex are each checked. Neither probe connects to
# every configured server; a missing plugin simply matches nothing.
if command -v claude &>/dev/null &&
	claude mcp get plugin:cloudflare:cloudflare 2>/dev/null </dev/null | grep -qF 'Needs authentication'; then
	echo "notice: Claude Code is not signed in to Cloudflare's MCP server; run /mcp in claude and authenticate plugin:cloudflare:cloudflare" >&2
fi

# Pangram's MCP server takes OAuth alone too, once per machine and per tool.
if command -v claude &>/dev/null &&
	claude mcp get pangram 2>/dev/null </dev/null | grep -qF 'Needs authentication'; then
	echo "notice: Claude Code is not signed in to Pangram's MCP server; run /mcp in claude and authenticate pangram" >&2
fi

# Starting codex once both signs it in and syncs OpenAI's curated plugin
# marketplace, which codex-plugins.sh installs the vercel plugin from.
if command -v codex &>/dev/null; then
	if ! codex login status >/dev/null 2>&1 </dev/null; then
		echo "notice: Codex is not signed in; run codex once and sign in" >&2
	elif ! codex plugin marketplace list 2>/dev/null </dev/null | grep -qE '^openai-(api-)?curated '; then
		echo "notice: Codex has not synced its curated plugin marketplace; run codex once, then re-apply to install the vercel plugin" >&2
	else
		echo "debug: Codex is signed in and has its curated plugin marketplace" >&2
	fi
	if codex mcp list 2>/dev/null </dev/null | grep -qE '^cloudflare[[:space:]].*Not logged in'; then
		echo "notice: Codex is not signed in to Cloudflare's MCP server; run codex mcp login cloudflare" >&2
	fi
	if codex mcp list 2>/dev/null </dev/null | grep -qE '^pangram[[:space:]].*Not logged in'; then
		echo "notice: Codex is not signed in to Pangram's MCP server; run codex mcp login pangram" >&2
	fi
else
	echo "debug: codex is not installed, skipping its reminder" >&2
fi

# `cf auth whoami` exits 0 either way and prints JSON; "authenticated" is
# false when there is neither a stored login nor CLOUDFLARE_API_TOKEN.
if command -v cf &>/dev/null; then
	if cf auth whoami 2>/dev/null </dev/null | grep -qF '"authenticated": true'; then
		echo "debug: cf is signed in" >&2
	else
		echo "notice: cf is not signed in; run cf auth login" >&2
	fi
else
	echo "debug: cf is not installed, skipping its sign-in reminder" >&2
fi

# ant (go-tools.toml) takes an API key only from ANTHROPIC_API_KEY or stdin,
# and its profiles hold only an OAuth sign-in or a federation rule, so there is
# no file for a key from Bitwarden. `ant auth status` reports, not checks: it
# exits 0 either way, and its Base URL, Organization and Workspace blocks have
# an (active) row even when signed out. A credential in use is an (active) row
# in its Credentials block, which runs from that heading to the next blank line
# (ant 2.16.0).
if command -v ant &>/dev/null; then
	if ant auth status 2>/dev/null </dev/null |
		awk '/^Credentials$/ { c = 1; next } /^$/ { c = 0 } c && /\(active\)/ { f = 1 } END { exit !f }'; then
		echo "debug: ant is signed in" >&2
	else
		echo "notice: ant is not signed in; run ant auth login" >&2
	fi
else
	echo "debug: ant is not installed, skipping its sign-in reminder" >&2
fi

# Every way of signing oci in -- setup bootstrap, setup config, session
# authenticate -- writes its config file, ~/.oci/config unless
# OCI_CLI_CONFIG_FILE points elsewhere, so that file is the check. No `oci`
# call: the CLI takes a couple of seconds just to start.
if command -v oci &>/dev/null; then
	if [ -s "${OCI_CLI_CONFIG_FILE:-$HOME/.oci/config}" ]; then
		echo "debug: oci has a config" >&2
	else
		echo "notice: log into \`oci\`" >&2
	fi
else
	echo "debug: oci is not installed, skipping its sign-in reminder" >&2
fi

# `ask configure` saves the Login with Amazon tokens into ~/.ask/cli_config,
# which chezmoi seeds without any (.chezmoitemplates/ask-cli-config.json), so a
# refresh token there is the check. No `ask` call, as with oci.
if command -v ask &>/dev/null; then
	if grep -qF '"refresh_token"' "$HOME/.ask/cli_config" 2>/dev/null; then
		echo "debug: ask-cli is signed in" >&2
	else
		echo "notice: log in with ASK-CLI; run ask configure" >&2
	fi
else
	echo "debug: ask is not installed, skipping its sign-in reminder" >&2
fi
