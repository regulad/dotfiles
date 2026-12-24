# .chezmoidata/fedora-packages.toml as this host takes it: its package lists,
# and nothing else. Shared by the system instance's 00-linux/020-dnf-packages
# (dnf, package-mode Fedora) and 02-atomic/020-rpm-ostree-packages
# (rpm-ostree, atomic Fedora), which also take the repositories from
# fedora-sources.sh, root's alone, and the user's 00-linux/022-brew-packages
# (brew, atomic Fedora). Entries with gui = true are left out on a headless
# host, entries with an arch list on any other arch. wsl and
# native = true are decided here when the script runs, from the preamble's
# IS_WSL and CONTAINERIZED; an atomic host is neither, so brew's formulas don't
# depend on them.
{{- $dnf := list }}
{{- $dnfOffWsl := list }}
{{- $dnfWsl := list }}
{{- $dnfNoFlatpak := list }}
{{- $dnfNoFlatpakOffWsl := list }}
{{- $dnfNative := list }}
{{- $dnfErasing := list }}
{{- $layer := list }}
{{- $layerNative := list }}
{{- $brew := list }}
{{- $brewUnlessInImage := list }}
{{- range .fedoraPackages.packages }}
{{-   $pkg := . }}
{{-   if not (or (hasKey $pkg "layer") (hasKey $pkg "brew")) }}
{{-     fail (printf "fedora-packages.toml: %s says neither layer nor brew, so how an atomic host gets it is undecided" $pkg.name) }}
{{-   end }}
{{-   with get $pkg "source" }}
{{-     if not (hasKey $.fedoraPackages.sources .) }}
{{-       fail (printf "fedora-packages.toml: %s comes from source %s, which [fedoraPackages.sources] does not define" $pkg.name .) }}
{{-     end }}
{{-   end }}
{{-   $arch := get $pkg "arch" }}
{{-   if not (or (and (get $pkg "gui") $.useHeadless) (and $arch (not (has $.chezmoi.arch $arch)))) }}
{{-     if or (not (hasKey $pkg "dnf")) (get $pkg "dnf") }}
{{-       if get $pkg "allowErasing" }}
{{-         $dnfErasing = append $dnfErasing $pkg.name }}
{{-       else if and (get $pkg "noFlatpak") (hasKey $pkg "wsl") (not (get $pkg "wsl")) }}
{{-         $dnfNoFlatpakOffWsl = append $dnfNoFlatpakOffWsl $pkg.name }}
{{-       else if get $pkg "noFlatpak" }}
{{-         $dnfNoFlatpak = append $dnfNoFlatpak $pkg.name }}
{{-       else if get $pkg "native" }}
{{-         $dnfNative = append $dnfNative $pkg.name }}
{{-       else if get $pkg "wsl" }}
{{-         $dnfWsl = append $dnfWsl $pkg.name }}
{{-       else if hasKey $pkg "wsl" }}
{{-         $dnfOffWsl = append $dnfOffWsl $pkg.name }}
{{-       else }}
{{-         $dnf = append $dnf $pkg.name }}
{{-       end }}
{{-     end }}
{{-     if get $pkg "layer" }}
{{-       if get $pkg "native" }}
{{-         $layerNative = append $layerNative $pkg.name }}
{{-       else }}
{{-         $layer = append $layer $pkg.name }}
{{-       end }}
{{-     else if and (get $pkg "brew") (get $pkg "unlessInImage") }}
{{-       $brewUnlessInImage = append $brewUnlessInImage (printf "%s:%s" $pkg.name (get $pkg "brew")) }}
{{-     else if get $pkg "brew" }}
{{-       if not (has (get $pkg "brew") $brew) }}
{{-         $brew = append $brew (get $pkg "brew") }}
{{-       end }}
{{-     end }}
{{-   end }}
{{- end }}
FEDORA_DNF_PACKAGES=(
{{- range $dnf }}
	{{ . }}
{{- end }}
)
FEDORA_DNF_ERASING_PACKAGES=(
{{- range $dnfErasing }}
	{{ . }}
{{- end }}
)
FEDORA_LAYERED_PACKAGES=(
{{- range $layer }}
	{{ . }}
{{- end }}
)
FEDORA_BREW_FORMULAE=(
{{- range $brew }}
	{{ . }}
{{- end }}
)
# <package>:<formula>, for an atomic host whose image lacks the package.
FEDORA_BREW_UNLESS_IN_IMAGE=(
{{- range $brewUnlessInImage }}
	{{ . }}
{{- end }}
)
# wsl: only on or off WSL. native = true: on a machine of its own,
# neither WSL nor a container.
if [ "$IS_WSL" -ne 1 ]; then
	FEDORA_DNF_PACKAGES+=(
{{- range $dnfOffWsl }}
		{{ . }}
{{- end }}
	)
else
	FEDORA_DNF_PACKAGES+=(
{{- range $dnfWsl }}
		{{ . }}
{{- end }}
	)
fi
# noFlatpak: only where desktop apps don't come from Flatpak, and with
# wsl = false, not in WSL either.
{{- if or $dnfNoFlatpak $dnfNoFlatpakOffWsl }}
{{ template "has-flatpak.sh" . }}
# runs_flatpak, not has_flatpak: the same dnf run installs flatpak where it
# isn't there yet.
if ! runs_flatpak; then
	FEDORA_DNF_PACKAGES+=(
{{- range $dnfNoFlatpak }}
		{{ . }}
{{- end }}
	)
{{- if $dnfNoFlatpakOffWsl }}
	if [ "$IS_WSL" -ne 1 ]; then
		FEDORA_DNF_PACKAGES+=(
{{- range $dnfNoFlatpakOffWsl }}
			{{ . }}
{{- end }}
		)
	fi
{{- end }}
fi
{{- end }}
if [ "$IS_WSL" -ne 1 ] && [ "$CONTAINERIZED" -ne 1 ]; then
	FEDORA_DNF_PACKAGES+=(
{{- range $dnfNative }}
		{{ . }}
{{- end }}
	)
	FEDORA_LAYERED_PACKAGES+=(
{{- range $layerNative }}
		{{ . }}
{{- end }}
	)
fi
