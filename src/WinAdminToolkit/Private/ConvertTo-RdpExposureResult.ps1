function ConvertTo-RdpExposureResult {
    <#
    .SYNOPSIS
        Applies Group Policy precedence to raw RDP settings and assigns a risk rating.

    .DESCRIPTION
        Rating rules (the highest matching level wins):

          None    RDP is disabled
          Low     RDP is enabled, NLA is required, and the firewall either blocks RDP or only
                  allows it from restricted addresses
          Medium  RDP is enabled and reachable from any address (an allow rule scoped to Any, or
                  a firewall profile that is off or allows all inbound traffic), or the listener
                  uses the legacy RDP security layer without TLS
          High    RDP is enabled and Network Level Authentication is not required
          Unknown the RDP enabled state could not be read

        A firewall rule counts as allowing RDP when it is enabled, its action is Allow, and its
        local port includes the configured listener port. Rules in the Remote Desktop (WebSocket)
        group count whatever their port, because they open other RDP transports. Rules with
        LocalPort Any are not counted: in the built-in groups that is only the program-scoped
        Shadow rule, which does not open the listener.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Envelope
    )

    $levels = @('None', 'Low', 'Medium', 'High')
    $findings = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $notes = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $data = $Envelope.Data

    if (-not $Envelope.Succeeded) {
        $notes.Add([string]$Envelope.ErrorMessage)
        return [pscustomobject]@{
            PSTypeName            = 'WinAdminToolkit.RdpExposure'
            ComputerName          = $Envelope.ComputerName
            Risk                  = 'Unreachable'
            RdpEnabled            = $null
            NlaRequired           = $null
            SecurityLayer         = $null
            Port                  = $null
            Listening             = $null
            ServiceStatus         = $null
            FirewallEnforced      = $null
            FirewallAllowsRdp     = $null
            FirewallRemoteAddress = $null
            PolicyManaged         = $null
            PolicySettings        = @()
            Findings              = $findings.ToArray()
            Notes                 = $notes.ToArray()
        }
    }

    foreach ($note in @($data.Notes)) {
        if ($note) { $notes.Add([string]$note) }
    }

    # Group Policy values (HKLM\SOFTWARE\Policies) take precedence over the local listener
    # configuration for as long as the policy applies.
    $denyValue = if ($null -ne $data.PolicyDenyTSConnections) { $data.PolicyDenyTSConnections } else { $data.DenyTSConnections }
    $nlaValue = if ($null -ne $data.PolicyUserAuthentication) { $data.PolicyUserAuthentication } else { $data.UserAuthentication }
    $layerValue = if ($null -ne $data.PolicySecurityLayer) { $data.PolicySecurityLayer } else { $data.SecurityLayer }
    $policySettings = @(
        if ($null -ne $data.PolicyDenyTSConnections) { 'fDenyTSConnections' }
        if ($null -ne $data.PolicyUserAuthentication) { 'UserAuthentication' }
        if ($null -ne $data.PolicySecurityLayer) { 'SecurityLayer' }
    )

    $rdpEnabled = if ($null -ne $denyValue) { [int]$denyValue -eq 0 } else { $null }
    $nlaRequired = if ($null -ne $nlaValue) { [int]$nlaValue -eq 1 } else { $null }
    $securityLayer = switch ("$layerValue") {
        '0' { 'RDP' }
        '1' { 'Negotiate' }
        '2' { 'TLS' }
        default { $null }
    }
    $port = if ($null -ne $data.Port) { [int]$data.Port } else { 3389 }

    # Firewall rules: which of the built-in rules actually open the configured listener?
    $opensPort = {
        param($Rule)
        $ports = @(([string]$Rule.LocalPort) -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($ports.Count -eq 0) { return $true }
        foreach ($entry in $ports) {
            if ($entry -eq "$port") { return $true }
            if ($entry -match '^(\d+)-(\d+)$' -and $port -ge [int]$Matches[1] -and $port -le [int]$Matches[2]) { return $true }
        }
        $false
    }
    $allRules = @($data.FirewallRules | Where-Object { $_ })
    $webSocketRules = @($allRules | Where-Object { $_.Group -eq '@FirewallAPI.dll,-28782' })
    $listenerRules = @($allRules | Where-Object { $_.Group -ne '@FirewallAPI.dll,-28782' -and (& $opensPort $_) })
    $allowRules = @(@($listenerRules) + @($webSocketRules) | Where-Object { $_ -and $_.Enabled -and $_.Action -eq 'Allow' })

    $firewallAllows = $null
    if ($allowRules.Count -gt 0) {
        $firewallAllows = $true
    }
    elseif ($listenerRules.Count -gt 0) {
        $firewallAllows = $false
    }
    elseif ($allRules.Count -gt 0) {
        $notes.Add("RDP listens on port $port, but the built-in Remote Desktop rules open other ports; custom rules for port $port are not evaluated.")
    }

    $addresses = @($allowRules | ForEach-Object { ([string]$_.RemoteAddress) -split ',' } |
            Where-Object { $_ } | Sort-Object -Unique)
    $openToAny = @($addresses | Where-Object { $_ -eq 'Any' -or $_ -eq '*' }).Count -gt 0

    # Firewall profiles: a profile that is off, or that allows inbound traffic by default,
    # makes the rule scoping above irrelevant on networks of that type. FirewallEnforced is $true
    # only when every profile is on and blocks unsolicited inbound traffic by default.
    $profiles = @($data.FirewallProfiles | Where-Object { $_ })
    $offProfiles = @($profiles | Where-Object { $_.Enabled -eq $false } | ForEach-Object { $_.Name })
    $allowAllProfiles = @($profiles | Where-Object { $_.Enabled -ne $false -and $_.DefaultInboundAction -eq 'Allow' } | ForEach-Object { $_.Name })
    $firewallEnforced = if ($profiles.Count -eq 0) { $null } else { ($offProfiles.Count + $allowAllProfiles.Count) -eq 0 }

    # Risk only ever moves up: each finding raises the floor to at least its level.
    $riskIndex = 0
    $low = [array]::IndexOf($levels, 'Low')
    $medium = [array]::IndexOf($levels, 'Medium')
    $high = [array]::IndexOf($levels, 'High')

    if ($null -eq $rdpEnabled) {
        $findings.Add('Could not determine whether RDP is enabled.')
    }
    elseif (-not $rdpEnabled) {
        if ($data.Listening -eq $true) {
            $riskIndex = [math]::Max($riskIndex, $low)
            $findings.Add("RDP is disabled but TCP $port is listening (pending restart or another service).")
        }
    }
    else {
        $riskIndex = [math]::Max($riskIndex, $low)
        $findings.Add('RDP is enabled.')

        if ($nlaRequired -ne $true) {
            $riskIndex = [math]::Max($riskIndex, $high)
            $findings.Add('Network Level Authentication is not required.')
        }

        if ($securityLayer -eq 'RDP') {
            $riskIndex = [math]::Max($riskIndex, $medium)
            $findings.Add('Security layer is RDP (no TLS server authentication).')
        }

        if ($offProfiles.Count -gt 0) {
            $riskIndex = [math]::Max($riskIndex, $medium)
            $findings.Add("Windows Firewall is off for the $($offProfiles -join ', ') profile(s), so RDP is reachable from any address on those networks.")
        }
        if ($allowAllProfiles.Count -gt 0) {
            $riskIndex = [math]::Max($riskIndex, $medium)
            $findings.Add("Windows Firewall allows all inbound traffic by default for the $($allowAllProfiles -join ', ') profile(s).")
        }

        if ($firewallAllows -eq $true) {
            if ($openToAny) {
                $riskIndex = [math]::Max($riskIndex, $medium)
                $findings.Add('Firewall allows RDP from any remote address.')
            }
            else {
                $findings.Add("Firewall allows RDP only from: $($addresses -join ', ').")
            }
        }
        elseif ($firewallAllows -eq $false) {
            $findings.Add('Remote Desktop firewall rules are disabled.')
        }

        if ($port -ne 3389) {
            $findings.Add("Listener uses non-default port $port; this is not a security control on its own.")
        }
    }

    $risk = if ($null -eq $rdpEnabled) { 'Unknown' } else { $levels[$riskIndex] }

    [pscustomobject]@{
        PSTypeName            = 'WinAdminToolkit.RdpExposure'
        ComputerName          = $Envelope.ComputerName
        Risk                  = $risk
        RdpEnabled            = $rdpEnabled
        NlaRequired           = $nlaRequired
        SecurityLayer         = $securityLayer
        Port                  = $data.Port
        Listening             = $data.Listening
        ServiceStatus         = $data.ServiceStatus
        FirewallEnforced      = $firewallEnforced
        FirewallAllowsRdp     = $firewallAllows
        FirewallRemoteAddress = ($addresses -join ',')
        PolicyManaged         = ($policySettings.Count -gt 0)
        PolicySettings        = $policySettings
        Findings              = $findings.ToArray()
        Notes                 = $notes.ToArray()
    }
}
