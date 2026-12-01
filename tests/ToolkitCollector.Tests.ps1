[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingComputerNameHardcoded', '', Justification = 'Tests use fictional computer names as fixtures; nothing is contacted.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test factory functions only build in-memory objects.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-ToolkitForTest
}

AfterAll {
    Remove-ToolkitTestState
}

Describe 'Test-IsLocalComputer' {
    BeforeEach {
        # A fictional computer: WKS-01 in example.test with one IPv4 and one link-local IPv6 address.
        Mock -ModuleName WinAdminToolkit -CommandName Get-LocalComputerName -MockWith { 'localhost', 'WKS-01', 'wks-01.example.test' }
        Mock -ModuleName WinAdminToolkit -CommandName Get-LocalIPAddress -MockWith {
            [System.Net.IPAddress]::Parse('192.0.2.15')
            [System.Net.IPAddress]::Parse('fe80::15')
        }
        Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { throw 'DNS must not be used without -Resolve.' }
    }

    It 'recognizes <_> as the local computer' -ForEach @(
        '.', 'localhost', 'LOCALHOST.', 'WKS-01', 'wks-01', 'wks-01.example.test', 'WKS-01.example.test.',
        '127.0.0.1', '127.10.20.30', '::1', '[::1]', '::ffff:127.0.0.1', '0.0.0.0', '192.0.2.15', 'fe80::15'
    ) {
        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Name = $_ } { Test-IsLocalComputer -ComputerName $Name } | Should -BeTrue
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -Times 0 -Exactly
    }

    # A different domain with the same host name is a different computer: the collectors must
    # run remotely there instead of returning this computer's data under that name.
    It 'treats <_> as remote' -ForEach @(
        'WKS-02', 'WKS-010', 'example.test', 'WKS-01.other.test', 'wks-01.example.test.other', 'localhost.other.test',
        '192.0.2.16', '198.51.100.7', 'fe80::16'
    ) {
        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Name = $_ } { Test-IsLocalComputer -ComputerName $Name } | Should -BeFalse
    }

    Context '-Conservative' {
        It 'treats <_>, a local name with another DNS suffix, as local without a DNS lookup' -ForEach @(
            'WKS-01.other.test', 'wks-01.example.test.other', 'localhost.localdomain'
        ) {
            InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Name = $_ } { Test-IsLocalComputer -ComputerName $Name -Conservative } | Should -BeTrue
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -Times 0 -Exactly
        }

        It 'recognizes a DNS alias that resolves to a local address' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { [System.Net.IPAddress]::Parse('192.0.2.15') }
            InModuleScope -ModuleName WinAdminToolkit { Test-IsLocalComputer -ComputerName 'files.example.test' -Conservative } | Should -BeTrue
        }

        It 'recognizes a name that resolves to loopback' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { [System.Net.IPAddress]::Loopback }
            InModuleScope -ModuleName WinAdminToolkit { Test-IsLocalComputer -ComputerName 'alias' -Conservative } | Should -BeTrue
        }

        It 'treats a name that resolves only to other addresses as remote' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { [System.Net.IPAddress]::Parse('198.51.100.7') }
            InModuleScope -ModuleName WinAdminToolkit { Test-IsLocalComputer -ComputerName 'WKS-02' -Conservative } | Should -BeFalse
        }

        It 'errs on the side of local when the name cannot be resolved' {
            Mock -ModuleName WinAdminToolkit -CommandName Resolve-HostAddress -MockWith { throw 'No such host is known.' }
            InModuleScope -ModuleName WinAdminToolkit { Test-IsLocalComputer -ComputerName 'WKS-77' -Conservative } | Should -BeTrue
        }
    }
}

Describe 'Local identity helpers' {
    It 'lists localhost and the NetBIOS name' {
        $names = InModuleScope -ModuleName WinAdminToolkit { @(Get-LocalComputerName) }
        $names | Should -Contain 'localhost'
        $names | Should -Contain $env:COMPUTERNAME
    }

    It 'lists IP addresses of local interfaces' {
        $addresses = InModuleScope -ModuleName WinAdminToolkit { @(Get-LocalIPAddress) }
        @($addresses | Where-Object { $_ -is [System.Net.IPAddress] }).Count | Should -BeGreaterThan 0
    }

    It 'resolves localhost to a loopback address' {
        $addresses = InModuleScope -ModuleName WinAdminToolkit { @(Resolve-HostAddress -Name 'localhost') }
        @($addresses | Where-Object { [System.Net.IPAddress]::IsLoopback($_) }).Count | Should -BeGreaterThan 0
    }
}

Describe 'Get-CollectorErrorMessage' {
    BeforeAll {
        function New-ErrorFixture {
            param([string]$Message, $TargetObject = $null, [string]$Origin)
            $fixture = [pscustomobject]@{
                Exception    = [System.Exception]::new($Message)
                TargetObject = $TargetObject
            }
            if ($Origin) {
                $fixture | Add-Member -NotePropertyName OriginInfo -NotePropertyValue ([pscustomobject]@{ PSComputerName = $Origin })
            }
            $fixture
        }
    }

    It 'prefers an exact TargetObject match over a name that appears in another message' {
        $records = @(
            New-ErrorFixture -Message 'Connecting to remote server wks-1.example.test failed: WinRM cannot complete the operation.' -TargetObject 'wks-1.example.test'
            New-ErrorFixture -Message 'Connecting to remote server WKS-1 failed: Access is denied.' -TargetObject 'WKS-1'
        )
        $requested = @('wks-1.example.test', 'WKS-1')

        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Records = $records; Requested = $requested } {
            Get-CollectorErrorMessage -ErrorRecord $Records -ComputerName 'WKS-1' -RequestedComputerName $Requested |
                Should -Match 'Access is denied'
            Get-CollectorErrorMessage -ErrorRecord $Records -ComputerName 'wks-1.example.test' -RequestedComputerName $Requested |
                Should -Match 'WinRM cannot complete'
        }
    }

    It 'maps an error raised inside the remote script block by OriginInfo' {
        $inner = [System.Management.Automation.ErrorRecord]::new(
            [System.UnauthorizedAccessException]::new('Requested registry access is not allowed.'), 'RegistryDenied',
            [System.Management.Automation.ErrorCategory]::PermissionDenied, $null)
        $origin = [System.Management.Automation.Remoting.OriginInfo]::new('WKS-2', [guid]::NewGuid())
        $record = [System.Management.Automation.Runspaces.RemotingErrorRecord]::new($inner, $origin)

        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Record = $record } {
            Get-CollectorErrorMessage -ErrorRecord @($Record) -ComputerName 'WKS-2' | Should -Be 'Requested registry access is not allowed.'
            Get-CollectorErrorMessage -ErrorRecord @($Record) -ComputerName 'WKS-20' | Should -BeNullOrEmpty
        }
    }

    It 'falls back to a whole-word match in the message' {
        $records = @(New-ErrorFixture -Message 'The WinRM client cannot process the request for WKS-1.')
        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Records = $records } {
            Get-CollectorErrorMessage -ErrorRecord $Records -ComputerName 'WKS-1' | Should -Match 'cannot process'
            Get-CollectorErrorMessage -ErrorRecord $Records -ComputerName 'WKS' | Should -BeNullOrEmpty
        }
    }

    It 'never gives one computer the error of a longer, similar name' -ForEach @('WKS-10', 'WKS-1.example.test', 'old-WKS-1') {
        $records = @(New-ErrorFixture -Message "Connecting to remote server $_ failed.")
        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Records = $records } {
            Get-CollectorErrorMessage -ErrorRecord $Records -ComputerName 'WKS-1' | Should -BeNullOrEmpty
        }
    }

    It 'skips records that belong to another requested computer' {
        $records = @(New-ErrorFixture -Message 'WKS-3 could not reach WKS-1.' -TargetObject 'WKS-3')
        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Records = $records } {
            Get-CollectorErrorMessage -ErrorRecord $Records -ComputerName 'WKS-1' -RequestedComputerName 'WKS-1', 'WKS-3' | Should -BeNullOrEmpty
        }
    }
}

Describe 'Invoke-ToolkitCollector' {
    It 'gives each unreachable computer its own error message' {
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
            # Non-terminating and silent, like Invoke-Command's per-computer connection errors
            # under -ErrorAction SilentlyContinue; they still reach the -ErrorVariable.
            Write-Error -Message 'Connecting to remote server wks-1.example.test failed: WinRM cannot complete the operation.' -TargetObject 'wks-1.example.test' -ErrorAction SilentlyContinue
            Write-Error -Message 'Connecting to remote server WKS-1 failed: Access is denied.' -TargetObject 'WKS-1' -ErrorAction SilentlyContinue
        }

        $results = InModuleScope -ModuleName WinAdminToolkit {
            @(Invoke-ToolkitCollector -ComputerName 'wks-1.example.test', 'WKS-1' -FunctionName 'Get-LocalComputerName')
        }

        $results.Count | Should -Be 2
        $results.Succeeded | Should -Not -Contain $true
        ($results | Where-Object ComputerName -EQ 'WKS-1').ErrorMessage | Should -Match 'Access is denied'
        ($results | Where-Object ComputerName -EQ 'wks-1.example.test').ErrorMessage | Should -Match 'WinRM cannot complete'
    }

    It 'runs loopback targets locally without remoting' {
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { throw 'Invoke-Command must not run for local targets.' }

        $result = InModuleScope -ModuleName WinAdminToolkit {
            Invoke-ToolkitCollector -ComputerName '127.0.0.1' -FunctionName 'Get-LocalComputerName'
        }

        $result.Succeeded | Should -BeTrue
        $result.ComputerName | Should -Be $env:COMPUTERNAME
    }

    It 'sends this host name under another DNS suffix through remoting' {
        # .invalid is a reserved top-level domain, so this can never be the FQDN of the test machine.
        $target = "$env:COMPUTERNAME.invalid"
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
            [pscustomobject]@{ PSComputerName = $ComputerName[0]; Source = 'remote' }
        }

        $result = InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Target = $target } {
            Invoke-ToolkitCollector -ComputerName $Target -FunctionName 'Get-LocalComputerName'
        }

        $result.ComputerName | Should -Be $target
        $result.Data.Source | Should -Be 'remote'
        Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly
    }
}
