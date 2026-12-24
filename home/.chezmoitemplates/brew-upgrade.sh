{{- /* Upgrades brew's outdated formulae and casks, except a brew chezmoi.
       Shared by 00-linux/030-brew-extras (outside Universal Blue's images) and
       brew-packages-macos.sh.

       chezmoi is never upgraded from inside an apply. The hookscripts that
       decrypt (decrypt-import.sh, syncthing-apply.sh) run the chezmoi applying
       them by its own path, .chezmoi.executable, which for brew's chezmoi is
       the versioned one under Cellar, and brew deletes an old keg once the new
       one is in: upgrading chezmoi in the middle of an apply took that path
       away from every script after it, and 155-syncthing failed with "No such
       file or directory" (WSL, 2026-12-02). Upgrade it outside an apply, with
       `brew upgrade chezmoi`. `brew outdated` prints its own progress to
       stderr only, so stdout is the names alone. */ -}}
brew_upgrade_formulae="$(brew outdated --formula --quiet | grep -vx chezmoi || true)"
if [ -n "$brew_upgrade_formulae" ]; then
	# One name per line, none with a space, so the split is intended.
	# shellcheck disable=SC2086
	brew upgrade -q --formula $brew_upgrade_formulae
fi
brew upgrade -q --cask
