{{- /* brew_service_start <formula>: a brew formula's service on Linux, for
       00-linux/030-brew-extras and 150-user-services. Where a systemd --user
       manager answers, `brew services start`, which writes the formula's unit
       to ~/.config/systemd/user, enables it and starts it. Where none does, as
       in an image build, `brew services` can't start anything and fails, so
       the unit the formula ships in its keg is put where brew would put it and
       enabled offline, to start with the manager: in a container made from the
       image, at the first login, which starts it. macOS's brew services drive
       launchd, which is always there. */ -}}
brew_service_start() {
	local formula=$1 unit="homebrew.$1.service" keg_unit
	if systemctl --user is-system-running >/dev/null 2>&1 || systemctl --user status >/dev/null 2>&1; then
		brew services start "$formula"
		return
	fi
	keg_unit="$(brew --prefix "$formula")/$unit"
	if [ ! -f "$keg_unit" ]; then
		echo "error: no systemd --user manager to start $formula in, and its keg has no $unit to enable instead" >&2
		return 1
	fi
	mkdir -p "$HOME/.config/systemd/user"
	install -m 0644 "$keg_unit" "$HOME/.config/systemd/user/$unit"
	# The directories `brew services` makes before it starts one (its
	# service's path_dirs): systemd makes neither a log file's directory nor
	# a working directory, and the unit fails without them.
	sed -n -e 's/^Standard\(Output\|Error\)=\(append\|file\|truncate\):\(.*\)$/\3/p' \
		-e 's/^WorkingDirectory=-\{0,1\}\(\/.*\)$/\1\/./p' "$keg_unit" \
		| while IFS= read -r path; do mkdir -p "$(dirname "$path")"; done
	systemctl --user enable "$unit"
	echo "notice: enabled $unit, which starts with the systemd --user manager at the next login" >&2
}
