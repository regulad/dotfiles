# Homebrew/homebrew-cask main, Casks/o/obs.rb at
# 3174bf9cd9b42b7318df711d1e1c51bca12affad (2026-11-22).
cask "obs" do
  arch arm: "apple", intel: "intel"
  version "{{ .version }}"
  sha256 arm:   "92212873b6f84c54285203cac3f846590ac00dfad76b312cf266100ff5edf0c8",
         intel: "45269723d1265563524cb3d635fe090a0b0e1104e3a2eb02ee5355bd16742903"

  url "https://cdn-fastly.obsproject.com/downloads/obs-studio-#{version}-macos-#{arch}.dmg"
  name "OBS"
  desc "Live streaming and screen recording"
  homepage "https://obsproject.com/"
  auto_updates true
  conflicts_with cask: "obs@beta"
  depends_on macos: :ventura

  app "OBS.app"
{{- if eq .era "ventura" }}
  # Brew 4.6 lacks command_wrapper. Use the shim from the Ventura cask.
  shim = "#{staged_path}/obs.wrapper.sh"
  binary shim, target: "obs"
  preflight do
    File.write shim, <<~EOS
      #!/bin/bash
      exec '#{appdir}/OBS.app/Contents/MacOS/OBS' "$@"
    EOS
  end
{{- else }}
  command_wrapper "obs", executable: "#{appdir}/OBS.app/Contents/MacOS/OBS"
{{- end }}

  uninstall quit:   "com.obsproject.obs-studio",
            delete: "/Library/CoreMediaIO/Plug-Ins/DAL/obs-mac-virtualcam.plugin"
end
