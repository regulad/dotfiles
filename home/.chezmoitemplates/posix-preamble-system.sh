{{ template "posix-preamble-core.sh" . }}
# The system instance's preamble, which every script in system/ opens with
# (docs/system-instance.md): the core above (posix-preamble-core.sh), a
# refusal to run as anyone but root, and the user the apply is for, from
# .system in system/.chezmoi.toml.tmpl, which the user apply's 000-system
# passes over sudo. For a script that acts for that user, such as a chsh, a
# file in their home or a directory they own:
#   TARGET_USER  their login name
#   TARGET_HOME  their home directory
#   TARGET_UID   their numeric user ID
#   TARGET_GID   the numeric ID of their primary group
# Not $HOME or `id`, which are root's here, nor $SUDO_USER, which an image
# build's apply, run as root without sudo, doesn't have.
#
# No sudo helpers, since the script is root already, and no brew, which
# refuses to run as root: what needs either stays with the user's hookscripts.
if [ "$EUID" -ne 0 ]; then
	echo "error: this script is the system instance's and runs as root, from its apply; not as $(id -un)" >&2
	exit 1
fi

export TARGET_USER={{ .system.user | quote }}
export TARGET_HOME={{ .system.home | quote }}
export TARGET_UID={{ .system.uid }}
export TARGET_GID={{ .system.gid }}
