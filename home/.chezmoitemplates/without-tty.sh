# without_tty <command> [argument...] runs a command cut off from the terminal,
# for a program that behaves differently when it has one (AGENTS.md, "Terminals
# in hookscripts"): stdin is /dev/null, output goes into pipes, and the process
# gives up its controlling terminal (TIOCNOTTY, _IO('t', 113) in XNU's
# bsd/sys/ttycom.h), so that neither it nor a child can open /dev/tty. It keeps
# the script's process group, so Ctrl-C still stops it. Returns the command's
# status.
without_tty_py='
import fcntl, os, sys, termios
try:
    tty = os.open("/dev/tty", os.O_RDWR)
except OSError:
    pass  # there is none to give up, as in CI and an image build
else:
    fcntl.ioctl(tty, getattr(termios, "TIOCNOTTY", 0x20007471))
    os.close(tty)
os.execvp(sys.argv[1], sys.argv[1:])
'
without_tty() (
	set -o pipefail
	{ python3 -c "$without_tty_py" "$@" </dev/null 2>&1 >&3 3>&- | cat >&2 3>&-; } 3>&1 | cat
)
