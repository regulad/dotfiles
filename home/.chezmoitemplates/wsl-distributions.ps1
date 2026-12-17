# Get-WslDistribution: the names of the registered WSL distributions, from
# `wsl.exe --list --quiet` given TimeoutSeconds to answer. When WSL's service
# (WSLService) is stuck, every wsl.exe command that needs it waits with no
# message and no end; `wsl --version` answers without the service, so it shows
# nothing. On 2026-12-16 wsl-deploy sat silent after its artifact line behind
# about 30 such calls left from the day before. Killing wslservice and starting
# it again got wsl.exe answering, but left the old VM running with its disks
# attached: wslpersist.vhdx then failed to attach (ERROR_SHARING_VIOLATION),
# `hcsdiag kill` hung on that VM, and only a restart of Windows freed it. So a
# list that takes longer stops the wsl.exe it started, and the child wsl.exe
# that one starts, and throws, saying to end WSL's VM with
# `wsl --shutdown --force` (its help warns that this can lose data), or else to
# restart Windows.
# Shared by the WSL helpers (wsl-common.ps1, wslpersist.ps1) and
# 00-nt/105-retired-packages; it runs under Windows PowerShell 5.1 and pwsh 7.
# With nothing registered, the list prints nothing and exits 0.
function Get-WslDistribution {
    param([int]$TimeoutSeconds = 60)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = 'wsl.exe'
    $psi.Arguments = '--list --quiet'
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    # UTF-8 rather than wsl.exe's UTF-16LE, whose NULs no comparison matches.
    $psi.EnvironmentVariables['WSL_UTF8'] = '1'
    $psi.StandardOutputEncoding = New-Object System.Text.UTF8Encoding $false
    $proc = [System.Diagnostics.Process]::Start($psi)
    # Both pipes drained at once, so neither fills up and blocks wsl.exe.
    $out = $proc.StandardOutput.ReadToEndAsync()
    $null = $proc.StandardError.ReadToEndAsync()
    if (-not $proc.WaitForExit($TimeoutSeconds * 1000)) {
        foreach ($child in @(Get-CimInstance Win32_Process -Filter "ParentProcessId = $($proc.Id)" -ErrorAction SilentlyContinue)) {
            Stop-Process -Id $child.ProcessId -Force -ErrorAction SilentlyContinue
        }
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
        throw "WSL did not answer 'wsl --list' within $TimeoutSeconds s, so its service is likely stuck, and every wsl.exe command would wait on it. Run 'wsl --shutdown --force', which WSL warns can lose data, and restart Windows if that does not return either. Killing wslservice gets wsl.exe answering, but leaves the old VM running with its disks attached until Windows restarts."
    }
    return @($out.Result -split "`r?`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
}
