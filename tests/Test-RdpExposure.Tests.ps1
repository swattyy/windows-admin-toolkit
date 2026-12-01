[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingComputerNameHardcoded', '', Justification = 'Tests use fictional computer names as fixtures; nothing is contacted.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test factory functions only build in-memory objects.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Initialize-PlatformStub
    Import-ToolkitForTest

    function New-RdpRule {
        param(
            [string]$Name = 'Remote Desktop - User Mode (TCP-In)',
            [bool]$Enabled = $true,
            [string]$RemoteAddress = 'Any',
            [string]$LocalPort = '3389',
            [string]$Group = '@FirewallAPI.dll,-28752'
        )
        [pscustomobject]@{
            DisplayName           = $Name
            Group                 = $Group
            Enabled               = if ($Enabled) { 'True' } else { 'False' }
            Direction             = 'Inbound'
            Action                = 'Allow'
            Profile               = 'Domain, Private'
            PolicyStoreSourceType = 'Local'
            TestRemoteAddress     = $RemoteAddress
            TestLocalPort         = $LocalPort
        }
    }

    function New-FirewallProfile {
        param([string]$Name, [string]$Enabled = 'True', [string]$DefaultInboundAction = 'Block')
        [pscustomobject]@{ Name = $Name; Enabled = $Enabled; DefaultInboundAction = $DefaultInboundAction }
    }
}

AfterAll {
    Remove-ToolkitTestState
}

Describe 'Test-RdpExposure' {
    BeforeEach {
        # Mutable state read by the mocks; each test adjusts only what it needs.
        $script:Rdp = @{
            Deny        = 1
            Nla         = 1
            Layer       = 2
            Port        = 3389
            PolicyDeny  = $null
            PolicyNla   = $null
            PolicyLayer = $null
            Listening   = $false
            Rules       = @(New-RdpRule -Enabled $false)
            Profiles    = @(
                New-FirewallProfile -Name 'Domain'
                New-FirewallProfile -Name 'Private'
                New-FirewallProfile -Name 'Public'
            )
        }

        Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*\Control\Terminal Server' } -MockWith {
            if ($null -ne $script:Rdp.Deny) { [pscustomobject]@{ fDenyTSConnections = $script:Rdp.Deny } }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*\WinStations\RDP-Tcp' } -MockWith {
            [pscustomobject]@{ UserAuthentication = $script:Rdp.Nla; SecurityLayer = $script:Rdp.Layer; PortNumber = $script:Rdp.Port }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-ItemProperty -ParameterFilter { "$Path" -like '*\Policies\Microsoft\Windows NT\Terminal Services' } -MockWith {
            if ($null -ne $script:Rdp.PolicyDeny -or $null -ne $script:Rdp.PolicyNla -or $null -ne $script:Rdp.PolicyLayer) {
                [pscustomobject]@{
                    fDenyTSConnections = $script:Rdp.PolicyDeny
                    UserAuthentication = $script:Rdp.PolicyNla
                    SecurityLayer      = $script:Rdp.PolicyLayer
                }
            }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-Service -ParameterFilter { $Name -eq 'TermService' } -MockWith {
            [pscustomobject]@{ Name = 'TermService'; Status = 'Running' }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetTCPConnection -MockWith {
            if ($script:Rdp.Listening) { [pscustomobject]@{ LocalPort = $LocalPort; State = 'Listen' } }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetFirewallRule -MockWith { $script:Rdp.Rules }
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetFirewallAddressFilter -MockWith {
            [pscustomobject]@{ RemoteAddress = $AssociatedNetFirewallRule.TestRemoteAddress }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetFirewallPortFilter -MockWith {
            [pscustomobject]@{ Protocol = 'TCP'; LocalPort = $AssociatedNetFirewallRule.TestLocalPort }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetFirewallProfile -MockWith { $script:Rdp.Profiles }
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { throw 'Invoke-Command must not run for local targets.' }
    }

    It 'rates a computer with RDP disabled as None' {
        $result = Test-RdpExposure

        $result.PSObject.TypeNames | Should -Contain 'WinAdminToolkit.RdpExposure'
        $result.ComputerName | Should -Be $env:COMPUTERNAME
        $result.Risk | Should -Be 'None'
        $result.RdpEnabled | Should -BeFalse
        $result.FirewallEnforced | Should -BeTrue
        $result.Findings | Should -BeNullOrEmpty
    }

    It 'reads firewall rules and profiles from the effective (ActiveStore) policy' {
        $null = Test-RdpExposure
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Get-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $PolicyStore -eq 'ActiveStore' -and $Group -contains '@FirewallAPI.dll,-28752' -and $Group -contains '@FirewallAPI.dll,-28782'
        }
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Get-NetFirewallProfile -Times 1 -Exactly -ParameterFilter { $PolicyStore -eq 'ActiveStore' }
    }

    It 'rates Low when RDP is disabled but the port is still listening' {
        $script:Rdp.Listening = $true
        $result = Test-RdpExposure
        $result.Risk | Should -Be 'Low'
        $result.Findings -join ' ' | Should -Match 'is listening'
    }

    It 'rates Medium when RDP with NLA is allowed from any address' {
        $script:Rdp.Deny = 0
        $script:Rdp.Listening = $true
        $script:Rdp.Rules = @(New-RdpRule -RemoteAddress 'Any')

        $result = Test-RdpExposure

        $result.Risk | Should -Be 'Medium'
        $result.RdpEnabled | Should -BeTrue
        $result.NlaRequired | Should -BeTrue
        $result.SecurityLayer | Should -Be 'TLS'
        $result.FirewallAllowsRdp | Should -BeTrue
        $result.FirewallRemoteAddress | Should -Be 'Any'
        $result.Listening | Should -BeTrue
        $result.Findings | Should -Contain 'Firewall allows RDP from any remote address.'
    }

    It 'rates Low when the firewall scopes RDP to specific addresses' {
        $script:Rdp.Deny = 0
        $script:Rdp.Rules = @(
            New-RdpRule -RemoteAddress 'LocalSubnet'
            New-RdpRule -Name 'Remote Desktop - User Mode (UDP-In)' -RemoteAddress 'LocalSubnet'
        )

        $result = Test-RdpExposure

        $result.Risk | Should -Be 'Low'
        $result.FirewallRemoteAddress | Should -Be 'LocalSubnet'
        $result.Findings -join ' ' | Should -Match 'only from: LocalSubnet'
    }

    It 'rates Low when RDP is enabled but its firewall rules are disabled' {
        $script:Rdp.Deny = 0
        $result = Test-RdpExposure
        $result.Risk | Should -Be 'Low'
        $result.FirewallAllowsRdp | Should -BeFalse
        $result.Findings | Should -Contain 'Remote Desktop firewall rules are disabled.'
    }

    It 'rates Medium when a firewall profile is off, even with the RDP rules disabled' {
        $script:Rdp.Deny = 0
        $script:Rdp.Profiles = @(
            New-FirewallProfile -Name 'Domain'
            New-FirewallProfile -Name 'Private' -Enabled 'False'
            New-FirewallProfile -Name 'Public'
        )

        $result = Test-RdpExposure

        $result.Risk | Should -Be 'Medium'
        $result.FirewallEnforced | Should -BeFalse
        $result.Findings -join ' ' | Should -Match 'Windows Firewall is off for the Private profile'
    }

    It 'rates Medium when a profile allows inbound traffic by default' {
        $script:Rdp.Deny = 0
        $script:Rdp.Profiles = @(New-FirewallProfile -Name 'Public' -DefaultInboundAction 'Allow')

        $result = Test-RdpExposure

        $result.Risk | Should -Be 'Medium'
        $result.FirewallEnforced | Should -BeFalse
        $result.Findings -join ' ' | Should -Match 'allows all inbound traffic by default for the Public profile'
    }

    It 'does not count the program-scoped Shadow rule (LocalPort Any) as opening the listener' {
        $script:Rdp.Deny = 0
        $script:Rdp.Rules = @(
            New-RdpRule -Enabled $false
            New-RdpRule -Name 'Remote Desktop - Shadow (TCP-In)' -LocalPort 'Any'
        )
        $result = Test-RdpExposure
        $result.FirewallAllowsRdp | Should -BeFalse
        $result.Risk | Should -Be 'Low'
    }

    It 'counts enabled Remote Desktop (WebSocket) rules' {
        $script:Rdp.Deny = 0
        $script:Rdp.Rules = @(
            New-RdpRule -Enabled $false
            New-RdpRule -Name 'Remote Desktop - (TCP-WSS-In)' -LocalPort '3392' -Group '@FirewallAPI.dll,-28782'
        )
        $result = Test-RdpExposure
        $result.FirewallAllowsRdp | Should -BeTrue
        $result.Risk | Should -Be 'Medium'
    }

    It 'rates High when NLA is not required' {
        $script:Rdp.Deny = 0
        $script:Rdp.Nla = 0
        $result = Test-RdpExposure
        $result.Risk | Should -Be 'High'
        $result.NlaRequired | Should -BeFalse
        $result.Findings | Should -Contain 'Network Level Authentication is not required.'
    }

    It 'rates at least Medium for the legacy RDP security layer' {
        $script:Rdp.Deny = 0
        $script:Rdp.Layer = 0
        $result = Test-RdpExposure
        $result.Risk | Should -Be 'Medium'
        $result.SecurityLayer | Should -Be 'RDP'
    }

    It 'lets Group Policy override local NLA and lists the policy-managed settings' {
        $script:Rdp.Deny = 0
        $script:Rdp.Nla = 0
        $script:Rdp.PolicyNla = 1

        $result = Test-RdpExposure

        $result.NlaRequired | Should -BeTrue
        $result.PolicyManaged | Should -BeTrue
        $result.PolicySettings | Should -Be @('UserAuthentication')
        $result.Risk | Should -Be 'Low'
    }

    It 'treats a policy that denies connections as disabled' {
        $script:Rdp.Deny = 0
        $script:Rdp.PolicyDeny = 1
        $result = Test-RdpExposure
        $result.RdpEnabled | Should -BeFalse
        $result.PolicySettings | Should -Be @('fDenyTSConnections')
        $result.Risk | Should -Be 'None'
    }

    It 'reads the configured port and notes non-default values' {
        $script:Rdp.Deny = 0
        $script:Rdp.Port = 3390

        $result = Test-RdpExposure

        $result.Port | Should -Be 3390
        $result.Findings -join ' ' | Should -Match 'non-default port 3390'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Get-NetTCPConnection -ParameterFilter { $LocalPort -eq 3390 } -Times 1 -Exactly
    }

    It 'does not rate built-in 3389 rules against a custom port' {
        $script:Rdp.Deny = 0
        $script:Rdp.Port = 3390
        $script:Rdp.Rules = @(New-RdpRule -RemoteAddress 'Any')

        $result = Test-RdpExposure

        $result.FirewallAllowsRdp | Should -BeNullOrEmpty
        $result.Findings | Should -Not -Contain 'Firewall allows RDP from any remote address.'
        $result.Notes -join ' ' | Should -Match 'custom rules for port 3390 are not evaluated'
    }

    It 'evaluates a built-in rule that was moved to the custom port' {
        $script:Rdp.Deny = 0
        $script:Rdp.Port = 3390
        $script:Rdp.Rules = @(New-RdpRule -RemoteAddress 'Any' -LocalPort '3390')

        $result = Test-RdpExposure

        $result.FirewallAllowsRdp | Should -BeTrue
        $result.Risk | Should -Be 'Medium'
    }

    It 'returns Unknown when the RDP setting cannot be read' {
        $script:Rdp.Deny = $null
        $result = Test-RdpExposure
        $result.Risk | Should -Be 'Unknown'
        $result.RdpEnabled | Should -BeNullOrEmpty
    }

    It 'notes when the built-in firewall rules are missing' {
        $script:Rdp.Deny = 0
        $script:Rdp.Rules = @()
        $result = Test-RdpExposure
        $result.FirewallAllowsRdp | Should -BeNullOrEmpty
        $result.Notes -join ' ' | Should -Match 'firewall rules were not found'
    }

    It 'notes when the firewall profiles cannot be read' {
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetFirewallProfile -MockWith { throw 'Access denied' }
        $result = Test-RdpExposure
        $result.FirewallEnforced | Should -BeNullOrEmpty
        $result.Notes -join ' ' | Should -Match 'Firewall profile check unavailable'
    }

    Context 'Remote computers' {
        It 'maps remote results and reports unreachable computers' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
                [pscustomobject]@{
                    PSComputerName           = 'WKS-02'
                    DenyTSConnections        = 0
                    UserAuthentication       = 0
                    SecurityLayer            = 1
                    PolicyDenyTSConnections  = $null
                    PolicyUserAuthentication = $null
                    PolicySecurityLayer      = $null
                    Port                     = 3389
                    Listening                = $true
                    ServiceStatus            = 'Running'
                    FirewallRules            = @([pscustomobject]@{ Name = 'RDP'; Enabled = $true; Action = 'Allow'; Profile = 'Any'; RemoteAddress = 'Any' })
                    FirewallProfiles         = @()
                    Notes                    = @()
                }
            }

            $results = @(Test-RdpExposure -ComputerName 'WKS-02', 'WKS-03')

            ($results | Where-Object ComputerName -EQ 'WKS-02').Risk | Should -Be 'High'
            ($results | Where-Object ComputerName -EQ 'WKS-03').Risk | Should -Be 'Unreachable'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly -ParameterFilter {
                $ScriptBlock.ToString() -match 'function Get-RdpConfigurationData'
            }
        }
    }
}
