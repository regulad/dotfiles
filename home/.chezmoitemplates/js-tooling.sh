{{- $era := "mainline" }}
{{- if eq .chezmoi.os "darwin" }}
{{- $pin := index .brewTiers.legacy (printf "%s-%s" .macos.series .chezmoi.arch) | default dict }}
{{- $era = get $pin "era" | default "mainline" }}
{{- end }}
brew install -q pnpm

# Every pnpm command here runs cut off from the terminal: a global install or
# update asks to approve builds and agent skills when stdin is one,
# dangerouslyAllowAllBuilds or not (pnpm 12.30.1,
# crates/cli/src/confirm_prompt.rs), and a dependency's script can open
# /dev/tty.
{{ template "without-tty.sh" . }}

# pnpm 11 moved its global binaries into PNPM_HOME/bin. Older pinned pnpm
# releases require PNPM_HOME itself on PATH before any global command works.
{{- if eq .chezmoi.os "darwin" }}
export PNPM_HOME="${PNPM_HOME:-$HOME/Library/pnpm}"
{{- else }}
export PNPM_HOME="${PNPM_HOME:-$HOME/.local/share/pnpm}"
{{- end }}
PNPM_MAJOR="$(without_tty pnpm --version | cut -d. -f1)"
if [ "$PNPM_MAJOR" -ge 11 ]; then
	PNPM_BIN="$PNPM_HOME/bin"
else
	PNPM_BIN="$PNPM_HOME"
fi
case ":$PATH:" in
	*":$PNPM_BIN:"*) ;;
	*) export PATH="$PNPM_BIN:$PATH" ;;
esac
mkdir -p "$PNPM_BIN"

{{- if eq .chezmoi.os "linux" }}
# pnpm's store in the XDG cache directory, and Puppeteer's browsers in the XDG
# data directory, as .commonprofile has them for every shell (keep the two
# together; docs/containers.md, "Writes at run time"), on Linux alone, as the
# state/config split is: an image's stages run
# without it.
export pnpm_config_store_dir="${XDG_CACHE_HOME:-$HOME/.cache}/pnpm/store"
if [ "$PNPM_MAJOR" -lt 11 ]; then
	export npm_config_store_dir="$pnpm_config_store_dir"
fi
# Global packages keep their files under $PNPM_HOME, not in pnpm 11's global
# virtual store inside the store: a container's empty ~/.cache would hide them,
# and go-ios' postinstall renames its binary into $PNPM_HOME, which fails where
# the store is on a file system of its own, as in an image build.
export pnpm_config_enable_global_virtual_store=false
export PUPPETEER_CACHE_DIR="$HOME/.local/share/puppeteer"
{{- end }}

# Global packages' dependencies run their build scripts, with nothing to
# approve. pnpm 11 and later read pnpm_config_*, 10 only npm_config_*, and
# older ones run them anyway. Through the environment, as pnpm 12 deprecates
# setting it in the global directory's pnpm-workspace.yaml.
export pnpm_config_dangerously_allow_all_builds=true
if [ "$PNPM_MAJOR" -lt 11 ]; then
	export npm_config_dangerously_allow_all_builds=true
fi

# No agent skills from global packages: pnpm 12.30 would link them into
# ~/.agent/skills, ~/.claude/skills and others once approved, beside the copy
# Playwright's own installer makes below. An empty skills.dirs turns that off.
# The links it made before go too: pnpm stops every global install at one it no
# longer records, as after the global packages moved
# (ERR_PNPM_AGENT_SKILL_PATH_OCCUPIED).
export pnpm_config_skills_dirs='[]'
for skill_link in "$HOME"/{.agent,.agents,.claude,.cursor,.gemini,.github}/skills/*; do
	case "$(readlink "$skill_link" 2>/dev/null)" in
		*pnpm/*/node_modules/*) rm "$skill_link" ;;
	esac
done

# The packages are .chezmoidata/pnpm-tools.toml, shared with
# 00-nt/570-pnpm-tooling: brew's formula or cask where this era has one,
# pnpm's package otherwise.
BREW_JS_TOOLS=()
BREW_PNPM_REPLACEMENTS=()
PNPM_CLI_PACKAGES=()
{{- $casks := list }}
{{- $brewMermaid := false }}
{{- $platform := printf "%s/%s" .chezmoi.os .chezmoi.arch }}
{{- range .pnpmTools.packages }}
{{-   $os := get . "os" }}
{{-   $skip := get . "skip" | default list }}
{{-   $macosMin := get . "macosMin" | default 0 }}
{{-   if and (or (not $os) (has $.chezmoi.os $os)) (has $platform $skip) }}
echo "notice: not installing {{ .pnpm }}, which has no build for {{ $platform }} (skip in .chezmoidata/pnpm-tools.toml)" >&2
{{-   else if and (or (not $os) (has $.chezmoi.os $os)) (eq $.chezmoi.os "darwin") (lt (int $.macos.major) (int $macosMin)) }}
echo "notice: not installing {{ .pnpm }}, which needs macOS {{ $macosMin }} or later (macosMin in .chezmoidata/pnpm-tools.toml)" >&2
{{-   else if or (not $os) (has $.chezmoi.os $os) }}
{{-     $provider := dict "tool" . "era" $era "os" $.chezmoi.os "macosMajor" $.macos.major }}
{{-     $cask := includeTemplate "tool-brew-provider" (merge (dict "field" "brewCask") $provider) | trim }}
{{-     $formula := includeTemplate "tool-brew-provider" (merge (dict "field" "brew") $provider) | trim }}
{{-     if $cask }}
{{-       $casks = append $casks $cask }}
BREW_PNPM_REPLACEMENTS+=({{ quote .pnpm }})
{{-     else if $formula }}
BREW_JS_TOOLS+=({{ $formula }})
BREW_PNPM_REPLACEMENTS+=({{ quote .pnpm }})
{{-       if eq .pnpm "@mermaid-js/mermaid-cli" }}
{{-         $brewMermaid = true }}
{{-       end }}
{{-     else }}
PNPM_CLI_PACKAGES+=({{ printf "%s@%s" .pnpm (get . "version" | default "latest") | quote }})
{{-     end }}
{{-   end }}
{{- end }}
brew install -q --formula "${BREW_JS_TOOLS[@]}"
{{- if $casks }}
brew install -q --cask {{ join " " $casks }}
{{- end }}
{{- if $brewMermaid }}

# Homebrew omits Puppeteer's browser download; its own mmdc test expects
# "Could not find Chrome". Preserve the working renderer the pnpm install
# provided by running this formula's bundled, version-matched installer.
# It reuses Puppeteer's user cache on subsequent applies.
mermaid_puppeteer="$(brew --prefix mermaid-cli)/libexec/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/puppeteer"
if [ -f "$mermaid_puppeteer/install.mjs" ]; then
	node "$mermaid_puppeteer/install.mjs"
elif [ -f "$mermaid_puppeteer/install.js" ]; then
	node "$mermaid_puppeteer/install.js"
else
	echo "error: mermaid-cli's Puppeteer browser installer is missing" >&2
	exit 1
fi
{{- end }}

# Global removals can also run lifecycle scripts for retained dependencies.
# Configure go-ios' npm-style prefix before any pnpm transaction.
PNPM_GLOBAL_DIR="$(without_tty pnpm root -g)"

{{- if eq .chezmoi.os "linux" }}
# Global packages installed from another store, $PNPM_HOME/store before it
# moved, which pnpm refuses to work on from this one (ERR_PNPM_UNEXPECTED_STORE):
# each records its store in its node_modules/.modules.yaml (pnpm 11 and later
# keep one directory per package under $PNPM_HOME/global, earlier ones one for
# them all). They are installed again, once, at the versions they have, and
# the old store goes.
if [ -d "$PNPM_HOME/global" ] \
	&& grep -rhs --include=.modules.yaml '"\{0,1\}storeDir"\{0,1\}:' "$PNPM_HOME/global" \
		| grep -vqF "$pnpm_config_store_dir"; then
	pnpm_moved="$(python3 -c 'import json,sys; print("\n".join(sorted({name + "@" + dep.get("version", "latest") for project in json.loads(sys.argv[1]) for name, dep in project.get("dependencies", {}).items()})))' "$(without_tty pnpm list -g --depth 0 --json 2>/dev/null || echo '[]')")"
	echo "notice: installing the global pnpm packages again from the store in $pnpm_config_store_dir: $(printf '%s\n' "$pnpm_moved" | tr '\n' ' ')" >&2
	rm -rf "$PNPM_HOME/global"
	if [ -n "$pnpm_moved" ]; then
		# shellcheck disable=SC2086 # one package per word
		without_tty pnpm i -g $pnpm_moved
	fi
fi
# The old store goes once no global package records it: after the move above,
# or on the next run where the move failed partway.
if [ -d "$PNPM_HOME/store" ] && [ "$PNPM_HOME/store" != "$pnpm_config_store_dir" ] \
	&& ! grep -rqsF --include=.modules.yaml "$PNPM_HOME/store" "$PNPM_HOME/global"; then
	rm -rf "$PNPM_HOME/store"
	echo "notice: removed pnpm's old store, $PNPM_HOME/store" >&2
fi
{{- end }}
mkdir -p "$PNPM_GLOBAL_DIR"
# The build setting's former home, which pnpm 12 warns about.
if grep -qs '^dangerouslyAllowAllBuilds:' "$PNPM_GLOBAL_DIR/pnpm-workspace.yaml"; then
	without_tty pnpm -C "$PNPM_GLOBAL_DIR" config delete --location project dangerouslyAllowAllBuilds
fi
export npm_config_prefix="$(dirname "$(without_tty pnpm bin -g)")"

# Only remove pnpm copies after their Homebrew replacements succeeded.
# Parse the dependency keys, not the presentation of `pnpm list`'s text tree.
pnpm_installed_json="$(without_tty pnpm list -g --depth 0 --json)"
pnpm_installed="$(python3 -c 'import json,sys; print("\n".join(sorted({name for project in json.loads(sys.argv[1]) for name in project.get("dependencies", {})})))' "$pnpm_installed_json")"
for package in "${BREW_PNPM_REPLACEMENTS[@]}"; do
	if printf '%s\n' "$pnpm_installed" | grep -Fxq "$package"; then
		without_tty pnpm remove -g "$package"
	fi
done

# An image build installs what is missing and upgrades nothing
# (DOTFILES_IMAGE_BUILD, docs/hookscripts.md): a package that is there keeps
# its version, `@latest` included.
if [ -n "${DOTFILES_IMAGE_BUILD:-}" ]; then
	pnpm_missing=()
	for spec in "${PNPM_CLI_PACKAGES[@]}"; do
		if ! printf '%s\n' "$pnpm_installed" | grep -Fxq "${spec%@*}"; then
			pnpm_missing+=("$spec")
		fi
	done
	if [ "${#pnpm_missing[@]}" -gt 0 ]; then
		without_tty pnpm i -g "${pnpm_missing[@]}"
	else
		echo "debug: every pnpm package is installed already" >&2
	fi
else
	without_tty pnpm i -g "${PNPM_CLI_PACKAGES[@]}"
	without_tty pnpm update --global
fi

# Playwright's CLI keeps its skill in the package. `install --skills -g` copies
# that into ~/.claude/skills (Claude Code's), and with =agents into
# ~/.agents/skills (Codex's), so it matches the CLI just updated. -g skips what
# a plain `install` also does: a workspace in the current directory and a
# browser download.
if command -v playwright-cli >/dev/null 2>&1; then
	echo "debug: installing Playwright's skill for Claude Code and Codex" >&2
	playwright-cli install --skills -g >/dev/null || echo "warning: could not install Playwright's skill for Claude Code" >&2
	playwright-cli install --skills=agents -g >/dev/null || echo "warning: could not install Playwright's skill for Codex" >&2
fi

export DENO_INSTALL="$HOME/.deno"
export PATH="$DENO_INSTALL/bin:$PATH"
