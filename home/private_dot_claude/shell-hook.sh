#!/usr/bin/env bash
# Claude Code's SessionStart and SubagentStart hook: tells the agent which
# interpreter its shell tool runs, so that it writes that shell's syntax.
#
#   shell-hook.sh <hook event name>
#
# Wired up by hooks in .chezmoitemplates/claude-settings.json, which runs it
# with bash on every platform, as notify-hook.sh is: Git Bash on Windows,
# /bin/bash 3.2 on macOS. It prints JSON rather than plain text, as
# regulad/skills' emit-rules.sh does: SessionStart would take plain text, but
# SubagentStart reads only hookSpecificOutput.additionalContext.
#
# On macOS and Linux the Bash tool runs CLAUDE_CODE_SHELL, which
# claude-settings.json sets to bash. Claude Code ignores a value that isn't a
# working bash or zsh, as on a fresh Mac before brew has installed bash, and
# then runs $SHELL when that is bash or zsh, else the first zsh, then bash, on
# PATH (CLAUDE_CODE_SHELL in https://code.claude.com/docs/en/env-vars); this
# names the one it falls back to the same way. On Windows the Bash tool is
# denied, and the PowerShell tool runs pwsh.exe, or powershell.exe where pwsh
# is missing (https://code.claude.com/docs/en/tools-reference).
set -u
event=${1:?usage: shell-hook.sh <hook event name>}

case $(uname -s) in
MINGW* | MSYS* | CYGWIN*)
	tool=PowerShell
	shell=$(command -v pwsh.exe 2>/dev/null || command -v powershell.exe 2>/dev/null || true)
	if [ -n "$shell" ]; then
		shell=$(cygpath -w "$shell")
	fi
	;;
*)
	tool=Bash
	shell=
	for candidate in "${CLAUDE_CODE_SHELL:-}" "${SHELL:-}"; do
		case $candidate in
		*/bash | */zsh)
			if [ -x "$candidate" ]; then
				shell=$candidate
				break
			fi
			;;
		esac
	done
	if [ -z "$shell" ]; then
		shell=$(command -v zsh 2>/dev/null || command -v bash 2>/dev/null || true)
	fi
	;;
esac

# Nothing to say when no interpreter is found; Claude Code reports that itself.
[ -n "$shell" ] || exit 0

message="Your $tool tool uses the interpreter \`$shell\`. Use proper syntax."
# JSON-escape backslashes (Windows paths) and double quotes. sed, not bash's
# ${var//...}, whose handling of backslashes in the replacement changed in
# bash 5.2.
escaped=$(printf '%s' "$message" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g')
printf '{"hookSpecificOutput":{"hookEventName":"%s","additionalContext":"%s"}}\n' "$event" "$escaped"
