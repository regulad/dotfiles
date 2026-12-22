# The environment claude-plugins.sh and claude-plugin-update.sh run Claude
# Code's CLI in. On Linux, against the seed, the plugins directory Claude Code
# reads without writing to (CLAUDE_CODE_PLUGIN_SEED_DIR, .commonprofile),
# which they build and update as an ordinary one: the state/config split is
# Linux's alone, in preparation for containers. CLAUDE_CODE_PLUGIN_CACHE_DIR
# names a plugins directory, not only its cache.
# .chezmoidata/claude-plugins.toml says what the seed holds and how Claude
# Code takes it. On macOS, against Claude Code's own home, ~/.claude, as
# Windows' 810 and 811 are.
{{- if eq .chezmoi.os "linux" }}
#
# With a configuration directory of their own: `marketplace add` and `install`
# record what they did in its settings.json (extraKnownMarketplaces,
# enabledPlugins) and .claude.json, which in Claude Code's own home,
# ~/.local/state/claude, a container starts without, and where settings.json
# is a symlink Claude Code would replace. dotfiles' settings enable the
# plugins instead (claude-settings.json). It is beside the seed, as only an
# apply writes either. CLAUDE_CODE_PLUGIN_SEED_DIR is unset, so that the CLI
# builds the seed rather than reading it.
export CLAUDE_CODE_PLUGIN_CACHE_DIR="$HOME/{{ .claudePlugins.seed }}"
export CLAUDE_CONFIG_DIR="$HOME/{{ .claudePlugins.build }}"
unset CLAUDE_CODE_PLUGIN_SEED_DIR
seed="$CLAUDE_CODE_PLUGIN_CACHE_DIR"
{{- end }}

# The marketplaces and plugins the seed holds, from the data: each marketplace
# as "name|source", each plugin as "plugin@marketplace".
MARKETPLACES=(
{{- range $name, $source := .claudePlugins.marketplaces }}
	{{ printf "%s|%s" $name $source | quote }}
{{- end }}
)
PLUGINS=(
{{- range .claudePlugins.plugins }}
	{{ . | quote }}
{{- end }}
)

# The marketplaces the seed has, one name a line, and its plugins, one
# "plugin@marketplace" a line. `marketplace list` and `plugin list` print each
# on a line of its own, after a marker, with lines of detail below it, such as
# a marketplace's source, which can hold another's name (a home directory's
# path holds the user's).
seed_marketplaces() {
	claude plugin marketplace list 2>/dev/null | awk 'NF == 2 && $2 !~ /:$/ { print $2 }'
}
seed_plugins() {
	claude plugin list 2>/dev/null | awk 'NF == 2 && $2 ~ /@/ { print $2 }'
}
