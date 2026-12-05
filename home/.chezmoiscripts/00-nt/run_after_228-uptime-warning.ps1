# The uptime warning: a task in the user's own session that, every 6 hours,
# notifies "Uptime Warning" once the system has been up for more than 7 days, so a machine that only ever sleeps still gets
# restarted now and then. Uptime is counted from Windows' last boot: a shutdown
# with Fast Startup on resumes rather than boots, so only a restart resets it.
#
# The notification goes through toastify (.chezmoidata/cargo-tools.toml), as
# Claude Code's hook sends its own (private_dot_claude/notify-hook.sh). It
# needs the user's session, so the task runs as them, interactively, and with
# no rights beyond theirs. Headless hosts don't get it (.chezmoiignore.tmpl):
# nobody is there to see it.
#
# Runs every apply, not run_once, and rebuilds the task each time, as
# 227-gpg-agent-autostart does, so the task always matches this file.
$TaskName = 'chezmoi-uptime-warning'
$Conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'

# What the task runs. toastify is found on PATH when the task runs rather than
# here, since a first apply installs it after this script; a run that can't
# find it exits 1, which Task Scheduler records as the task's last result.
$Check = @'
$Uptime = (Get-Date) - (Get-CimInstance -ClassName Win32_OperatingSystem).LastBootUpTime
if ($Uptime.TotalDays -le 7) { exit 0 }
$Toastify = (Get-Command toastify -ErrorAction SilentlyContinue).Source
if (-not $Toastify) { exit 1 }
& $Toastify send -- 'Uptime Warning' ('System has been up for {0} hours. Restart when possible.' -f [math]::Floor($Uptime.TotalHours))
'@
$Encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($Check))

if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
}

# conhost --headless keeps a console window from flashing up every 6 hours,
# as in 227.
$Action = New-ScheduledTaskAction -Execute $Conhost `
    -Argument "--headless powershell.exe -NoProfile -NonInteractive -EncodedCommand $Encoded"

# Every 6 hours from this apply, indefinitely, and across reboots. Not at
# logon: a logon trigger's repetition starts only at the next logon, and a
# machine up for more than 7 days is one that hasn't had one in a long time
# (a logon-triggered first version, registered mid-session on 2026-12-05, had
# no next run at all). A slot missed while the machine sleeps runs at wake
# (-StartWhenAvailable), and one with no one logged on doesn't run.
$Trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 6)

$Principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" `
    -LogonType Interactive -RunLevel Limited

$Settings = New-ScheduledTaskSettingsSet `
    -StartWhenAvailable `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 5)

Register-ScheduledTask -TaskName $TaskName -Action $Action -Trigger $Trigger `
    -Principal $Principal -Settings $Settings `
    -Description 'Notifies "Uptime Warning" every 6 hours once the system has been up for more than 7 days. Managed by chezmoi.' `
    -Force | Out-Null

# Read back what fails silently, as 227 does: the session settings, and the
# repetition, which an older Task Scheduler bounds to a day when no duration
# is given.
$Registered = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if (-not $Registered) {
    Write-Host "error: scheduled task '$TaskName' was not registered"
    exit 1
}
if ("$($Registered.Principal.LogonType)" -ne 'Interactive' -or "$($Registered.Principal.RunLevel)" -ne 'Limited') {
    Write-Host "error: scheduled task '$TaskName' registered as $($Registered.Principal.LogonType)/$($Registered.Principal.RunLevel), expected Interactive/Limited"
    exit 1
}
$Repetition = $Registered.Triggers[0].Repetition
if ("$($Repetition.Interval)" -ne 'PT6H' -or "$($Repetition.Duration)" -ne '') {
    Write-Host "error: scheduled task '$TaskName' repeats every '$($Repetition.Interval)' for '$($Repetition.Duration)', expected every PT6H indefinitely"
    exit 1
}
Write-Host "debug: scheduled task '$TaskName' registered"
