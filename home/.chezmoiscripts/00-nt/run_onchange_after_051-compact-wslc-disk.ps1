# Self-elevate the script if required, as 050-dev-drive does: registering a
# task that runs as SYSTEM needs an administrator.
if (-Not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] 'Administrator')) {
  $CommandLine = "-NoProfile -File `"" + $MyInvocation.MyCommand.Path + "`" " + $MyInvocation.UnboundArguments
  # A declined UAC prompt is an error, not a silent exit 0: chezmoi records a
  # run_onchange_ script that exits 0 as done and never runs that version again.
  try {
    Start-Process -Wait -FilePath powershell.exe -Verb Runas -ArgumentList $CommandLine -ErrorAction Stop
  } catch {
    Write-Host "error: 051-compact-wslc-disk needs elevation, and the UAC prompt was declined or failed: $($_.Exception.Message)"
    exit 1
  }
  Exit
}

# The CompactWSLCDisk task: at every boot, as SYSTEM, compact the disk of every
# WSL container (wslc) session, so space freed inside it comes back to C:.
#
# wslc keeps a session's images, containers and volumes on an ext4 VHDX,
# %LOCALAPPDATA%\wslc\sessions\<session>\storage.vhdx. It is dynamic and not
# sparse, so it only grows: ext4 inside discards what it frees, and the VHDX
# records those blocks as free, but its file keeps their space until something
# compacts it. Optimize-VHD -Mode Pretrimmed does, from those records alone,
# without reading the file (as MountDevDrive does for the Dev Drive,
# 050-dev-drive): on 2026-12-05 it took a disk from 29.12 GB to 6.03 GB in six
# seconds, after test image builds had filled C:.
#
# It needs the disk detached. A session attaches its disk only while it runs,
# and one runs only when something runs wslc, after logon, so at boot every
# disk is free. Still, a disk that something has open is left alone: each is
# opened exclusively first, and Optimize-VHD itself fails rather than compact
# a disk in use.
#
# Only the default place: a session's disk moves elsewhere when wslc's
# settings name a session.storagePath, which none here do.
#
# Each boot's result goes to the Application event log, source
# CompactWSLCDisk, which the task registers: event 1 a compaction and its
# sizes, 2 one that failed, 3 a disk skipped because it was in use. Windows
# PowerShell, which the task runs, has the *-EventLog cmdlets PowerShell 7
# dropped.
$BootScript = @'
$Source = 'CompactWSLCDisk'
if (-not [Diagnostics.EventLog]::SourceExists($Source)) { New-EventLog -LogName Application -Source $Source }

$Disks = Get-ChildItem -Path 'C:\Users\*\AppData\Local\wslc\sessions\*\storage.vhdx' -File -Force -ErrorAction SilentlyContinue
foreach ($Disk in $Disks) {
    $Path = $Disk.FullName
    try {
        $Stream = [IO.File]::Open($Path, 'Open', 'ReadWrite', 'None')
        $Stream.Close()
    }
    catch {
        Write-EventLog -LogName Application -Source $Source -EventId 3 -EntryType Information -Message "$Path is in use; not compacting it"
        continue
    }

    $Before = $Disk.Length
    $Started = Get-Date
    try {
        Optimize-VHD -Path $Path -Mode Pretrimmed -ErrorAction Stop
        $After = (Get-Item -LiteralPath $Path).Length
        $Line = '{0}: Optimize-VHD -Mode Pretrimmed: {1:N2} GiB -> {2:N2} GiB in {3:N0} s' -f $Path, ($Before / 1GB), ($After / 1GB), ((Get-Date) - $Started).TotalSeconds
        Write-EventLog -LogName Application -Source $Source -EventId 1 -EntryType Information -Message $Line
    }
    catch {
        Write-EventLog -LogName Application -Source $Source -EventId 2 -EntryType Warning -Message "Optimize-VHD failed on ${Path}: $_"
    }
}
'@

# Encoded rather than inline -Command, so the script needs no escaping and the
# task carries it whole, as MountDevDrive's does. Registered with -Force,
# replacing an earlier version: run_onchange_ re-runs this file whenever it
# changes. On battery too, as MountDevDrive: a task's defaults would skip a
# boot unplugged and stop one that gets unplugged.
$Encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($BootScript))
$Action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand $Encoded"
$Trigger = New-ScheduledTaskTrigger -AtStartup
$Settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName "CompactWSLCDisk" -Action $Action -Trigger $Trigger `
    -Settings $Settings -RunLevel Highest -User "SYSTEM" -Force | Out-Null
Write-Host "notice: registered the CompactWSLCDisk task, which compacts wslc's session disks at every boot"
