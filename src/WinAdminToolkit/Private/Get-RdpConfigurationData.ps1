function Get-RdpConfigurationData {
    <#
    .SYNOPSIS
        Collects raw Remote Desktop configuration from the computer it runs on. Read-only.

    .DESCRIPTION
        Collector for Test-RdpExposure. It must stay self-contained because Invoke-ToolkitCollector
        sends its text to remote computers. It returns raw values; ConvertTo-RdpExposureResult
        applies Group Policy precedence and rates the risk.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $notes = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $terminalServerKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
    $rdpTcpKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp'
    $policyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'

    $terminalServer = Get-ItemProperty -Path $terminalServerKey -ErrorAction SilentlyContinue
    $rdpTcp = Get-ItemProperty -Path $rdpTcpKey -ErrorAction SilentlyContinue
    $policy = Get-ItemProperty -Path $policyKey -ErrorAction SilentlyContinue

    if (-not $terminalServer) { $notes.Add('Terminal Server registry key could not be read.') }
    if (-not $rdpTcp) { $notes.Add('RDP-Tcp listener registry key could not be read.') }

    $port = if ($rdpTcp -and $null -ne $rdpTcp.PortNumber) { [int]$rdpTcp.PortNumber } else { 3389 }

    $serviceStatus = $null
    $service = Get-Service -Name 'TermService' -ErrorAction SilentlyContinue
    if ($service) { $serviceStatus = [string]$service.Status }

    $listening = $null
    try {
        $listeners = @(Get-NetTCPConnection -State Listen -LocalPort $port -ErrorAction SilentlyContinue)
        $listening = $listeners.Count -gt 0
    }
    catch {
        $notes.Add("Listening port check unavailable: $($_.Exception.Message)")
    }

    # Built-in "Remote Desktop" and "Remote Desktop (WebSocket)" rule groups, referenced by resource
    # ID so this works in any display language. ActiveStore is the effective policy, so rules
    # delivered by Group Policy are included.
    $firewallRules = @()
    try {
        $rules = @(Get-NetFirewallRule -PolicyStore ActiveStore -Group '@FirewallAPI.dll,-28752', '@FirewallAPI.dll,-28782' `
                -ErrorAction SilentlyContinue | Where-Object { [string]$_.Direction -eq 'Inbound' })
        $firewallRules = @(foreach ($rule in $rules) {
                $addressFilter = $rule | Get-NetFirewallAddressFilter -ErrorAction SilentlyContinue
                $portFilter = $rule | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue
                [pscustomobject]@{
                    Name          = [string]$rule.DisplayName
                    Group         = [string]$rule.Group
                    Enabled       = ([string]$rule.Enabled -eq 'True')
                    Action        = [string]$rule.Action
                    Profile       = [string]$rule.Profile
                    Protocol      = [string]$portFilter.Protocol
                    LocalPort     = (@($portFilter.LocalPort) | Where-Object { $_ }) -join ','
                    RemoteAddress = (@($addressFilter.RemoteAddress) | Where-Object { $_ }) -join ','
                    Source        = [string]$rule.PolicyStoreSourceType
                }
            })
        if ($rules.Count -eq 0) {
            $notes.Add('Built-in Remote Desktop firewall rules were not found; custom rules are not evaluated.')
        }
    }
    catch {
        $notes.Add("Firewall rule check unavailable: $($_.Exception.Message)")
    }

    # Effective firewall profile state. A disabled profile filters nothing.
    $firewallProfiles = @()
    try {
        $firewallProfiles = @(Get-NetFirewallProfile -PolicyStore ActiveStore -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{
                    Name                 = [string]$_.Name
                    Enabled              = switch ([string]$_.Enabled) { 'True' { $true } 'False' { $false } default { $null } }
                    DefaultInboundAction = [string]$_.DefaultInboundAction
                }
            })
    }
    catch {
        $notes.Add("Firewall profile check unavailable: $($_.Exception.Message)")
    }

    [pscustomobject]@{
        DenyTSConnections        = if ($terminalServer) { $terminalServer.fDenyTSConnections } else { $null }
        UserAuthentication       = if ($rdpTcp) { $rdpTcp.UserAuthentication } else { $null }
        SecurityLayer            = if ($rdpTcp) { $rdpTcp.SecurityLayer } else { $null }
        PolicyDenyTSConnections  = if ($policy) { $policy.fDenyTSConnections } else { $null }
        PolicyUserAuthentication = if ($policy) { $policy.UserAuthentication } else { $null }
        PolicySecurityLayer      = if ($policy) { $policy.SecurityLayer } else { $null }
        Port                     = $port
        Listening                = $listening
        ServiceStatus            = $serviceStatus
        FirewallRules            = $firewallRules
        FirewallProfiles         = $firewallProfiles
        Notes                    = $notes.ToArray()
    }
}
