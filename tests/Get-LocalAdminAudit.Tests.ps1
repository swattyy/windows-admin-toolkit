[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingComputerNameHardcoded', '', Justification = 'Tests use fictional computer names as fixtures; nothing is contacted.')]
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test factory functions only build in-memory objects.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Initialize-PlatformStub
    Import-ToolkitForTest

    function New-Member {
        param([string]$Name, [string]$Sid, [string]$ObjectClass = 'User', [string]$Source = 'Local')
        [pscustomobject]@{ Name = $Name; SID = $Sid; ObjectClass = $ObjectClass; PrincipalSource = $Source }
    }

    $script:NetOutput = @(
        'Alias name     administrators'
        'Comment        Administrators have complete and unrestricted access to the computer/domain'
        ''
        'Members'
        ''
        '-------------------------------------------------------------------------------'
        'Administrator'
        'CONTOSO\Domain Admins'
        'S-1-5-21-1111111111-2222222222-3333333333-1105'
        'The command completed successfully.'
        ''
    )
}

AfterAll {
    Remove-ToolkitTestState
}

Describe 'Get-LocalAdminAudit' {
    BeforeEach {
        Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMember -MockWith {
            New-Member -Name "$env:COMPUTERNAME\Administrator" -Sid 'S-1-5-21-1000-2000-3000-500'
            New-Member -Name 'CONTOSO\Domain Admins' -Sid 'S-1-5-21-4000-5000-6000-512' -ObjectClass 'Group' -Source 'ActiveDirectory'
            New-Member -Name "$env:COMPUTERNAME\helpdesk" -Sid 'S-1-5-21-1000-2000-3000-1001'
            New-Member -Name 'CONTOSO\jdoe' -Sid 'S-1-5-21-4000-5000-6000-1105' -Source 'ActiveDirectory'
        }
        Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMemberAdsi -MockWith { throw 'ADSI should not be needed.' }
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-NetLocalGroup -MockWith { throw 'net.exe should not be needed.' }
        Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith { throw 'Invoke-Command must not run for local targets.' }
    }

    Context 'Allowlist evaluation' {
        It 'allows the built-in Administrator and Domain Admins by default' {
            $results = @(Get-LocalAdminAudit)

            $results.Count | Should -Be 4
            $results[0].PSObject.TypeNames | Should -Contain 'WinAdminToolkit.LocalAdminMember'
            ($results | Where-Object Status -EQ 'Allowed').Member | Should -Be @("$env:COMPUTERNAME\Administrator", 'CONTOSO\Domain Admins')
            ($results | Where-Object Status -EQ 'Unexpected').Member | Should -Be @("$env:COMPUTERNAME\helpdesk", 'CONTOSO\jdoe')
            $results.Method | Select-Object -Unique | Should -Be 'Get-LocalGroupMember'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMember -Times 1 -Exactly -ParameterFilter { $SID -eq 'S-1-5-32-544' }
        }

        It 'expands .\ to the target computer name' {
            $result = Get-LocalAdminAudit -Allowlist '.\helpdesk' | Where-Object Member -EQ "$env:COMPUTERNAME\helpdesk"
            $result.Status | Should -Be 'Allowed'
        }

        It 'supports wildcards' {
            $result = Get-LocalAdminAudit -Allowlist 'CONTOSO\*' | Where-Object Member -EQ 'CONTOSO\jdoe'
            $result.Status | Should -Be 'Allowed'
        }

        It 'matches entries that start with S-1- against the SID' {
            $result = Get-LocalAdminAudit -Allowlist 'S-1-5-21-4000-5000-6000-1105' | Where-Object Member -EQ 'CONTOSO\jdoe'
            $result.Status | Should -Be 'Allowed'
        }

        It 'does not treat a bare account name as matching every authority' {
            $result = Get-LocalAdminAudit -Allowlist 'jdoe' | Where-Object Member -EQ 'CONTOSO\jdoe'
            $result.Status | Should -Be 'Unexpected'
        }

        It 'drops the default allowlist with -NoDefaultAllowlist' {
            $results = @(Get-LocalAdminAudit -NoDefaultAllowlist)
            @($results | Where-Object Status -EQ 'Allowed').Count | Should -Be 0
        }

        It 'returns only non-allowed members with -UnexpectedOnly' {
            $results = @(Get-LocalAdminAudit -UnexpectedOnly)
            $results.Count | Should -Be 2
            $results.Status | Select-Object -Unique | Should -Be 'Unexpected'
        }
    }

    Context 'Fallbacks for the Get-LocalGroupMember orphaned-SID failure' {
        BeforeEach {
            Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMember -MockWith {
                throw [System.InvalidOperationException]::new('Failed to compare two elements in the array.')
            }
        }

        It 'falls back to ADSI and flags the orphaned SID' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMemberAdsi -MockWith {
                New-Member -Name "$env:COMPUTERNAME\Administrator" -Sid 'S-1-5-21-1000-2000-3000-500'
                New-Member -Name 'S-1-5-21-7000-8000-9000-1234' -Sid 'S-1-5-21-7000-8000-9000-1234' -Source 'Unknown'
            }

            $results = @(Get-LocalAdminAudit)

            $results.Method | Select-Object -Unique | Should -Be 'ADSI'
            ($results | Where-Object Member -Like 'S-1-*').Status | Should -Be 'Orphaned'
            $results[0].Notes | Should -Match 'Failed to compare two elements'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMemberAdsi -Times 1 -Exactly -ParameterFilter { $GroupName }
        }

        It 'allows an unresolved SID that is explicitly allowlisted' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMemberAdsi -MockWith {
                New-Member -Name 'S-1-5-21-7000-8000-9000-1234' -Sid 'S-1-5-21-7000-8000-9000-1234' -Source 'Unknown'
            }
            (Get-LocalAdminAudit -Allowlist 'S-1-5-21-7000-8000-9000-1234').Status | Should -Be 'Allowed'
        }

        It 'does not let the default allowlist hide an orphaned RID 500 SID' {
            Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMemberAdsi -MockWith {
                New-Member -Name 'S-1-5-21-7000-8000-9000-500' -Sid 'S-1-5-21-7000-8000-9000-500' -Source 'Unknown'
            }
            (Get-LocalAdminAudit).Status | Should -Be 'Orphaned'
        }

        Context 'Entra ID role SIDs' {
            BeforeEach {
                Mock -ModuleName WinAdminToolkit -CommandName Get-LocalGroupMemberAdsi -MockWith {
                    New-Member -Name "$env:COMPUTERNAME\Administrator" -Sid 'S-1-5-21-1000-2000-3000-500'
                    New-Member -Name 'S-1-12-1-1111111111-2222222222-3333333333-4444444444' -Sid 'S-1-12-1-1111111111-2222222222-3333333333-4444444444' -Source 'AzureAD'
                }
            }

            It 'reports them as Unresolved, not Orphaned' {
                $entra = Get-LocalAdminAudit | Where-Object Member -Like 'S-1-12-1-*'
                $entra.Status | Should -Be 'Unresolved'
                $entra.PrincipalSource | Should -Be 'AzureAD'
            }

            It 'allows them through a SID allowlist entry' {
                $entra = Get-LocalAdminAudit -Allowlist 'S-1-12-1-*' | Where-Object Member -Like 'S-1-12-1-*'
                $entra.Status | Should -Be 'Allowed'
            }
        }

        It 'falls back to net localgroup when ADSI also fails' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-NetLocalGroup -MockWith { $script:NetOutput }

            $results = @(Get-LocalAdminAudit)

            $results.Method | Select-Object -Unique | Should -Be 'net localgroup'
            $results.Member | Should -Be @("$env:COMPUTERNAME\Administrator", 'CONTOSO\Domain Admins', 'S-1-5-21-1111111111-2222222222-3333333333-1105')
            ($results | Where-Object Member -Like 'S-1-*').Status | Should -Be 'Orphaned'
        }

        It 'returns a single Error row when every method fails' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-NetLocalGroup -MockWith { throw 'Access is denied.' }

            $results = @(Get-LocalAdminAudit)

            $results.Count | Should -Be 1
            $results[0].Status | Should -Be 'Error'
            $results[0].Member | Should -BeNullOrEmpty
            ($results[0].Notes -join ' ') | Should -Match 'Access is denied'
        }
    }

    Context 'Remote computers' {
        It 'sends the collector with its helper functions and evaluates the result locally' {
            Mock -ModuleName WinAdminToolkit -CommandName Invoke-Command -MockWith {
                [pscustomobject]@{
                    PSComputerName = 'wks-02.contoso.com'
                    LocalName      = 'WKS-02'
                    GroupName      = 'Administrators'
                    Method         = 'Get-LocalGroupMember'
                    Members        = @(
                        New-Member -Name 'WKS-02\Administrator' -Sid 'S-1-5-21-1-2-3-500'
                        New-Member -Name 'WKS-02\svc-backup' -Sid 'S-1-5-21-1-2-3-1002'
                    )
                    Notes          = @()
                }
            }

            $results = @(Get-LocalAdminAudit -ComputerName 'wks-02.contoso.com', 'WKS-03' -Allowlist '.\svc-backup')

            $online = @($results | Where-Object ComputerName -EQ 'wks-02.contoso.com')
            $online.Status | Should -Be @('Allowed', 'Allowed')
            ($results | Where-Object ComputerName -EQ 'WKS-03').Status | Should -Be 'Unreachable'
            Should -Invoke -ModuleName WinAdminToolkit -CommandName Invoke-Command -Times 1 -Exactly -ParameterFilter {
                $text = $ScriptBlock.ToString()
                $text -match 'function Get-LocalAdminMemberData' -and
                $text -match 'function Get-LocalGroupMemberAdsi' -and
                $text -match 'function Invoke-NetLocalGroup' -and
                $text -match 'function ConvertFrom-NetLocalGroupOutput'
            }
        }
    }
}

Describe 'ConvertFrom-NetLocalGroupOutput' {
    It 'parses members between the separator and the status line' {
        InModuleScope -ModuleName WinAdminToolkit -Parameters @{ Lines = $script:NetOutput } {
            $members = @(ConvertFrom-NetLocalGroupOutput -InputObject $Lines -ComputerName 'WKS-01')

            $members.Count | Should -Be 3
            $members[0].Name | Should -Be 'WKS-01\Administrator'
            $members[0].PrincipalSource | Should -Be 'Local'
            $members[1].Name | Should -Be 'CONTOSO\Domain Admins'
            $members[1].PrincipalSource | Should -Be 'ActiveDirectory'
            $members[2].SID | Should -Be 'S-1-5-21-1111111111-2222222222-3333333333-1105'
            $members[2].PrincipalSource | Should -Be 'Unknown'
        }
    }

    It 'marks unresolved Entra ID SIDs as AzureAD' {
        InModuleScope -ModuleName WinAdminToolkit {
            $lines = @('-------------------------------------------------------------------------------', 'S-1-12-1-1-2-3-4', 'The command completed successfully.')
            (ConvertFrom-NetLocalGroupOutput -InputObject $lines -ComputerName 'WKS-01').PrincipalSource | Should -Be 'AzureAD'
        }
    }

    It 'returns nothing for an empty group' {
        InModuleScope -ModuleName WinAdminToolkit {
            $lines = @('Alias name     administrators', '', '-------------------------------------------------------------------------------', 'The command completed successfully.')
            @(ConvertFrom-NetLocalGroupOutput -InputObject $lines -ComputerName 'WKS-01').Count | Should -Be 0
        }
    }

    It 'throws on output it does not recognize' {
        InModuleScope -ModuleName WinAdminToolkit {
            { ConvertFrom-NetLocalGroupOutput -InputObject @('System error 5 has occurred.') -ComputerName 'WKS-01' } | Should -Throw '*separator*'
        }
    }
}
