# Shared setup, dot-sourced from BeforeAll in each test file.
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only load and unload modules in the test session.')]
param()

function Get-ToolkitRepoRoot {
    Split-Path -Path $PSScriptRoot -Parent
}

function Import-ToolkitForTest {
    Get-Module -Name WinAdminToolkit | Remove-Module -Force
    Import-Module -Name (Join-Path -Path (Get-ToolkitRepoRoot) -ChildPath 'src/WinAdminToolkit/WinAdminToolkit.psd1') -Force
}

function Initialize-PlatformStub {
    <#
        Commands from optional Windows modules (BitLocker, Storage, NetSecurity, NetTCPIP,
        LocalAccounts) may be missing on a CI runner, or may not load natively in PowerShell 7.
        Pester can only mock commands that exist, so stand-ins with matching parameters are
        loaded first. Every test mocks them; the stubs themselves never run.
    #>
    $definitions = @'
function Get-BitLockerVolume { [CmdletBinding()] param([string[]]$MountPoint) }
function Get-PhysicalDisk { [CmdletBinding()] param() }
function Get-LocalGroupMember { [CmdletBinding()] param($SID, $Group, $Name) }
function Get-NetFirewallRule { [CmdletBinding()] param($Group, $DisplayGroup, $PolicyStore) }
function Get-NetFirewallAddressFilter { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$AssociatedNetFirewallRule) process { } }
function Get-NetFirewallPortFilter { [CmdletBinding()] param([Parameter(ValueFromPipeline)]$AssociatedNetFirewallRule, $Protocol, $PolicyStore) process { } }
function Get-NetFirewallProfile { [CmdletBinding()] param($Name, $PolicyStore) }
function Get-NetTCPConnection { [CmdletBinding()] param($LocalPort, $State) }
function Disable-NetFirewallRule { [CmdletBinding(SupportsShouldProcess)] param($Group, $InputObject) }
Export-ModuleMember -Function *
'@
    Get-Module -Name WatPlatformStubs | Remove-Module -Force
    $null = New-Module -Name WatPlatformStubs -ScriptBlock ([scriptblock]::Create($definitions)) |
        Import-Module -Global -Force -PassThru
}

function Remove-ToolkitTestState {
    Get-Module -Name WinAdminToolkit, WatPlatformStubs | Remove-Module -Force -ErrorAction SilentlyContinue
}
