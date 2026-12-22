# Invoked by the system instance's 022-obs-studio, in a private build
# directory. On Bluefin the same script runs in a disposable Fedora image.
set -e
export DEBIAN_FRONTEND=noninteractive
version={{ .obs.minimum }}
{{- $apt := has .chezmoi.osRelease.id (list "ubuntu" "debian") }}
{{- if $apt }}
apt-get install -y --no-install-recommends \
	build-essential git cmake ninja-build pkg-config extra-cmake-modules ca-certificates file \
	libavcodec-dev libavdevice-dev libavfilter-dev libavformat-dev libavutil-dev libswresample-dev libswscale-dev \
	libjansson-dev zlib1g-dev uthash-dev libsimde-dev uuid-dev libx11-dev libx11-xcb-dev libxcb1-dev \
	libglvnd-dev libdrm-dev libxcb-xfixes0-dev libxcb-randr0-dev libxcb-shm0-dev libxcb-xinerama0-dev \
	libxcb-composite0-dev libva-dev libpci-dev libsrt-gnutls-dev librist-dev libx264-dev libmbedtls-dev \
	libfreetype-dev libfontconfig-dev qt6-base-dev qt6-svg-dev nlohmann-json3-dev libcurl4-openssl-dev \
	libluajit-5.1-dev swig python3-dev libwayland-dev libxkbcommon-dev libpipewire-0.3-dev libpulse-dev \
	libasound2-dev libv4l-dev libudev-dev libglib2.0-dev libspeexdsp-dev libffmpeg-nvenc-dev libvlc-dev \
	libasio-dev libwebsocketpp-dev libqrcodegencpp-dev{{ if eq .chezmoi.arch "amd64" }} libvpl-dev{{ end }}
{{- else }}
{{- if eq .chezmoi.osRelease.id "bluefin" }}
# On package-mode Fedora, 010-fedora already added RPM Fusion.
dnf install -y "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-$(rpm -E %fedora).noarch.rpm"
{{- end }}
dnf install -y --setopt=install_weak_deps=False \
	gcc-c++ git-core cmake ninja-build pkgconf-pkg-config extra-cmake-modules rpm-build util-linux \
	ffmpeg-devel jansson-devel zlib-ng-compat-devel uthash-devel simde-devel libuuid-devel \
	libX11-devel libxcb-devel libXinerama-devel libglvnd-devel libdrm-devel libva-devel \
	pciutils-devel srt-devel librist-devel x264-devel mbedtls-devel freetype-devel fontconfig-devel \
	qt6-qtbase-devel qt6-qtsvg-devel json-devel libcurl-devel luajit-devel swig python3-devel \
	wayland-devel libxkbcommon-devel pipewire-devel pulseaudio-libs-devel alsa-lib-devel \
	libv4l-devel systemd-devel glib2-devel speexdsp-devel nv-codec-headers vlc-devel \
	asio-devel websocketpp-devel libqrcodegencpp-devel{{ if eq .chezmoi.arch "amd64" }} libvpl-devel{{ end }}
{{- if eq .chezmoi.osRelease.id "bluefin" }}
# x264 is the one runtime library that needs RPM Fusion. Supply the same
# signed RPM to rpm-ostree if the host image doesn't already provide it.
dnf download --arch="$(uname -m)" x264-libs
rpmkeys --checksig x264-libs-*.rpm
{{- end }}
{{- end }}

# Keep the compiler and git away from root's credentials, the user's git
# templates and brew's headers. OBS pins both required submodules itself.
install -d -o nobody -m 700 build
cd build
runuser -u nobody -- env -i PATH=/usr/sbin:/usr/bin:/bin HOME="$PWD" VERSION="$version" bash -e <<'BUILD_OBS'
git clone -q --depth 1 --branch "$VERSION" https://github.com/obsproject/obs-studio.git src
if [ "$(git -C src rev-parse HEAD)" != "{{ .obs.revision }}" ]; then
	echo "error: unexpected commit for OBS Studio $VERSION" >&2
	exit 1
fi
git -C src submodule update --init --depth 1 plugins/obs-browser plugins/obs-websocket

# Browser needs OBS's separate CEF binary distribution. WebRTC, AJA and
# RNNoise need libraries that aren't common to all four build targets.
cmake -S src -B out -G Ninja \
	-DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr \
	-DOBS_VERSION_OVERRIDE="$VERSION" -DCMAKE_COMPILE_WARNING_AS_ERROR=OFF \
	-DENABLE_BROWSER=OFF -DENABLE_WEBRTC=OFF -DENABLE_AJA=OFF -DENABLE_RNNOISE=OFF \
	-DENABLE_VST=OFF -DENABLE_SCRIPTING_PYTHON=ON -DENABLE_NEW_MPEGTS_OUTPUT=ON \
{{- if $apt }}
	-DLibsrt_LIBRARY=srt-gnutls \
{{- end }}
	-DENABLE_VLC=ON
cmake --build out --parallel 4
cd out

# Upstream packages libobs and the modules with the app. Replace the
# distribution's split packages in the same transaction.
{{- if $apt }}
cpack -G DEB -D CPACK_DEBIAN_DEBUGINFO_PACKAGE=OFF -D CPACK_DEBIAN_PACKAGE_RELEASE=1regulad1 \
	-D "CPACK_DEBIAN_PACKAGE_DEPENDS=qt6-wayland, qt6-image-formats-plugins" \
	-D "CPACK_DEBIAN_PACKAGE_REPLACES=libobs0t64, obs-plugins" \
	-D "CPACK_DEBIAN_PACKAGE_CONFLICTS=libobs0t64, obs-plugins"
{{- else }}
cpack -G RPM -D CPACK_RPM_PACKAGE_LICENSE=GPL-2.0-or-later -D CPACK_RPM_PACKAGE_RELEASE=1.regulad \
	-D "CPACK_RPM_PACKAGE_OBSOLETES=obs-studio-libs < $VERSION, obs-studio-plugin-vlc-video < $VERSION, obs-studio-plugin-browser < $VERSION" \
	-D CPACK_RPM_PACKAGE_REQUIRES=qt6-qtwayland \
	-D "CPACK_RPM_EXCLUDE_FROM_AUTO_FILELIST_ADDITION=/usr/share/icons;/usr/share/icons/hicolor;/usr/share/applications;/usr/share/metainfo"
{{- end }}
BUILD_OBS
