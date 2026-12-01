[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingComputerNameHardcoded', '', Justification = 'Tests use fictional computer names as fixtures; nothing is contacted.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test factory functions only build in-memory objects.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Initialize-PlatformStub
    Import-ToolkitForTest
}

AfterAll {
    Remove-ToolkitTestState
}

Describe 'Set-RdpHardening' {
    BeforeEach {
        # Simulated computer. The Set-ItemProperty and firewall mocks change it the way the real
        # registry writes would, so the re-check after a change sees the new state.
        $script:State = @{
            Risk              = 'High'
            RdpEnabled        = $true
            NlaRequired       = $false
            FirewallAllowsRdp = $true
            PolicySettings    = @()
            RdpSession        = $false
        }

        Mock -ModuleName WinAdminToolkit -CommandName Test-RdpExposure -MockWith {
            [pscustomobject]@{
                ComputerName      = if ($ComputerName -contains 'localhost' -or $ComputerName -contains '.') { $env:COMPUTERNAME } else { $ComputerName[0] }
                Risk              = $script:State.Risk
                RdpEnabled        = $script:State.RdpEnabled
                NlaRequired       = $script:State.NlaRequired
                FirewallAllowsRdp = $script:State.FirewallAllowsRdp
                PolicyManaged     = @($script:State.PolicySettings).Count -gt 0
                PolicySettings    = $script:State.PolicySettings
                Notes             = @('test note')
            }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -MockWith {
            if ($Name -eq 'UserAuthentication') { $script:State.NlaRequired = $true }
            if ($Name -eq 'fDenyTSConnections') { $script:State.RdpEnabled = $false }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-NetFirewallRule -MockWith {
            [pscustomobject]@{ DisplayName = 'Remote Desktop - User Mode (TCP-In)'; Direction = 'Inbound'; Enabled = 'True' }
            [pscustomobject]@{ DisplayName = 'Remote Desktop - User Mode (UDP-In)'; Direction = 'Inbound'; Enabled = 'True' }
            [pscustomobject]@{ DisplayName = 'Remote Desktop - Shadow (TCP-In)'; Direction = 'Inbound'; Enabled = 'False' }
        }
        Mock -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -MockWith { $script:State.FirewallAllowsRdp = $false }
        Mock -ModuleName WinAdminToolkit -CommandName Test-RemoteDesktopSession -MockWith { $script:State.RdpSession }
        Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { throw "Unexpected DNS lookup for $Name." }
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { throw 'Invoke-Command must not run for local targets.' }
    }

    It 'declares SupportsShouldProcess with ConfirmImpact High' {
        $command = Get-Command -Name Set-RdpHardening
        $attribute = $command.ScriptBlock.Attributes | Where-Object { $_ -is [System.Management.Automation.CmdletBindingAttribute] }
        $attribute.SupportsShouldProcess | Should -BeTrue
        $attribute.ConfirmImpact | Should -Be 'High'
    }

    It 'requires at least one change switch' {
        { Set-RdpHardening -Confirm:$false } | Should -Throw '*-RequireNla, -DisableRdp*'
    }

    It 'changes nothing with -WhatIf' {
        $output = Set-RdpHardening -RequireNla -DisableRdp -WhatIf

        $output | Should -BeNullOrEmpty
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Test-RdpExposure -Times 1 -Exactly
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -Times 0 -Exactly
    }

    It 'requires NLA and confirms the effective setting afterwards' {
        $result = Set-RdpHardening -RequireNla -Confirm:$false

        $result.Change | Should -Be 'RequireNla'
        $result.Result | Should -Be 'Applied'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $Path -like '*\WinStations\RDP-Tcp' -and $Name -eq 'UserAuthentication' -and $Value -eq 1
        }
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Test-RdpExposure -Times 2 -Exactly
    }

    It 'leaves compliant computers untouched' {
        $script:State.NlaRequired = $true
        $result = Set-RdpHardening -RequireNla -Confirm:$false

        $result.Result | Should -Be 'AlreadyCompliant'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
    }

    It 'disables RDP and its enabled inbound firewall rules' {
        $result = Set-RdpHardening -DisableRdp -Confirm:$false

        $result.Result | Should -Be 'Applied'
        $result.Message | Should -Match '2 built-in firewall rule'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 1 -Exactly -ParameterFilter {
            $Name -eq 'fDenyTSConnections' -and $Value -eq 1
        }
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Get-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            $Group -contains '@FirewallAPI.dll,-28752' -and $Group -contains '@FirewallAPI.dll,-28782'
        }
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -Times 1 -Exactly -ParameterFilter {
            @($InputObject).Count -eq 2
        }
    }

    It 'still disables the firewall rules when RDP is already off' {
        $script:State.RdpEnabled = $false
        $result = Set-RdpHardening -DisableRdp -Confirm:$false
        $result.Result | Should -Be 'Applied'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -Times 1 -Exactly
    }

    Context 'Group Policy' {
        It 'reports PolicyManaged and writes nothing when policy turns NLA off' {
            $script:State.PolicySettings = @('UserAuthentication')

            $result = Set-RdpHardening -RequireNla -Confirm:$false

            $result.Result | Should -Be 'PolicyManaged'
            $result.Message | Should -Match 'takes precedence'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
        }

        It 'reports PolicyManaged and writes nothing when policy allows RDP' {
            $script:State.PolicySettings = @('fDenyTSConnections')

            $result = Set-RdpHardening -DisableRdp -Confirm:$false

            $result.Result | Should -Be 'PolicyManaged'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -Times 0 -Exactly
        }

        It 'reports PolicyManaged under -WhatIf too' {
            $script:State.PolicySettings = @('UserAuthentication')
            (Set-RdpHardening -RequireNla -WhatIf).Result | Should -Be 'PolicyManaged'
        }

        It 'still applies a change whose own setting is not policy-managed' {
            $script:State.PolicySettings = @('SecurityLayer')
            (Set-RdpHardening -RequireNla -Confirm:$false).Result | Should -Be 'Applied'
        }

        It 'reports NotEffective when the written value does not take effect' {
            Mock -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -MockWith {
                $script:State.PolicySettings = @('UserAuthentication')
            }

            $result = Set-RdpHardening -RequireNla -Confirm:$false

            $result.Result | Should -Be 'NotEffective'
            $result.Message | Should -Match 'Group Policy sets this value'
        }
    }

    Context 'Partial and unverified changes' {
        It 'reports PartiallyApplied, not a failure, when the firewall step fails after RDP is off' {
            Mock -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -MockWith {
                throw "No MSFT_NetFirewallRule objects found with property 'RuleGroup' equal to '@FirewallAPI.dll,-28752'."
            }

            # -ErrorAction Stop turns any Write-Error from Set-RdpHardening into a test failure.
            $result = Set-RdpHardening -DisableRdp -Confirm:$false -ErrorAction Stop

            $result.Result | Should -Be 'PartiallyApplied'
            $result.Message | Should -Match '^RDP is disabled\. Disabling the Remote Desktop firewall rules failed: No MSFT_NetFirewallRule'
        }

        It 'reports PartiallyApplied when a rule still allows RDP afterwards' {
            Mock -ModuleName WinAdminToolkit -CommandName Disable-NetFirewallRule -MockWith { }
            $result = Set-RdpHardening -DisableRdp -Confirm:$false
            $result.Result | Should -Be 'PartiallyApplied'
            $result.Message | Should -Match 'still allows the RDP port'
        }

        It 'reports Unverified when the state cannot be read back' {
            Mock -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -MockWith {
                $script:State.Risk = 'Unreachable'
                $script:State.NlaRequired = $null
            }
            $result = Set-RdpHardening -RequireNla -Confirm:$false
            $result.Result | Should -Be 'Unverified'
        }

        It 'reports a change that failed outright on the error stream' {
            Mock -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -MockWith { throw 'Requested registry access is not allowed.' }

            $output = Set-RdpHardening -RequireNla -Confirm:$false -ErrorVariable failures -ErrorAction SilentlyContinue

            $output | Should -BeNullOrEmpty
            $failures | Should -Match 'registry access is not allowed'
        }
    }

    Context 'Lockout guard' {
        BeforeEach {
            $script:State.RdpSession = $true
        }

        It 'refuses to disable RDP on <_> from inside an RDP session' -ForEach @('localhost', '.', '127.0.0.1', '::1', '[::1]', 'localhost.') {
            $output = Set-RdpHardening -ComputerName $_ -DisableRdp -Confirm:$false -ErrorVariable failures -ErrorAction SilentlyContinue

            $output | Should -BeNullOrEmpty
            $failures | Should -Match 'Refusing to disable RDP'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 0 -Exactly
        }

        It 'refuses for this host name under another DNS suffix, even if DNS points elsewhere' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { [System.Net.IPAddress]::Parse('192.0.2.10') }
            $target = "$env:COMPUTERNAME.invalid"

            $output = Set-RdpHardening -ComputerName $target -DisableRdp -Confirm:$false -ErrorVariable failures -ErrorAction SilentlyContinue

            $output | Should -BeNullOrEmpty
            $failures | Should -Match 'Refusing to disable RDP'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
        }

        It 'refuses when a DNS alias resolves to this computer' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { [System.Net.IPAddress]::Loopback }

            $output = Set-RdpHardening -ComputerName 'files-alias' -DisableRdp -Confirm:$false -ErrorVariable failures -ErrorAction SilentlyContinue

            $output | Should -BeNullOrEmpty
            $failures | Should -Match 'Refusing to disable RDP on files-alias'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 0 -Exactly
        }

        It 'refuses when the target cannot be ruled out as this computer' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { throw 'No such host is known.' }

            $null = Set-RdpHardening -ComputerName 'WKS-77' -DisableRdp -Confirm:$false -ErrorVariable failures -ErrorAction SilentlyContinue

            ($failures -join ' ') | Should -Match 'could not be ruled out'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 0 -Exactly
        }

        It 'allows a remote target that resolves elsewhere' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { [System.Net.IPAddress]::Parse('192.0.2.10') }
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
                $script:State.RdpEnabled = $false
                $script:State.FirewallAllowsRdp = $false
                [pscustomobject]@{ PSComputerName = 'WKS-02'; Change = 'DisableRdp'; FirewallRulesDisabled = 2; FirewallError = $null }
            }

            $result = Set-RdpHardening -ComputerName 'WKS-02' -DisableRdp -Confirm:$false

            $result.Result | Should -Be 'Applied'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly
        }

        It 'warns instead of failing under -WhatIf' {
            $output = Set-RdpHardening -DisableRdp -WhatIf -WarningVariable warnings -WarningAction SilentlyContinue -ErrorVariable failures -ErrorAction SilentlyContinue

            $output | Should -BeNullOrEmpty
            $warnings | Should -Match 'Refusing to disable RDP'
            $failures | Should -BeNullOrEmpty
        }

        It 'allows it with -IgnoreActiveRdpSession' {
            $result = Set-RdpHardening -DisableRdp -IgnoreActiveRdpSession -Confirm:$false
            $result.Result | Should -Be 'Applied'
        }

        It 'does not guard -RequireNla' {
            (Set-RdpHardening -RequireNla -Confirm:$false).Result | Should -Be 'Applied'
        }
    }

    It 'skips computers whose state cannot be read' {
        $script:State.Risk = 'Unreachable'

        $output = Set-RdpHardening -ComputerName 'WKS-09' -RequireNla -Confirm:$false -ErrorVariable failures -ErrorAction SilentlyContinue

        $output | Should -BeNullOrEmpty
        $failures | Should -Match 'Skipping WKS-09'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 0 -Exactly
    }

    It 'applies changes to remote computers through Invoke-Command' {
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
            $script:State.NlaRequired = $true
            [pscustomobject]@{ PSComputerName = 'WKS-02'; Change = 'RequireNla'; FirewallRulesDisabled = 0; FirewallError = $null }
        }

        $result = Set-RdpHardening -ComputerName 'WKS-02' -RequireNla -Confirm:$false

        $result.ComputerName | Should -Be 'WKS-02'
        $result.Result | Should -Be 'Applied'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Set-ItemProperty -Times 0 -Exactly
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly -ParameterFilter {
            $ScriptBlock.ToString() -match 'function Invoke-RdpHardeningChange' -and $ArgumentList[0].Change -eq 'RequireNla'
        }
    }

    It 'accepts Test-RdpExposure output from the pipeline' {
        $script:State.NlaRequired = $true
        $results = @(
            [pscustomobject]@{ ComputerName = 'localhost' }
            [pscustomobject]@{ ComputerName = '.' }
        ) | Set-RdpHardening -RequireNla -Confirm:$false

        $results.Count | Should -Be 2
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Test-RdpExposure -Times 2 -Exactly
    }
}

Describe 'Test-RemoteDesktopSession' {
    It 'treats an RDP-Tcp SESSIONNAME as a Remote Desktop session' {
        $original = $env:SESSIONNAME
        try {
            $env:SESSIONNAME = 'RDP-Tcp#4'
            InModuleScope -ModuleName WinAdminToolkit { Test-RemoteDesktopSession } | Should -BeTrue
        }
        finally {
            $env:SESSIONNAME = $original
        }
    }
}
