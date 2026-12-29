# Hookscripts

POSIX-like platforms will automatically install required dependencies thanks to the hookscripts in `.chezmoiscripts/00-macos/` and `.chezmoiscripts/00-linux/` (plus `01-ubuntu/`, `02-atomic/` and `03-ublue/` layers on Linux: atomic Fedora's, and Universal Blue's images').

Similarly NT platforms use the hookscripts in `.chezmoiscripts/00-nt/` for dependency installation.

Every POSIX hookscript opens with one of two shared preambles from `.chezmoitemplates/`. Both start with `posix-preamble-core.sh`, the shell setup and detection that hold as root too: the Rosetta re-exec or the native-architecture check on a Mac, the error trap, the platform guards and OS floors, `IS_WSL`, `CONTAINERIZED` and `IS_ATOMIC`.

- `posix-preamble.sh` -- the core, then the refusal to run as root, lazy `can_sudo`/`require_sudo`, `load_brew` (loads brew if present, sets `HAS_BREW`), and `MANAGER`. For scripts that merely prefer brew and have a fallback.
- `posix-preamble-brew.sh` -- the above plus `require_brew`, the brew counterpart of `require_sudo`: fails fast if brew is missing and guarantees `$HOMEBREW_PREFIX` is set. For scripts whose whole job is brew work (package lists, casks, taps, anything that reads `$HOMEBREW_PREFIX`).

Before any other hookscript, and before any file is written, `run_before_000-system` in `00-linux` and `00-macos` (`.chezmoitemplates/system-apply.sh`) applies the [system instance](system-instance.md) as root, with one `sudo`. `DOTFILES_SKIP_SYSTEM=1` skips it. The scripts in `system/` open with a third preamble, `posix-preamble-system.sh`: the core, a refusal to run as anyone but root, and the user the instance is applied for, as `TARGET_USER`, `TARGET_HOME`, `TARGET_UID` and `TARGET_GID`.

`DOTFILES_IMAGE_BUILD`, which the Dockerfiles set for the hookscripts and applies of an image build but those of its system and brew stages ([containers.md](containers.md#the-layered-build)), makes them install what is missing and upgrade nothing. Each stage of the build is a layer, and a later stage, or the final apply, that upgraded what a layer below holds would put a second copy of it in its own; the system and brew stages, which install the distribution's packages and brew's, upgrade them within their own layer, and the weekly build that starts without cache is where the image takes new releases. So every hookscript that upgrades, updates or refreshes what it installed on each run skips that where the variable is set, with a comment pointing here, and the brew scripts export `HOMEBREW_NO_AUTO_UPDATE` and `HOMEBREW_NO_INSTALL_UPGRADE` (`posix-preamble-brew.sh`, on Linux), as `brew install` upgrades an outdated formula it is given. A real host never sets it, and upgrades on every apply as before.

On macOS, the system instance's `003-macos-prereqs` runs first, as root, and installs the Apple-shipped prerequisites on every Mac: the Xcode Command Line Tools through `softwareupdate`, non-interactively, at no older a version than brew accepts on that macOS (so a macOS upgrade gets the matching CLT on the next apply, Xcode.app or not); the license of an installed Xcode.app, which becomes the active developer directory from macOS 12 on, for Theos ([theos.md](theos.md)); and Rosetta 2 on Apple Silicon. So all of it is in place before brew, MacPorts or any source build, and when it can't be (softwareupdate offers no CLT, say) the apply stops there rather than failing later in brew. `015-brew-taps` then adds the third-party brew taps; everything installed from them is written as `user/repo/name`. Brew itself is installed by `005-homebrew` on both platforms, from `.chezmoitemplates/homebrew-install.sh`, before anything that needs it, and without `sudo`: the [system instance](system-instance.md)'s `005-homebrew-prefix` makes brew's directories as root and gives them to the user first. It is a `run_after_`, so a host whose brew was removed gets it back on the next apply. On Apple Silicon up to Tahoe 26, `006-homebrew-x86`, `021-brew-packages-x86` and `031-brew-extras-x86` do the same for a second, x86_64 brew in `/usr/local` under Rosetta, from the same templates; see [Rosetta brew](rosetta-brew.md).

The brew prefix is decided once, at `chezmoi init`, as `.homebrewPrefix` (`/opt/homebrew` on Apple Silicon, `/usr/local` on Intel, `/home/linuxbrew/.linuxbrew` on Linux) and rendered into every static file that has to name a brew binary: tmux, gpg-agent, the Touch ID PAM lines, the Chrome gpgme manifest, `.bootstrap.sh`. Hookscripts get the same answer at runtime from `brew shellenv`. **After pulling a version of this repo that introduced `.homebrewPrefix`, `.macos.series`, `.nativeArch` or `.machine`, run `chezmoi init` once** -- `.chezmoi.toml.tmpl` is only re-rendered by init, and templates reference these keys (`.machine` in `.chezmoiignore.tmpl`, so every chezmoi command fails until then).

### Applying a Mac over SSH

Some macOS changes are only granted through a prompt on the Mac's own screen, which an SSH session cannot show. The scripts that run into one print a `warning:` instead of stopping the apply, and they are `run_after_` so the next apply from the Mac's own session (in person or over Screen Sharing) finishes the job:

- The system instance's `004-emudhra-distrust`: the line that points Apple's pip at the filtered `/etc/ssl/cert.pem` goes into each Apple Python's stdlib, and Xcode.app's is inside the app bundle, which takes App Management as for `170-firefox-bundle-policies` below.
- `140-ca-certs`: certificate trust settings ("no user interaction was possible"). Apple supports no non-interactive way short of MDM.
- `141-client-cert`: an SSH session sees the login keychain locked, even while you are logged in at the Mac. `security unlock-keychain` in that session unlocks it.
- The system instance's `170-firefox-bundle-policies`: taking the `policies.json` earlier applies wrote out of `Firefox.app` takes App Management, root or not. The policies themselves are `/Library/Preferences/org.mozilla.firefox.plist` now, which needs none. Allowing full disk access for remote users (System Settings → General → Sharing → Remote Login) grants it over SSH too.

#### sudo over SSH

Touch ID cannot be used without the Mac's screen, so from Sonoma on `025-pam-sudo-touchid` also gives sudo [pam_rssh](https://github.com/z4yx/pam_rssh): connect with your agent forwarded (`ForwardAgent yes`, as `~/.ssh/config` has for the Macs) and sudo asks that agent to sign, which on the client is Bitwarden's approval prompt. `sudo -n` goes the same way (`Defaults noninteractive_auth`). Without a forwarded agent, sudo over SSH wants the password. The one key it accepts is `id_rsa3072`, in a root-owned `/opt/pam_rssh/<user>.keys`, never `~/.ssh/authorized_keys`, which anything running as you could add a key to. Macs older than Sonoma get passwordless sudo instead (see [homebrew-older-macos.md](homebrew-older-macos.md)).

A known gap, not fixed: `pam_reattach.so`, the Touch ID line's tmux helper, is loaded from brew's prefix, which you own. Anything running as you could replace it and have sudo run its code as root on the next use, without Touch ID or the agent.

On Linux, the [system instance](system-instance.md)'s `00-linux/025-pam-sudo-rssh` does the same, as root, with pam_rssh's package, `pam-rssh`, from regulad/jobs' mirror of upstream's release packages in Nexus: dnf on Fedora and layered on an atomic one ([Fedora packages](#fedora-packages)), apt on Ubuntu ([Ubuntu apt sources](#ubuntu-apt-sources)). It puts `libpam_rssh.so` first in `/etc/pam.d/sudo`'s auth stack, as `sufficient`, and in `/etc/pam.d/sudo-i`'s where `sudo -i` has a stack of its own (Ubuntu's; Fedora's includes sudo's), trusting the same `id_rsa3072` from a root-owned `/etc/security/pam_rssh/<user>.keys`, with the same sudoers lines. It leaves alone WSL and containers, an atomic host until the next boot after layering the module (the apply that layers it included, though 025 runs before the layering), and a host whose sudo already needs no password, from a NOPASSWD rule this repository doesn't own. Upstream builds for a new Fedora or Ubuntu release some time after it is out (as of 2026-11-21, nothing for Ubuntu 26.10; Fedora 45's is in the testing channel alone, as of 2026-12-24), and pam-rssh's sources are `optional`, so on a release it has not built for the package scripts go without it, and 025 gives sudo no password instead, from `/etc/sudoers.d/90-<user>-nopasswd`, as on a Mac before Sonoma. The first apply that finds the module installed puts pam_rssh in and removes that file. Ubuntu's sudo is sudo-rs, which has no `noninteractive_auth`, so before 26.10 `01-ubuntu/024-sudo-ws` makes `/usr/bin/sudo` sudo.ws, the original sudo, which Ubuntu supports beside sudo-rs through 26.04 LTS. It is the system instance's too, and a `run_before_` there, so 025 finds sudo.ws in the same apply. Both ask the user's own sudo whether it needs a password, running `sudo -n` as the user from root. The user's `00-linux/025-pam-sudo-rssh` keeps what takes their session: whether sudo passes through its agent. From 26.10 on Ubuntu supports sudo-rs alone; 024 leaves sudo as it is and says so in a `notice:`, and there `sudo` and `sudo -i` go through the agent, but `sudo -n` still refuses over ssh. 024 skips WSL and containers and a release `apt-sources.toml` has no pam-rssh suite for (26.10 for now, which gets passwordless sudo), and leaves a NOPASSWD host's sudo alone as 025 does. Debian's and Ubuntu's `pam_ssh_agent_auth` would not do: it verifies RSA signatures only as SHA-1 `ssh-rsa`, which Bitwarden's agent never makes.

## Per-model hookscripts

`.chezmoiscripts/99-<os>-<make>-<model>/` holds hookscripts for one computer model only, usually a workaround for its firmware or hardware. For example, `99-nt-ASUSTeK+COMPUTER+INC.-ROG+Flow+Z13+GZ302EA_GZ302EA/` replaces the ROG Flow Z13's broken S0ix sleep with hibernation. `<os>` is the tier name (`nt`, `macos`, `linux`). `<make>` and `<model>` are exactly what the firmware reports in its SMBIOS System Information (`hw.model` on a Mac), put through `urlquery`, so the name is valid on NT and Unix alike. `chezmoi data` shows the raw strings as `.machine.make` and `.machine.model`, and `.chezmoiignore.tmpl` masks every such directory except the host's own. Containers and WSL report no model, so they never get one. Being `99`, these scripts run after everything in `00-*`, the sign-in reminders included. To get the directory name for a new machine:

```bash
chezmoi execute-template '99-nt-{{ urlquery .machine.make }}-{{ urlquery .machine.model }}'
```

(A model ending in `.` also has that dot escaped as `%2E`, since Win32 strips trailing dots.)

Windows updates tend to put such workarounds back. A Windows one can be a `run_onchange_` `.tmpl` that renders `{{ output "cmd.exe" "/d" "/c" "ver" | trim }}` into a comment, as `010-hibernate-not-s0ix` does, so that every build, monthly update revision included, re-runs it. That only works if the script is idempotent and checks before it elevates, so that a re-run with nothing to fix raises no UAC prompt.

## Headless hosts

`useHeadless` (the `Headless` question `chezmoi init` asks once) leaves out what only works with someone at the screen: GUI apps, and what exists only to serve one, like visualizer presets, browser and mail-client setup, pinentry dialogs and Explorer shell extensions. The Docker images and the macOS and Windows CI applies are headless. A WSL instance never is, whatever the answer: `.chezmoi.toml.tmpl` turns it off wherever `WSL_DISTRO_NAME` is set, so WSL gets the GUI apps, VS Code included.

- A hookscript that is GUI-only as a whole is masked in `.chezmoiignore.tmpl`'s Head block.
- A GUI package in a hookscript's list it shares with CLI tools sits in `{{ if not .useHeadless }}` within that list: 040's casks, 200's scoop apps, and the apt and brew lists.
- A GUI package in a `.chezmoidata` list has `gui = true` on its entry: winget's (`winget-packages.toml`) and Fedora's (`fedora-packages.toml`).

In a `run_once_` or `run_onchange_` script, or a template one renders, explain such a gate in a template comment (`{{/* */}}`), not a shell one. The rendered text is the script's hash, so a desktop that renders it exactly as before does not run it again.

## Packages: winget/scoop/apt/pkg/brew/pnpm/uv/whatever

Remember to define the package in the correct hookscript under `.chezmoiscripts/00-macos/`, `.chezmoiscripts/00-linux/` or `.chezmoiscripts/00-nt/`. Python (uv), JavaScript (pnpm), Rust (cargo) and Go tools are the exception: they go in `.chezmoidata/{python,pnpm,cargo,go}-tools.toml`, which the hookscripts of every platform read ([Tooling](tooling.md)). So do the Fedora family's packages, in `.chezmoidata/fedora-packages.toml` ([below](#fedora-packages)), Windows' winget packages, in `.chezmoidata/winget-packages.toml`, which `00-nt/100-winget` installs and upgrades, and the repositories Ubuntu's come from beyond its own, in `.chezmoidata/apt-sources.toml` ([below](#ubuntu-apt-sources)).

### Retiring a Windows package

Taking a package out of winget's list (`.chezmoidata/winget-packages.toml`) or `00-nt/200-scoop-install`'s stops new installs, but it never uninstalls the package from a machine that already has it. To remove it there too, add an entry to the `$Retired` table in `00-nt/105-retired-packages`. That script re-runs whenever its text changes and skips anything not installed. An entry can close processes first, refuse while others run, wait for a replacement to be in place, uninstall through `sudo` (one UAC prompt, for a per-machine install such as an MSI), and name user data it leaves behind. The script's header documents each field.

### Phi Silica

On a Copilot+ PC, one with an NPU, Windows Update installs Phi Silica, Microsoft's on-device language model, and marks it not removable, so Settings → System → AI components offers no Uninstall for it. `00-nt/106-phi-silica` removes it through the same code that button would run, on every apply, because Windows Update can bring it back with any AI component update. With nothing to remove it does nothing and raises no UAC prompt; otherwise it takes one. While some of the model is in use, Windows defers the removal and finishes it once nothing uses it; the script reports that as deferred, not failed, and skips the product without a prompt until the next restart. Its header has the mechanism, which is internal to Windows and undocumented. Two policies in `registry-system.reg` keep apps and Click to Do off any copy that is back until the next apply removes it.

### Java

JDK 25, the current LTS, is the one Java everything here runs on. Every older LTS that Adoptium still supports (8, 11, 17 and 21) is installed beside it, for programs that want that Java, from the platform's own packages where it has them and from Adoptium's otherwise.

On Windows they are all winget's Temurins (`00-nt/100-winget`). Temurin 25's installer puts it on `PATH`, gives it the `.jar` association and sets the machine-wide `JAVA_HOME`. The older ones get only their files and the JavaSoft registry keys those programs find a Java by. `00-nt/107-java-home` removes the `PATH`, `JAVA_HOME` and `.jar` features from any older Temurin that has them. Removing a Temurin, or its `JAVA_HOME` feature, deletes the variable, so the script also repairs Temurin 25 whenever `JAVA_HOME` doesn't name it, and keeps the JavaSoft `CurrentVersion` on 25. It deletes any per-user `JAVA_HOME` too, which would shadow the machine one. A Temurin respin installs beside the build it replaces rather than over it, so the script also uninstalls every build that isn't the newest of its major, repairs the one kept, and removes the empty folders upgrades leave in `C:\Program Files\Eclipse Adoptium` and any JavaSoft key whose `JavaHome` is gone.

On macOS the JDK is `openjdk@25`, linked into `/Library/Java/JavaVirtualMachines` for the system's `java`; the eras pinned before it entered homebrew-core keep their `openjdk`. 17 and 21 are brew's `openjdk@17` and `openjdk@21`, linked there too, where `java_home -v` finds them. 8 and 11 are the `temurin@8` and `temurin@11` casks (`00-macos/040-macos-casks`), since brew's `openjdk@11` is deprecated and `openjdk@8` has no macOS bottle; `temurin@8` is Intel-only, and runs under Rosetta 2 on Apple silicon. The eras take what their pins have, as `.chezmoitemplates/brew-packages-macos.sh` lists.

Ubuntu gets `openjdk-25-jdk` and its own `openjdk-21-jdk`, `openjdk-17-jdk` and `openjdk-8-jdk`. 11, which Ubuntu doesn't package, is `temurin-11-jdk` from Adoptium's apt repository ([Ubuntu apt sources](#ubuntu-apt-sources)). Fedora 44 packages only 25, `java-25-openjdk-devel`, so the four older ones are Adoptium's `temurin-<N>-jdk`, from its rpm repository. An atomic Fedora host gets brew's `openjdk@25`, and `openjdk@8` through `openjdk@21`. On both distributions the `java` alternative stays on 25, which has the highest priority. On macOS and Linux alike, `.commonprofile` points `JAVA_HOME` at 25. Where the JDK comes from brew on Linux, it also puts it first on `PATH`, since `openjdk@25` is keg-only there.

### Rust and MSVC on Windows

Windows builds for x64 and ARM64 alike, either one on the other, as ChronoTV does. `00-nt/104-rustup` installs rustup from winget's `Rustlang.Rustup` into `%CARGO_HOME%` on the Dev Drive, with the stable toolchain and the standard library for `x86_64-pc-windows-msvc` and `aarch64-pc-windows-msvc`, and has rustup keep the toolchain and itself current on every apply. It replaced scoop's `rust`, which can't add a target, on 2026-12-11; scoop's `rustup` points a per-user `CARGO_HOME` into scoop's `persist` directory, over the machine one. `00-nt/103-visual-studio-components` adds the latest MSVC build tools for x64 and ARM64 to the Visual Studio 2026 already installed, with one UAC prompt, and does nothing where both are there or no 2026 instance is: this repo doesn't install Visual Studio itself.

### OBS Studio

Headful hosts get OBS Studio from a published build; nothing here builds it.
Windows and macOS keep 33.0.3 or newer, which `.chezmoidata/obs.toml` sets, and
Linux takes the newest its sources offer. Normal updates stay enabled. When
raising the minimum, also update the checksums in
`.chezmoitemplates/obs-cask.rb` and the WinGet minimum in
`.chezmoidata/winget-packages.toml`. Run `python tools/test-tooling.py` to
check the platform selections.

* Windows uses `00-nt/100-winget`. It checks the installer's DisplayVersion
  after a normal install or upgrade. If OBS is running, the change waits
  for another apply.
* On macOS 13 and later, `00-macos/040-macos-casks` checks the app bundle
  and keeps any release that meets the minimum. It uses Homebrew's OBS cask
  on mainline and a local cask where the Homebrew snapshot is too old.
  [OBS 33 requires macOS
  13](https://obsproject.com/download). Catalina through Monterey keep their
  compatible OBS 28, 29 and 30 casks respectively.
* On Linux, OBS comes as `mpv` and VLC do. x86-64 desktops that run Flatpak
  ([Flatpak apps](#flatpak-apps)) get Flathub's, with its Vulkan capture
  plugin, and `00-linux/174-obs-flatpak-scripts` shares [the
  scripts](obs-scripts.md) with it, read-only. It also turns NVIDIA's explicit
  sync off for that Flatpak, without which OBS leaks memory with every frame it
  shows ([the fix it works around](https://github.com/NVIDIA/egl-wayland2/pull/56)).
  A leak in the driver itself, which `gnome-shell` has too, is turned off for the
  whole desktop session: `~/.config/environment.d/50-nvidia-gl.conf` sets
  `__GL_4718a5=0` ([the report that names
  it](https://forums.developer.nvidia.com/t/host-memory-leak-in-wayland-explicit-sync-present-path-eglgears-wayland-repro-rtx-5080-610-43-02/371770/2)),
  which Flatpak apps inherit, from the next login.
* WSL, containers that can't run Flatpak and ARM64 take a package. On x86-64
  Ubuntu it is the OBS project's PPA's ([Ubuntu apt
  sources](#ubuntu-apt-sources)), and on ARM64 Ubuntu the archive's. Fedora,
  atomic or not, takes Fedora's own, the build the [OBS
  wiki](https://github.com/obsproject/obs-studio/wiki/unofficial-linux-builds)
  lists for Fedora, with its VLC, browser and Vulkan capture plugins, and from
  RPM Fusion x264 and Mesa's codecs for AMD's encoders. Where RPM Fusion's
  NVIDIA driver is installed, `020-dnf-packages` adds its CUDA libraries, for
  NVENC. An atomic host layers only what Fedora itself ships. Ubuntu packages no
  Vulkan capture plugin.

Either way, OBS on Linux writes only where a container may: a package's
`~/.config/obs-studio` is a [state link](containers.md#the-state-links), and
the Flatpak's directories are in `~/.var`, which is one too. The published
Docker images remain headless.

### Windows OBS plugins

On headful Windows hosts, `00-nt/100-winget` installs OBS before its
plugins. WinGet supplies Audio Monitor, Background Removal, ChronoTV,
Composite Blur, DistroAV, Shaderfilter and Logitech G HUB, which includes the
Logitech OBS plugin.
DistroAV skips WinGet dependency resolution because the same script already
installs OBS and [the NDI runtime](#ndi-runtime) from their respective sources.
LiveSplit One comes from the
[regulad scoop bucket](https://github.com/regulad/scoop-regulad) instead
(`00-nt/200-scoop-install`), as Parker decided: upstream ships a bare DLL, with
no installer. Its manifest links it into `%ProgramData%\obs-studio\plugins`.
The [regulad WinGet source](https://github.com/regulad/winget-regulad)
provides `FiniteSingularity.CompositeBlur` and `exeldro.OBSShaderfilter`.
Composite Blur's MSI registers with Windows Installer and uses the OBS 33
directory under `%ProgramData%\obs-studio\plugins`. Shaderfilter's Inno Setup
installer registers in Add/Remove Programs and installs into OBS's own directory.
Close OBS before applying plugin changes.

Windows on ARM runs x64 OBS and x64 plugins under emulation, as Parker decided:
WinGet carries no ARM64 OBS. The script installs OBS and ChronoTV with
`--architecture x64`, and scoop's LiveSplit One is the x64 build everywhere,
the baseline one, so that the emulation can run it.

### macOS OBS plugins

On headful Macs from Sonoma on, `00-macos/040-macos-casks` installs DistroAV
from its project's own tap, and Audio Monitor, Background Removal, Composite
Blur and Shaderfilter from `regulad/tap`. ChronoTV has no macOS build.
Logitech's OBS plugin isn't installed there: Homebrew's G HUB cask doesn't
carry it. Each cask runs its project's package, which installs into `/Library`,
and links the plugin into `~/Library/Application Support/obs-studio/plugins`:
OBS loads `.plugin` bundles from the user's Library, not the system's, so a
second user of the Mac gets the link only from their own apply. Ventura's pinned
brew can't load the casks.

LiveSplit One isn't installed on macOS, as Parker decided: upstream's build is
for Apple silicon alone, only ad hoc signed, in a tarball, so a cask could
install it only by removing Gatekeeper's quarantine mark.

### Linux OBS plugins

On headful x86_64 Linux hosts with Flatpak, `00-linux/027-flatpak-packages`
installs Audio Monitor, Background Removal, Composite Blur, DistroAV, LiveSplit
One and Shaderfilter beside OBS, each as Flathub's add-on to it, and ChronoTV's
add-on from
[`regulad/flatpak-regulad`](https://github.com/regulad/flatpak-regulad), as
Flathub has none. `174-obs-flatpak-scripts` lets OBS reach the host's Avahi,
which DistroAV finds NDI devices through.

Where Flatpak can't run, on x86-64 Ubuntu with the OBS project's OBS from its
PPA, the system instance's `00-linux/021-apt-packages` installs Composite Blur:
upstream's `.deb`, which
[`regulad/jobs`](https://github.com/regulad/jobs) mirrors into an apt repository
of its own ([Ubuntu apt sources](#ubuntu-apt-sources)). The user's
`00-linux/050-linux-casks` installs ChronoTV there from `regulad/tap`, into
`~/.local/share/obs-studio/plugins`. Audio Monitor, DistroAV and Background
Removal are left out, as Parker decided, since their upstream packages don't
fit:

- **Audio Monitor** needs `libqt6gui6t64`, which Ubuntu 26.04 doesn't have.
- **DistroAV** needs it too, and Ubuntu's own `distroav` doesn't install beside
  the PPA's OBS.
- **Background Removal** depends on Ubuntu's `libobs`, so installing it removes
  the PPA's OBS.

Shaderfilter comes from `regulad/tap` too, on x86-64 Ubuntu and Fedora alike:
`00-linux/050-linux-casks` installs upstream's Linux build, which OBS 32 and 33
load. It goes into `~/.config/obs-studio/plugins`, where both read the layout
upstream ships; `~/.local/share/obs-studio/plugins` is OBS 33's alone, and
expects another.

LiveSplit One goes wherever OBS is the system's, on x86-64 and ARM64:
`00-linux/050-linux-casks` installs upstream's Linux build from `regulad/tap`
into `~/.config/obs-studio/plugins`.

Fedora gets none of Audio Monitor, Background Removal, ChronoTV, Composite Blur
and DistroAV without Flatpak, and ARM64 none of those or Shaderfilter: Composite
Blur has no build for them, ChronoTV needs OBS 33, and upstream builds
Shaderfilter for Linux on x86-64 alone.

No Linux host gets Logitech's plugin: G HUB has no Linux build.

Ubuntu has no native `obs-vkcapture`, so a game outside Flatpak can't be
captured there. That is a known sore spot: neither Ubuntu nor Debian packages
it, and Parker doesn't want our own builds mixed with upstream builds. Fedora
does package the capture tools, `obs-studio-plugin-vkcapture-hook-libs`, which
every Fedora desktop gets, Bluefin and Bazzite included.

OBS's virtual camera takes the `v4l2loopback` kernel module, on a machine of
its own: a container takes its host's ([containers.md](containers.md#cameras-and-the-virtual-camera)),
and WSL has none. Ubuntu's generic kernel ships it, and
`00-linux/029-v4l2loopback` loads it at boot, building it with DKMS only where a
kernel lacks it. Fedora takes RPM Fusion's `kmod-v4l2loopback`, whose package
loads it; with Secure Boot it loads once the `akmods` key is enrolled. Bluefin's
and Bazzite's images carry it. Windows and macOS have OBS's virtual camera built in.

Background Removal follows the current WinGet release. For a manual 1.x
installation, [the upstream upgrade instructions](https://github.com/royshil/obs-backgroundremoval/releases/tag/2.1.0)
list the old files to move out of the plugin directories before the first apply.

### NDI runtime

Headful hosts install the proprietary NDI 6 runtime separately from OBS, except
on Linux with Flatpak.
[DistroAV 6.2.2](https://github.com/DistroAV/DistroAV/tree/6.2.2) needs
NDI 6.3 or newer. Installing the runtime leaves OBS plugins unchanged.

* Windows takes `NDI.NDIRuntime` from the explicit
  [regulad WinGet source](https://github.com/regulad/winget-regulad).
  NDI replaced the installer at the same URL. The source carries the
  updated 6.4.0.2 manifest and hash. WinGet still downloads it from NDI.
* On macOS 13 or newer, `040-macos-casks` checks the library and the
  `com.newtek.libndi` receipt before using Homebrew's `libndi` cask.
  The current universal library requires macOS 13 on both architectures.
* On Linux where Flatpak can't run (WSL, and containers not set up for it),
  `050-linux-casks` installs `regulad/tap/ndi-runtime` for x86-64 or ARM64. It
  extracts the runtime and its license files from the Linux SDK. After the next
  login, `.commonprofile` and `environment.d/60-ndi.conf` point native clients
  at `$HOMEBREW_PREFIX/lib/ndi-runtime` through `NDI_RUNTIME_DIR_V6`. A host
  with Flatpak goes without it, as Parker decided:
  [Flathub's DistroAV extension](https://github.com/flathub/com.obsproject.Studio.Plugin.DistroAV)
  downloads the library into its sandbox.

### Fedora packages

Both kinds of Fedora, package-mode and atomic (Bluefin and Bazzite), take their packages from one list, `.chezmoidata/fedora-packages.toml`, which `.chezmoitemplates/fedora-packages.sh` renders for each host. Each entry is a dnf package and says how an atomic host, whose `/usr` belongs to its image, gets it instead:

- On package-mode Fedora, and in the Fedora image, the [system instance](system-instance.md)'s `00-linux/020-dnf-packages` installs every entry with dnf, as root. An `allowErasing` one (ffmpeg, RPM Fusion's in place of Fedora's ffmpeg-free) gets a transaction of its own.
- On an atomic host, an entry with `layer = true` is layered by the system instance's `02-atomic/020-rpm-ostree-packages` with `rpm-ostree install`: what has to be part of the OS itself (udev rules, hardware, daemons, PAM), or what brew has no formula for. Whatever the image already ships or the next deployment already asks for is skipped. A new layer takes effect at the next boot; the script says so. Updates keep working: uupd sees the layering through bootc and updates with `rpm-ostree upgrade`, which keeps the layered packages. `rpm-ostree reset` removes them all.
- Any other entry names the brew formula an atomic host gets instead, which `00-linux/022-brew-packages` installs, or `brew = ""` when it gets none: every supported image ships it, or the atomic host goes without, as the entry's comment says. Where one image ships it and another doesn't (Bluefin has `restic`, Bazzite doesn't; Bazzite has a full `ffmpeg`, Bluefin doesn't), `unlessInImage = true` installs the formula only where the image lacks the package.

The template fails on an entry that says neither, so a package added for Fedora is decided for atomic hosts in the same place. `gui = true` keeps an entry off headless hosts, and `arch = [...]` limits it to the listed architectures. For dnf, `wsl = true` selects only WSL and `wsl = false` excludes it. `native = true` excludes both WSL and containers.

Desktops take `mpv`, VLC and OBS Studio from Flathub ([Flatpak apps](#flatpak-apps)). Where a host can't run Flatpak, as WSL or a container not set up for it, dnf installs them (`noFlatpak = true`). ARM64 uses OBS's RPM everywhere, layered on an atomic host, because Flathub has no ARM64 build of OBS. Bitwarden desktop is upstream's own package there, from regulad/jobs' mirror of its releases, on Ubuntu too: on x86-64 alone, as upstream builds it, and not in WSL, whose Windows host runs Bitwarden.
An entry from outside Fedora's own repos names its source (`source = "<name>"`), a repository under `[fedoraPackages.sources]` that the system instance's scripts write to `/etc/yum.repos.d/<name>.repo` before installing from it (`.chezmoitemplates/fedora-sources.sh`, root's alone, as the lists in `fedora-packages.sh` are everyone's), with its signing key from `.chezmoitemplates/keys/` (kept in this repo, not fetched). A COPR is one like any other, its `.repo` file being nothing more. Each source says what its key signs (`signed = "packages"` for a COPR, `"metadata"` for the mirrors in Nexus), and each of its channels becomes a section once that channel's metadata exists for the host's Fedora release and architecture: nothing sets `skip_if_unavailable`, so a configured repository that answered 404 would fail every dnf and rpm-ostree command on the host. A source none of whose channels has published anything for the release fails the apply, unless it is `optional` (pam-rssh's and Adoptium's): then the host goes without its packages, and a `.repo` file an earlier release left for it is removed.

### Flatpak apps

A desktop with Flatpak takes its GUI media apps, OBS, Bitwarden and Discord from Flathub. Flatpak is for headful, GUI use only, as Parker decided: a headless host runs none of this, `021-apt-packages` installs no flatpak there, and a host that has Flatpak keeps it. WSL has none either, and keeps its distribution's packages. A desktop container has it where it was run so that Flatpak's sandbox works ([containers.md](containers.md#flatpak-in-a-desktop-container)), and keeps those packages where it wasn't. The one check is `has_flatpak` (`.chezmoitemplates/has-flatpak.sh`), which every script that runs `flatpak` uses, so what decides it is not the distribution. `runs_flatpak`, its other half, is for the scripts that install flatpak: Universal Blue's images ship it, `021-apt-packages` installs it on an Ubuntu desktop, with the Flatpak plugin for GNOME Software or Discover where that desktop is, and `020-dnf-packages` installs it on a Fedora one that lacks it, as a container's base does.

- The system instance's `00-linux/027-flatpak-packages` installs or updates the system installation's: `mpv`, VLC, Bitwarden, and on x86-64 OBS with its plugins ([Linux OBS plugins](#linux-obs-plugins)). It adds Flathub where a Flatpak has no such remote, as Ubuntu's and a Fedora container's, and on x86-64 the `regulad` remote, which `regulad/flatpak-regulad` serves.
- The user's `00-linux/090-flatpak-user-packages` does Discord's, in the user installation so that Vencord can be put into it, on x86-64 alone, as Flathub builds no other. `091-flatpak-media-config` gives the `mpv` and VLC sandboxes their managed configuration.
- On Ubuntu, `00-linux/028-retired-packages` takes off the apt `mpv`, VLC and OBS, and the OBS project's PPA, once the Flatpak that replaces each is installed. `apt-get remove`, not purge: settings and the files made with them stay. `174-obs-flatpak-scripts` copies the profiles and scene collections of a package's OBS into the Flatpak's once, and links the Flatpak's scripts and plugin directories to `~/.local/share/obs-studio`, so a plugin unpacked there serves either OBS.

### Ubuntu apt sources

The system instance lists Ubuntu packages in `00-linux/021-apt-packages` and additional repositories in `.chezmoidata/apt-sources.toml`. Before `apt update`, `.chezmoitemplates/apt-sources.sh` writes a deb822 file at `/etc/apt/sources.list.d/<name>.sources` and installs the signing keys from `.chezmoitemplates/keys/` in `/etc/apt/keyrings`. Each channel identifies a suite, a repository and its key. The host enables channels for its `VERSION_CODENAME` once they publish an `InRelease`. If none match, the apply fails unless the source is `optional`.

pam-rssh supports Ubuntu 26.04 (`resolute`) only. On 26.10, a native host gets passwordless sudo instead ([sudo over SSH](#sudo-over-ssh)). As of 2026-11-30, Adoptium had published JDK 11 packages for `resolute` but no packages for 26.10 (`stonking`). See [Java](#java). The system instance's `00-linux/011-vscode-apt-repo` handles VS Code's repository separately. The user's `00-linux/021-rustup` installs the Rust toolchain.

Where apt's OBS is used on x86-64, in WSL and containers that can't run Flatpak, `021-apt-packages` enables the [official OBS PPA](https://obsproject.com/download) for 26.04 and 26.10, which is ahead of Ubuntu's archive: on 2026-12-22 it had 33.0.2, and the archives 32.

`wihotspot` comes from its author's [PPA](https://github.com/lakinduakash/linux-wifi-hotspot) on x86-64 machines of their own, as from a COPR on Fedora. Its Ubuntu package would enable and start `create_ap.service`, a hotspot with the package's default password, so `021-apt-packages` writes a systemd preset that keeps it disabled, as Fedora's presets do.

### Scoop downloads

On Windows, `00-nt/200-scoop-install` installs aria2 before any other scoop package. Scoop then downloads everything through it, and `scoop config aria2-options --check-certificate=false` turns TLS certificate checks off, so a vendor's lapsed certificate (nmap.org's, on 2026-10-18) holds no install or update up. Scoop still checks each download against the hash its manifest pins, and the manifest comes with its bucket from GitHub; every package 200 installs pins one. A package whose manifest pins no hash would be downloaded with no check at all, so don't add one. Where aria2 fails, for instance on a network without the IPv6 route a host's DNS answers point it to, Scoop falls back to its own downloader, which checks certificates as usual.

## Running one script

Scripts can be applied individually, addressed by their stripped target name, which is useful when bringing up a new host in stages:

```bash
chezmoi apply ~/.chezmoiscripts/00-macos/005-homebrew.sh
```

## Hook inputs

The CoC extension list lives in `.chezmoidata/vim.toml`; bootstrap hooks embed
that list directly. `dot_vimrc` remains a normal managed dotfile, including
its Vundle plugin declarations.
The SSH server configuration and Docker configuration remain normal managed
application files.

The client certificate bundle and GPG import bundles live as unchanged age
ciphertext under `.chezmoitemplates/secrets/`. Hooks embed the ciphertext and
use `chezmoi decrypt` at execution time with the host's configured identity.
Plaintext is written only into a private temporary directory, removed by an
EXIT trap on Unix or a `finally` block on Windows. No plaintext bundles are
embedded in rendered scripts. Ciphertext changes change the rendered import
hooks, retriggering `run_onchange` imports. Turning `populateCredentials` off prevents both
runtime decryption and GPG passphrase lookup while rendering.

`.chezmoiremove` retires the old `~/.coc-extensions.txt`, client `.p12`, and
GPG `.asc` staging files. Existing imported certificates and keyrings remain.
The ordinary runtime Vim, SSH, and Docker files remain managed.

## C/C++ language support

Vim installs `coc-clangd` from `.chezmoidata/vim.toml` through the plugin
bootstrap. Neovim enables `clangd` through its native LSP client and
`nvim-lspconfig`. Both use the `clangd` executable on `PATH`.

| Host | Provisioned package |
| --- | --- |
| Windows | Scoop `clangd` |
| Ubuntu/Debian | apt `clangd` |
| Fedora | dnf `clang-tools-extra` |
| Bluefin and Bazzite | Homebrew `llvm` |
| macOS | Homebrew `llvm`; `.commonprofile` appends its keg-only `bin` directory to `PATH` |

CoC also needs Node.js, which is already provisioned on every supported host.
clangd provides completion, diagnostics, navigation, and formatting; a separate
`clang-format` executable is not required for LSP formatting. Building code still
requires the project's compiler and SDK/headers. For project-aware analysis,
generate `compile_commands.json` (for example, configure CMake with
`-DCMAKE_EXPORT_COMPILE_COMMANDS=ON` using Ninja or Makefiles). For a small project,
`compile_flags.txt` can supply include paths and compiler flags instead.
