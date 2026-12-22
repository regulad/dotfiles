# Claude Code plugin bootstrap, shared by the linux and macos hooks: it
# installs .chezmoidata/claude-plugins.toml's marketplaces and plugins, into
# the seed on Linux, which that file says the why of, and into Claude Code's
# own home on macOS; the file also says why each plugin is there. The Windows
# half is
# .chezmoiscripts/00-nt/run_onchange_after_810-claude-plugins.cmd, which does
# the same steps against a list of its own, into ~/.claude/plugins. Ongoing
# updates are a separate every-apply pass, claude-plugin-update.sh (168 / 811).
#
# Why this is a script and not part of the ~/.claude.json / settings.json merge
# templates (claude-code-config.json / claude-settings.json): provisioning a
# plugin is not a config write. `claude plugin marketplace add` git-clones a
# repo, and `claude plugin install` fetches an archive and -- for
# command-installed plugins -- runs a marketplace-declared command, which a
# modify_ merge template cannot do. The merge owns the mcpServers slice and
# enabledPlugins; this owns the fetch/install side effects.
#
# Append-only by design: it installs what is declared and never uninstalls.
# Claude auto-installs the official marketplace and dependency plugins on its
# own, so the "the list is the whole truth" prune that the vim/coc/lazy
# scripts run would fight the CLI and churn on every apply.
#
# The list is rendered into this script from the data, so editing it is what
# retriggers this run_onchange pass.

{{ template "claude-plugin-seed.sh" . }}

if ! command -v claude &>/dev/null; then
	echo "notice: claude is not installed, skipping Claude Code plugin bootstrap" >&2
	exit 0
fi
{{- if eq .chezmoi.os "linux" }}
mkdir -p "$seed/marketplaces" "$CLAUDE_CONFIG_DIR"
{{- end }}

known="$(seed_marketplaces)"
for entry in "${MARKETPLACES[@]}"; do
	name="${entry%%|*}"
	src="${entry#*|}"
	local_dir=
	# The data writes a directory under the home directory as "~/...", which
	# this matches as written, and expands below.
	# shellcheck disable=SC2088
	case "$src" in
	"~/"*)
		local_dir="$HOME/${src#"~/"}"
		src="$local_dir"
		;;
	esac
	if printf '%s\n' "$known" | grep -qxF -- "$name"; then
		echo "debug: marketplace $name already configured" >&2
	else
		echo "debug: adding marketplace $name from $src" >&2
		claude plugin marketplace add "$src" || echo "warning: failed to add marketplace $name" >&2
	fi
{{- if eq .chezmoi.os "linux" }}
	# A local marketplace's files stay where they are, and the seed records
	# only their path, which Claude Code doesn't take from a seed: it looks for
	# every marketplace's files in its marketplaces/<name> ("Seed marketplace
	# ... not found under .../marketplaces/, skipping", 2.1.345). A symlink
	# there is enough, and its plugins still load in place.
	if [ -n "$local_dir" ]; then
		link="$seed/marketplaces/$name"
		if [ "$(readlink "$link" 2>/dev/null)" != "$local_dir" ]; then
			if [ -d "$link" ] && [ ! -L "$link" ]; then
				rm -rf "$link"
			fi
			ln -sfn "$local_dir" "$link"
			echo "debug: linked marketplace $name into the seed" >&2
		fi
	fi
{{- end }}
done

have="$(seed_plugins)"
for entry in "${PLUGINS[@]}"; do
	if printf '%s\n' "$have" | grep -qxF -- "$entry"; then
		echo "debug: plugin $entry already installed" >&2
	else
		echo "debug: installing plugin $entry" >&2
		# -y is required off-TTY and auto-accepts any marketplace-declared
		# install command; all sources here are plain git repos.
		claude plugin install "$entry" -y || echo "warning: failed to install $entry" >&2
	fi
done
