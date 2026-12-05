{{ template "posix-preamble.sh" . }}
# Homebrew installer, shared verbatim by 00-macos/005-homebrew.sh and
# 00-linux/005-homebrew.sh -- and by 00-macos/006-homebrew-x86.sh, which
# renders it with brewArch=amd64 to lay the Rosetta brew down in /usr/local on
# Apple Silicon (BREW_SECONDARY=1; docs/rosetta-brew.md). That one is always
# era-pinned, from the "<series>-amd64" rows of brew-tiers.toml: the upstream
# installer refuses x86_64 outright since Homebrew/install e078684
# (2026-09-04). This used to live in posix-preamble.sh, which
# every hookscript inlines -- so whichever script chezmoi happened to run first
# on a brew-less host did the installing, and the installer's own environment
# (pinned refs, launchctl PATH) had nowhere to live. Now it is one script that
# runs before anything that includes posix-preamble-brew.sh, and it is a
# run_after_ rather than run_once_ so a host whose brew was removed gets it
# back on the next apply.
#
# Two modes, decided by .chezmoidata/brew-tiers.toml via the preamble:
#
#  mainline  (BREW_ERA_PINNED=0): the current upstream installer, current
#            brew, formulae from the JSON API. Every Linux host and every macOS
#            that mainline Homebrew still ships bottles for.
#
#  era-pinned (BREW_ERA_PINNED=1): a macOS that upstream has demoted to
#            source-only. Mainline brew would still *run* there, but without
#            bottles every `brew install` is a from-source build that may not
#            succeed. The bottles built while that OS was supported are still
#            on ghcr.io, so brew is laid down here BY HAND -- no upstream
#            installer: none of them pins a ref (they reset to the moving
#            branch or the newest tag), all of them end with `brew update`,
#            and the older ones clone homebrew-core from a branch that no
#            longer exists. What the installer does is small and stable, and
#            is reproduced below: the prefix directories with their
#            ownership, a git clone of Homebrew/brew checked out at the last
#            release that treated this OS as fully supported, and the Intel
#            bin/brew symlink (the Command Line Tools are 003-macos-prereqs'
#            job on every Mac, pinned or not). Then homebrew/core and
#            homebrew/cask are laid down as single-commit checkouts of the
#            era's commit for each. From then on
#            HOMEBREW_NO_AUTO_UPDATE keeps brew from moving itself and
#            HOMEBREW_NO_INSTALL_FROM_API makes it read those local taps
#            instead of the API, which only describes today's bottles. The
#            preamble exports both for every hookscript; .commonprofile does
#            it for interactive shells and turns `brew update` into a warning.
#
# No sudo: brew lives under /opt/homebrew, /usr/local or /home/linuxbrew, all
# of which need root to create, and the system instance's 005-homebrew-prefix
# (.chezmoitemplates/homebrew-prefix.sh) makes them as root at the start of
# the apply and gives them to this user. This only installs into them. There
# is no rootless mode -- Homebrew's own is unsupported, and it used to be a
# source of half-working hosts here.

if [ "$(uname -s)" != "Darwin" ] && [ "$(uname -s)" != "Linux" ]; then
	echo "notice: not Darwin or Linux, nothing to install" >&2
	exit 0
fi

if [ "$IS_ATOMIC" -eq 1 ] && ! load_brew; then
	# Bluefin lays brew down itself, via brew-setup.service on first boot, into
	# the same /var/home/linuxbrew prefix the upstream installer would use.
	# Running the installer here would race that unit. 022-brew-packages.sh
	# refuses with a pointer to `systemctl status brew-setup.service` if it
	# still hasn't landed by the time packages are due.
	echo "notice: atomic host, leaving brew to brew-setup.service" >&2
	exit 0
fi

# The brew git repo, found WITHOUT running brew: the layout is fixed -- the
# prefix itself on Apple Silicon, $prefix/Homebrew on Intel and Linux -- and
# a brew invocation is not always possible (a stray `brew update` on a 10.x
# host leaves a checkout that refuses to start there).
brew_repo_path() {
	if [ "$(uname -s)" = "Darwin" ] && [ "$(uname -m)" = "arm64" ]; then
		printf '%s\n' "$CHEZMOI_HOMEBREW_PREFIX"
	else
		printf '%s\n' "$CHEZMOI_HOMEBREW_PREFIX/Homebrew"
	fi
}

# Two halves, because of what sits between them. The brew repo is pinned
# with git alone, by path; only then is brew loaded and asked to pin the
# taps.
# Every pinned checkout is SHALLOW: one commit, fetched by tag or by hash at
# depth 1 (GitHub serves any reachable commit by hash). Nothing in the pinned
# flow needs history -- `brew install` reads the formula files in the working
# tree, and the one command that does need history, `brew update`, is the one
# that never runs here. A full homebrew-core clone is well over a gigabyte;
# this is the working tree's size, on the slowest machines this repo targets.
# `brew doctor` will mention the shallow clones; a deliberate `brew! update`
# has to `git fetch --unshallow` all three first.
pin_brew_repo() {
	[ "$BREW_ERA_PINNED" -eq 1 ] || return 0
	local repo have
	repo="$(brew_repo_path)"
	have="$(git -C "$repo" describe --tags --exact-match 2>/dev/null || true)"
	if [ "$have" != "$BREW_PIN_TAG" ]; then
		echo "debug: pinning brew to $BREW_PIN_TAG (was ${have:-untagged})" >&2
		git -C "$repo" fetch --quiet --depth 1 origin "refs/tags/$BREW_PIN_TAG:refs/tags/$BREW_PIN_TAG"
		git -C "$repo" checkout --quiet "$BREW_PIN_TAG"
	fi
}

pin_brew_taps() {
	[ "$BREW_ERA_PINNED" -eq 1 ] || return 0
	# Git taps are required for HOMEBREW_NO_INSTALL_FROM_API. They are laid
	# down here rather than by `brew tap`, which would clone the full history.
	pin_tap homebrew/core "$BREW_ERA_CORE_COMMIT"
	pin_tap homebrew/cask "$BREW_ERA_CASK_COMMIT"
	# Eras whose brew predates 4.6 also get homebrew/services, the tap that
	# `brew services` lived in before it moved into brew: its upstream HEAD is
	# now only a README, so auto-tapping it would yield no command.
	if [ -n "$BREW_ERA_SERVICES_COMMIT" ]; then
		pin_tap homebrew/services "$BREW_ERA_SERVICES_COMMIT"
	fi
}

pin_tap() {
	local tapname="$1" want="$2" tap
	# brew's tap path, e.g. .../Library/Taps/homebrew/homebrew-core; the
	# repo is github.com/Homebrew/homebrew-<name>.
	tap="$(brew --repository "$tapname")"
	if [ ! -d "$tap/.git" ]; then
		echo "debug: fetching $tapname at ${want:0:8} (era $BREW_ERA_NAME, single commit)" >&2
		mkdir -p "$tap"
		git -C "$tap" init --quiet
		git -C "$tap" config remote.origin.url "https://github.com/Homebrew/homebrew-${tapname#homebrew/}"
		git -C "$tap" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
	fi
	if ! git -C "$tap" cat-file -e "$want^{commit}" 2>/dev/null; then
		# First fetch, or the table was bumped: fetch the commit by hash.
		git -C "$tap" fetch --quiet --depth 1 origin "$want"
	fi
	if [ "$(git -C "$tap" rev-parse HEAD 2>/dev/null)" != "$want" ]; then
		echo "debug: pinning $tapname to ${want:0:8} (era $BREW_ERA_NAME)" >&2
		git -C "$tap" checkout --quiet "$want"
	fi
}

# Homebrew by hand, for an era-pinned macOS. Mirrors what install.sh does
# for the same prefix, minus the parts that move: the repo, the Intel
# symlink, the cache dir. The directory set and its user:admin ownership are
# the system instance's 005-homebrew-prefix, which lays them down as root
# before this runs. The Command Line Tools are 003-macos-prereqs' job and are
# already in place.
install_brew_pinned() {
	local prefix="$CHEZMOI_HOMEBREW_PREFIX" repo
	repo="$(brew_repo_path)"
	mkdir -p "$HOME/Library/Caches/Homebrew"

	# The repo: init + fetch, not clone, because on Apple Silicon the repo
	# directory is the prefix and already has entries in it. Only the era tag
	# is fetched, at depth 1 (see pin_brew_repo, which does the fetch).
	if [ ! -d "$repo/.git" ]; then
		echo "debug: fetching Homebrew/brew $BREW_PIN_TAG into $repo" >&2
		git -C "$repo" init --quiet
		git -C "$repo" config remote.origin.url https://github.com/Homebrew/brew
		git -C "$repo" config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
		git -C "$repo" config core.autocrlf false
		git -C "$repo" config --bool core.symlinks true
	fi
	pin_brew_repo

	# Intel: brew lives in $prefix/Homebrew and is reached via a symlink.
	if [ "$repo" != "$prefix" ]; then
		ln -sf ../Homebrew/bin/brew "$prefix/bin/brew"
	fi
}

# Already installed? Re-verify the pin on every apply: the repo first, with
# git alone, then the taps through the (now correct) brew.
if [ -x "$(brew_repo_path)/bin/brew" ]; then
	pin_brew_repo
	if ! load_brew; then
		echo "error: brew is present under $CHEZMOI_HOMEBREW_PREFIX but 'brew shellenv' failed" >&2
		exit 1
	fi
	echo "debug: brew already installed at $HOMEBREW_PREFIX ($(uname -m))" >&2
	pin_brew_taps
	exit 0
fi

# The repository's directory, or for Linux's, whose installer makes it, the
# prefix it goes in: the system instance's 005-homebrew-prefix makes and
# hands over both.
brew_target="$(brew_repo_path)"
[ -d "$brew_target" ] || brew_target="$CHEZMOI_HOMEBREW_PREFIX"
if [ ! -d "$brew_target" ] || [ ! -w "$brew_target" ]; then
	echo "error: $brew_target is missing or not writable by $(id -un); the system instance's 005-homebrew-prefix lays it down as root at the start of a full apply, which DOTFILES_SKIP_SYSTEM or a user who can't sudo skips" >&2
	exit 1
fi
echo "debug: installing brew into $CHEZMOI_HOMEBREW_PREFIX" >&2
# The new brew's first run fetches portable-ruby, a bottle like any other, and
# neither the upstream installer nor the bare brew below goes through the
# preamble's `brew` wrapper (there was no brew when it ran): pick a source that
# answers now (brew-mirror-env.sh).
_brew_source_pick

if [ "$BREW_ERA_PINNED" -eq 1 ]; then
	if [ "$(uname -s)" != "Darwin" ]; then
		echo "error: era pins are macOS-only, but this Linux host has one" >&2
		exit 1
	fi
	install_brew_pinned
elif [ "$BREW_SECONDARY" -eq 1 ]; then
	echo "error: no era pin for the Rosetta brew on macOS $VERSION_ID (add \"$VERSION_ID-amd64\" to .chezmoidata/brew-tiers.toml); the upstream installer refuses x86_64" >&2
	exit 1
else
	# The official installer. NONINTERACTIVE skips its "press RETURN" prompt.
	# HOMEBREW_NO_SUDO, which it reads, keeps it from sudo: every directory
	# it makes or changes is in a prefix this user owns already, and it tries
	# each change without sudo first (execute_sudo), and without sudo it
	# leaves out /etc/paths.d/homebrew, which the system instance writes.
	# Read at Homebrew/install 1ab2a262 (2026-12-04). It would install the
	# Command Line Tools too, but 003-macos-prereqs has already done that, so
	# it finds them.
	HOMEBREW_NO_SUDO=1 NONINTERACTIVE=1 /bin/bash -c "$(curl -fsSL --retry 3 https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
fi

# launchd's PATH is the system instance's
# 00-macos/005-homebrew-launchd-path, root's alone to set.

if ! load_brew; then
	echo "error: brew install finished but no brew found under $CHEZMOI_HOMEBREW_PREFIX (or any fallback)" >&2
	exit 1
fi
pin_brew_taps
echo "notice: brew $(brew --version | head -n1) ready at $HOMEBREW_PREFIX ($(uname -m))" >&2
