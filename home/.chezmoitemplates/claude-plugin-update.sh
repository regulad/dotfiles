# Update pass for Claude Code plugins; runs on every apply, shared verbatim by
# the linux and macos hooks. The Windows half is
# .chezmoiscripts/00-nt/run_after_811-claude-plugin-update.cmd. Installation and
# the declared list live in the bootstrap (167 / 810) and
# .chezmoidata/claude-plugins.toml, except for the Mac's xcode below;
# otherwise this pass only moves what is installed forward: the seed's on
# Linux, Claude Code's own home's on macOS. A session already
# running keeps what it loaded, and takes an update at its next start.

{{ template "claude-plugin-seed.sh" . }}

if ! command -v claude &>/dev/null; then
	echo "notice: claude is not installed, skipping Claude Code plugin update" >&2
	exit 0
fi
# An image build installs what is missing and upgrades nothing
# (DOTFILES_IMAGE_BUILD, docs/hookscripts.md): the plugins stay as the
# bootstrap installed them.
if [ -n "${DOTFILES_IMAGE_BUILD:-}" ]; then
	echo "debug: an image build updates no Claude Code plugin" >&2
	exit 0
fi

{{- if eq .chezmoi.os "linux" }}
# What a host installed into Claude Code's own plugins directory before the
# seed: a clone of each marketplace and a copy of each plugin, which the
# seed's replace. Claude Code points a marketplace of its own at the seed's
# copy of the same name as it starts, and the clone, and the copies of the
# seed's plugins from it, are then removed. Anything else there stays: a
# plugin installed by hand, the plugins' data, what Claude Code writes as it
# runs. Until Claude Code has started once, its own still name the clones.
own="$HOME/.local/state/claude/plugins"
if [ -f "$own/known_marketplaces.json" ]; then
	for entry in "${MARKETPLACES[@]}"; do
		name="${entry%%|*}"
		grep -qF -- "\"installLocation\": \"$seed/marketplaces/$name\"" "$own/known_marketplaces.json" || continue
		if [ -e "$own/marketplaces/$name" ]; then
			rm -rf "$own/marketplaces/$name"
			echo "notice: removed Claude Code's own clone of marketplace $name, which the seed has" >&2
		fi
		for plugin in "${PLUGINS[@]}"; do
			[ "${plugin#*@}" = "$name" ] || continue
			if [ -d "$own/cache/$name/${plugin%@*}" ]; then
				rm -rf "$own/cache/$name/${plugin%@*}"
				echo "notice: removed Claude Code's own copy of plugin $plugin, which the seed has" >&2
			fi
		done
		rmdir "$own/cache/$name" 2>/dev/null || true
	done
fi
{{- end }}

echo "debug: updating Claude Code marketplaces" >&2
claude plugin marketplace update || echo "warning: marketplace update failed" >&2
{{- if and (eq .chezmoi.os "darwin") (ge (int .macos.major) 26) }}

# xcode (claude-plugins-official) is Apple's skills and Xcode's MCP bridge.
# Its marketplace entry builds it from the installed Xcode (`xcrun agent plugin
# path`), which needs Xcode 27, from macOS 26 on. Xcode arrives by hand
# (060-mac-app-store leaves it alone), at any time, so it is installed here on
# every apply once it is there, rather than by the bootstrap's one run per list
# change. Its server and skills need Xcode's MCP server in headless mode,
# which 171-xcode-mcp-server turns on; Xcode still asks about each agent.
PLUGINS+=("xcode@claude-plugins-official")
if ! seed_plugins | grep -qxF -- "xcode@claude-plugins-official"; then
	xcode_major="$(xcodebuild -version 2>/dev/null | awk 'NR == 1 { split($2, v, "."); print v[1] }')"
	if [ "${xcode_major:-0}" -ge 27 ] 2>/dev/null; then
		echo "debug: installing plugin xcode@claude-plugins-official" >&2
		claude plugin install xcode@claude-plugins-official -y || echo "warning: failed to install xcode@claude-plugins-official" >&2
	else
		echo "debug: no Xcode 27 or later, skipping the xcode plugin" >&2
	fi
fi
{{- end }}

# `claude plugin update` needs an explicit plugin (there is no update-all); a
# plugin a given machine failed to install is skipped. It reports "restart
# required to apply", which is expected here.
have="$(seed_plugins)"
for entry in "${PLUGINS[@]}"; do
	if printf '%s\n' "$have" | grep -qxF -- "$entry"; then
		echo "debug: updating plugin $entry" >&2
		claude plugin update "$entry" || echo "warning: failed to update $entry" >&2
	fi
done

{{- if eq .chezmoi.os "linux" }}
# One version of each plugin in the seed, the one its installed_plugins.json
# names: an update leaves the one before beside it, as it would in Claude
# Code's own directory for its running sessions, and from a seed Claude Code
# then loads neither (claude-plugins.toml). A session started before this
# loses the files of the version it loaded.
if [ -f "$seed/installed_plugins.json" ]; then
	for version_dir in "$seed"/cache/*/*/*/; do
		[ -d "$version_dir" ] || continue
		version_dir="${version_dir%/}"
		rel="${version_dir#"$seed"/}"
		if ! grep -qF -- "/$rel\"" "$seed/installed_plugins.json"; then
			rm -rf "$version_dir"
			echo "debug: removed $rel from the seed, which an update replaced" >&2
		fi
	done
fi
{{- end }}
