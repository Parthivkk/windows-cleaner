@{
    RootModule        = 'WindowsCleaner.psm1'
    ModuleVersion     = '0.1.1'
    GUID              = '6f1d6a2e-4b7c-4f0e-9a51-2c7e3b8d9f10'
    Author            = 'Parthivkk'
    Description       = 'Safely find and remove junk files (temp, caches, update leftovers, crash dumps) that waste space on the Windows C: drive. Dry-run by default.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @('Get-CleanerTarget', 'New-CleanerTarget', 'Invoke-CleanerScan', 'Invoke-CleanerClean',
                          'Get-CleanerSpaceHint', 'Get-CleanerDriveInfo', 'Format-CleanerSize', 'Test-CleanerPathIsProtected')
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags       = @('Windows', 'Cleanup', 'DiskSpace', 'Temp', 'Cache')
            LicenseUri = 'https://github.com/Parthivkk/windows-cleaner/blob/main/LICENSE'
            ProjectUri = 'https://github.com/Parthivkk/windows-cleaner'
        }
    }
}
