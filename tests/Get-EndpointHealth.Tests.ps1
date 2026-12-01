[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingComputerNameHardcoded', '', Justification = 'Tests use fictional computer names as fixtures; nothing is contacted.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test factory functions only build in-memory objects.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Initialize-PlatformStub
    Import-ToolkitForTest

    function New-RemoteHealthData {
        param([string]$ComputerName)
        [pscustomobject]@{
            PSComputerName             = $ComputerName
            OSName                     = 'Microsoft Windows 11 Enterprise'
            OSVersion                  = '10.0.26100'
            LastBootTime               = (Get-Date).AddDays(-1)
            UptimeDays                 = 1.0
            SystemDrive                = 'C:'
            SystemDriveSizeGB          = 237.5
            SystemDriveFreeGB          = 120.2
            SystemDriveFreePercent     = 50.6
            BitLockerProtection        = 'On'
            BitLockerVolumeStatus      = 'FullyEncrypted'
            BitLockerEncryptionPercent = 100
            DiskHealth                 = 'Healthy'
            PhysicalDisks              = @('NVMe SSD (SSD): Healthy')
            LastUpdateInstalled        = (Get-Date).AddDays(-5)
            LastHotFixId               = 'KB0000003'
            PendingRebootReasons       = @()
            PendingFileRename          = $false
            Notes                      = @()
        }
    }
}

AfterAll {
    Remove-ToolkitTestState
}

Describe 'Get-EndpointHealth' {
    BeforeEach {
        Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_OperatingSystem' } -MockWith {
            [pscustomobject]@{
                Caption        = 'Microsoft Windows 11 Pro'
                Version        = '10.0.26100'
                SystemDrive    = 'C:'
                LastBootUpTime = (Get-Date).AddDays(-3)
            }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' } -MockWith {
            [pscustomobject]@{ DeviceID = 'C:'; Size = 500GB; FreeSpace = 200GB }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_QuickFixEngineering' } -MockWith {
            [pscustomobject]@{ HotFixID = 'KB0000001'; InstalledOn = (Get-Date).AddDays(-40) }
            [pscustomobject]@{ HotFixID = 'KB0000002'; InstalledOn = (Get-Date).AddDays(-9).ToString('M/d/yyyy', [cultureinfo]::InvariantCulture) }
            [pscustomobject]@{ HotFixID = 'KB0000000'; InstalledOn = $null }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-BitLockerVolume -MockWith {
            [pscustomobject]@{ ProtectionStatus = 'On'; VolumeStatus = 'FullyEncrypted'; EncryptionPercentage = 100 }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith {
            [pscustomobject]@{ FriendlyName = 'NVMe SSD'; MediaType = 'SSD'; HealthStatus = 'Healthy' }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Test-Path -ParameterFilter { "$Path" -like 'HKLM:*' } -MockWith { $false }
        Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*Session Manager' } -MockWith { $null }
        Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*\Control\ComputerName\*' } -MockWith {
            [pscustomobject]@{ ComputerName = 'WKS-01' }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { throw 'Invoke-Command must not run for local targets.' }
    }

    Context 'Healthy local computer' {
        It 'returns OK with the collected values' {
            $result = Get-EndpointHealth

            $result.PSObject.TypeNames | Should -Contain 'WinAdminToolkit.EndpointHealth'
            $result.ComputerName | Should -Be $env:COMPUTERNAME
            $result.Status | Should -Be 'OK'
            $result.Issues | Should -BeNullOrEmpty
            $result.Notes | Should -BeNullOrEmpty
            $result.OSName | Should -Be 'Microsoft Windows 11 Pro'
            $result.BitLockerProtection | Should -Be 'On'
            $result.SystemDriveFreePercent | Should -Be 40
            $result.SystemDriveFreeGB | Should -Be 200
            $result.DiskHealth | Should -Be 'Healthy'
            $result.PhysicalDisks | Should -Be 'NVMe SSD (SSD): Healthy'
            $result.LastHotFixId | Should -Be 'KB0000002'
            $result.PendingReboot | Should -BeFalse
            $result.UptimeDays | Should -BeGreaterOrEqual 3
        }

        It 'treats <_> as the local computer and does not use remoting' -ForEach @('localhost', '.') {
            $result = Get-EndpointHealth -ComputerName $_
            $result.ComputerName | Should -Be $env:COMPUTERNAME
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 0 -Exactly
        }
    }

    Context 'BitLocker' {
        It 'flags protection that is off' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-BitLockerVolume -MockWith {
                [pscustomobject]@{ ProtectionStatus = 'Off'; VolumeStatus = 'FullyDecrypted'; EncryptionPercentage = 0 }
            }
            $result = Get-EndpointHealth
            $result.Status | Should -Be 'Attention'
            $result.Issues | Should -Match 'BitLocker protection is off on C:'
        }

        It 'explains suspended protection on an encrypted volume' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-BitLockerVolume -MockWith {
                [pscustomobject]@{ ProtectionStatus = 'Off'; VolumeStatus = 'FullyEncrypted'; EncryptionPercentage = 100 }
            }
            (Get-EndpointHealth).Issues | Should -Match 'suspended'
        }

        It 'falls back to Win32_EncryptableVolume when Get-BitLockerVolume fails' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-BitLockerVolume -MockWith { throw 'The term Get-BitLockerVolume is not recognized.' }
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_EncryptableVolume' } -MockWith {
                [pscustomobject]@{ DriveLetter = 'C:'; ProtectionStatus = 1 }
            }
            $result = Get-EndpointHealth
            $result.BitLockerProtection | Should -Be 'On'
            $result.Status | Should -Be 'OK'
        }

        It 'reports Incomplete, not a failure, when BitLocker cannot be read without elevation' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-BitLockerVolume -MockWith { throw 'Access denied' }
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_EncryptableVolume' } -MockWith { throw 'Access denied' }
            $result = Get-EndpointHealth
            $result.BitLockerProtection | Should -Be 'Unknown'
            $result.Status | Should -Be 'Incomplete'
            $result.Notes | Should -Match 'run elevated'
        }
    }

    Context 'Disk space and disk health' {
        It 'flags free space below the threshold' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' } -MockWith {
                [pscustomobject]@{ DeviceID = 'C:'; Size = 500GB; FreeSpace = 25GB }
            }
            $result = Get-EndpointHealth
            $result.SystemDriveFreePercent | Should -Be 5
            $result.Issues | Should -Match 'free space is 5%'
        }

        It 'honors -MinimumFreePercent' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_LogicalDisk' } -MockWith {
                [pscustomobject]@{ DeviceID = 'C:'; Size = 500GB; FreeSpace = 25GB }
            }
            (Get-EndpointHealth -MinimumFreePercent 3).Status | Should -Be 'OK'
        }

        It 'reports the worst physical disk state' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith {
                [pscustomobject]@{ FriendlyName = 'Disk A'; MediaType = 'SSD'; HealthStatus = 'Healthy' }
                [pscustomobject]@{ FriendlyName = 'Disk B'; MediaType = 'HDD'; HealthStatus = 'Warning' }
            }
            $result = Get-EndpointHealth
            $result.DiskHealth | Should -Be 'Warning'
            $result.PhysicalDisks.Count | Should -Be 2
            $result.Issues | Should -Match 'Physical disk health is Warning'
        }

        It 'maps numeric HealthStatus values' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith {
                [pscustomobject]@{ FriendlyName = 'Disk A'; MediaType = 'HDD'; HealthStatus = 2 }
            }
            (Get-EndpointHealth).DiskHealth | Should -Be 'Unhealthy'
        }

        It 'falls back to Win32_DiskDrive SMART status' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith { throw 'Storage module unavailable' }
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_DiskDrive' } -MockWith {
                [pscustomobject]@{ Model = 'Legacy HDD'; Status = 'Pred Fail' }
            }
            $result = Get-EndpointHealth
            $result.DiskHealth | Should -Be 'Unhealthy'
            $result.PhysicalDisks | Should -Be 'Legacy HDD: Unhealthy'
        }

        It 'maps Win32_DiskDrive status <Status> to <Expected>' -ForEach @(
            @{ Status = 'Error'; Expected = 'Unhealthy' }
            @{ Status = 'NonRecover'; Expected = 'Unhealthy' }
            @{ Status = 'Degraded'; Expected = 'Warning' }
            @{ Status = 'OK'; Expected = 'Healthy' }
        ) {
            Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith { throw 'Storage module unavailable' }
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_DiskDrive' } -MockWith {
                [pscustomobject]@{ Model = 'Legacy HDD'; Status = $Status }
            }
            (Get-EndpointHealth).DiskHealth | Should -Be $Expected
        }

        It 'reports Incomplete when disk health is unknown' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith {
                [pscustomobject]@{ FriendlyName = 'Virtual Disk'; MediaType = 'Unspecified'; HealthStatus = 5 }
            }
            $result = Get-EndpointHealth
            $result.DiskHealth | Should -Be 'Unknown'
            $result.Status | Should -Be 'Incomplete'
            $result.Notes | Should -Match 'Disk health unknown'
        }

        It 'notes when no physical disks are reported' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-PhysicalDisk -MockWith { }
            $result = Get-EndpointHealth
            $result.DiskHealth | Should -Be 'Unknown'
            $result.Notes | Should -Match 'no physical disks'
        }
    }

    Context 'Updates, reboots and uptime' {
        It 'flags a stale most recent update' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_QuickFixEngineering' } -MockWith {
                [pscustomobject]@{ HotFixID = 'KB0000009'; InstalledOn = (Get-Date).AddDays(-60) }
            }
            $result = Get-EndpointHealth
            $result.Status | Should -Be 'Attention'
            $result.Issues | Should -Match 'installed 60 days ago'
        }

        It 'notes when no update date can be read' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_QuickFixEngineering' } -MockWith { }
            $result = Get-EndpointHealth
            $result.LastUpdateInstalled | Should -BeNullOrEmpty
            $result.Status | Should -Be 'Incomplete'
        }

        It 'detects a pending reboot from Component Based Servicing' {
            Mock -ModuleName WinAdminToolkit -CommandName Test-Path -ParameterFilter { "$Path" -like '*Component Based Servicing\RebootPending' } -MockWith { $true }
            $result = Get-EndpointHealth
            $result.PendingReboot | Should -BeTrue
            $result.PendingRebootReasons | Should -Be 'Component Based Servicing'
            $result.Status | Should -Be 'Attention'
        }

        It 'detects a pending reboot from <Key>' -ForEach @(
            @{ Key = 'Component Based Servicing\RebootInProgress'; Reason = 'Component Based Servicing reboot in progress' }
            @{ Key = 'Component Based Servicing\PackagesPending'; Reason = 'Component Based Servicing packages pending' }
            @{ Key = 'WindowsUpdate\Auto Update\RebootRequired'; Reason = 'Windows Update' }
            @{ Key = 'Services\Netlogon\JoinDomain'; Reason = 'Domain join' }
            @{ Key = 'Services\Netlogon\AvoidSpnSet'; Reason = 'Domain join (SPN update)' }
        ) {
            $pattern = '*\' + $Key
            Mock -ModuleName WinAdminToolkit -CommandName Test-Path -ParameterFilter { "$Path" -like $pattern } -MockWith { $true }
            $result = Get-EndpointHealth
            $result.PendingRebootReasons | Should -Be $Reason
            $result.Status | Should -Be 'Attention'
        }

        It 'detects a pending computer rename' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*\ComputerName\ComputerName' } -MockWith {
                [pscustomobject]@{ ComputerName = 'WKS-01-NEW' }
            }
            $result = Get-EndpointHealth
            $result.PendingReboot | Should -BeTrue
            $result.PendingRebootReasons | Should -Be 'Computer rename to WKS-01-NEW'
        }

        It 'reports pending file renames for information only by default' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*Session Manager' } -MockWith {
                [pscustomobject]@{ PendingFileRenameOperations = @('*1\??\C:\Program Files\App\Temp\old.exe', '') }
            }
            $result = Get-EndpointHealth
            $result.PendingFileRename | Should -BeTrue
            $result.PendingReboot | Should -BeFalse
            $result.PendingRebootReasons | Should -BeNullOrEmpty
            $result.Status | Should -Be 'OK'
        }

        It 'counts pending file renames with -IncludePendingFileRename' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*Session Manager' } -MockWith {
                [pscustomobject]@{ PendingFileRenameOperations = @('\??\C:\temp\file.tmp', '') }
            }
            $result = Get-EndpointHealth -IncludePendingFileRename
            $result.PendingReboot | Should -BeTrue
            $result.PendingRebootReasons | Should -Be 'Pending file rename operations'
            $result.Status | Should -Be 'Attention'
        }

        It 'flags uptime above -MaximumUptimeDays' {
            $result = Get-EndpointHealth -MaximumUptimeDays 2
            $result.Issues | Should -Match '^Uptime is 3'
        }
    }

    Context 'Remote computers' {
        It 'queries remote computers through Invoke-Command with a self-contained script block' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { New-RemoteHealthData -ComputerName 'WKS-02' }

            $result = Get-EndpointHealth -ComputerName 'WKS-02'

            $result.ComputerName | Should -Be 'WKS-02'
            $result.Status | Should -Be 'OK'
            $result.OSName | Should -Be 'Microsoft Windows 11 Enterprise'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly -ParameterFilter {
                $ComputerName -contains 'WKS-02' -and $ScriptBlock.ToString() -match 'function Get-EndpointHealthData'
            }
        }

        It 'returns Unreachable for computers that send nothing back' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { New-RemoteHealthData -ComputerName 'WKS-02' }

            $results = @(Get-EndpointHealth -ComputerName 'WKS-02', 'WKS-03')

            $results.Count | Should -Be 2
            ($results | Where-Object ComputerName -EQ 'WKS-02').Status | Should -Be 'OK'
            $offline = $results | Where-Object ComputerName -EQ 'WKS-03'
            $offline.Status | Should -Be 'Unreachable'
            $offline.Notes | Should -Not -BeNullOrEmpty
        }

        It 'runs the local computer directly and fans remote computers out in one call' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
                New-RemoteHealthData -ComputerName 'WKS-02'
                New-RemoteHealthData -ComputerName 'WKS-04'
            }

            $results = @('localhost', 'WKS-02', 'WKS-04' | Get-EndpointHealth)

            $results.ComputerName | Should -Be @($env:COMPUTERNAME, 'WKS-02', 'WKS-04')
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly -ParameterFilter {
                ($ComputerName -join ',') -eq 'WKS-02,WKS-04'
            }
        }

        It 'passes -Credential to Invoke-Command' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { New-RemoteHealthData -ComputerName 'WKS-02' }
            $credential = [pscredential]::new('CONTOSO\auditor', [System.Security.SecureString]::new())

            $null = Get-EndpointHealth -ComputerName 'WKS-02' -Credential $credential

            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly -ParameterFilter {
                $Credential.UserName -eq 'CONTOSO\auditor'
            }
        }
    }
}
