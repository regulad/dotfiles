{{- /* For 00-linux/030-brew-extras and brew-extras-macos.sh, in their
       HAS_BREW block right after they install SECONDARY_BINARY_DEPENDENCIES. */}}
	# regulad/tap's builds with our unreleased pull requests, listed above as
	# regulad/tap/<name>@<version>-pr<N>...: keg-only versioned formulae, since
	# their commands are <name>'s (regulad/homebrew-tap's AGENTS.md). Each
	# takes <name>'s place: <name> is uninstalled, and so is any other
	# <name>@...-pr... build, which a build with another set of pull requests
	# leaves behind with its commands linked, and the build linked by force, a
	# link `brew upgrade` keeps. Their tap is trusted first, as a later load of
	# its formulae needs (see the brew-gem note in 00-linux/030-brew-extras).
	for formula in "${SECONDARY_BINARY_DEPENDENCIES[@]}"; do
		case $formula in
		regulad/tap/*@*-pr*) ;;
		*) continue ;;
		esac
		keg=${formula##*/}
		upstream=${keg%%@*}
		brew_trust --tap "${formula%/*}"
		if brew list --formula "$upstream" &>/dev/null; then
			echo "notice: uninstalling $upstream for $formula" >&2
			brew uninstall -q --formula "$upstream"
		fi
		for other in $(brew list --formula -1); do
			case $other in
			"$keg") ;;
			"$upstream"@*-pr*)
				echo "notice: uninstalling $other, which $formula replaces" >&2
				brew uninstall -q --formula "$other"
				;;
			esac
		done
		if [ ! -e "$HOMEBREW_PREFIX/var/homebrew/linked/$keg" ]; then
			echo "notice: linking $formula, which is keg-only, into $HOMEBREW_PREFIX" >&2
			brew link -q --force "$formula"
		fi
	done
