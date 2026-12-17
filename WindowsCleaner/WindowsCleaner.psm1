#Requires -Version 5.1
<#
    WindowsCleaner - find and remove junk files that waste space on the C: drive.

    Safety model
    ------------
    * Every cleanup target is a fixed, well-known cache/temp location. Nothing
      outside those locations is ever enumerated or deleted.
    * Scanning is the default. Deletion only happens through Invoke-CleanerClean
      (or Clean-CDrive.ps1 -Clean), which asks for confirmation unless -Force.
    * Junctions and symbolic links are never followed, so a link inside a temp
      folder cannot lead the cleaner into your documents.
    * A hard deny-list (user profile folders like Documents, Desktop, Pictures,
      plus Windows\System32 etc.) is checked for every single file before it is
      deleted, as a second line of defence.
    * Files in use are skipped, never forced.
    * Temp folders only lose files older than a minimum age (default 1 day),
      so programs that are running right now are not disturbed.
#>

Set-StrictMode -Version 2.0

# --------------------------------------------------------------------------
# Helpers
# --------------------------------------------------------------------------

function Format-CleanerSize {
    <#
    .SYNOPSIS
        Formats a byte count as a human readable string (e.g. 1.5 GB).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory, ValueFromPipeline)][double]$Bytes)
    process {
        $units = 'B', 'KB', 'MB', 'GB', 'TB'
        $i = 0
        $value = $Bytes
        while ($value -ge 1024 -and $i -lt $units.Count - 1) { $value /= 1024; $i++ }
        if ($i -eq 0) { return ('{0} {1}' -f [int64]$value, $units[$i]) }
        return ('{0:N2} {1}' -f $value, $units[$i])
    }
}

function Test-CleanerIsAdmin {
    if (-not (Test-CleanerIsWindows)) { return $false }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-CleanerIsWindows {
    # $IsWindows only exists on PowerShell 6+; Windows PowerShell 5.1 is always Windows.
    if (Get-Variable -Name IsWindows -ErrorAction SilentlyContinue) { return [bool]$IsWindows }
    return $true
}

function Get-CleanerProtectedPath {
    <#
    .SYNOPSIS
        Paths that must never be deleted from, no matter what a target says.
    #>
    $list = New-Object System.Collections.Generic.List[string]
    if (Test-CleanerIsWindows) {
        $profileDir = $env:USERPROFILE
        foreach ($name in 'Documents', 'Desktop', 'Pictures', 'Videos', 'Music', 'Downloads',
                          'OneDrive', 'Favorites', 'Contacts', 'Saved Games', 'Links', 'Searches') {
            if ($profileDir) { $list.Add((Join-Path $profileDir $name)) }
        }
        foreach ($sf in 'MyDocuments', 'Desktop', 'MyPictures', 'MyVideos', 'MyMusic') {
            $p = [Environment]::GetFolderPath([Environment+SpecialFolder]$sf)
            if ($p) { $list.Add($p) }
        }
        $win = $env:WINDIR
        if ($win) {
            foreach ($name in 'System32', 'SysWOW64', 'WinSxS', 'servicing', 'Boot', 'Fonts', 'INF') {
                $list.Add((Join-Path $win $name))
            }
        }
        if ($env:ProgramFiles) { $list.Add($env:ProgramFiles) }
        if (${env:ProgramFiles(x86)}) { $list.Add(${env:ProgramFiles(x86)}) }
    }
    return , $list.ToArray()
}

function Test-CleanerPathIsProtected {
    param(
        [Parameter(Mandatory)][string]$Path,
        [string[]]$ProtectedPath = (Get-CleanerProtectedPath)
    )
    $full = [IO.Path]::GetFullPath($Path).TrimEnd('\', '/')
    foreach ($p in $ProtectedPath) {
        if (-not $p) { continue }
        $prot = [IO.Path]::GetFullPath($p).TrimEnd('\', '/')
        if ($full.Equals($prot, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        if ($full.StartsWith($prot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        if ($full.StartsWith($prot + '/', [StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function New-CleanerTarget {
    <#
    .SYNOPSIS
        Builds a cleanup target definition. Useful for adding your own targets.
    .PARAMETER Path
        Root folders to clean. Wildcards are allowed in the path (e.g. browser
        profile folders) and are expanded at scan time.
    .PARAMETER Include
        File name patterns to match (default: all files).
    .PARAMETER MinAgeDays
        Only files whose last write time is older than this are selected.
    .PARAMETER NoRecurse
        Only look at files directly inside the root folders.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Description,
        [Parameter(Mandatory)][AllowEmptyCollection()][AllowNull()][AllowEmptyString()][string[]]$Path,
        [string[]]$Include = @('*'),
        [double]$MinAgeDays = 0,
        [switch]$NoRecurse,
        [switch]$RequiresAdmin,
        [string]$Kind = 'Files',
        [string[]]$StopServices = @()
    )
    [pscustomobject]@{
        PSTypeName    = 'WindowsCleaner.Target'
        Name          = $Name
        Description   = $Description
        Path          = @($Path | Where-Object { $_ })
        Include       = @($Include)
        MinAgeDays    = $MinAgeDays
        Recurse       = -not $NoRecurse
        RequiresAdmin = [bool]$RequiresAdmin
        Kind          = $Kind
        StopServices  = @($StopServices)
    }
}

function Get-CleanerTarget {
    <#
    .SYNOPSIS
        Lists the built-in cleanup targets.
    .EXAMPLE
        Get-CleanerTarget | Format-Table Name, RequiresAdmin, Description
    #>
    [CmdletBinding()]
    param([string[]]$Name)

    $local = $env:LOCALAPPDATA
    $roaming = $env:APPDATA
    $win = $env:WINDIR
    $progData = $env:ProgramData
    $temp = [IO.Path]::GetTempPath()

    $chromium = @(
        'Google\Chrome\User Data',
        'Microsoft\Edge\User Data',
        'BraveSoftware\Brave-Browser\User Data',
        'Vivaldi\User Data'
    )
    $browserPaths = New-Object System.Collections.Generic.List[string]
    if ($local) {
        foreach ($b in $chromium) {
            foreach ($sub in 'Cache', 'Code Cache', 'GPUCache', 'Service Worker\CacheStorage') {
                $browserPaths.Add((Join-Path $local "$b\Default\$sub"))
                $browserPaths.Add((Join-Path $local "$b\Profile *\$sub"))
            }
            foreach ($sub in 'ShaderCache', 'GrShaderCache') {
                $browserPaths.Add((Join-Path $local "$b\$sub"))
            }
        }
        $browserPaths.Add((Join-Path $local 'Mozilla\Firefox\Profiles\*\cache2'))
        $browserPaths.Add((Join-Path $local 'Opera Software\Opera Stable\Cache'))
    }

    $targets = @(
        New-CleanerTarget -Name 'UserTemp' -MinAgeDays 1 `
            -Description 'Your temp folder (%TEMP%), files older than 1 day' `
            -Path @($temp)

        New-CleanerTarget -Name 'WindowsTemp' -MinAgeDays 1 -RequiresAdmin `
            -Description 'C:\Windows\Temp, files older than 1 day' `
            -Path @($(if ($win) { Join-Path $win 'Temp' }))

        New-CleanerTarget -Name 'WindowsUpdateCache' -RequiresAdmin -StopServices 'wuauserv', 'bits' `
            -Description 'Downloaded Windows Update installers (already installed updates are not affected)' `
            -Path @($(if ($win) { Join-Path $win 'SoftwareDistribution\Download' }))

        New-CleanerTarget -Name 'DeliveryOptimization' -RequiresAdmin `
            -Description 'Delivery Optimization cache (update files shared with other PCs)' `
            -Path @($(if ($win) { Join-Path $win 'ServiceProfiles\NetworkService\AppData\Local\Microsoft\Windows\DeliveryOptimization\Cache' }))

        New-CleanerTarget -Name 'RecycleBin' -Kind 'RecycleBin' `
            -Description 'Items in the Recycle Bin on C:' `
            -Path @()

        New-CleanerTarget -Name 'CrashDumps' `
            -Description 'Crash dumps and Windows Error Reporting files' `
            -Path @(
                $(if ($local) { Join-Path $local 'CrashDumps' }),
                $(if ($local) { Join-Path $local 'Microsoft\Windows\WER' }),
                $(if ($progData) { Join-Path $progData 'Microsoft\Windows\WER\ReportArchive' }),
                $(if ($progData) { Join-Path $progData 'Microsoft\Windows\WER\ReportQueue' }),
                $(if ($win) { Join-Path $win 'Minidump' }),
                $(if ($win) { Join-Path $win 'LiveKernelReports' })
            )

        New-CleanerTarget -Name 'MemoryDump' -RequiresAdmin -NoRecurse -Include 'MEMORY.DMP' `
            -Description 'Full system memory dump (C:\Windows\MEMORY.DMP)' `
            -Path @($win)

        New-CleanerTarget -Name 'ThumbnailCache' -NoRecurse -Include 'thumbcache_*.db', 'iconcache_*.db' `
            -Description 'Explorer thumbnail and icon cache (rebuilt automatically; files in use are skipped)' `
            -Path @($(if ($local) { Join-Path $local 'Microsoft\Windows\Explorer' }))

        New-CleanerTarget -Name 'BrowserCache' `
            -Description 'Chrome, Edge, Brave, Vivaldi, Opera and Firefox caches (not history, passwords or cookies)' `
            -Path $browserPaths.ToArray()

        New-CleanerTarget -Name 'ShaderCache' `
            -Description 'DirectX / GPU shader caches (rebuilt automatically)' `
            -Path @(
                $(if ($local) { Join-Path $local 'D3DSCache' }),
                $(if ($local) { Join-Path $local 'NVIDIA\DXCache' }),
                $(if ($local) { Join-Path $local 'NVIDIA\GLCache' }),
                $(if ($local) { Join-Path $local 'AMD\DxCache' }),
                $(if ($local) { Join-Path $local 'AMD\DxcCache' })
            )

        New-CleanerTarget -Name 'WindowsLogs' -MinAgeDays 7 -RequiresAdmin -Include '*.log', '*.cab', '*.etl', '*.old' `
            -Description 'Old Windows setup/servicing logs (older than 7 days)' `
            -Path @(
                $(if ($win) { Join-Path $win 'Logs\CBS' }),
                $(if ($win) { Join-Path $win 'Logs\DISM' }),
                $(if ($win) { Join-Path $win 'Logs\MoSetup' }),
                $(if ($win) { Join-Path $win 'Panther' })
            )

        New-CleanerTarget -Name 'AppCaches' -MinAgeDays 1 `
            -Description 'Caches of common apps (Teams, Discord, Spotify, VS Code, npm, pip)' `
            -Path @(
                $(if ($local) { Join-Path $local 'Microsoft\Teams\Cache' }),
                $(if ($local) { Join-Path $local 'Packages\MSTeams_8wekyb3d8bbwe\LocalCache\Microsoft\MSTeams\EBWebView\Default\Cache' }),
                $(if ($roaming) { Join-Path $roaming 'discord\Cache' }),
                $(if ($roaming) { Join-Path $roaming 'discord\Code Cache' }),
                $(if ($local) { Join-Path $local 'Spotify\Data' }),
                $(if ($roaming) { Join-Path $roaming 'Code\Cache' }),
                $(if ($roaming) { Join-Path $roaming 'Code\CachedData' }),
                $(if ($local) { Join-Path $local 'npm-cache\_cacache' }),
                $(if ($local) { Join-Path $local 'pip\Cache' })
            )

        # Unity: only caches that Unity and Unity Hub rebuild or re-download on
        # their own. Installed editors, your projects, Asset Store downloads
        # (%APPDATA%\Unity\Asset Store-5.x) and game save data (LocalLow) are
        # deliberately left alone. Files touched in the last day are skipped so
        # an open editor is not disturbed.
        New-CleanerTarget -Name 'UnityCache' -MinAgeDays 1 `
            -Description 'Unity package, GI and shader caches, Unity Hub cache and old editor logs (re-downloaded or rebuilt when needed)' `
            -Path @(
                $(if ($local) { Join-Path $local 'Unity\cache' }),
                $(if ($local) { Join-Path $local 'Unity\Caches' }),
                $(if ($local) { Join-Path $local 'Unity\Editor\Logs' }),
                $(if ($local) { Join-Path $local 'UnityHub\Cache' }),
                $(if ($roaming) { Join-Path $roaming 'UnityHub\Cache' }),
                $(if ($roaming) { Join-Path $roaming 'UnityHub\Code Cache' }),
                $(if ($roaming) { Join-Path $roaming 'UnityHub\GPUCache' }),
                $(if ($roaming) { Join-Path $roaming 'UnityHub\logs' }),
                $(if ($roaming) { Join-Path $roaming 'Unity\Caches' })
            )
    )

    # Drop empty path entries (e.g. env vars that do not exist on this machine).
    foreach ($t in $targets) { $t.Path = @($t.Path | Where-Object { $_ }) }

    if ($Name) { $targets = $targets | Where-Object { $Name -contains $_.Name } }
    return $targets
}

function Resolve-CleanerRoot {
    # Expands wildcards in a target root path; returns existing, non-link directories only.
    param([string]$Path)
    if (-not $Path) { return @() }
    if ($Path -match '[\*\?]') {
        $parent = Split-Path $Path -Parent
        $leaf = Split-Path $Path -Leaf
        $parents = @(Resolve-CleanerRoot -Path $parent)
        $out = @()
        foreach ($p in $parents) {
            try {
                $out += @([IO.Directory]::GetDirectories($p, $leaf) | Where-Object {
                        -not (([IO.File]::GetAttributes($_)) -band [IO.FileAttributes]::ReparsePoint) })
            } catch { }
        }
        return $out
    }
    if ([IO.Directory]::Exists($Path)) { return @($Path) }
    return @()
}

function Get-CleanerFile {
    # Walks a directory without following junctions/symlinks and returns matching files.
    param(
        [Parameter(Mandatory)][string]$Root,
        [string[]]$Include = @('*'),
        [bool]$Recurse = $true,
        [double]$MinAgeDays = 0
    )
    $cutoff = (Get-Date).AddDays(-$MinAgeDays)
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $dir = $stack.Pop()
        $info = New-Object IO.DirectoryInfo($dir)
        try {
            $entries = $info.GetFileSystemInfos()
        } catch {
            continue   # access denied etc.
        }
        foreach ($e in $entries) {
            if ($e.Attributes -band [IO.FileAttributes]::ReparsePoint) { continue }
            if ($e -is [IO.DirectoryInfo]) {
                if ($Recurse) { $stack.Push($e.FullName) }
                continue
            }
            $match = $false
            foreach ($pattern in $Include) { if ($e.Name -like $pattern) { $match = $true; break } }
            if (-not $match) { continue }
            if ($MinAgeDays -gt 0 -and $e.LastWriteTime -gt $cutoff) { continue }
            $e
        }
    }
}

function Get-CleanerRecycleBinSize {
    param([string]$Drive = 'C:')
    $result = [pscustomobject]@{ Bytes = [int64]0; Count = 0 }
    if (-not (Test-CleanerIsWindows)) { return $result }
    try {
        $shell = New-Object -ComObject Shell.Application
        $bin = $shell.Namespace(10)
        foreach ($item in $bin.Items()) {
            $orig = $bin.GetDetailsOf($item, 1)   # "Original Location"
            if ($orig -and -not $orig.StartsWith($Drive, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $result.Count++
            try { $result.Bytes += [int64]$item.ExtendedProperty('System.Size') } catch { }
        }
    } catch { }
    return $result
}

# --------------------------------------------------------------------------
# Public commands
# --------------------------------------------------------------------------

function Invoke-CleanerScan {
    <#
    .SYNOPSIS
        Scans the cleanup targets and reports how much space could be freed.
        Nothing is deleted.
    .PARAMETER Name
        Only scan these targets (see Get-CleanerTarget).
    .PARAMETER Target
        Scan custom target objects (from New-CleanerTarget) instead of the built-in list.
    .PARAMETER IncludeFiles
        Attach the list of matched files to each result (used by Invoke-CleanerClean).
    .EXAMPLE
        Invoke-CleanerScan | Format-Table Name, Size, Files, Note
    #>
    [CmdletBinding()]
    param(
        [string[]]$Name,
        [object[]]$Target,
        [switch]$IncludeFiles
    )
    if (-not $Target) { $Target = @(Get-CleanerTarget -Name $Name) }
    $isAdmin = Test-CleanerIsAdmin
    $protected = Get-CleanerProtectedPath

    $i = 0
    foreach ($t in $Target) {
        $i++
        Write-Progress -Activity 'Scanning' -Status $t.Name -PercentComplete (100 * $i / [math]::Max(1, $Target.Count))
        $bytes = [int64]0
        $count = 0
        $files = New-Object System.Collections.Generic.List[object]
        $note = ''

        if ($t.Kind -eq 'RecycleBin') {
            $rb = Get-CleanerRecycleBinSize
            $bytes = $rb.Bytes; $count = $rb.Count
        } else {
            if ($t.RequiresAdmin -and -not $isAdmin) { $note = 'Run as Administrator to fully scan/clean' }
            foreach ($p in $t.Path) {
                foreach ($root in (Resolve-CleanerRoot -Path $p)) {
                    if (Test-CleanerPathIsProtected -Path $root -ProtectedPath $protected) {
                        Write-Warning "Skipping protected path $root"
                        continue
                    }
                    foreach ($f in (Get-CleanerFile -Root $root -Include $t.Include -Recurse $t.Recurse -MinAgeDays $t.MinAgeDays)) {
                        $bytes += $f.Length
                        $count++
                        if ($IncludeFiles) { $files.Add($f) }
                    }
                }
            }
        }

        $obj = [pscustomobject]@{
            PSTypeName    = 'WindowsCleaner.ScanResult'
            Name          = $t.Name
            Description   = $t.Description
            Bytes         = $bytes
            Size          = (Format-CleanerSize $bytes)
            Files         = $count
            RequiresAdmin = $t.RequiresAdmin
            Note          = $note
            Target        = $t
        }
        if ($IncludeFiles) { $obj | Add-Member -NotePropertyName FileList -NotePropertyValue $files.ToArray() }
        $obj
    }
    Write-Progress -Activity 'Scanning' -Completed
}

function Invoke-CleanerClean {
    <#
    .SYNOPSIS
        Deletes the files found by Invoke-CleanerScan. Asks for confirmation
        first unless -Force is given. Supports -WhatIf.
    .EXAMPLE
        Invoke-CleanerClean -Name UserTemp, BrowserCache
    .EXAMPLE
        Invoke-CleanerClean -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [string[]]$Name,
        [object[]]$Target,
        [switch]$Force
    )
    if (-not $Target) { $Target = @(Get-CleanerTarget -Name $Name) }
    $scan = @(Invoke-CleanerScan -Target $Target -IncludeFiles)
    $total = ($scan | Measure-Object -Property Bytes -Sum).Sum
    if (-not $total) { $total = 0 }

    if (-not $Force -and -not $WhatIfPreference) {
        $summary = ($scan | Where-Object { $_.Bytes -gt 0 -or $_.Files -gt 0 } |
                ForEach-Object { '  {0,-22} {1,12}  ({2} files)' -f $_.Name, $_.Size, $_.Files }) -join [Environment]::NewLine
        if (-not $PSCmdlet.ShouldContinue("About to delete:`n$summary`n`nTotal: $(Format-CleanerSize $total). Continue?", 'WindowsCleaner')) {
            Write-Host 'Cancelled. Nothing was deleted.'
            return
        }
    }

    # The user already confirmed the whole batch above (or passed -Force), so do
    # not prompt again for every single file. ShouldProcess still honours -WhatIf,
    # and an explicit -Confirm still asks per file. This also keeps the cmdlet
    # working in non-interactive hosts, where a per-file prompt would throw.
    if (-not $PSBoundParameters.ContainsKey('Confirm')) { $ConfirmPreference = 'None' }

    $protected = Get-CleanerProtectedPath
    foreach ($r in $scan) {
        $t = $r.Target
        $freed = [int64]0; $deleted = 0; $skipped = 0

        if ($t.Kind -eq 'RecycleBin') {
            if ($r.Files -gt 0 -and $PSCmdlet.ShouldProcess('Recycle Bin (C:)', 'Empty')) {
                try {
                    Clear-RecycleBin -DriveLetter C -Force -ErrorAction Stop
                    $freed = $r.Bytes; $deleted = $r.Files
                } catch { $skipped = $r.Files }
            }
        } else {
            $stopped = @()
            if ($t.StopServices -and $r.Files -gt 0 -and -not $WhatIfPreference -and (Test-CleanerIsAdmin)) {
                foreach ($svc in $t.StopServices) {
                    $s = Get-Service -Name $svc -ErrorAction SilentlyContinue
                    if ($s -and $s.Status -eq 'Running') {
                        try { Stop-Service -Name $svc -Force -ErrorAction Stop; $stopped += $svc } catch { }
                    }
                }
            }
            try {
                foreach ($f in $r.FileList) {
                    if (Test-CleanerPathIsProtected -Path $f.FullName -ProtectedPath $protected) { $skipped++; continue }
                    if (-not $PSCmdlet.ShouldProcess($f.FullName, 'Delete')) { continue }
                    try {
                        $len = $f.Length
                        if ($f.IsReadOnly) { $f.IsReadOnly = $false }
                        $f.Delete()
                        $freed += $len; $deleted++
                    } catch {
                        $skipped++   # in use or access denied: leave it alone
                    }
                }
                # Only tidy empty folders for whole-folder caches, never for
                # filtered or non-recursive targets (e.g. C:\Windows itself).
                $wholeFolder = $t.Recurse -and (@($t.Include).Count -eq 1) -and ($t.Include[0] -eq '*')
                if ($wholeFolder -and -not $WhatIfPreference) {
                    foreach ($p in $t.Path) {
                        foreach ($root in (Resolve-CleanerRoot -Path $p)) { Remove-CleanerEmptyDirectory -Root $root }
                    }
                }
            } finally {
                foreach ($svc in $stopped) { try { Start-Service -Name $svc -ErrorAction Stop } catch { Write-Warning "Could not restart service $svc" } }
            }
        }

        [pscustomobject]@{
            PSTypeName = 'WindowsCleaner.CleanResult'
            Name       = $r.Name
            Freed      = (Format-CleanerSize $freed)
            FreedBytes = $freed
            Deleted    = $deleted
            Skipped    = $skipped
        }
    }
}

function Remove-CleanerEmptyDirectory {
    # Removes empty sub-folders below Root (never Root itself, never through links).
    param([Parameter(Mandatory)][string]$Root)
    $dirs = New-Object System.Collections.Generic.List[string]
    $stack = New-Object System.Collections.Generic.Stack[string]
    $stack.Push($Root)
    while ($stack.Count -gt 0) {
        $d = $stack.Pop()
        try { $subs = [IO.Directory]::GetDirectories($d) } catch { continue }
        foreach ($s in $subs) {
            if (([IO.File]::GetAttributes($s)) -band [IO.FileAttributes]::ReparsePoint) { continue }
            $dirs.Add($s); $stack.Push($s)
        }
    }
    # Deepest first.
    foreach ($d in ($dirs | Sort-Object { $_.Length } -Descending)) {
        try {
            if (-not [IO.Directory]::EnumerateFileSystemEntries($d).GetEnumerator().MoveNext()) {
                [IO.Directory]::Delete($d, $false)
            }
        } catch { }
    }
}

function Get-CleanerSpaceHint {
    <#
    .SYNOPSIS
        Reports large items the cleaner deliberately does NOT delete, with advice.
    #>
    [CmdletBinding()]
    param()
    $hints = @()
    if (-not (Test-CleanerIsWindows)) { return $hints }
    $sysDrive = if ($env:SystemDrive) { $env:SystemDrive } else { 'C:' }

    $add = {
        param($name, $path, $advice, [switch]$Folder)
        $bytes = [int64]0
        if ($Folder) {
            if ([IO.Directory]::Exists($path)) {
                foreach ($f in (Get-CleanerFile -Root $path)) { $bytes += $f.Length }
            } else { return }
        } else {
            try { $bytes = (Get-Item -LiteralPath $path -Force -ErrorAction Stop).Length } catch { return }
        }
        [pscustomobject]@{ Name = $name; Path = $path; Bytes = $bytes; Size = (Format-CleanerSize $bytes); Advice = $advice }
    }

    $hints += & $add 'Previous Windows install' (Join-Path $sysDrive '\Windows.old') 'Remove with Settings > System > Storage > Temporary files > "Previous Windows installation(s)"' -Folder
    $hints += & $add 'Hibernation file' (Join-Path $sysDrive '\hiberfil.sys') 'If you never hibernate: run "powercfg /hibernate off" as Administrator'
    if ($env:USERPROFILE) {
        $hints += & $add 'Your Downloads folder' (Join-Path $env:USERPROFILE 'Downloads') 'Review and delete old installers/archives yourself (never touched by this tool)' -Folder
    }
    $hints += & $add 'Component store (WinSxS)' (Join-Path $env:WINDIR 'WinSxS') 'Shrink safely with "Dism /Online /Cleanup-Image /StartComponentCleanup" as Administrator' -Folder
    return $hints | Where-Object { $_ }
}

function Get-CleanerDriveInfo {
    [CmdletBinding()]
    param([string]$Drive = 'C')
    try {
        $d = New-Object IO.DriveInfo($Drive)
        [pscustomobject]@{
            Drive     = $d.Name
            Total     = Format-CleanerSize $d.TotalSize
            Free      = Format-CleanerSize $d.AvailableFreeSpace
            FreeBytes = $d.AvailableFreeSpace
        }
    } catch { $null }
}

Export-ModuleMember -Function Get-CleanerTarget, New-CleanerTarget, Invoke-CleanerScan, Invoke-CleanerClean,
    Get-CleanerSpaceHint, Get-CleanerDriveInfo, Format-CleanerSize, Test-CleanerPathIsProtected
