# The Windows half of wsl-notify-bridge: shows freedesktop notifications as
# toasts and reports what becomes of them. ~/.local/bin/wsl-notify-bridge, the
# Linux half, says how the two fit. It starts Windows PowerShell 5.1 with a
# short -EncodedCommand that reads this script from the first line of stdin
# and runs it with that reader: the script would exceed a command line's
# 32,767 characters once encoded. pwsh 7 has no WinRT projection.
#
# One JSON object per line each way, UTF-8 over stdin and stdout, as the
# console's code pages would mangle anything else.
#   in   {"op":"init","aumid":...,"name":...}  register the AppUserModelID
#        {"op":"show","id":N,"title":...,"body":...,"app":...,"default":bool,
#         "actions":[label,...],"sticky":bool,"popup":bool,"silent":bool,
#         "expires":ms}  0 for no expiration time
#        {"op":"close","id":N}
#   out  {"event":"ready"}
#        {"event":"activated","id":N,"arguments":"default"|"action:<i>"|""}
#        {"event":"dismissed","id":N,"reason":"user"|"timeout"|"app"}
#        {"event":"failed","id":N,"error":...}
# Errors go to stderr as one plain line each, never as CLIXML.
param([Parameter(Mandatory)][IO.TextReader]$Stdin)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
try {
	$null = [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime]
	$null = [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime]
	$stdout = New-Object System.IO.StreamWriter ([Console]::OpenStandardOutput()), (New-Object System.Text.UTF8Encoding $false)
	$stdout.AutoFlush = $true

	# Windows PowerShell can't subscribe to a WinRT event ("Windows
	# PowerShell cannot subscribe to Windows RT events"), so a toast's
	# Activated, Dismissed and Failed reach it through ToastWatch, which
	# raises each as a .NET event Register-ObjectEvent takes. Compiled through
	# CodeDom rather than Add-Type, which tries to load each reference itself
	# and can't load a .winmd; csc takes them as references. About 3 s.
	$framework = [Runtime.InteropServices.RuntimeEnvironment]::GetRuntimeDirectory()
	$winmd = Join-Path $env:SystemRoot 'System32\WinMetadata'
	$compiler = New-Object System.CodeDom.Compiler.CompilerParameters
	$compiler.GenerateInMemory = $true
	foreach ($reference in @(
			'System.dll',
			(Join-Path $winmd 'Windows.UI.winmd'),
			(Join-Path $winmd 'Windows.Foundation.winmd'),
			(Join-Path $framework 'System.Runtime.dll'),
			(Join-Path $framework 'System.Runtime.WindowsRuntime.dll'),
			(Join-Path $framework 'System.Runtime.InteropServices.WindowsRuntime.dll'))) {
		$null = $compiler.ReferencedAssemblies.Add($reference)
	}
	$compiled = (New-Object Microsoft.CSharp.CSharpCodeProvider).CompileAssemblyFromSource($compiler, @'
using System;
using Windows.UI.Notifications;
namespace WslNotifyBridge {
	public sealed class ToastSignal : EventArgs {
		public readonly string Kind;
		public readonly string Detail;
		public ToastSignal(string kind, string detail) { Kind = kind; Detail = detail; }
	}
	public sealed class ToastWatch {
		public event EventHandler<ToastSignal> Signaled;
		public ToastWatch(ToastNotification toast) {
			toast.Activated += (sender, args) => {
				ToastActivatedEventArgs activated = args as ToastActivatedEventArgs;
				Raise("activated", activated == null ? "" : activated.Arguments);
			};
			toast.Dismissed += (sender, args) => Raise("dismissed", ((int)args.Reason).ToString());
			toast.Failed += (sender, args) => Raise("failed", args.ErrorCode == null ? "" : args.ErrorCode.Message);
		}
		void Raise(string kind, string detail) {
			EventHandler<ToastSignal> handler = Signaled;
			if (handler != null) handler(this, new ToastSignal(kind, detail));
		}
	}
}
'@)
	if ($compiled.Errors.HasErrors) {
		throw "ToastWatch doesn't compile: $(@($compiled.Errors | Where-Object { -not $_.IsWarning })[0])"
	}

	# stdin is read on a runspace of its own, which turns each line into an
	# engine event, so that one Wait-Event below waits for requests and for
	# the toasts' own events alike, with no polling.
	$runspace = [RunspaceFactory]::CreateRunspace()
	$runspace.Open()
	$reader = [PowerShell]::Create()
	$reader.Runspace = $runspace
	$null = $reader.AddScript({
			param($events, $stdin)
			while ($null -ne ($line = $stdin.ReadLine())) {
				$null = $events.GenerateEvent('stdin', $null, @($line), $null)
			}
			$null = $events.GenerateEvent('stdin-closed', $null, $null, $null)
		}).AddArgument($ExecutionContext.Events).AddArgument($Stdin)
	$null = $reader.BeginInvoke()

	# What the functions below change, in one hashtable: the loader runs this
	# script as a script block, which has no script scope for $script: to
	# name. Each run of the host is a toast group of its own, so a toast left
	# in the notification center by an earlier run, whose ids the Linux half
	# numbers from 1 again, is never replaced or removed by a new one.
	$state = @{
		Group = [guid]::NewGuid().ToString('N').Substring(0, 16)
		Aumid = $null
		Notifier = $null
		Serial = 0
	}
	# id -> @{ Toast; Watch; Serial }: the toasts whose events are still
	# awaited.
	$watched = @{}
	# @{ Id; Due }: closed toasts to remove from the notification center once
	# more (Close-Toast says why).
	$recheck = New-Object System.Collections.ArrayList
} catch {
	[Console]::Error.WriteLine("error: toast host: $($_.Exception.Message)")
	exit 1
}

function Send-HostEvent([hashtable]$Payload) {
	$stdout.WriteLine((ConvertTo-Json $Payload -Compress))
}

function ConvertTo-XmlText([string]$Text) {
	[Security.SecurityElement]::Escape($Text)
}

function Stop-Watching([string]$Id) {
	$entry = $watched[$Id]
	if (-not $entry) { return $null }
	Unregister-Event -SourceIdentifier "toast.$($entry.Serial)" -ErrorAction SilentlyContinue
	$watched.Remove($Id)
	$entry.Toast
}

function Initialize-ToastHost($Request) {
	# Registered for this user only, under the name the toasts show; no
	# shortcut, no activator, so a toast clicked after this host is gone
	# starts nothing.
	$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey("Software\Classes\AppUserModelId\$($Request.aumid)")
	try { $key.SetValue('DisplayName', [string]$Request.name) } finally { $key.Close() }
	$state.Aumid = [string]$Request.aumid
	$state.Notifier = [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($state.Aumid)
	Send-HostEvent @{ event = 'ready' }
}

function Show-Toast($Request) {
	$id = [string]$Request.id
	$null = Stop-Watching $id
	$launch = if ($Request.default) { 'default' } else { '' }
	$scenario = if ($Request.sticky) { ' scenario="reminder"' } else { '' }
	$xml = New-Object System.Text.StringBuilder
	$null = $xml.Append("<toast launch=`"$launch`"$scenario><visual><binding template=`"ToastGeneric`">")
	$null = $xml.Append("<text>$(ConvertTo-XmlText $Request.title)</text>")
	if ($Request.body) { $null = $xml.Append("<text>$(ConvertTo-XmlText $Request.body)</text>") }
	if ($Request.app) { $null = $xml.Append("<text placement=`"attribution`">$(ConvertTo-XmlText $Request.app)</text>") }
	$null = $xml.Append('</binding></visual><actions>')
	$index = 0
	foreach ($label in @($Request.actions)) {
		if ($null -eq $label) { continue }
		$null = $xml.Append("<action content=`"$(ConvertTo-XmlText $label)`" arguments=`"action:$index`" activationType=`"foreground`"/>")
		$index++
	}
	# A reminder stays on screen only with a button to end it.
	if ($Request.sticky -and $index -eq 0) {
		$null = $xml.Append('<action content="" arguments="dismiss" activationType="system"/>')
	}
	$null = $xml.Append('</actions>')
	if ($Request.silent) { $null = $xml.Append('<audio silent="true"/>') }
	$null = $xml.Append('</toast>')

	$document = [Windows.Data.Xml.Dom.XmlDocument]::new()
	$document.LoadXml($xml.ToString())
	$toast = [Windows.UI.Notifications.ToastNotification]::new($document)
	$toast.Tag = $id
	$toast.Group = $state.Group
	if ($Request.popup -eq $false) { $toast.SuppressPopup = $true }
	# Windows takes it out of the notification center itself then, even
	# should this host be gone by that time.
	if ($Request.expires -gt 0) { $toast.ExpirationTime = [DateTimeOffset]::Now.AddMilliseconds([double]$Request.expires) }

	$serial = ++$state.Serial
	$watch = [WslNotifyBridge.ToastWatch]::new($toast)
	Register-ObjectEvent -InputObject $watch -EventName Signaled -SourceIdentifier "toast.$serial" `
		-MessageData @{ Id = $id; Serial = $serial }
	# The watch keeps the toast alive, and with it the toast's events.
	$watched[$id] = @{ Toast = $toast; Watch = $watch; Serial = $serial }
	$state.Notifier.Show($toast)
}

function Close-Toast($Request) {
	$id = [string]$Request.id
	$toast = Stop-Watching $id
	# Hide takes it off the screen, Remove out of the notification center;
	# either fails harmlessly when the toast is no longer there.
	if ($toast) { try { $state.Notifier.Hide($toast) } catch { } }
	Remove-FromHistory $id
	# Show returns before Windows has the toast, so a close that follows it
	# within milliseconds finds nothing to remove, and the toast arrives after
	# (a transient notification with a 1 ms expire_timeout, 2026-12-13). So
	# it's removed once more, a little later.
	$null = $recheck.Add(@{ Id = $id; Due = [DateTime]::UtcNow.AddSeconds(2) })
}

function Remove-FromHistory([string]$Id) {
	try { [Windows.UI.Notifications.ToastNotificationManager]::History.Remove($Id, $state.Group, $state.Aumid) } catch { }
}

function Invoke-Recheck {
	foreach ($item in @($recheck)) {
		if ($item.Due -gt [DateTime]::UtcNow) { continue }
		$recheck.Remove($item)
		# Shown again under the same id since: that toast stays.
		if (-not $watched.ContainsKey($item.Id)) { Remove-FromHistory $item.Id }
	}
}

function Receive-ToastSignal($HostEvent) {
	$data = $HostEvent.MessageData
	$entry = $watched[$data.Id]
	# Already replaced or closed: its events were queued before it was.
	if (-not $entry -or $entry.Serial -ne $data.Serial) { return }
	$signal = $HostEvent.SourceEventArgs
	switch ($signal.Kind) {
		'activated' {
			$null = Stop-Watching $data.Id
			Send-HostEvent @{ event = 'activated'; id = [int64]$data.Id; arguments = $signal.Detail }
		}
		'dismissed' {
			# ToastDismissalReason: UserCanceled, ApplicationHidden, TimedOut.
			$reason = switch ($signal.Detail) { '0' { 'user' } '1' { 'app' } default { 'timeout' } }
			# A toast that timed out is still in the notification center, and
			# can still be clicked there.
			if ($reason -ne 'timeout') { $null = Stop-Watching $data.Id }
			Send-HostEvent @{ event = 'dismissed'; id = [int64]$data.Id; reason = $reason }
		}
		'failed' {
			$null = Stop-Watching $data.Id
			Send-HostEvent @{ event = 'failed'; id = [int64]$data.Id; error = $signal.Detail }
		}
	}
}

while ($true) {
	# Waits for good (-1) unless a recheck is due.
	$hostEvent = Wait-Event -Timeout $(if ($recheck.Count) { 1 } else { -1 })
	Invoke-Recheck
	if (-not $hostEvent) { continue }
	Remove-Event -EventIdentifier $hostEvent.EventIdentifier
	try {
		switch ($hostEvent.SourceIdentifier) {
			'stdin' {
				$request = ConvertFrom-Json $hostEvent.SourceArgs[0]
				switch ($request.op) {
					'init' { Initialize-ToastHost $request }
					'show' {
						try { Show-Toast $request } catch {
							Send-HostEvent @{ event = 'failed'; id = [int64]$request.id; error = $_.Exception.Message }
						}
					}
					'close' { Close-Toast $request }
					default { [Console]::Error.WriteLine("warning: toast host: unknown op '$($request.op)'") }
				}
			}
			'stdin-closed' { exit 0 }
			default { Receive-ToastSignal $hostEvent }
		}
	} catch {
		[Console]::Error.WriteLine("warning: toast host: $($_.Exception.Message)")
	}
}
