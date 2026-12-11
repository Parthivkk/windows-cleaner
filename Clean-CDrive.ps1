<#
.SYNOPSIS
    Scan the C: drive for junk files and (optionally) delete them.

.DESCRIPTION
    By default this only SCANS and prints a report. Nothing is deleted unless
    you pass -Clean, and even then you are asked to confirm (unless -Force).

.PARAMETER Clean
    Delete the files that the scan found.
.PARAMETER Only
    Only these targets, e.g. -Only UserTemp,BrowserCache. See -List.
.PARAMETER Skip
    Skip these targets, e.g. -Skip RecycleBin.
.PARAMETER Force
    Do not ask for confirmation when cleaning.
.PARAMETER ReportPath
    Also save the report as JSON to this file.
.PARAMETER List
    Show all available targets and exit.

.EXAMPLE
    .\Clean-CDrive.ps1                      # scan only (safe)
.EXAMPLE
    .\Clean-CDrive.ps1 -Clean               # scan, confirm, delete
.EXAMPLE
    .\Clean-CDrive.ps1 -Clean -Skip RecycleBin,BrowserCache
#>
[CmdletBinding()]
param(
    [switch]$Clean,
    [string[]]$Only,
    [string[]]$Skip,
    [switch]$Force,
    [string]$ReportPath,
    [switch]$List
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'WindowsCleaner\WindowsCleaner.psd1') -Force

$targets = @(Get-CleanerTarget)
if ($List) {
    $targets | Format-Table Name, RequiresAdmin, Description -AutoSize -Wrap
    return
}
if ($Only) { $targets = @($targets | Where-Object { $Only -contains $_.Name }) }
if ($Skip) { $targets = @($targets | Where-Object { $Skip -notcontains $_.Name }) }
if (-not $targets) { throw 'No targets selected. Use -List to see target names.' }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
$before = Get-CleanerDriveInfo -Drive C

Write-Host ''
Write-Host 'WindowsCleaner - C: drive junk scan' -ForegroundColor Cyan
if ($before) { Write-Host ("Drive C: {0} free of {1}" -f $before.Free, $before.Total) }
if (-not $isAdmin) {
    Write-Host 'Not running as Administrator: system folders (Windows Temp, Update cache, logs) will be partly skipped.' -ForegroundColor Yellow
}
Write-Host ''

$scan = @(Invoke-CleanerScan -Target $targets)
$scan | Sort-Object Bytes -Descending | Format-Table Name, Size, Files, Note -AutoSize
$total = [int64](($scan | Measure-Object Bytes -Sum).Sum)
Write-Host ("Reclaimable: {0}" -f (Format-CleanerSize $total)) -ForegroundColor Green

$hints = @(Get-CleanerSpaceHint | Where-Object { $_.Bytes -gt 100MB })
if ($hints) {
    Write-Host ''
    Write-Host 'Other large items (NOT deleted by this tool):' -ForegroundColor Cyan
    $hints | Format-Table Name, Size, Advice -AutoSize -Wrap
}

$report = [ordered]@{
    Date        = (Get-Date).ToString('s')
    Computer    = $env:COMPUTERNAME
    Admin       = $isAdmin
    FreeBefore  = $(if ($before) { $before.FreeBytes })
    Scan        = @($scan | Select-Object Name, Description, Bytes, Size, Files, Note)
    Hints       = @($hints | Select-Object Name, Path, Bytes, Size, Advice)
    Cleaned     = $null
    FreeAfter   = $null
}

if ($Clean) {
    $cleanTargets = @($scan | Where-Object { $_.Files -gt 0 } | ForEach-Object { $_.Target })
    if (-not $cleanTargets) {
        Write-Host 'Nothing to clean.'
    } else {
        $result = @(Invoke-CleanerClean -Target $cleanTargets -Force:$Force)
        if ($result) {
            Write-Host ''
            $result | Format-Table Name, Freed, Deleted, Skipped -AutoSize
            $freed = [int64](($result | Measure-Object FreedBytes -Sum).Sum)
            $after = Get-CleanerDriveInfo -Drive C
            Write-Host ("Freed: {0}. Drive C: now has {1} free." -f (Format-CleanerSize $freed), $after.Free) -ForegroundColor Green
            Write-Host '(Skipped files were in use; close apps or reboot and run again to remove them.)'
            $report.Cleaned = @($result | Select-Object Name, FreedBytes, Freed, Deleted, Skipped)
            $report.FreeAfter = $after.FreeBytes
        }
    }
} else {
    Write-Host ''
    Write-Host 'This was a scan only. Nothing was deleted. Run again with -Clean to delete.' -ForegroundColor Yellow
}

if ($ReportPath) {
    $report | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
    Write-Host "Report saved to $ReportPath"
}
