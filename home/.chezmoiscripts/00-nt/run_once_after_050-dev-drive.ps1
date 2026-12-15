# Self-elevate the script if required
if (-Not ([Security.Principal.WindowsPrincipal] [Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole] 'Administrator')) {
  if ([int](Get-CimInstance -Class Win32_OperatingSystem | Select-Object -ExpandProperty BuildNumber) -ge 6000) {
    $CommandLine = "-NoExit -File `"" + $MyInvocation.MyCommand.Path + "`" " + $MyInvocation.UnboundArguments
    # A declined UAC prompt is an error, not a silent exit 0: chezmoi records a
    # run_once_ script that exits 0 as done and never runs that version again,
    # which on 2026-11-22 left MountDevDrive on its old settings.
    try {
      Start-Process -Wait -FilePath powershell.exe -Verb Runas -ArgumentList $CommandLine -ErrorAction Stop
    } catch {
      Write-Host "error: 050-dev-drive needs elevation, and the UAC prompt was declined or failed: $($_.Exception.Message)"
      exit 1
    }
    Exit
  }
}

# Create VHDX if it doesn't exist
if (-not (Test-Path "C:\DevDrive.vhdx")) {
    New-VHD -Path C:\DevDrive.vhdx -SizeBytes 1TB -Dynamic
}

# Mount, initialize, and format if not already done
if (-not (Get-DiskImage -ImagePath "C:\DevDrive.vhdx").Attached) {
    $vhd = Mount-VHD -Path C:\DevDrive.vhdx -PassThru | Get-Disk
    if ($vhd.PartitionStyle -eq "RAW") {
        Initialize-Disk -Number $vhd.Number -PartitionStyle GPT
        $part = New-Partition -DiskNumber $vhd.Number -UseMaximumSize -AssignDriveLetter
        Format-Volume -DriveLetter $part.DriveLetter -DevDrive -Confirm:$false
    }
}

# Reassign to D: if mounted on a different letter. Not while another volume
# holds D: (a second disk, an optical drive, a CI runner's work disk):
# Set-Partition only fails there, and the MountDevDrive task below moves that
# volume aside and mounts the Dev Drive at D: on the next boot.
$img = Get-DiskImage -ImagePath "C:\DevDrive.vhdx"
$letter = $null
if ($img.Attached) {
    $letter = ($img | Get-Disk | Get-Partition | Where-Object { $_.DriveLetter } | Select-Object -First 1).DriveLetter
    if ($letter -and $letter -ne 'D') {
        if (Get-Volume -DriveLetter D -ErrorAction SilentlyContinue) {
            Write-Host "notice: D: is taken by another volume; the Dev Drive is at ${letter}: until the MountDevDrive task moves it at the next boot"
        } else {
            Set-Partition -DriveLetter $letter -NewDriveLetter D
            $letter = 'D'
        }
    }
}

# Apply allowed filters
fsutil devdrv setfiltersallowed "PrjFlt, MsSecFlt, WdFilter, bindFlt, wcifs, FileInfo, ProcMon24"

# Label, only once the Dev Drive is the volume at D:
if ($letter -eq 'D' -and -not (Get-Volume -DriveLetter D).FileSystemLabel) {
    Set-Volume -DriveLetter D -NewFileSystemLabel "DevDrive"
}

# The MountDevDrive task: at every boot, as SYSTEM, mount the VHDX at D:,
# moving any other volume that holds D: to the first free letter from F: on.
# Not E:, which is the RAM disk's: 216-ram-disk's MountRamDisk task runs at
# the same boot and moves whatever holds E: aside the same way, so the two
# never take each other's letter.
#
# On battery too. A task's defaults are DisallowStartIfOnBatteries and
# StopIfGoingOnBatteries, both true: a laptop booted unplugged would get no D:,
# and one unplugged at the wrong moment would have it stopped short of the
# mount.
#
# Mount-DiskImage, from the Storage module, rather than Hyper-V's Mount-VHD:
# Hyper-V's cmdlets go through the Virtual Machine Management service, which
# at boot can still be starting when this task runs. On 2026-12-10 that held
# D: back to a minute and a half after boot. Mount-DiskImage attaches without
# it, so the task needs no part of Hyper-V.
#
# Nothing gives back to C: the space ReFS frees inside the VHDX, as of Windows
# 11 build 26300 (ReFS 3.14), so the task compacts nothing, as Parker decided.
# The VHDX is dynamic, and the file grows a 32 MiB block at a time; it can
# only give back a whole block it has recorded as unmapped or zero. A disk
# attached on the host, by Mount-VHD or Mount-DiskImage, records neither from
# the file system inside it, NTFS or ReFS: not the TRIMs ReFS sends as files
# are deleted, and not a retrim (Optimize-Volume -ReTrim). So Optimize-VHD
# finds nothing to reclaim in any mode: Pretrimmed and Prezeroed on the
# detached disk, Quick, Retrim and Full on one attached read-only, where the
# free-space query of Quick understands only NTFS. All of them were tried on
# scratch ReFS VHDXs, and earlier versions of this task compacted D: with
# Pretrimmed at every boot without reclaiming a byte. Optimize Drives' slab
# consolidation can only grow the file: the slabs it empties stay in the file,
# and the data it moves can land in slabs the file doesn't hold yet. The file
# keeps its high-water mark, short of rebuilding the VHDX.
#
# WSL gives such space back live by making its VHDXs sparse files and
# attaching them with sparse files allowed, through the Host Compute Service.
# No supported tool does that for a disk mounted on the host: Mount-VHD,
# diskpart and Disk Management all refuse a sparse VHDX ("Virtual hard disk
# files must be uncompressed and unencrypted and must not be sparse"), and
# getting past that would take an attach harness of our own, around virtdisk
# flags Microsoft documents by name only.
#
# Each boot's mount goes to the Application event log, source MountDevDrive,
# which the task registers: event 3 the mount and how long after boot D:
# appeared, 4 a mount that failed (1 and 2 were the compaction's). No file:
# nothing a task writes goes in C:\, where earlier versions kept
# C:\DevDrive.optimize.log; this script deletes it. Windows PowerShell, which
# the task runs, has the *-EventLog cmdlets PowerShell 7 dropped.
#
# Already attached (the task run by hand mid-session) means there is nothing to
# mount; the task leaves it as it is, rather than moving the Dev Drive itself
# off D: as "the volume holding D:".
$BootScript = @'
$Vhd = 'C:\DevDrive.vhdx'
$Letter = 'D'
$Source = 'MountDevDrive'
if (-not [Diagnostics.EventLog]::SourceExists($Source)) { New-EventLog -LogName Application -Source $Source }
if (-not (Test-Path -LiteralPath $Vhd)) {
    Write-EventLog -LogName Application -Source $Source -EventId 4 -EntryType Error -Message "$Vhd does not exist; nothing to mount at ${Letter}:"
    exit 1
}
if ((Get-DiskImage -ImagePath $Vhd).Attached) { exit 0 }

$ErrorActionPreference = 'Stop'
try {
    $Free = 70..90 | ForEach-Object { [char]$_ } | Where-Object { -not (Get-Volume -DriveLetter $_ -ErrorAction SilentlyContinue) } | Select-Object -First 1
    $Taken = Get-CimInstance Win32_Volume -Filter "DriveLetter='${Letter}:'"
    if ($Taken) { Set-CimInstance -InputObject $Taken -Property @{ DriveLetter = "${Free}:" } }
    $Partition = Mount-DiskImage -ImagePath $Vhd -PassThru | Get-Disk | Get-Partition | Where-Object { $_.Type -ne 'Reserved' }
    if ($Partition.DriveLetter -ne $Letter) { $Partition | Set-Partition -NewDriveLetter $Letter }
    $Uptime = (Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime
    Write-EventLog -LogName Application -Source $Source -EventId 3 -EntryType Information -Message ('Mounted {0} at {1}:, {2:N0} s after boot' -f $Vhd, $Letter, $Uptime.TotalSeconds)
}
catch {
    Write-EventLog -LogName Application -Source $Source -EventId 4 -EntryType Error -Message "Mounting $Vhd at ${Letter}: failed: $_ ($($_.FullyQualifiedErrorId))"
    exit 1
}
'@

# Encoded rather than inline -Command, so the script needs no escaping and the
# task carries it whole; a file beside it would be one more thing SYSTEM runs
# that has to be kept unwritable by users.
#
# Registered with -Force, replacing a task from an earlier version of this
# script: run_once_ re-runs it whenever this file changes, so the task always
# matches what is above.
$Encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($BootScript))
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument "-NoProfile -NonInteractive -WindowStyle Hidden -EncodedCommand $Encoded"
$trigger = New-ScheduledTaskTrigger -AtStartup
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
Register-ScheduledTask -TaskName "MountDevDrive" -Action $action -Trigger $trigger `
    -Settings $settings -RunLevel Highest -User "SYSTEM" -Force | Out-Null

# The log file earlier versions of the task wrote, now the event log's job.
Remove-Item -LiteralPath 'C:\DevDrive.optimize.log' -Force -ErrorAction SilentlyContinue
