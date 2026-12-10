<#
Assembles the mods the way they are installed: each mod's own files, a copy of the shared
modules it loads (from shared\) under scripts\mods\<mod>\shared, and the license files.

  dist\mods\darktide_dualsense\   the mod
  dist\mods\dtds_probe\           the stage 0 diagnostics probe
  dist\<mod>[-<version>].zip      with -Zip; unpack into the game's mods folder

Usage:
  powershell -ExecutionPolicy Bypass -File tools\build.ps1 [-Mod <name>[,<name>]] [-Zip] [-Install <Darktide folder>]

-Mod      which mods to build (and install); both by default.
-Install  copies the built mods into <Darktide folder>\mods, replacing the same mods there, and
          adds their names to mod_load_order.txt. The game must be closed and the Darktide Mod
          Framework installed. Nothing else in the game folder is touched. A mod is copied next
          to the installed one first (<mod>.new) and swapped in after, so a copy that fails
          leaves the installed mod as it was.
#>
param(
	[string[]]$Mod,
	[switch]$Zip,
	[string]$Install
)

$ErrorActionPreference = 'Stop'

$repo = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $repo 'dist'
$mods = @(
	@{ Name = 'darktide_dualsense'; Source = 'mod\darktide_dualsense' },
	@{ Name = 'dtds_probe'; Source = 'probe\dtds_probe' }
)
$notices = @('LICENSE', 'NOTICE.md')

# With -File, PowerShell hands "a,b" over as one string.
$Mod = @($Mod | ForEach-Object { "$_" -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })

if ($Mod.Count -gt 0) {
	$unknown = @($Mod | Where-Object { $_ -notin $mods.Name })

	if ($unknown.Count -gt 0) {
		throw "Unknown mod: $($unknown -join ', '). Known: $($mods.Name -join ', ')."
	}

	$mods = @($mods | Where-Object { $_.Name -in $Mod })
}

# The version a mod's entry script declares (VERSION = "x.y.z"), or nothing.
function Get-ModVersion([string]$Folder, [string]$Name) {
	$script = Join-Path $Folder "scripts\mods\$Name\$Name.lua"
	$match = Select-String -LiteralPath $script -Pattern '^local VERSION = "([0-9.]+)"' -Encoding UTF8 | Select-Object -First 1

	if ($match) {
		return $match.Matches[0].Groups[1].Value
	}

	return $null
}

# The shared modules a mod loads: those whose name its Lua code writes out in quotes, as in
# load_module(SHARED_DIR, "clock") or SHARED_MODULES = { "effects", ... }. A module no mod names
# is not shipped.
function Get-SharedModules([string]$Source) {
	$code = @(Get-ChildItem -LiteralPath $Source -Recurse -File -Filter '*.lua' |
		ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8 }) -join "`n"

	return @(Get-ChildItem -LiteralPath (Join-Path $repo 'shared') -File -Filter '*.lua' |
		Where-Object { $code.Contains('"' + $_.BaseName + '"') } | Sort-Object Name)
}

function Build-Mod($Entry) {
	$name = $Entry.Name
	$source = Join-Path $repo $Entry.Source
	$target = Join-Path $dist "mods\$name"
	$shared = Join-Path $target "scripts\mods\$name\shared"
	$sharedModules = Get-SharedModules $source

	if (Test-Path -LiteralPath $target) {
		Remove-Item -LiteralPath $target -Recurse -Force
	}

	New-Item -ItemType Directory -Force -Path (Split-Path -Parent $target) | Out-Null
	Copy-Item -LiteralPath $source -Destination $target -Recurse
	New-Item -ItemType Directory -Force -Path $shared | Out-Null

	foreach ($module in $sharedModules) {
		Copy-Item -LiteralPath $module.FullName -Destination $shared
	}

	foreach ($notice in $notices) {
		$file = Join-Path $repo $notice

		if (-not (Test-Path -LiteralPath $file)) {
			throw "$notice is missing from the repository root; a build without it must not be shared."
		}

		Copy-Item -LiteralPath $file -Destination $target
	}

	$count = @(Get-ChildItem -LiteralPath $target -Recurse -File).Count

	Write-Host "built  dist\mods\$name ($count files; shared: $($sharedModules.BaseName -join ', '))"

	return $target
}

# Compress-Archive in Windows PowerShell 5.1 stores entry paths with backslashes. The zip format
# requires forward slashes, and tools that follow it (mod managers, other unzippers) can unpack
# files named "darktide_dualsense\scripts\..." into one folder. Entries here use "/".
function Write-ZipFolder([string]$Folder, [string]$ZipPath) {
	Add-Type -AssemblyName System.IO.Compression
	Add-Type -AssemblyName System.IO.Compression.FileSystem

	$base = [System.IO.Path]::GetFullPath((Split-Path -Parent $Folder)).TrimEnd('\') + '\'
	$stream = [System.IO.File]::Open($ZipPath, [System.IO.FileMode]::CreateNew)

	try {
		$archive = New-Object System.IO.Compression.ZipArchive($stream, [System.IO.Compression.ZipArchiveMode]::Create)

		try {
			foreach ($file in @(Get-ChildItem -LiteralPath $Folder -Recurse -File | Sort-Object FullName)) {
				if (-not $file.FullName.StartsWith($base, [System.StringComparison]::OrdinalIgnoreCase)) {
					throw "$($file.FullName) is not under $base"
				}

				$entryName = $file.FullName.Substring($base.Length).Replace('\', '/')

				[void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $file.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal)
			}
		} finally {
			$archive.Dispose()
		}
	} finally {
		$stream.Dispose()
	}
}

function Compress-Mod($Entry, [string]$Folder) {
	$version = Get-ModVersion $Folder $Entry.Name
	$zipName = if ($version) { "$($Entry.Name)-$version.zip" } else { "$($Entry.Name).zip" }
	$zipPath = Join-Path $dist $zipName

	if (Test-Path -LiteralPath $zipPath) {
		Remove-Item -LiteralPath $zipPath -Force
	}

	Write-ZipFolder $Folder $zipPath

	Write-Host "zipped dist\$zipName"
}

function Install-Mod($Entry, [string]$Folder, [string]$GameMods) {
	$name = $Entry.Name
	$target = Join-Path $GameMods $name
	$staged = "$target.new"
	$order = Join-Path $GameMods 'mod_load_order.txt'

	if (Test-Path -LiteralPath $staged) {
		Remove-Item -LiteralPath $staged -Recurse -Force
	}

	Copy-Item -LiteralPath $Folder -Destination $staged -Recurse

	if (Test-Path -LiteralPath $target) {
		Remove-Item -LiteralPath $target -Recurse -Force
	}

	Rename-Item -LiteralPath $staged -NewName $name

	$listed = @(Get-Content -LiteralPath $order -Encoding UTF8 | Where-Object { $_.Trim() -eq $name }).Count -gt 0

	if (-not $listed) {
		# A last line without a line break would be joined with the name.
		$text = [System.IO.File]::ReadAllText($order)
		$lead = if ($text.Length -gt 0 -and -not $text.EndsWith("`n")) { "`r`n" } else { '' }

		[System.IO.File]::AppendAllText($order, "$lead$name`r`n", (New-Object System.Text.UTF8Encoding($false)))
	}

	Write-Host "installed $name$(if (-not $listed) { ' (added to mod_load_order.txt)' })"
}

if ($Install) {
	$gameMods = Join-Path $Install 'mods'

	if (Get-Process -Name 'Darktide' -ErrorAction SilentlyContinue) {
		throw 'Darktide is running. Close the game before installing.'
	}

	if (-not (Test-Path -LiteralPath (Join-Path $gameMods 'dmf'))) {
		throw "No Darktide Mod Framework in $gameMods. Install the Darktide Mod Loader and DMF first."
	}

	if (-not (Test-Path -LiteralPath (Join-Path $gameMods 'mod_load_order.txt'))) {
		throw "No mod_load_order.txt in $gameMods."
	}
}

foreach ($entry in $mods) {
	$folder = Build-Mod $entry

	if ($Zip) {
		Compress-Mod $entry $folder
	}

	if ($Install) {
		Install-Mod $entry $folder (Join-Path $Install 'mods')
	}
}
