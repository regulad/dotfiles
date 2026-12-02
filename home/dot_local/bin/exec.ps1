# POSIX `exec`, as near as PowerShell comes: runs the rest of the line and
# exits with its exit code. A stopgap for Claude Code's agent teams under
# psmux 3.4.0 (dot_psmux.conf), which starts each teammate pane with
#   /bin/sh -c "cd '<dir>' && exec env K=V ... '<claude.exe>' --agent-id ..."
# psmux 3.4.0 unwraps the /bin/sh -c and hands the rest to the pane shell,
# `pwsh -Command`, which has no `exec`, so the teammate's pane died at once:
# https://github.com/psmux/psmux/issues/1077, fixed on psmux's master after
# 3.4.0. Found on PATH through ~/.local/bin (00-nt/066-local-bin-path).
# Delete this, and that script's PATH entry if nothing else needs it, once
# psmux 3.4.1 is installed.
#
# A leading `env` is handled here rather than by an env.exe on PATH: Gow's
# env.exe replaces itself the way the Windows C runtime emulates exec, by
# starting the program and exiting, so the pane's pwsh would exit with it and
# leave the teammate running without its pane. psmux's own `env` function
# isn't defined in this route. Claude Code's es() single-quotes every value
# that isn't a plain word, and PowerShell reads single quotes the same way, so
# there are no backslash escapes to undo (Claude Code 2.1.332).
$program = "$($args[0])"
$arguments = @($args | Select-Object -Skip 1 | ForEach-Object { "$_" })
if ($program -eq 'env') {
    $i = 0
    while ($i -lt $arguments.Count -and $arguments[$i] -match '^([A-Za-z_][A-Za-z0-9_]*)=(.*)$') {
        [Environment]::SetEnvironmentVariable($Matches[1], $Matches[2], 'Process')
        $i++
    }
    $program = $arguments[$i]
    $arguments = @($arguments | Select-Object -Skip ($i + 1))
}
& $program @arguments
exit $LASTEXITCODE
