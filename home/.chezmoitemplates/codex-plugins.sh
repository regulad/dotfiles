# Codex CLI plugin bootstrap, shared by Linux and macOS; Windows counterpart:
# .chezmoiscripts/00-nt/run_after_812-codex-plugins.cmd.
# Run on every apply so a missing/older Codex, or a curated marketplace Codex
# has not synced yet, can be retried on the next apply.
# Append-only: leave other plugins and the CLI-owned configuration alone.
if ! command -v codex &>/dev/null; then
	echo "notice: codex is not installed, skipping Codex plugin bootstrap" >&2
	exit 0
fi
if ! codex plugin add --help >/dev/null 2>&1; then
	echo "warning: update Codex to a version supporting 'plugin add' to install plugins" >&2
	exit 0
fi

# Git marketplaces added here, "name|add-source":
#   wakatime    https://wakatime.com/codex-cli-plugin -- the plugin reads
#               ~/.wakatime.cfg, already provisioned by this repository.
#   cloudflare  https://github.com/cloudflare/skills#codex
#   onesignal   https://github.com/OneSignal/onesignal-agent-plugin#install-in-codex
#   googlechrome https://github.com/GoogleChrome/modern-web-guidance
# and the others claude-plugins.sh takes from their makers, under the names
# their Codex manifests give: MicrosoftDocs' is microsoftdocs-local there.
# trailofbits has no Codex manifest; Codex reads its Claude one, as its README
# says. chrome-devtools-plugins is left out: its plugin's server runs npx with
# --prefix ${CLAUDE_PLUGIN_DATA}, which only Claude Code fills in, so Codex has
# the server itself in dot_codex/modify_private_config.toml instead. So has
# Firefox's: mozilla/firefox-mcp has no Codex marketplace.
MARKETPLACES=(
	"wakatime|wakatime/codex-cli-wakatime"
	"cloudflare|cloudflare/skills"
	"onesignal|OneSignal/onesignal-agent-plugin"
	"googlechrome|GoogleChrome/modern-web-guidance"
	"microsoftdocs-local|MicrosoftDocs/mcp"
	"trailofbits|trailofbits/skills"
	"astral-sh|astral-sh/agent-plugins"
	"docker|docker/skills"
	"typescript-skills|microsoft/typescript-skills"
	"android-skills|android/skills"
)
# "plugin|marketplace". The marketplace "curated" stands for OpenAI's curated
# one, resolved below. vercel comes from there because that is where Vercel's
# installer (`npx plugins add vercel/vercel-plugin`) sends Codex; the repo has
# no Codex marketplace of its own.
#
# onesignal comes from OneSignal's marketplace, the curated one having no copy.
# Its MCP server takes OAuth only and is left signed out, as in Claude Code
# (claude-plugins.sh); OneSignal's README says `codex mcp login onesignal`
# fails against it for now, so in Codex the plugin is its skills.
#
# modern-web-guidance comes from Google Chrome's marketplace, the curated one
# having no copy. It is skills only, as in Claude Code (claude-plugins.sh).
# Its marketplace entry's authPolicy is ON_INSTALL too, like the curated
# supabase plugin's below, but with no ChatGPT app behind it there is nothing
# to sign in to, and Codex offers its skills straight after `plugin add`.
#
# The Trail of Bits plugins are claude-plugins.sh's, less insecure-defaults,
# which is only a slash command, and Codex takes no commands from a Claude
# plugin. Codex gets astral's skills but not its language server.
#
# The curated supabase plugin is left out: its authPolicy is ON_INSTALL, so
# Codex withholds its skills until its ChatGPT app is signed in to, on every
# machine. Supabase's server is configured directly with the Bitwarden token
# in dot_codex/modify_private_config.toml instead.
#
# Figma's is left out too. The curated figma plugin is a ChatGPT app with the
# same ON_INSTALL authPolicy. Figma's server takes OAuth only, and
# `codex mcp login figma` fails against it on Windows
# (https://github.com/openai/codex/issues/58160), so a direct entry would have
# no way to sign in either. Claude Code has it from its plugin
# (claude-plugins.sh).
PLUGINS=(
	"codex-cli-wakatime|wakatime"
	"cloudflare|cloudflare"
	"vercel|curated"
	"onesignal|onesignal"
	"modern-web-guidance|googlechrome"
	"microsoft-docs|microsoftdocs-local"
	"c-review|trailofbits"
	"rust-review|trailofbits"
	"modern-cpp|trailofbits"
	"static-analysis|trailofbits"
	"sharp-edges|trailofbits"
	"variant-analysis|trailofbits"
	"differential-review|trailofbits"
	"supply-chain-risk-auditor|trailofbits"
	"testing-handbook-skills|trailofbits"
	"property-based-testing|trailofbits"
	"dwarf-expert|trailofbits"
	"yara-authoring|trailofbits"
	"astral|astral-sh"
	"docker-skills|docker"
	"typescript|typescript-skills"
	"android-skills|android-skills"
)

failed=
# Capture output first so a failed list cannot be mistaken for an empty list.
if marketplaces=$(codex plugin marketplace list); then
	for entry in "${MARKETPLACES[@]}"; do
		name="${entry%%|*}"
		src="${entry#*|}"
		if ! printf '%s\n' "$marketplaces" | grep -q "^$name "; then
			echo "debug: adding Codex marketplace $name from $src" >&2
			codex plugin marketplace add "$src" || failed=1
		fi
	done
else
	failed=1
fi

# Codex clones OpenAI's curated marketplace (github.com/openai/plugins) by
# itself on an interactive start, and names it openai-curated under a ChatGPT
# login, openai-api-curated otherwise. Before that first start there is
# nothing to install from.
curated=
for name in openai-curated openai-api-curated; do
	if printf '%s\n' "$marketplaces" | grep -q "^$name "; then
		curated=$name
		break
	fi
done

for entry in "${PLUGINS[@]}"; do
	plugin="${entry%%|*}"
	marketplace="${entry#*|}"
	if [ "$marketplace" = curated ]; then
		if [ -z "$curated" ]; then
			echo "notice: Codex has not synced its curated marketplace yet, skipping $plugin; start codex once and re-apply" >&2
			continue
		fi
		marketplace=$curated
	fi
	# JSON output excludes uninstalled plugins unless --available is supplied.
	if ! plugins=$(codex plugin list --marketplace "$marketplace" --json); then
		failed=1
		continue
	fi
	if ! printf '%s\n' "$plugins" | grep -qF -- "\"$plugin@$marketplace\""; then
		echo "debug: installing Codex plugin $plugin@$marketplace" >&2
		codex plugin add "$plugin@$marketplace" || failed=1
	fi
done
# Codex may request review/trust of plugin hooks on the next interactive start.

if [ -n "$failed" ]; then
	echo "error: Codex plugin bootstrap failed; next apply will retry" >&2
	exit 1
fi
