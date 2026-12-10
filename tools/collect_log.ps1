<#
Copies the lines of this project's mods out of a Darktide console log.
Copied: lines with "DTDS|" (what the mods log), "darktide_dualsense" or "dtds_probe" (what the
mod loader and DMF say about them, load errors included), and four kinds of engine lines that hold no
account details: which input device the game uses, Wwise events that failed to play, frame
stalls of 100 ms or more, and game state changes. Everything else in the log stays behind,
because it can hold account details.

Usage:
  powershell -ExecutionPolicy Bypass -File collect_log.ps1 [-Log <console log>] [-Out <file>] [-Force]
In this repository it is tools\collect_log.ps1; releases ship it next to the mod zip.
Without -Log the newest console-*.log in %APPDATA%\Fatshark\Darktide\console_logs is read.
An existing -Out file is kept unless -Force is given, so one run's log never replaces another's.
#>
param(
	[string]$Log,
	[string]$Out,
	[switch]$Force
)

$ErrorActionPreference = 'Stop'

if ($Out -and (Test-Path -LiteralPath $Out) -and -not $Force) {
	throw "$Out already exists. Give another name, or add -Force to replace it."
}

$probePattern = 'DTDS\||darktide_dualsense|dtds_probe'
$enginePattern = '\[Input Manager\] Using input from|Failed to trigger event|\[Profiler\] \[main\] Stall|\[ConstantElementLoading\] State changed'

if (-not $Log) {
	$dir = Join-Path $env:APPDATA 'Fatshark\Darktide\console_logs'
	$latest = Get-ChildItem -Path $dir -Filter 'console-*.log' | Sort-Object LastWriteTime -Descending | Select-Object -First 1

	if (-not $latest) {
		throw "No console-*.log in $dir. Start the game once with mods enabled."
	}

	$Log = $latest.FullName
}

$probeCount = @(Select-String -Path $Log -Pattern $probePattern -Encoding UTF8).Count

if ($probeCount -eq 0) {
	Write-Output "No mod lines in $(Split-Path $Log -Leaf). Is darktide_dualsense (or dtds_probe) listed in mods\mod_load_order.txt?"
	exit 1
}

$lines = @(Select-String -Path $Log -Pattern "$probePattern|$enginePattern" -Encoding UTF8 | ForEach-Object { $_.Line })

if ($Out) {
	$lines | Set-Content -Path $Out -Encoding UTF8
	Write-Output "$($lines.Count) lines ($probeCount from the mods) from $(Split-Path $Log -Leaf) written to $Out"
} else {
	$lines
}
