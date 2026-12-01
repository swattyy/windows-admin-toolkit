BeforeDiscovery {
    $script:PublicFunctions = @(
        Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath '../src/WinAdminToolkit/Public') -Filter '*.ps1' -ErrorAction SilentlyContinue |
            ForEach-Object { @{ Name = $_.BaseName } }
    )
}

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
    Import-ToolkitForTest
    $script:Manifest = Test-ModuleManifest -Path (Join-Path -Path (Get-ToolkitRepoRoot) -ChildPath 'src/WinAdminToolkit/WinAdminToolkit.psd1')
}

AfterAll {
    Remove-ToolkitTestState
}

Describe 'Module manifest' {
    It 'is valid and targets Windows PowerShell 5.1 and PowerShell 7' {
        $script:Manifest.Name | Should -Be 'WinAdminToolkit'
        $script:Manifest.PowerShellVersion | Should -Be ([version]'5.1')
        $script:Manifest.CompatiblePSEditions | Should -Contain 'Desktop'
        $script:Manifest.CompatiblePSEditions | Should -Contain 'Core'
    }

    It 'exports exactly the functions in the Public folder' {
        $expected = @(Get-ChildItem -Path (Join-Path -Path (Get-ToolkitRepoRoot) -ChildPath 'src/WinAdminToolkit/Public') -Filter '*.ps1' -ErrorAction SilentlyContinue).BaseName
        $exported = @((Get-Module -Name WinAdminToolkit).ExportedFunctions.Keys)
        ($exported | Sort-Object) -join ',' | Should -Be (($expected | Sort-Object) -join ',')
        @($script:Manifest.ExportedFunctions.Keys | Sort-Object) -join ',' | Should -Be (($expected | Sort-Object) -join ',')
    }

    It 'does not export private helpers' {
        Get-Command -Module WinAdminToolkit -Name 'Invoke-ToolkitCollector' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
    }
}

Describe 'Public function <Name>' -ForEach $script:PublicFunctions {
    BeforeAll {
        $script:Help = Get-Help -Name $Name -Full
        $script:Command = Get-Command -Name $Name -Module WinAdminToolkit
    }

    It 'has a synopsis, description and at least one example' {
        $script:Help.Synopsis | Should -Not -BeNullOrEmpty
        $script:Help.Synopsis | Should -Not -Match '^\s*\w+-\w+\s*\['
        ($script:Help.Description | Out-String).Trim() | Should -Not -BeNullOrEmpty
        @($script:Help.Examples.Example).Count | Should -BeGreaterThan 0
    }

    It 'documents every parameter' {
        $common = [System.Management.Automation.Cmdlet]::CommonParameters + [System.Management.Automation.Cmdlet]::OptionalCommonParameters
        $parameters = $script:Command.Parameters.Keys | Where-Object { $common -notcontains $_ }
        foreach ($parameter in $parameters) {
            $entry = $script:Help.Parameters.Parameter | Where-Object Name -EQ $parameter
            ($entry.Description | Out-String).Trim() | Should -Not -BeNullOrEmpty -Because "-$parameter needs help text"
        }
    }

    It 'supports -WhatIf when it can change state' {
        if ($Name -match '^(Set|Disable|Enable|Remove|New|Export)-') {
            $script:Command.Parameters.Keys | Should -Contain 'WhatIf'
            $script:Command.Parameters.Keys | Should -Contain 'Confirm'
        }
        else {
            $script:Command.Parameters.Keys | Should -Not -Contain 'WhatIf'
        }
    }
}
