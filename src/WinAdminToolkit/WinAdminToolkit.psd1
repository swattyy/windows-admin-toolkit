@{
    RootModule           = 'WinAdminToolkit.psm1'
    ModuleVersion        = '0.1.0'
    GUID                 = '8137f0bc-d346-4671-ae07-b10cbf2f5620'
    Author               = 'Skyler Watson'
    Copyright            = '(c) 2026 Skyler Watson. MIT License.'
    Description          = 'Read-only Windows endpoint auditing: health checks (BitLocker, disk, patch age, pending reboot), RDP exposure, and local Administrators membership, with an opt-in RDP hardening command.'
    PowerShellVersion    = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')
    FormatsToProcess     = @('WinAdminToolkit.Format.ps1xml')
    FunctionsToExport    = @(
        'Export-EndpointHealthReport'
        'Get-EndpointHealth'
        'Get-LocalAdminAudit'
        'Set-RdpHardening'
        'Test-RdpExposure'
    )
    CmdletsToExport      = @()
    VariablesToExport    = @()
    AliasesToExport      = @()
    PrivateData          = @{
        PSData = @{
            Tags       = @('Windows', 'Audit', 'BitLocker', 'RDP', 'Security', 'SysAdmin', 'Endpoint')
            LicenseUri = 'https://github.com/swattyy/windows-admin-toolkit/blob/main/LICENSE'
            ProjectUri = 'https://github.com/swattyy/windows-admin-toolkit'
        }
    }
}
