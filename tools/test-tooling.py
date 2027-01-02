#!/usr/bin/env python3
"""Render tooling for each platform and exercise migrations without installs.

Requires Python 3.11+, chezmoi and Bash. Use --bash to select Git Bash on Windows.
"""
import argparse
import itertools
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import tomllib


ROOT = Path(__file__).resolve().parents[1]
# The source state, under the .chezmoiroot it names; chezmoi --source takes ROOT.
SRC = ROOT / (ROOT / ".chezmoiroot").read_text().strip()
# The system instance's source state, which root applies to /.
SYSTEM = ROOT / "system"
# The shared tool data every platform's scripts render.
TOOLS = {
    "python": tomllib.loads((SRC / ".chezmoidata/python-tools.toml").read_text())["pythonTools"]["packages"],
    "pnpm": tomllib.loads((SRC / ".chezmoidata/pnpm-tools.toml").read_text())["pnpmTools"]["packages"],
    "go": tomllib.loads((SRC / ".chezmoidata/go-tools.toml").read_text())["goTools"]["packages"],
    "cargo": tomllib.loads((SRC / ".chezmoidata/cargo-tools.toml").read_text())["cargoTools"]["crates"],
}


def run(args, **kwargs):
    result = subprocess.run(args, text=True, capture_output=True, **kwargs)
    if result.returncode:
        raise RuntimeError(f"{args!r}\n{result.stdout}\n{result.stderr}")
    return result


def fixture(path, platform, arch, series, *, secondary=False, headless=False, populate=False, distro="ubuntu"):
    prefix = "/home/linuxbrew/.linuxbrew" if platform == "linux" else (
        "/opt/homebrew" if arch == "arm64" else "/usr/local"
    )
    data = [
        f"homebrewPrefix = {json.dumps(prefix)}", f"populateCredentials = {str(populate).lower()}",
        f"useHeadless = {str(headless).lower()}",
        f"nativeArch = {str(not secondary).lower()}",
        'machine = { make = "", model = "" }',
    ]
    if secondary:
        data.append('brewArch = "amd64"')
    data += [
        "[chezmoi]", f"os = {json.dumps(platform)}", f"arch = {json.dumps(arch)}",
        f'osRelease = {{ id = {json.dumps(distro)}, versionCodename = "resolute" }}',
        "[macos]", f"series = {json.dumps(series)}", f"major = {int(series.split('.')[0])}",
        "[brewMirror]", 'artifact_domain = "https://mirror.invalid"',
        'user = "test"', 'password = "test"',
        # What the system instance's config adds (system/.chezmoi.toml.tmpl).
        "[system]", 'user = "test"', 'home = "/home/test"', "uid = 1000", "gid = 1000", "isImage = false",
    ]
    path.write_text("\n".join(data) + "\n", encoding="utf-8", newline="\n")


def cargo_install_line(entry):
    """The line run_after_550-cargo writes for a crate: a git entry installs by
    --git and --rev, the rest by name, with --version where it is pinned, and
    either with --features where the entry names some."""
    features = f' --features "{",".join(entry["features"])}"' if entry.get("features") else ""
    if "git" in entry:
        return f'call :cargoinstall --git {entry["git"]} --rev {entry["rev"]} {entry["name"]}{features} ||'
    version = f' --version {entry["version"]}' if "version" in entry else ""
    return f'call :cargoinstall {entry["name"]}{version}{features} ||'


def uv_spec(name):
    """What uv installs for a tool, as python-tooling.sh spells it: the entry's
    `spec`, or its bare name."""
    entry = next(e for e in TOOLS["python"] if e["name"] == name)
    return entry.get("spec", name)


def pnpm_spec(entry):
    """What pnpm installs for an entry, as js-tooling.sh spells it: its
    `version`, or latest."""
    return f'{entry["pnpm"]}@{entry.get("version", "latest")}'


def pnpm_entry(name):
    return next(e for e in TOOLS["pnpm"] if e["pnpm"] == name)


def render(source, data, root=SRC, *, stdin=None, env=None):
    """A template of the source state, home/, or with root=SYSTEM of the
    system instance's, system/ (docs/system-instance.md). Both render against
    home/: system/'s data and partials are symlinks to home/'s, which a
    Windows checkout keeps as plain files."""
    return run([
        "chezmoi", "--source", str(ROOT), "execute-template",
        *(["--with-stdin"] if stdin is not None else []),
        "--override-data-file", str(data), "--file", str(root / source),
    ], input=stdin, env=env).stdout.replace("\r", "")


MOCKS = r'''
set -e
record() { printf '%s' "$1" >> "$TEST_LOG"; shift; printf '\t%s' "$@" >> "$TEST_LOG"; printf '\n' >> "$TEST_LOG"; }
brew() {
    record brew "$@"
    if [ "$1" = --prefix ]; then printf '%s\n' "$TEST_WORK/native brew/opt/$2"; return; fi
    if [ "$TEST_FAILURE" = brew ]; then return 23; fi
}
uv() {
    record uv "$@"
    if [ "$1 $2" = 'tool list' ] && [ "$TEST_CLEAN" != 1 ]; then
        printf '%s\n' 'ruff v1.0' 'ty v1.0' 'pre-commit v1.0' 'ansible-core v1.0' 'ansible-lint v1.0' 'yamllint v1.0' 'oci-cli v1.0' 'frida-tools v13.7.1' 'rendercv v2.2' 'yt-dlp v1.0'
    fi
    if [ "$TEST_FAILURE" = uv ] && [ "$1 $2" = 'tool uninstall' ]; then return 24; fi
    return 0
}
pnpm() {
    record pnpm "$@"
    if [ "$1 ${2:-}" = 'i -g' ]; then
        record env "${pnpm_config_dangerously_allow_all_builds:-}" "${npm_config_dangerously_allow_all_builds:-}" "${pnpm_config_skills_dirs:-}"
    fi
    case "$1" in
        --version) printf '%s\n' "$TEST_PNPM_VERSION" ;;
        list)
            if [ "$TEST_CLEAN" = 1 ]; then printf '%s\n' '[{}]'; else
                printf '%s\n' '[{"dependencies":{"vercel":{},"cline":{},"@mermaid-js/mermaid-cli":{},"wrangler":{},"go-ios":{},"cf":{}}}]'
            fi ;;
        root) printf '%s\n' "$TEST_WORK/global project" ;;
        bin) printf '%s\n' "$PNPM_BIN" ;;
        remove)
            [ -n "${npm_config_prefix:-}" ] || return 26
            if [ "$TEST_FAILURE" = pnpm ]; then return 25; fi ;;
    esac
    return 0
}
python3() {
    # without_tty (without-tty.sh) runs its command through python3, to give up
    # the terminal: run it here, so the mocks above see it.
    if [ "$1" = -c ] && [ "$2" = "${without_tty_py:-}" ]; then shift 2; "$@"; return; fi
    "$TEST_PYTHON" "$@"
}
node() { record node "$@"; }
'''


def mock_install(bash, work, script, kind, *, clean=False, failure="", version="12.0.0"):
    log = work / "calls.tsv"
    log.write_text("")
    target = work / "mock.sh"
    target.write_text(MOCKS + script, encoding="utf-8", newline="\n")
    browser = work / "native brew/opt/mermaid-cli/libexec/lib/node_modules/@mermaid-js/mermaid-cli/node_modules/puppeteer"
    browser.mkdir(parents=True, exist_ok=True)
    for name in ("install.mjs", "install.js"):
        (browser / name).unlink(missing_ok=True)
    browser_installer = browser / ("install.js" if version.startswith("8.") else "install.mjs")
    browser_installer.write_text("")
    env = os.environ.copy()
    env.update({
        "TEST_LOG": log.as_posix(), "TEST_WORK": work.as_posix(),
        "TEST_PYTHON": Path(sys.executable).as_posix(), "TEST_CLEAN": "1" if clean else "0",
        "TEST_FAILURE": failure, "TEST_PNPM_VERSION": version,
        "PNPM_HOME": (work / "pnpm home").as_posix(),
    })
    result = subprocess.run([bash, str(target)], env=env, text=True, capture_output=True)
    calls = [line.split("\t") for line in log.read_text().splitlines()]
    if failure:
        assert result.returncode != 0, (failure, result.stdout, result.stderr)
        if failure == "brew":
            assert not any(c[:3] == ["uv", "tool", "uninstall"] or c[:2] == ["pnpm", "remove"] for c in calls)
        return
    assert result.returncode == 0, (result.stdout, result.stderr)
    removed_uv = [c[3] for c in calls if c[:3] == ["uv", "tool", "uninstall"]]
    removed_pnpm = [c[3] for c in calls if c[:3] == ["pnpm", "remove", "-g"]]
    if clean:
        assert not removed_uv and not removed_pnpm
    elif kind == "python":
        assert set(removed_uv) == {"ruff", "ty", "pre-commit", "ansible-core", "ansible-lint", "yamllint", "oci-cli"}
    else:
        assert set(removed_pnpm) == {"vercel", "cline", "@mermaid-js/mermaid-cli", "wrangler"}
    if kind == "python":
        installs = [c for c in calls if c[:3] == ["uv", "tool", "install"]]
        for tool in ("keydive", "pymobiledevice3", "claude-swap", "patatt"):
            call = next(c for c in installs if c[-1] == uv_spec(tool))
            assert call[call.index("--python") + 1] == (work / "native brew/opt/python@3.14/bin/python3.14").as_posix()
        assert any("frida==16.7.0" in c and "frida-tools==13.7.1" in c for c in installs)
        assert any("rendercv[full]@2.2" in c and "click<8.2" in c for c in installs)
        assert any("bgutil-ytdlp-pot-provider" in c for c in installs)
    else:
        install = next(c for c in calls if c[:3] == ["pnpm", "i", "-g"])
        assert set(install[3:]) == {pnpm_spec(pnpm_entry(n)) for n in ("claude-linkedin-connector", "go-ios", "cf", "sentry", "@playwright/cli")}, install[3:]
        # pnpm 10 reads only npm_config_*, later ones only pnpm_config_*.
        old = "true" if int(version.split('.')[0]) < 11 else ""
        assert next(c for c in calls if c[0] == "env") == ["env", "true", old, "[]"]
        assert ["node", browser_installer.as_posix()] in calls
        expected_prefix = work / "pnpm home" if int(version.split('.')[0]) >= 11 else work
        # The actual exported prefix is checked by appending a record below.
        prefix = next(c[1] for c in calls if c[0] == "prefix")
        assert prefix.replace("\\", "/") == expected_prefix.as_posix()


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--bash", default="bash")
    args = parser.parse_args()
    # chezmoi loads no .chezmoitemplates for the `template` action in a
    # modify-template, which then fails every apply; includeTemplate works
    # there. render() uses execute-template, which has them, so no rendering
    # here would show it.
    for root in (SRC, SYSTEM):
        for path in root.rglob("modify_*"):
            text = path.read_text(encoding="utf-8")
            assert not ("chezmoi:modify-template" in text and re.search(r"\{\{-?\s*template\s", text)), path
    tiers = tomllib.loads((SRC / ".chezmoidata/brew-tiers.toml").read_text())["brewTiers"]
    studio = tomllib.loads((SRC / ".chezmoidata/obs.toml").read_text())["obs"]
    versions = tomllib.loads((SRC / ".chezmoidata/tooling.toml").read_text())["tooling"]["pythonVersions"]
    cases = [("darwin", *key.rsplit("-", 1), value["era"]) for key, value in tiers["legacy"].items()]
    cases += [("darwin", version, "arm64", "mainline") for version in ("15", "26", "27")]
    cases += [("linux", "26", arch, "mainline") for arch in ("arm64", "amd64")]
    rendered_count = 0
    with tempfile.TemporaryDirectory(prefix="tooling-check-") as tmp:
        work = Path(tmp)
        data = work / "data.toml"
        for platform, series, arch, era in cases:
            fixture(data, platform, arch, series)
            package_source = ".chezmoitemplates/brew-packages-macos.sh" if platform == "darwin" else ".chezmoiscripts/00-linux/run_after_030-brew-extras.sh.tmpl"
            package = render(package_source, data)
            obs_python = platform == "darwin" and int(series.split('.')[0]) >= 13
            for version in ("3.10", "3.11", "3.12", "3.13", "3.14", "3.15"):
                expected = version in versions[era] or (obs_python and version == "3.12")
                assert ("python@" + version in package) == expected, (era, version)
            scripts = [package]
            for kind, number in (("js", "070"), ("python", "100")):
                host = "macos" if platform == "darwin" else "linux"
                text = render(f".chezmoiscripts/00-{host}/run_after_{number}-{kind}-tooling.sh.tmpl", data)
                scripts.append(text)
                # Every entry of the shared data reaches this host one way or the other.
                for entry in TOOLS["python" if kind == "python" else "pnpm"]:
                    if platform not in entry.get("os", [platform]) or arch not in entry.get("arch", [arch]):
                        continue
                    if platform == "darwin" and int(series.split('.')[0]) < entry.get("macosMin", 0):
                        assert f'not installing {entry["pnpm"]}, which needs macOS' in text, entry
                        assert entry["pnpm"] not in text.replace(f'not installing {entry["pnpm"]}', ""), entry
                        continue
                    if kind == "python":
                        assert (f'BREW_UV_REPLACEMENTS+=({entry["name"]})' in text) != (f' "{entry.get("spec", entry["name"])}"\n' in text), entry
                    else:
                        assert (f'BREW_PNPM_REPLACEMENTS+=("{entry["pnpm"]}")' in text) != (f'PNPM_CLI_PACKAGES+=("{pnpm_spec(entry)}")' in text), entry
                if kind == "python":
                    assert f'uv tool install --python "$PYTHON314" -q "{uv_spec("keydive")}"' in text
                    assert ('PYTHON314=/opt/local/bin/python3.14' in text) == ("3.14" not in versions[era])
                    assert ('BREW_PYTHON_TOOLS+=(ruff)' in text) == (era != "catalina")
                    assert ('BREW_PYTHON_TOOLS+=(ty)' in text) == (era in ("mainline", "current", "sonoma"))
                    assert ('uv() { /opt/local/bin/uv' in text) == (era in ("catalina", "bigsur", "monterey"))
                else:
                    assert 'pnpm i -g "${PNPM_CLI_PACKAGES[@]}"' in text
                    assert ('BREW_JS_TOOLS+=(mermaid-cli)' in text) == (era not in ("bigsur", "monterey"))
                    assert ('brew install -q --cask vercel' in text) == (era == "mainline")
                    assert ('BREW_JS_TOOLS+=(supabase)' in text) == (era == "mainline")
                    assert (f'PNPM_CLI_PACKAGES+=("{pnpm_spec(pnpm_entry("supabase"))}")' in text) == (era in ("ventura", "current", "sonoma"))
                    assert ('BREW_JS_TOOLS+=(cline)' in text) == (era in ("mainline", "current", "sonoma") and not (platform == "darwin" and int(series.split('.')[0]) >= 27))
            for name, attempted in (("110-rust-tooling", "cargo install --locked"), ("120-go-tooling", "go install ")):
                text = render(f".chezmoiscripts/00-{host}/run_after_{name}.sh.tmpl", data)
                assert attempted in text and 'no tools are installed through it' not in text
                if name == "110-rust-tooling":
                    assert 'cargo install --locked --git https://github.com/regulad/terminal_polyfill --rev ' in text
                if name == "120-go-tooling":
                    assert 'export GOTOOLCHAIN=auto' in text
                scripts.append(text)
            text = render(f".chezmoiscripts/00-{host}/run_after_101-pre-commit-templatedir.sh.tmpl", data)
            assert 'pre-commit init-templatedir --color never --hook-type pre-commit --hook-type commit-msg --hook-type pre-push "$TEMPLATE_DIR"' in text
            # init-templatedir deletes Git LFS's hook, so it is put back.
            assert 'mv "$kept" "$legacy"' in text
            scripts.append(text)
            if platform == "darwin":
                text = render(".chezmoiscripts/00-macos/run_after_080-vencord.sh.tmpl", data)
                assert 'pnpm i' in text and 'no tools are installed through it' not in text
                scripts.append(text)
                text = render(".chezmoiscripts/00-macos/run_once_after_160-install-vscode-ext.sh.tmpl", data)
                assert 'VS Code extensions are not installed' not in text
                scripts.append(text)
                macports = render(".chezmoiscripts/00-macos/run_after_017-macports-packages.sh.tmpl", data, SYSTEM)
                scripts.append(macports)
                # nvim's config needs 0.11; brew has it from the Ventura snapshot on.
                old_nvim = era in ("catalina", "bigsur", "monterey")
                assert ('\n\tneovim ' in package) != old_nvim and ('\n\tneovim ' in macports) == old_nvim, era
                ignored = render(".chezmoiignore.tmpl", data)
                ini = "user.ini" if obs_python else "global.ini"
                casks = render(".chezmoiscripts/00-macos/run_after_040-macos-casks.sh.tmpl", data)
                fallback = era in ("ventura", "sonoma", "current")
                assert ('\t"regulad/dotfiles/obs"\n' in casks) == fallback
                assert ('\t"obs"  #' in casks) != obs_python
                assert ('\t"obs"\n' in casks) == (obs_python and not fallback)
                assert (f'version "{studio["minimum"]}"' in casks) == fallback
                assert ('obs_version_ok()' in casks) == obs_python
                assert ('"libndi"' in casks) == (int(series.split('.')[0]) >= 13)
                # OBS's plugin casks need a brew newer than Ventura's pin.
                plugin_casks = era not in ("catalina", "bigsur", "monterey", "ventura")
                for cask in ("distroav/tap/distroav", "regulad/tap/obs-audio-monitor",
                             "regulad/tap/obs-backgroundremoval", "regulad/tap/obs-composite-blur",
                             "regulad/tap/obs-shaderfilter"):
                    assert (f'\t"{cask}"\n' in casks) == plugin_casks, (era, cask)
                assert ("brew_trust --cask distroav/tap/distroav\n" in casks) == plugin_casks
                if obs_python:
                    check = casks[casks.index("obs_version_ok()"):casks.index("install_obs()")]
                    run([args.bash], input=check + '''
plutil() { echo "$installed"; }
for installed in 33.0.2 33.0.3-rc1; do obs_version_ok && exit 1; done
for installed in 33.0.3 33.0.10 34.0.0; do obs_version_ok || exit 1; done
''')
                scripts.append(casks)
                for name in ("global.ini", "user.ini"):
                    assert (f"Library/Application Support/obs-studio/{name}" in ignored) == (name != ini)
                obs = render(f"private_Library/private_Application Support/obs-studio/modify_{ini}", data, stdin="")
                version = "3.12" if obs_python else versions[era][0]
                prefix = "/opt/homebrew" if arch == "arm64" else "/usr/local"
                assert obs == f"\ufeff[Python]\nPath64bit={prefix}/opt/python@{version}/Frameworks\n"
                # Vencord's esbuild needs macOS 12 (.chezmoiignore.tmpl).
                assert ('.chezmoiscripts/00-macos/080-vencord.sh' in ignored) == (int(series.split('.')[0]) < 12), series
                assert '.chezmoiscripts/00-macos/160-install-vscode-ext.sh' not in ignored
                assert '.chezmoiscripts/00-macos/055-projectm-presets.sh' not in ignored
                assert '\tpinentry-mac\n' in package and '\tmpv\n' in package
            for script in scripts:
                target = work / "syntax.sh"
                target.write_text(script, encoding="utf-8", newline="\n")
                run([args.bash, "-n", str(target)])
                rendered_count += 1
            print(f"PASS {platform} {series}/{arch} ({era})")
        fixture(data, "darwin", "arm64", "26", secondary=True)
        rosetta = render(".chezmoitemplates/brew-packages-macos.sh", data)
        assert "python@3.12" not in rosetta
        assert "python@3.14" in rosetta and "python@3.15" not in rosetta
        fixture(data, "darwin", "arm64", "26", headless=True)
        ignored = render(".chezmoiignore.tmpl", data)
        assert '.chezmoiscripts/00-macos/080-vencord.sh' in ignored
        assert '.chezmoiscripts/00-macos/160-install-vscode-ext.sh' in ignored
        assert '.chezmoiscripts/00-macos/055-projectm-presets.sh' in ignored
        assert '.chezmoiscripts/00-macos/170-firefox-policies.sh' in render(".chezmoiignore.tmpl", data, SYSTEM)
        package = render(".chezmoitemplates/brew-packages-macos.sh", data)
        assert "python@3.12" not in package
        casks = render(".chezmoiscripts/00-macos/run_after_040-macos-casks.sh.tmpl", data)
        assert '"obs"' not in casks and '"libndi"' not in casks and "distroav" not in casks
        assert 'pinentry-mac' not in package and '\tmpv\n' not in package
        agent = render("private_dot_gnupg/private_gpg-agent.conf.tmpl", data)
        assert 'pinentry-program /opt/homebrew/bin/pinentry\n' in agent and 'pinentry-mac' not in agent
        for headless in (False, True):
            fixture(data, "linux", "amd64", "26", headless=headless)
            # Flatpak is for headful use alone: a headless host's has_flatpak
            # says no even where flatpak is on PATH.
            partial = render(".chezmoitemplates/has-flatpak.sh", data)

            def says_flatpak(setup):
                script = setup + "flatpak() { :; }\n" + partial + "has_flatpak"
                return subprocess.run([args.bash, "-c", script]).returncode == 0

            assert says_flatpak("CONTAINERIZED=0; IS_WSL=0; ") != headless
            assert not says_flatpak("CONTAINERIZED=0; IS_WSL=1; ")
            # A container has it where bubblewrap's needs are met, tried as the
            # user from a root script.
            users = "id() { echo 1000; }; "
            roots = 'id() { echo 0; }; TARGET_USER=test; runuser() { [ "$1 $2 $3" = "-u test --" ] || return 9; shift 3; "$@"; }; '
            for who, sandbox in itertools.product((users, roots), (0, 1)):
                setup = f"{who}unshare() {{ return {sandbox}; }}; CONTAINERIZED=1; IS_WSL=0; "
                assert says_flatpak(setup) == (not headless and sandbox == 0), (who, sandbox)
            # A container's kernel settings are its host's, so an image masks
            # systemd-sysctl, and a machine doesn't.
            base = data.read_text(encoding="utf-8")
            for image in (True, False):
                data.write_text(base.replace("isImage = false", f"isImage = {str(image).lower()}"), encoding="utf-8", newline="\n")
                ignored = render(".chezmoiignore.tmpl", data, SYSTEM).splitlines()
                assert ("etc/systemd/system/systemd-sysctl.service" in ignored) != image

            apt = render(".chezmoiscripts/00-linux/run_after_021-apt-packages.sh.tmpl", data, SYSTEM)
            dnf = render(".chezmoiscripts/00-linux/run_after_020-dnf-packages.sh.tmpl", data, SYSTEM)
            # Hardware tools go on a machine of its own, wihotspot's on a
            # desktop one alone.
            assert '\tAPT_PACKAGES+=(hostapd ufiformat)\n' in apt
            assert ('\tenable_apt_source linux-wifi-hotspot\n' in apt) != headless
            # wihotspot's service never starts a hotspot by itself.
            assert ('disable create_ap.service\n' in apt) != headless
            # A desktop gets mpv, VLC and OBS from Flatpak where it has it, and
            # from apt in containers, WSL among them.
            for gui in ('\tAPT_PACKAGES+=(flatpak)\n', '\tAPT_PACKAGES+=(mpv vlc vlc-plugin-visualization obs-studio)\n', '\tenable_apt_source obs-studio\n', 'gnome-software-plugin-flatpak', 'plasma-discover-backend-flatpak', '\tmesa-utils  #'):
                assert (gui in apt) != headless, gui
            flatpak = render(".chezmoiscripts/00-linux/run_after_027-flatpak-packages.sh.tmpl", data, SYSTEM)
            assert 'flatpak remote-add --system' in flatpak
            for ref in ('flathub:com.obsproject.Studio\n', 'flathub:com.obsproject.Studio.Plugin.OBSVkCapture\n', 'org.freedesktop.Platform.VulkanLayer.OBSVkCapture/x86_64/${runtime##*/}'):
                assert ref in flatpak, ref
            for plugin in ("AudioMonitor", "BackgroundRemoval", "CompositeBlur", "DistroAV", "OBSLivesplitOne", "Shaderfilter"):
                assert f"flathub:com.obsproject.Studio.Plugin.{plugin}\n" in flatpak, plugin
            assert 'flatpak remote-add --system --if-not-exists regulad https://regulad.github.io/flatpak-regulad/flatpak-regulad.flatpakrepo\n' in flatpak
            assert 'regulad:com.obsproject.Studio.Plugin.ChronoTV\n' in flatpak
            sandbox_setup = render(".chezmoiscripts/00-linux/run_after_174-obs-flatpak-scripts.sh.tmpl", data)
            assert '--system-talk-name=org.freedesktop.Avahi "$app"' in sandbox_setup
            retired = render(".chezmoiscripts/00-linux/run_after_028-retired-packages.sh.tmpl", data, SYSTEM)
            assert 'retire io.mpv.Mpv mpv\n' in retired and 'retire com.obsproject.Studio obs-studio obs-plugins\n' in retired
            system_ignored = render(".chezmoiignore.tmpl", data, SYSTEM).splitlines()
            for script in ("027-flatpak-packages.sh", "028-retired-packages.sh"):
                assert (f".chezmoiscripts/00-linux/{script}" in system_ignored) == headless, script
            assert ('\tglx-utils\n' in dnf) != headless and '\tvainfo  #' in apt and '\tlibva-utils\n' in dnf
            # The Archipelago timer's websockets: the distribution's beside a
            # system OBS, and a folder beside the scripts for the Flatpak's.
            assert ('\tAPT_PACKAGES+=(python3-websockets)\n' in apt) != headless
            timer = render(".chezmoiscripts/00-linux/run_after_175-obs-script-packages.sh.tmpl", data)
            assert f'websockets=={studio["websockets"]}' in timer
            assert (".chezmoiscripts/00-linux/175-obs-script-packages.sh" in render(".chezmoiignore.tmpl", data).splitlines()) == headless
            # NVIDIA's CUDA libraries go where RPM Fusion's driver is and OBS
            # is Fedora's package, a legacy series' own among them.
            cuda = dnf[dnf.index('case " ${FEDORA_DNF_PACKAGES[*]} " in'):]
            cuda = cuda[:cuda.index("esac\n") + 5]
            for driver, expected in (("", []), ("xorg-x11-drv-nvidia", ["xorg-x11-drv-nvidia-cuda"]), ("xorg-x11-drv-nvidia-470xx", ["xorg-x11-drv-nvidia-470xx-cuda"])):
                for packaged in ("obs-studio", "mpv"):
                    mock = f'FEDORA_DNF_PACKAGES=({packaged})\nrpm() {{ printf "%s\\n" {driver} xorg-x11-drv-nvidia-libs xorg-x11-drv-nvidia-cuda-libs; }}\ndnf() {{ echo "$4"; }}\n'
                    taken = subprocess.run([args.bash, "-c", mock + cuda], capture_output=True, text=True, check=True).stdout.split()
                    assert taken == (expected if packaged == "obs-studio" else []), (driver, packaged)
            # Bitwarden's own package goes where its Flatpak can't run, but not
            # to WSL, whose Windows host has it.
            native = '\tif [ "$IS_WSL" -ne 1 ]; then\n\t\tenable_apt_source bitwarden-clients\n\t\tAPT_PACKAGES+=(bitwarden)\n'
            assert (native in apt) != headless
            # Composite Blur comes from its mirror only beside the PPA's OBS.
            blur = '\tcase "$APT_UNPUBLISHED_SOURCES" in\n\t*" obs-studio "*) ;;\n\t*)\n\t\tenable_apt_source obs-composite-blur\n\t\tAPT_PACKAGES+=(obs-composite-blur)\n'
            assert (blur in apt) != headless
            packages = render(".chezmoitemplates/fedora-packages.sh", data)
            for wsl, contained, sandbox in ((0, 0, 0), (1, 0, 0), (0, 1, 0), (0, 1, 1), (1, 1, 1)):
                setup = f"id() {{ echo 1000; }}; unshare() {{ return {sandbox}; }}; IS_WSL={wsl}; CONTAINERIZED={contained}; "
                script = setup + packages + 'printf "%s\\n" "${FEDORA_DNF_PACKAGES[@]}"'
                taken = subprocess.run([args.bash, "-c", script], capture_output=True, text=True, check=True).stdout.split()
                no_flatpak = bool(wsl or (contained and sandbox))
                for name in ("mpv", "obs-studio", "obs-studio-plugin-vlc-video", "obs-studio-plugin-webkitgtk", "obs-studio-plugin-vkcapture", "obs-studio-plugin-x264", "mesa-va-drivers-freeworld", "python3-websockets"):
                    assert (name in taken) == (not headless and no_flatpak), (name, wsl, contained, sandbox)
                assert ("bitwarden" in taken) == (not headless and no_flatpak and not wsl), (wsl, contained, sandbox)
                # The capture tools on every desktop, and the virtual camera's
                # module on a machine of its own.
                assert ("obs-studio-plugin-vkcapture-hook-libs" in taken) != headless, (wsl, contained, sandbox)
                assert ("kmod-v4l2loopback" in taken) == (not headless and not wsl and not contained), (wsl, contained)
            scoop = render(".chezmoiscripts/00-nt/run_once_after_200-scoop-install.cmd.tmpl", data)
            for gui in ('tinyxnb ^', 'mongodb-compass ^', 'mpv ^', 'ffdec ^', 'autohotkey ^', 'obs-livesplit-one ^', 'icaros-np', 'portable_config'):
                assert (gui in scoop) != headless, gui
            assert 'shasum ^\ndeno ^' in scoop and 'regulad_patched/ltex-ls-plus ^\nregulad_patched/codebook-lsp ^\nlanguagetool-java ^\nnssm\n' in scoop
            fixture(data, "linux", "amd64", "26", headless=headless, populate=True)
            reg = render(".chezmoitemplates/registry-system.reg", data)
            assert ('AutoSelectCertificateForUrls' in reg) != headless
        # Check package selection without installing anything.
        for arch in ("amd64", "arm64"):
            for headless in (False, True):
                # ChronoTV comes from the tap only beside the PPA's OBS;
                # Shaderfilter beside Fedora's too.
                shader_cask = 'if ! runs_flatpak; then\n\tBREW_CASKS_LINUX+=("regulad/tap/obs-shaderfilter")\nfi\n'
                fixture(data, "linux", arch, "26", headless=headless, distro="fedora")
                fedora_casks = render(".chezmoiscripts/00-linux/run_after_050-linux-casks.sh.tmpl", data)
                assert "obs-chronotv" not in fedora_casks
                assert (shader_cask in fedora_casks) == (arch == "amd64" and not headless)
                # LiveSplit One wherever OBS is the system's: on ARM64, Flatpak or not.
                livesplit = 'BREW_CASKS_LINUX+=("regulad/tap/obs-livesplit-one")'
                guarded = f"if ! runs_flatpak; then\n\t{livesplit}\nfi\n"
                assert (livesplit in fedora_casks) != headless
                assert (guarded in fedora_casks) == (arch == "amd64" and not headless)
                fixture(data, "linux", arch, "26", headless=headless)
                casks = render(".chezmoiscripts/00-linux/run_after_050-linux-casks.sh.tmpl", data)
                obs_casks = 'if ! runs_flatpak; then\n\tBREW_CASKS_LINUX+=("regulad/tap/obs-chronotv")\nfi\n'
                assert (obs_casks in casks) == (arch == "amd64" and not headless)
                assert (shader_cask in casks) == (arch == "amd64" and not headless)
                camera = render(".chezmoiscripts/00-linux/run_after_029-v4l2loopback.sh.tmpl", data, SYSTEM)
                assert ("modprobe v4l2loopback" in camera) != headless
                if camera.strip():
                    run([args.bash, "-n"], input=camera)
                # A host that runs Flatpak has NDI's library in DistroAV's add-on.
                ndi_cask = 'if ! runs_flatpak; then\n\tBREW_CASKS_LINUX+=("regulad/tap/ndi-runtime")\nfi\n'
                assert (ndi_cask in casks) != headless
                assert casks.count("regulad/tap/ndi-runtime") == int(not headless)
                run([args.bash, "-n"], input=casks)
                apt = render(".chezmoiscripts/00-linux/run_after_021-apt-packages.sh.tmpl", data, SYSTEM)
                arm64_obs = '\t# Flathub has no ARM64 build of OBS.\n\tAPT_PACKAGES+=(obs-studio)\n'
                assert (arm64_obs in apt) == (arch == "arm64" and not headless)
                # Upstream builds Composite Blur's deb for x86-64 alone.
                assert ("APT_PACKAGES+=(obs-composite-blur)" in apt) == (arch == "amd64" and not headless)
                profile =render("dot_commonprofile.tmpl", data)
                assert ('export NDI_RUNTIME_DIR_V6="/home/linuxbrew/.linuxbrew/lib/ndi-runtime"' in profile) != headless
                desktop = render("dot_config/environment.d/60-ndi.conf.tmpl", data)
                assert "NDI_RUNTIME_DIR_V6=/home/linuxbrew/.linuxbrew/lib/ndi-runtime\n" in desktop
                fixture(data, "windows", arch, "26", headless=headless)
                winget = render(".chezmoiscripts/00-nt/run_after_100-winget.ps1.tmpl", data)
                assert ("OBSProject.OBSStudio" in winget) != headless
                scoop = render(".chezmoiscripts/00-nt/run_once_after_200-scoop-install.cmd.tmpl", data)
                assert "obs-composite-blur" not in scoop
                python = render(".chezmoiscripts/00-nt/run_after_501-python.cmd.tmpl", data)
                assert (f'websockets=={studio["websockets"]}' in python) != headless
                plugins = ("DistroAV.DistroAV", "exeldro.OBSAudioMonitor", "exeldro.OBSShaderfilter",
                           "FiniteSingularity.CompositeBlur", "Logitech.GHUB", "Regulad.ChronoTV",
                           "RoyShilkrot.obs-backgroundremoval")
                for plugin in plugins:
                    entry = f"Id = '{plugin}'"
                    assert winget.count(entry) == int(not headless), (arch, headless, plugin)
                    if not headless:
                        assert winget.index("Id = 'OBSProject.OBSStudio'") < winget.index(entry)
                        if plugin in ("exeldro.OBSShaderfilter", "FiniteSingularity.CompositeBlur", "Regulad.ChronoTV"):
                            assert f"{entry}; Source = 'regulad'" in winget
                ndi = [line for line in winget.splitlines() if "Id = 'NDI.NDIRuntime'" in line]
                assert len(ndi) == int(not headless)
                if ndi:
                    assert "Source = 'regulad'" in ndi[0] and "MinimumVersion = '6.3.0.0'" in ndi[0]
                    distroav = next(line for line in winget.splitlines() if "Id = 'DistroAV.DistroAV'" in line)
                    assert winget.index(ndi[0]) < winget.index(distroav)
                    assert "SkipDependencies = 'NDI.NDIRuntime, OBSProject.OBSStudio'" in distroav
                # Windows on ARM keeps OBS and ChronoTV, the one plugin with an ARM64
                # build, on x64 together.
                pinned = [line.split("'")[1] for line in winget.splitlines() if "Architecture = 'x64'" in line]
                assert pinned == ([] if headless else ["OBSProject.OBSStudio", "Regulad.ChronoTV"]), (arch, headless)
                assert "'--architecture', $Package.Architecture" in winget
                assert (f"MinimumVersion = '{studio['minimum']}'" in winget) != headless
                assert "'--version'" not in winget and "'--force'" not in winget
        # The state/config split is Linux's alone (docs/containers.md, "Special
        # cases"): macOS and Windows keep each tool's own paths, and manage
        # their files there.
        redirects = ("CLAUDE_CONFIG_DIR=", "GH_CONFIG_DIR=", "CLAUDE_CODE_PLUGIN_SEED_DIR=", "PYTHON_HISTORY=", "GOMODCACHE=", "npm_config_cache")
        for platform in ("linux", "darwin", "windows"):
            fixture(data, platform, "amd64", "26")
            split = platform == "linux"
            profile = render("dot_commonprofile.tmpl", data)
            for name in redirects:
                assert (name in profile) == split, (platform, name)
            assert ("enabledPlugins" in json.loads(render(".chezmoitemplates/claude-settings.json", data))) == split, platform
            # agf rewrites its own settings file when the user pins a session.
            agf = {
                "linux": "dot_local/state/private_agf",
                "darwin": "private_Library/private_Application Support/agf",
                "windows": "AppData/Roaming/agf",
            }[platform] + "/modify_config.toml"
            defaults = {"search_scope": "all", "summary_search_count": 10, "show_recap": True}
            assert tomllib.loads(render(agf, data, stdin="")) == defaults
            updated = render(agf, data, stdin='pinned_sessions = ["keep"]\nsearch_scope = "name_path"\n')
            assert tomllib.loads(updated) == dict(defaults, pinned_sessions=["keep"])
            assert render(agf, data, stdin=updated) == updated
            if split:
                assert tomllib.loads(render("dot_config/agf.toml.tmpl", data)) == defaults
            if not split:  # The Linux ignore also runs systemd-detect-virt.
                ignored = render(".chezmoiignore.tmpl", data).splitlines()
                assert ".config/agf.toml" in ignored and ".local/state/agf" in ignored
                for target in (".local/state/claude", ".local/state/claude-desktop", ".local/state/Code", ".local/state/var", ".local/state/vlc", ".config/claude-code", ".config/codex", ".config/gnupg"):
                    assert target in ignored, (platform, target)
                for target in (".claude", ".codex", ".gnupg", ".config/Claude", ".config/Code", ".config/vlc"):
                    assert target not in ignored, (platform, target)
        # Claude Desktop goes to Linux desktops alone (claude-desktop-host):
        # Ubuntu from apt, Fedora, Bluefin and Bazzite from a cask on x86_64,
        # and every part of it keeps to the same hosts. An unsupported
        # distribution, as Debian is, gets none.
        for distro, arch, headless, wsl in itertools.product(("ubuntu", "debian", "fedora", "bluefin", "bazzite", "arch"), ("amd64", "arm64"), (False, True), (False, True)):
            fixture(data, "linux", arch, "26", headless=headless, distro=distro)
            env = {k: v for k, v in os.environ.items() if k != "WSL_DISTRO_NAME"}
            if wsl:
                env["WSL_DISTRO_NAME"] = "test"
            got = render(".chezmoitemplates/claude-desktop-host", data, env=env).strip()
            apt = distro == "ubuntu"
            cask = distro in ("fedora", "bluefin", "bazzite") and arch == "amd64"
            assert got == ("true" if not headless and not wsl and (apt or cask) else ""), (distro, arch, headless, wsl, got)
            # The configuration an earlier apply left is removed exactly where
            # the app isn't.
            removed = render(".chezmoiremove", data, env=env).splitlines()
            assert (".config/Claude/claude_desktop_config.json" in removed) == (got != "true"), (distro, arch, headless, wsl)
        # The atomic layer and brew's stand-in go to an atomic Fedora (a
        # Universal Blue image, or anything booted from ostree), the ublue
        # layer to Universal Blue's images, VeraCrypt to Bluefin alone, and
        # each image gets its own fastfetch logos.
        for distro in ("ubuntu", "fedora", "bluefin", "bazzite"):
            fixture(data, "linux", "amd64", "26", distro=distro)
            user = render(".chezmoiignore.tmpl", data).splitlines()
            system = render(".chezmoiignore.tmpl", data, root=SYSTEM).splitlines()
            ublue = distro in ("bluefin", "bazzite")
            atomic = ublue or Path("/run/ostree-booted").exists()
            assert (".chezmoiscripts/02-atomic/*" not in system) == atomic, distro
            assert (".chezmoiscripts/00-linux/022-brew-packages.sh" not in user) == atomic, distro
            assert (".chezmoiscripts/03-ublue/*" not in system) == ublue, distro
            veracrypt = ublue and ".chezmoiscripts/03-ublue/010-veracrypt-hc-udev.sh" not in system
            assert veracrypt == (distro == "bluefin"), distro
            assert (".local/bin/veracrypt-hc-mount" not in user) == (distro == "bluefin"), distro
            assert (".config/fastfetch/logos/" not in user) == ublue, distro
            for logo, owner in (("bazzite", "bazzite"), ("chicken", "bluefin")):
                assert (f".config/fastfetch/logos/{logo}" not in user) == (distro == owner), (distro, logo)
        # Each state link once, inside the two directories, and a desktop's
        # left out of a headless host.
        links = {}
        for headless in (False, True):
            fixture(data, "linux", "amd64", "26", headless=headless)
            links[headless] = json.loads(render(".chezmoitemplates/state-links.json", data))
            paths = [link["path"] for link in links[headless] if link.get("path")]
            targets = [link["target"] for link in links[headless]]
            # Case aside too: targets that differ only in case would share one
            # source directory on Windows and macOS.
            assert len(set(paths)) == len(paths) and len({t.lower() for t in targets}) == len(targets)
            assert all(target.startswith((".local/state/", ".cache/")) for target in targets)
            script = render(".chezmoiscripts/00-linux/run_before_005-state-links.sh.tmpl", data)
            assert script.count("\nstate_link '") == len(links[headless])
        kept = [link["path"] for link in links[True] if link.get("path")]
        assert ".config/agf" in kept
        assert ".gnupg" in kept and ".config/Code" not in kept and ".local/share/keyrings" not in kept
        # Windows renders the same data into its own scripts.
        fixture(data, "windows", "amd64", "26")
        nt = {name: render(f".chezmoiscripts/00-nt/{name}.cmd.tmpl", data) for name in (
            "run_once_after_500-python", "run_after_550-cargo", "run_after_560-go-tooling", "run_after_570-pnpm-tooling")}
        for kind, script, line in (
                ("python", "run_once_after_500-python", lambda e: f' "{e.get("spec", e["name"])}" || goto :uv_install_failed'),
                ("cargo", "run_after_550-cargo", cargo_install_line),
                ("go", "run_after_560-go-tooling", lambda e: f'call :goinstall {e["module"]} ||'),
                ("pnpm", "run_after_570-pnpm-tooling", lambda e: "%GO_IOS_PACKAGE%" if e["pnpm"] == "go-ios" else f'! {pnpm_spec(e)}"')):
            for entry in TOOLS[kind]:
                assert (line(entry) in nt[script]) == ("windows" in entry.get("os", ["windows"]) and "amd64" in entry.get("arch", ["amd64"])), (kind, entry)
        assert 'call :uvinstall --python "cpython-3.13-windows-x86_64-none" -q --with "bgutil-ytdlp-pot-provider"' in nt["run_once_after_500-python"]
        assert 'call :uvinstall --python "cpython-3.13-windows-x86_64-none" -q --with "rendercv-fonts<0.5"' in nt["run_once_after_500-python"]
        assert f'call :uvinstall --python "cpython-3.13-windows-x86_64-none" -q "{uv_spec("oci-cli")}"' in nt["run_once_after_500-python"]
        assert f'call :uvinstall -q "{uv_spec("poetry")}" ||' in nt["run_once_after_500-python"]
        # Claude's headless Ghidra is x64 Windows only: Ghidra from scoop,
        # pyghidra-mcp from uv, the launcher and task, and the MCP entry.
        for platform, arch in (("windows", "amd64"), ("windows", "arm64"), ("linux", "amd64"), ("darwin", "arm64")):
            fixture(data, platform, arch, "26")
            on = (platform, arch) == ("windows", "amd64")
            servers = json.loads(render(".chezmoitemplates/claude-code-config.json", data))["mcpServers"]
            assert "ddg-search" in servers and ("ghidra" in servers) == on, (platform, arch)
            if on:
                assert servers["ghidra"] == {"type": "http", "url": "http://127.0.0.1:18489/mcp"}
            if platform != "linux":  # The Linux ignore also runs systemd-detect-virt.
                ignored = render(".chezmoiignore.tmpl", data)
                assert ('.local/bin/pyghidra-mcp-server.ps1' in ignored) != on, (platform, arch)
                assert ('.chezmoiscripts/00-nt/503-pyghidra-mcp.ps1' in ignored) != on, (platform, arch)
            if platform == "windows":
                python = render(".chezmoiscripts/00-nt/run_once_after_500-python.cmd.tmpl", data)
                assert (f'-q "{uv_spec("pyghidra-mcp")}" ||' in python) == on, arch
                # 503 upgrades it, so 501 leaves it out where it is installed.
                upgrade = render(".chezmoiscripts/00-nt/run_after_501-python.cmd.tmpl", data)
                machine = "x86_64" if arch == "amd64" else "aarch64"
                runtime = f"cpython-3.12-windows-{machine}-none"
                assert f"uv python install --no-bin --no-registry {runtime}" in upgrade
                ini = "AppData/Roaming/obs-studio/modify_user.ini"
                state = "\ufeff[Python]\nPath64bit=old\nPath32bit=keep\n[Other]\nPath64bit=keep\n"
                updated = render(ini, data, stdin=state)
                path = updated.splitlines()[1]
                assert path.startswith("Path64bit=") and path.endswith("/" + runtime)
                assert updated == state.replace("Path64bit=old", path)
                assert render(ini, data, stdin=updated) == updated
                assert ('if /i "%%T"=="pyghidra-mcp" set "SKIP=1"' in upgrade) == on, arch
                assert ("uv tool upgrade --quiet --all" in upgrade) != on, arch
                if on:
                    ghidra = render(".chezmoiscripts/00-nt/run_after_503-pyghidra-mcp.ps1.tmpl", data)
                    assert f"$Requirements = @('{uv_spec('pyghidra-mcp')}')" in ghidra and "$Tool = 'pyghidra-mcp'" in ghidra
                    assert "'UV_CACHE_DIR','UV_PYTHON_BIN_DIR'" in ghidra
                scoop = render(".chezmoiscripts/00-nt/run_once_after_200-scoop-install.cmd.tmpl", data)
                assert ('\nghidra ^\n' in scoop) == on, arch
        fixture(data, "linux", "arm64", "26")
        for kind in ("python", "js"):
            script = render(f".chezmoitemplates/{kind}-tooling.sh", data)
            if kind == "js":
                script += '\nrecord prefix "$npm_config_prefix"\n'
            mock_install(args.bash, work, script, kind)
            mock_install(args.bash, work, script, kind, clean=True)
            mock_install(args.bash, work, script, kind, failure="brew")
            mock_install(args.bash, work, script, kind, failure="uv" if kind == "python" else "pnpm")
            if kind == "js":
                mock_install(args.bash, work, script, kind, version="8.15.0")
        subprocess.run([sys.executable, "-I", str(Path(__file__).with_name("make-virtual-edid.py")), "--check"], check=True)
        print(f"PASS {rendered_count} rendered scripts, shared tool data on every platform, Rosetta/headless gates (macOS, Linux packages, scoop, registry), and 9 mocked migrations")


if __name__ == "__main__":
    main()
