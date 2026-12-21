{{ template "posix-preamble-brew.sh" . }}
{{- /* Shared by 00-macos/020-brew-packages (the native brew) and
       021-brew-packages-x86 (the Rosetta brew in /usr/local on Apple
       Silicon, rendered with brewArch=amd64 and nativeArch=false; see
       docs/rosetta-brew.md). Same formulae for both; what only the native
       brew does is marked inline. */ -}}
{{- $brewArch := get . "brewArch" | default .chezmoi.arch }}
{{- $secondary := ne $brewArch .chezmoi.arch }}
{{- /* Era-pinned host (see .chezmoidata/brew-tiers.toml)? A few entries
       below pick the name the same formula had at that checkout, or are
       left out because it did not exist there yet, inline and keyed on the
       era name. $brewEra is "" on a Tier 1 host. */ -}}
{{- $brewEra := "" }}
{{- if eq .chezmoi.os "darwin" }}
{{-   $p := index .brewTiers.legacy (printf "%s-%s" .macos.series $brewArch) | default dict }}
{{-   if $p }}{{ $brewEra = $p.era }}{{ end }}
{{- end }}
{{- /* eras whose tap checkout predates the given year */ -}}
{{- $pre2024 := has $brewEra (list "catalina" "bigsur") }}
{{- $pre2025 := has $brewEra (list "catalina" "bigsur" "monterey") }}
{{- $pre2026 := has $brewEra (list "catalina" "bigsur" "monterey" "ventura") }}
{{- /* The JDK: 25, the LTS every platform here runs on (00-nt/100-winget
       installs Temurin 25), from openjdk@25, which homebrew-core has had
       since 2026-05-19 (cf9dcf8bb3e2). The eras pinned before that keep the
       openjdk of their pin. */ -}}
{{- $jdk := "openjdk@25" }}
{{- if $pre2026 }}{{ $jdk = "openjdk" }}{{ end }}
{{- /* The older LTS JDKs Adoptium still supports, which 00-nt/100-winget
       installs too: 17 and 21 are brew's formulae; 8 and 11 the temurin@
       casks (040-macos-casks), as openjdk@11 is deprecated and openjdk@8 has
       no macOS bottle at all. Checked at each era's pins on 2026-11-30:
       openjdk@21 is there from ventura on (openjdk, $jdk, is itself 21 at
       the bigsur and monterey pins, 19 at catalina's), and the catalina and
       bigsur cask pins predate the temurin@ casks, so those two eras take
       openjdk@11 and, on Intel only, openjdk@8 instead. The native brew's
       only: they are for /Library/Java (below). */ -}}
{{- $olderJdks := list "openjdk@17" }}
{{- if not $pre2025 }}{{ $olderJdks = append $olderJdks "openjdk@21" }}{{ end }}
{{- if $pre2024 }}
{{-   $olderJdks = append $olderJdks "openjdk@11" }}
{{-   if eq $brewArch "amd64" }}{{ $olderJdks = append $olderJdks "openjdk@8" }}{{ end }}
{{- end }}
{{- if $secondary }}{{ $olderJdks = list }}{{ end }}
{{- /* apple/container host? See .chezmoidata/containers.toml. */ -}}
{{- $appleContainer := and (eq $brewArch "arm64") (ge .macos.major .containers.appleMinMacos) }}
# system-level binary dependencies for macOS hosts (brew).
# these are typically very stable applications that MUST be provided by a
# package manager; they are not particularly version-sensitive and are all f(l)oss.
BREW_PACKAGES=(
	# =+= CORE
	bash  # also Claude Code's Bash tool (claude-settings.json's CLAUDE_CODE_SHELL)
	nushell
	tmux
	fastfetch
{{- if not $pre2024 }}
	retry  # not in homebrew-core until 2024; MacPorts supplies it on the older eras (017)
{{- end }}
	zsh
	binwalk
	ncdu
	htop
	nmap
	curl
	watch
{{- if not (has $brewEra (list "bigsur" "monterey" "ventura")) }}
	age  # older than 1.3 at those eras' pins, so go-tools.toml builds it there
{{- end }}

	# =+= CONTAINERIZATION
	# One engine per Mac, chosen in .chezmoidata/containers.toml and started by
	# 035-container-runtime; the docker CLI talks to whichever it is (see
	# docs/containers.md). podman left this list -- on a Mac it is only a
	# client for a `podman machine` VM, which nothing here created, and
	# podman 6 dropped Intel Macs. 018-podman-remove uninstalls an earlier
	# install. The engine only where this environment runs natively
	# (.nativeArch): the Rosetta brew would be a second, translated copy of
	# the hypervisor stack, so it gets the clients only.
{{- if .nativeArch }}
{{-   if $appleContainer }}
	container  # apple/container; Apple silicon on macOS 26+ only
	socktainer  # Docker Engine API on top of container, for the docker CLI and friends
{{-   else }}
	colima  # dockerd in a lima VM; vz from Ventura on, qemu before it
{{-   end }}
{{-   if and (eq $brewArch "arm64") (ge .macos.major 26) }}
	# tart itself runs from Ventura, but its softnet dependency (same tap)
	# declares `depends_on macos: :tahoe`, and brew refuses the pair below 26.
	openai/tools/tart  # macOS/Linux VMs as OCI images (tapped by 015, trusted below)
{{-   end }}
{{- end }}
	docker  # the CLI only
	docker-compose
	docker-buildx
	docker-credential-helper  # docker-credential-osxkeychain, the credsStore in ~/.docker/config.json

	# =+= macOS-SPECIFIC
	reattach-to-user-namespace
	mas
	smartmontools
	pam-reattach
{{- if not .useHeadless }}
	# A pinentry dialog in the console session, which no one sees on a headless
	# Mac; gpg-agent.conf uses gnupg's own terminal pinentry there instead.
	pinentry-mac
{{- end }}

	# =+= BUILD TOOLS
	ninja
{{- if $pre2025 }}
	pkg-config  # freedesktop pkg-config; at these pins pkgconf is a separate, conflicting formula that installs no pkg-config binary
{{- else }}
	pkgconf  # pkg-config is an alias of it since 2025 and it links bin/pkg-config
{{- end }}
	cmake

	# =+= DEPENDENCIES
	cairo  # needed by cairo PyPi package
	libxml2
	freetype
	jpeg

	# =+= EDITOR
	llvm  # includes clangd; keg-only bin is exposed in .commonprofile
{{- if not $pre2025 }}
	neovim  # the older eras' snapshots stop at 0.8.0-0.9.5, too old for ~/.config/nvim; MacPorts supplies it there (017)
{{- end }}
	vim
	shellcheck
{{- if $pre2025 }}
	tree-sitter  # the CLI was split out as tree-sitter-cli in 2025; before that it shipped in tree-sitter
{{- else }}
	tree-sitter-cli
{{- end }}
	ripgrep
	imagemagick
{{- if not .useHeadless }}

	# =+= DESKTOP
	mpv
{{- end }}

	# =+= SERIAL
	minicom

	# =+= UTILS
	# See the note on the apt side. No bind-utils equivalent is needed here:
	# macOS ships dig in the base system at /usr/bin/dig.
	direnv
	jq
	socat
	# telnet, not inetutils. brew's `telnet` formula is macOS-only, which is the
	# only reason the Linux list carries inetutils instead. On macOS inetutils
	# unprefixes just dnsdomainname/ftp/rcp/rexec/rlogin/rsh/telnet, declares
	# conflicts_with telnet, and refuses to install while telnet is linked --
	# which took the whole single-shot `brew install` below down with it.
	# (macOS has shipped no ftp since 10.13; add `tnftp` if that is ever missed.)
	telnet
	binutils
	perl
{{- if not $pre2024 }}
	sshpass  # not in homebrew-core until 2024; MacPorts supplies it on the older eras (017)
{{- end }}
	git-lfs
	git-filter-repo
	gnupg # gpg
	gpgme
	openssh # ssh-agent & ssh
	keychain
	gh # GitHub
	restic
	ffmpeg
	syncthing

	# =+= JS/TS
	node
	npm # just to install pnpm

	# =+= JVM
	# openjdk@25 rather than openjdk, which is 27 by now; maven still pulls
	# openjdk in, keg-only and out of the system Java wrappers' sight (see the
	# /Library/Java links at the end). Then the older LTS JDKs ($olderJdks).
	{{ $jdk }}
{{- range $olderJdks }}
	{{ . }}
{{- end }}
	maven

	# =+= RUST
	rustup

	# =+= PYTHON
{{- range index .tooling.pythonVersions ($brewEra | default "mainline") }}
	python@{{ . }}  # explicit versions shared with 100-python-tooling
{{- end }}
{{- if and .nativeArch (not .useHeadless) (ge .macos.major 13) }}
	python@3.12  # OBS embeds this framework (obs-studio/modify_user.ini).
{{- end }}

	# =+= GO
	go

	# =+= RUBY
{{- if $pre2026 }}
	ruby  # ruby@4 is an alias of ruby.rb only since 2026; before that the current ruby was plain `ruby`
{{- else }}
	ruby@4
{{- end }}

	# =+= LUA
	lua
	luarocks
)

# OMITTED, and why. Everything here goes through a single `brew install`, so
# one unknown formula aborts the whole list before anything installs -- keep
# this current. The Linux counterpart is the block in 00-linux/022-brew-packages.
#
#   gone from homebrew-core:
#     libolm -- deprecated upstream, formula removed (brew returns "No available
#       formula"). It was only ever here to build the mautrix tools, and nothing
#       in this repo builds those any more.
#   deprecated in homebrew-core (still installs with a warning, but brew disables
#   deprecated formulae after ~1 year and then deletes them):
#     nyx -- deprecated 2026-03-29, upstream repo archived. Still in the dnf and
#       apt lists, where distro packaging is unaffected.
#     minio-mc -- deprecated 2026-07-17, MinIO archived the repo. Was in
#       030-brew-extras; rclone, awscli and s3cmd cover the same S3 workflows.
#   conflicts with a formula we want more:
#     inetutils -- conflicts_with telnet; see the note in the UTILS section.
#   deliberately host-owned:
#     git -- Apple's, from the Command Line Tools or Xcode; see the unlink
#       after the install below.

# Migration for a host that got inetutils before the list switched to telnet:
# the conflict is symmetric, so `brew install telnet` would fail the same way.
if brew list --formula inetutils &>/dev/null; then
	echo "debug: replacing inetutils with telnet (conflicting formulae)" >&2
	brew uninstall -q inetutils
fi
{{- if $pre2025 }}

# Migration for an era host that got pkgconf before the list switched to
# pkg-config: at these pins the two are separate formulae that conflict over
# pkg.m4, so pkgconf has to go first or the install below fails.
if brew list --formula pkgconf &>/dev/null; then
	echo "debug: replacing pkgconf with pkg-config (conflicting formulae at this era)" >&2
	brew uninstall -q --ignore-dependencies pkgconf
fi
{{- end }}

{{- if $pre2025 }}
# Apple's trust store on this release predates roots that today's download
# hosts chain to (emSign, via InCommon, since July 2026: ftp.osuosl.org,
# where get.videolan.org sends the vlc cask, for one), and on 10.15/11 that
# curl's LibreSSL 2.8.3 backend speaks TLS 1.2 at most, which the bottle
# mirror refuses. The preamble therefore sets
# HOMEBREW_FORCE_BREWED_CURL, which only takes effect once brew's own curl
# exists, so it goes in first, on its own, before anything below or in the
# cask list has to fetch from such a host. (curl is in the list below anyway;
# this just makes the order explicit.) This one install is the only brew
# download that may still run through the system curl, so it bypasses the
# mirror: the TLS 1.2 ceiling that rules out the mirror does not apply to
# ghcr.io, and its DigiCert chain is in Apple's store. No-op once brew's curl
# exists, since then brew is already using it.
env -u HOMEBREW_ARTIFACT_DOMAIN -u HOMEBREW_DOCKER_REGISTRY_BASIC_AUTH_TOKEN \
	brew install -q --formula curl
{{- end }}

{{- if and .nativeArch (eq $brewArch "arm64") (ge .macos.major 26) }}

# openai/tools (tart, and softnet with it) is a non-official tap: trusted
# before the install, as 040 does for its taps. A no-op on a brew without
# `brew trust`.
brew_trust --tap openai/tools
{{- end }}

# --formula: several names here (cmake, mpv, syncthing) are also casks -- the
# GUI apps -- and without it brew guesses formula with a warning each time.
brew install -q --formula "${BREW_PACKAGES[@]}"
{{ includeTemplate "brew-upgrade.sh" . | trim }}

# git is Apple's (/usr/bin/git, the Command Line Tools' or Xcode's), the way
# the image's podman is on Linux (00-linux/030-brew-extras): out of the list
# above, and a brew git that an earlier apply installed is unlinked so it no
# longer shadows /usr/bin on PATH. Nothing in the list depends on brew's git
# on macOS (git-filter-repo uses the system git here, unlike on Linux); this
# sits after the install anyway, in case a formula ever pulls it back in.
# send-email then runs under Apple's git as well, which keeps it on the
# git-credential-osxkeychain 146-git-smtp-credential stored its password
# through. .gitconfig renders against Apple's git too, so a Mac on Big Sur or
# older signs with GPG, and the config-defined hook waits for Apple's git to
# reach 2.54.
if brew list --formula git &>/dev/null; then
	brew unlink git
fi
{{- if $secondary }}

# The rest is the native brew's: ~/.cargo is shared by both arches, and
# /Library/Java takes the native brew's JDKs.
{{- else }}

# Rust toolchain. The `rustup` entry above is two different things by era:
# from 2024 on it is the rustup formula, which ships rustup itself; at the
# Catalina through Monterey pins it is an alias of rustup-init, which ships
# only the rustup-init bootstrapper and no `rustup` on PATH. rustup-init puts
# the cargo/rustc proxies in ~/.cargo/bin; the keg-only rustup formula keeps
# them in its own bin, added to PATH below. ~/.cargo/bin/cargo is the test:
# on a brew-rustup host it is absent, so `rustup default stable` reruns each
# apply, which is a no-op once stable is installed.
# It used to be `! -d ~/.cargo`, which never fires: chezmoi puts
# ~/.cargo/credentials.toml there before this script runs, so on the
# rustup-init eras neither branch ran and 110-rust-tooling found no cargo.
# brew's rustup is keg-only (the preamble adds this dir too, but only when it
# already existed as this script started).
[ -d "$HOMEBREW_PREFIX/opt/rustup/bin" ] && export PATH="$HOMEBREW_PREFIX/opt/rustup/bin:$PATH"
if [ ! -x "$HOME/.cargo/bin/cargo" ]; then
	if command -v rustup-init &>/dev/null; then
		# --no-modify-path: the shell rc files are chezmoi's, and .commonprofile
		# already sources ~/.cargo/env.
		rustup-init -y --no-modify-path --default-toolchain stable --profile default
	elif command -v rustup &>/dev/null; then
		# brew's rustup: installs stable into ~/.rustup and the proxies into
		# ~/.cargo/bin.
		rustup default stable
	else
		echo "error: neither rustup-init nor rustup is on PATH after the brew install above" >&2
		exit 1
	fi
fi
export PATH="$HOME/.cargo/bin:$PATH"
rustup component add rust-analyzer

if can_sudo; then
	# The system Java wrappers (/usr/bin/java, /usr/libexec/java_home) take the
	# newest JDK under /Library/Java/JavaVirtualMachines. The JDK every platform
	# runs on is linked there under the name it always had, replaced in place;
	# the older LTS formulae under the names their caveats give, where
	# `java_home -v <version>` finds them, as it finds the temurin@ casks' own
	# temurin-8.jdk and temurin-11.jdk. Never maven's openjdk, which would win
	# over openjdk@25.
	sudo ln -sfn $HOMEBREW_PREFIX/opt/{{ $jdk }}/libexec/openjdk.jdk /Library/Java/JavaVirtualMachines/openjdk.jdk
{{- range $olderJdks }}
	sudo ln -sfn $HOMEBREW_PREFIX/opt/{{ . }}/libexec/openjdk.jdk /Library/Java/JavaVirtualMachines/openjdk-{{ trimPrefix "openjdk@" . }}.jdk
{{- end }}
fi
{{- end }}
