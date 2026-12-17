# Pester 5 tests. They only touch a throw-away folder under the temp directory.
BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\WindowsCleaner\WindowsCleaner.psd1') -Force
}

Describe 'Format-CleanerSize' {
    It 'formats bytes' { Format-CleanerSize 512 | Should -Be '512 B' }
    It 'formats gigabytes' { Format-CleanerSize (1.5GB) | Should -Match '^1[.,]50 GB$' }
}

Describe 'Built-in targets' {
    It 'defines the expected targets' {
        $names = (Get-CleanerTarget).Name
        foreach ($n in 'UserTemp', 'WindowsTemp', 'WindowsUpdateCache', 'RecycleBin', 'CrashDumps', 'ThumbnailCache', 'BrowserCache', 'UnityCache') {
            $names | Should -Contain $n
        }
    }
    It 'never points at a protected folder' -Skip:(-not $IsWindows -and $PSVersionTable.PSEdition -eq 'Core') {
        foreach ($t in Get-CleanerTarget) {
            foreach ($p in $t.Path) {
                if ($p -notmatch '[\*\?]') { Test-CleanerPathIsProtected -Path $p | Should -BeFalse -Because "$($t.Name): $p" }
            }
        }
    }
}

Describe 'Scan and clean' {
    BeforeEach {
        $script:root = Join-Path ([IO.Path]::GetTempPath()) ("wc-test-" + [guid]::NewGuid())
        $script:keep = Join-Path ([IO.Path]::GetTempPath()) ("wc-keep-" + [guid]::NewGuid())
        New-Item -ItemType Directory -Path (Join-Path $root 'sub\deep') -Force | Out-Null
        New-Item -ItemType Directory -Path $keep -Force | Out-Null
        Set-Content (Join-Path $root 'a.tmp') ('x' * 100)
        Set-Content (Join-Path $root 'sub\deep\b.tmp') ('x' * 200)
        Set-Content (Join-Path $root 'new.tmp') 'fresh'
        Set-Content (Join-Path $keep 'important.txt') 'do not delete'
        $old = (Get-Date).AddDays(-5)
        (Get-Item (Join-Path $root 'a.tmp')).LastWriteTime = $old
        (Get-Item (Join-Path $root 'sub\deep\b.tmp')).LastWriteTime = $old
        $script:target = New-CleanerTarget -Name 'Test' -Description 'test' -Path $root -MinAgeDays 1
    }
    AfterEach {
        Remove-Item $root, $keep -Recurse -Force -ErrorAction SilentlyContinue
    }

    It 'scan reports old files only and deletes nothing' {
        $r = Invoke-CleanerScan -Target $target
        $r.Files | Should -Be 2
        Test-Path (Join-Path $root 'a.tmp') | Should -BeTrue
    }

    It 'WhatIf deletes nothing' {
        Invoke-CleanerClean -Target $target -WhatIf | Out-Null
        Test-Path (Join-Path $root 'a.tmp') | Should -BeTrue
    }

    It 'clean deletes old files, keeps new ones and the root' {
        $r = Invoke-CleanerClean -Target $target -Force -Confirm:$false
        $r.Deleted | Should -Be 2
        Test-Path (Join-Path $root 'a.tmp') | Should -BeFalse
        Test-Path (Join-Path $root 'new.tmp') | Should -BeTrue
        Test-Path (Join-Path $root 'sub') | Should -BeFalse
        Test-Path $root | Should -BeTrue
    }

    It '-Force works without -Confirm:$false (non-interactive hosts)' {
        $r = Invoke-CleanerClean -Target $target -Force
        $r.Deleted | Should -Be 2
    }

    It 'does not follow links out of the target folder' {
        $link = Join-Path $root 'link'
        try { New-Item -ItemType Junction -Path $link -Target $keep -ErrorAction Stop | Out-Null }
        catch { New-Item -ItemType SymbolicLink -Path $link -Target $keep -ErrorAction Stop | Out-Null }
        (Get-Item (Join-Path $keep 'important.txt')).LastWriteTime = (Get-Date).AddDays(-5)
        Invoke-CleanerClean -Target $target -Force -Confirm:$false | Out-Null
        Test-Path (Join-Path $keep 'important.txt') | Should -BeTrue
    }
}
