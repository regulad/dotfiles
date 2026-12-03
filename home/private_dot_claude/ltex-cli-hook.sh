#!/usr/bin/env bash
# Claude Code's PreToolUse hook on the Bash and PowerShell tools: denies a
# command that runs ltex-cli-plus over several files in one run, which can
# stop partway and never exit: ltex-plus/ltex-ls-plus#231,
# https://github.com/ltex-plus/ltex-ls-plus/issues/231. Given seven Markdown
# files, it stalled in all seven runs on 2026-12-01: the last line of
# --verbose output was "Waiting for diagnostics for file" on the sixth or
# seventh, with the Java processes idle from then on, though each file alone
# took about ten seconds. The cause, found for ltex-plus/lsp-cli-plus#68:
# lsp-cli-plus gives the server a pipe for its standard error and never reads
# it, and the server, which logs there at FINE, blocks once the pipe is full,
# about 4 KB on Windows. Every file adds to that log, so one file per run
# rarely stalls, but it can: #99 there does, and so did regulad/jobs'
# README.md at 4c7f9fa, in three runs of three on 2026-12-03. The patched
# lsp-cli-plus that regulad/jobs builds has the fix; this hook goes once
# dotfiles installs it.
#
# Wired up by hooks in .chezmoitemplates/claude-settings.json, which runs it
# with bash on every platform, as notify-hook.sh is: Git Bash on Windows,
# /bin/bash 3.2 on macOS. Field names are from the hooks reference,
# https://code.claude.com/docs/en/hooks (PreToolUse input; a deny is
# hookSpecificOutput.permissionDecision, whose reason Claude is shown).
#
# It reads the command line only roughly, the way a shell would split it:
# ltex-cli-plus in command position (at the start, after ; & | ( { or a
# newline, after do, then or else, after PowerShell's & call operator, or
# behind a path), its
# arguments up to the next ; & | ) } or newline, quotes kept together, and
# options and redirections dropped. A bare variable ($cfg, "${f}",
# $env:CFG) isn't counted: it may hold an option as well as a file, or
# several, so only paths written out count, "$HOME/a.md" among them.
# Denied: two paths or more, a directory
# (which ltex-cli-plus walks for every file it supports), a glob or a
# PowerShell splat (@files), and xargs feeding it without -n 1, -L 1 or -I.
# Anything else, a command it can't read included, is let through: it
# guards the usual mistake, and never blocks a command it isn't sure of.
input=$(cat)
case $input in
*ltex-cli-plus*) ;;
*) exit 0 ;;
esac

# One line per call: DENY and the reason, or CHECKDIR and the single path,
# which is a denial when it names a directory.
verdicts=$(printf '%s' "$input" | jq -r '
  def unquote: if test("^\".*\"$") or test("^'"'"'.*'"'"'$") then .[1:-1] else . end;
  def positional:
    [scan("\"(?:[^\"\\\\]|\\\\.)*\"|'"'"'[^'"'"']*'"'"'|[^\\s]+")]
    | reduce .[] as $t ({out: [], skip: false};
        ($t | unquote) as $u
        | if .skip then .skip = false
          elif $u == "--client-configuration" then .skip = true
          elif ($t | test("^[0-9*]*>>?$|^<$")) then .skip = true
          elif ($t | test("^[0-9*]*[<>]")) then .
          elif ($u | test("^\\$(\\{[^}]*\\}|[A-Za-z_][A-Za-z0-9_]*(:[A-Za-z_][A-Za-z0-9_]*)?)$")) then .
          elif ($u | test("^-.")) then .
          else .out += [$u]
          end)
    | .out;
  (.tool_input.command // "")
  | [capture("(?:^|[;&|({\\n])\\s*(?:(?:do|then|else)\\s+)?(?:&\\s*)?(?<xargs>xargs(?:\\s+-[^\\s]+(?:\\s+[0-9]+)?)*\\s+)?(?:[\"'"'"']?[^\\s;&|\"'"'"'(){}]*[/\\\\])?ltex-cli-plus(?:\\.(?:bat|cmd))?[\"'"'"']?(?=\\s|$)(?<rest>[^;&|)}\\n]*)"; "g")]
  | .[]
  | (.rest | positional) as $args
  | if .xargs and (.xargs | test("-n\\s*1(\\s|$)|-L\\s*1(\\s|$)|-I") | not) then
      "DENY\txargs can hand it several files in one run"
    elif ($args | length) > 1 then
      "DENY\tit is given \($args | length) paths in one run"
    elif ($args | length) == 1 and ($args[0] | test("[*?\\[]|^@")) then
      "DENY\tits argument, \($args[0]), may stand for several files"
    elif ($args | length) == 1 then
      "CHECKDIR\t\($args[0])"
    else empty
    end' 2>/dev/null | tr -d '\r')

[ -n "$verdicts" ] || exit 0
cwd=$(printf '%s' "$input" | jq -r '.cwd // ""' 2>/dev/null | tr -d '\r')
reason=
while IFS=$'\t' read -r kind value; do
    case $kind in
    DENY)
        reason=$value
        break
        ;;
    CHECKDIR)
        case $value in
        '~/'*) value=$HOME/${value#\~/} ;;
        *'$'*) continue ;; # a variable: its value isn't known here
        esac
        if (cd "${cwd:-.}" 2>/dev/null && [ -d "$value" ]); then
            reason="its argument, $value, is a directory, which it walks for every file"
            break
        fi
        ;;
    esac
done <<EOF
$verdicts
EOF

[ -n "$reason" ] || exit 0
jq -nc --arg r "Blocked: ltex-cli-plus would check several files in one run: $reason. Given several files it can stop partway and never exit (https://github.com/ltex-plus/ltex-ls-plus/issues/231), so run it once per file (a loop over the files, one ltex-cli-plus per file). See ~/.claude/ltex-cli-hook.sh." \
    '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny", permissionDecisionReason: $r}}'
exit 0
