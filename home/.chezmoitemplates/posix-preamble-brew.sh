{{ template "posix-preamble.sh" . }}
# "Needs brew" preamble: posix-preamble.sh plus require_brew, for scripts whose
# entire job is brew work (package lists, casks, taps, brew services). It is
# the brew counterpart of the require_sudo call the dnf/apt scripts open with:
# no brew, no degraded mode, stop now with a clear message.
#
# After this line $HOMEBREW_PREFIX is guaranteed set (brew shellenv exports
# it), brew is on PATH, and on an era-pinned macOS HOMEBREW_NO_AUTO_UPDATE and
# HOMEBREW_NO_INSTALL_FROM_API are already exported. Shared JS and Python
# tooling use this preamble because their selected providers require brew.
require_brew "$(basename "$0")"
{{- if eq .chezmoi.os "linux" }}
# An image build installs what is missing and upgrades nothing, not even
# through an install (DOTFILES_IMAGE_BUILD, docs/hookscripts.md).
if [ -n "${DOTFILES_IMAGE_BUILD:-}" ]; then
	export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_UPGRADE=1
fi
{{- end }}
# These scripts are about to fetch bottles, so the source is picked (asked)
# now rather than at their first `brew install` (brew-mirror-env.sh). brew's
# download queue does not print URLs, so this is the one place an apply's
# output says which host the bottles come from.
_brew_source_pick
if [ "$_BREW_SOURCE" = mirror ]; then
	echo "debug: brew bottles from $HOMEBREW_ARTIFACT_DOMAIN" >&2
elif [ -n "${HOMEBREW_DOCKER_REGISTRY_TOKEN:-}" ]; then
	echo "debug: brew bottles from ghcr.io, authenticated with DOTFILES_GITHUB_TOKEN" >&2
else
	echo "debug: brew bottles from ghcr.io, anonymously" >&2
fi
