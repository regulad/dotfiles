#!/usr/bin/env bash
# Claude Code's Stop and Notification hooks: a toast with the event's own
# text. Wired up by hooks in .chezmoitemplates/claude-settings.json, which
# runs it with bash on every platform, as the status line is run: Git Bash on
# Windows, /bin/bash 3.2 on macOS.
#   notify-hook.sh osc      print terminalSequence JSON: BEL plus
#                           OSC 777;notify, for the terminal Claude Code runs in
#   notify-hook.sh desktop  a desktop notification through toastify
#                           (.chezmoidata/cargo-tools.toml), where no OSC 777
#                           reaches a terminal: in the VS Code extension's
#                           native panel (CLAUDE_CODE_ENTRYPOINT is
#                           claude-vscode), which has no terminal, and in a
#                           psmux pane before psmux 3.4.1 (see below). In WSL
#                           it reaches the session bus, where
#                           wsl-notify-bridge shows it as a Windows toast.
# Exactly one of the two acts for any session, so a toast is never doubled.
# Title: a Notification's own title where it has one, else "Claude Code · "
# and the working directory, with ~ for the home directory. Body: a
# Notification's message, or the first non-blank line of Stop's
# last_assistant_message. Field names are from the hooks reference,
# https://code.claude.com/docs/en/hooks (Notification input, Stop input).
# Always exits 0, so a failure never shows as a hook error.
mode=$1

# Whether this runs in a pane of a psmux that drops OSC 777. psmux, scoop's
# native Windows tmux (dot_psmux.conf), sets TMUX=/tmp/psmux-<pid>/...; up to
# 3.4.0 it forwards no passthrough to its clients, whatever allow-passthrough
# says, so a pane's OSC 777 never reaches the terminal. The forwarding is
# https://github.com/psmux/psmux/pull/1068, merged after 3.4.0 and taken to
# ship in 3.4.1. "psmux -V" prints "tmux 3.4.0", then "psmux 3.4.0 (<commit>
# <date>)", through scoop's shim in about 200 ms; a psmux whose version can't
# be read counts as an old one, as every release so far is.
psmux_drops_osc() {
    case ${TMUX:-} in
    */psmux-*) ;;
    *) return 1 ;;
    esac
    psmux_version=$(psmux -V 2>/dev/null | tr -d '\r' | sed -n 's/^psmux \([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' | head -n 1)
    [ -n "$psmux_version" ] || return 0
    IFS=. read -r v1 v2 v3 <<EOF
$psmux_version
EOF
    [ $((v1 * 1000000 + v2 * 1000 + v3)) -lt 3004001 ]
}

case $mode in
osc)
    if psmux_drops_osc; then
        exit 0
    fi
    ;;
desktop)
    if [ "$CLAUDE_CODE_ENTRYPOINT" != claude-vscode ] && ! psmux_drops_osc; then
        exit 0
    fi
    ;;
esac
input=$(cat)
# Control characters (newlines included) become spaces: they would end the
# escape sequence early, and Claude Code ignores a terminalSequence holding
# anything its allowlist doesn't. tr because a native Windows jq.exe ends
# lines with CRLF.
{ IFS= read -r title; IFS= read -r body; } <<EOF
$(printf '%s' "$input" | jq -r --arg home "$HOME" --arg winhome "${USERPROFILE:-}" '
  def oneline: gsub("[\u0000-\u001f\u007f]+"; " ") | gsub("^ +| +$"; "");
  def cut($n): if length > $n then .[:$n - 1] + "…" else . end;
  # The length of home $h when the path $c is $h or lies under it, else null.
  # On Windows Claude Code passes a Windows path (C:\Users\...), which never
  # matches $HOME as Git Bash spells it (/c/Users/...), so %USERPROFILE% is tried
  # too, without case and with a backslash as the separator.
  def homelen($c; $h; $win):
    (if $win then [($c | ascii_downcase), ($h | ascii_downcase)] else [$c, $h] end) as [$a, $b]
    | if $b != "" and ($a == $b or ($a | startswith($b + "/"))
                       or ($win and ($a | startswith($b + "\\"))))
      then $b | length else null end;
  (.cwd // "") as $cwd
  | (homelen($cwd; $home; false) // homelen($cwd; $winhome; true)) as $n
  | (if $n then "~" + $cwd[$n:] else $cwd end) as $where
  | (if .hook_event_name == "Notification" and ((.title // "") | test("\\S"))
     then .title else "Claude Code · " + $where end | oneline | cut(80)),
    (if .hook_event_name == "Notification" then (.message // "")
     else ((.last_assistant_message // "") | split("\n")
           | map(select(test("\\S"))) | .[0] // "")
     end | oneline | cut(120))' 2>/dev/null | tr -d '\r')
EOF
title=${title:-Claude Code}
if [ -z "$body" ]; then
    if [ "$(printf '%s' "$input" | jq -r .hook_event_name 2>/dev/null | tr -d '\r')" = Notification ]; then
        body="Needs your attention"
    else
        body="Response ready"
    fi
fi
case $mode in
osc)
    # OSC 777;notify;<title>;<body>: a semicolon would move the split.
    jq -nc --arg t "${title//;/,}" --arg b "${body//;/,}" \
        '{terminalSequence: ("\u0007\u001b]777;notify;" + $t + ";" + $b + "\u0007")}'
    ;;
desktop)
    # On Linux the freedesktop app_name, which the notification server shows
    # as its sender (wsl-notify-bridge as the toast's attribution). Not on
    # macOS, where toastify looks an app name up as the bundle identifier to
    # send as (its src/main.rs), which would change the sender.
    case $(uname -s) in
    Linux) set -- --app-name "Claude Code" ;;
    *) set -- ;;
    esac
    # -- so a body such as "- item" isn't read as an option.
    toastify send "$@" -- "$title" "$body" >/dev/null 2>&1
    ;;
esac
exit 0
