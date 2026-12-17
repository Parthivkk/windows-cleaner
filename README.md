# windows-cleaner

A small, safe, open-source PowerShell tool that finds the junk eating your **C: drive** (temp files, Windows Update leftovers, browser caches, crash dumps, the Recycle Bin and more), tells you how much space it uses, and removes it only when you say so.

- **Scan first, always.** Running it with no options only prints a report. Nothing is deleted.
- **Deletes only from known cache/temp folders.** Your Documents, Desktop, Pictures, Downloads, OneDrive, Program Files and `C:\Windows\System32` are on a hard deny-list that is checked for every file.
- **Never follows junctions or symlinks**, so a link inside a temp folder can't lead it anywhere else.
- **Skips files in use** instead of forcing them, and leaves temp files younger than a day alone.
- No install, no dependencies: Windows PowerShell 5.1 (built into Windows 10/11) or PowerShell 7.

## Quick start

1. Download the repo ([Code → Download ZIP](https://github.com/Parthivkk/windows-cleaner/archive/refs/heads/main.zip)) and unzip it.
2. Right-click **Start** → **Terminal (Admin)** (or "Windows PowerShell (Admin)"). Admin is optional, but without it the Windows Temp, Update cache and log folders are skipped.
3. Go to the folder and scan:

```powershell
cd $HOME\Downloads\windows-cleaner-main
powershell -ExecutionPolicy Bypass -File .\Clean-CDrive.ps1
```

You'll get something like:

```
WindowsCleaner - C: drive junk scan
Drive C: 12.40 GB free of 237.87 GB

Name                 Size      Files Note
----                 ----      ----- ----
WindowsUpdateCache   3.12 GB     214
BrowserCache         1.87 GB   20381
UserTemp             1.25 GB    6022
...
Reclaimable: 7.05 GB

This was a scan only. Nothing was deleted. Run again with -Clean to delete.
```

4. If you're happy with the list, clean it (you'll be asked to confirm):

```powershell
powershell -ExecutionPolicy Bypass -File .\Clean-CDrive.ps1 -Clean
```

Or just double-click `run-cleaner.cmd` to scan.

## Options

| Option | What it does |
| --- | --- |
| *(none)* | Scan and report only |
| `-Clean` | Delete what the scan found, after asking you |
| `-Force` | With `-Clean`, don't ask |
| `-Only UserTemp,BrowserCache` | Only these targets |
| `-Skip RecycleBin` | Everything except these targets |
| `-ReportPath report.json` | Also save the report as JSON |
| `-List` | Show all targets |

## What gets cleaned

| Target | Location | Admin |
| --- | --- | --- |
| `UserTemp` | `%TEMP%` (files older than 1 day) | |
| `WindowsTemp` | `C:\Windows\Temp` (older than 1 day) | ✔ |
| `WindowsUpdateCache` | `C:\Windows\SoftwareDistribution\Download` (Update service is paused while cleaning) | ✔ |
| `DeliveryOptimization` | Delivery Optimization cache | ✔ |
| `RecycleBin` | Recycle Bin on C: | |
| `CrashDumps` | `%LOCALAPPDATA%\CrashDumps`, Windows Error Reporting, `C:\Windows\Minidump`, `LiveKernelReports` | partly |
| `MemoryDump` | `C:\Windows\MEMORY.DMP` | ✔ |
| `ThumbnailCache` | Explorer `thumbcache_*.db` / `iconcache_*.db` | |
| `BrowserCache` | Chrome, Edge, Brave, Vivaldi, Opera, Firefox **cache only** (not history, cookies, passwords) | |
| `ShaderCache` | DirectX, NVIDIA and AMD shader caches | |
| `WindowsLogs` | CBS, DISM, setup logs older than 7 days | ✔ |
| `AppCaches` | Teams, Discord, Spotify, VS Code, npm and pip caches | |
| `UnityCache` | Unity package, GI and shader caches, Unity Hub cache and logs (older than 1 day). Your projects, installed editors and Asset Store downloads are not touched. | |

Everything on this list is rebuilt automatically by Windows or the app when needed. Close your browsers before cleaning to free the most space.

### Big things it does *not* delete (but tells you about)

The report also lists these if they're over 100 MB, with advice on how to deal with them safely:

- `C:\Windows.old` (previous Windows install) → Settings › System › Storage › Temporary files
- `hiberfil.sys` → `powercfg /hibernate off` if you never hibernate
- `C:\Windows\WinSxS` → `Dism /Online /Cleanup-Image /StartComponentCleanup`
- Your Downloads folder → review it yourself

## Use it as a library

```powershell
Import-Module .\WindowsCleaner\WindowsCleaner.psd1

Get-CleanerTarget | Format-Table Name, RequiresAdmin, Description
Invoke-CleanerScan | Sort-Object Bytes -Descending | Format-Table Name, Size, Files
Invoke-CleanerClean -Name UserTemp, BrowserCache -WhatIf   # preview
Invoke-CleanerClean -Name UserTemp, BrowserCache           # asks, then deletes

# Your own target
$t = New-CleanerTarget -Name 'GradleCache' -Description 'Gradle caches' -Path "$HOME\.gradle\caches" -MinAgeDays 30
Invoke-CleanerScan -Target $t
```

## Development

Tests use [Pester 5](https://pester.dev) and only touch a throw-away temp folder:

```powershell
Invoke-Pester ./tests
```

CI runs them on Windows PowerShell 5.1 and PowerShell 7.

## Disclaimer

This tool only deletes caches and temporary files, but you use it at your own risk. Always look at the scan report before running `-Clean`. MIT licensed; contributions welcome.
