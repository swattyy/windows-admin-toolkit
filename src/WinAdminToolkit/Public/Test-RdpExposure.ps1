function Test-RdpExposure {
    <#
    .SYNOPSIS
        Audits Remote Desktop configuration and rates how exposed each computer is.

    .DESCRIPTION
        Reads, without changing anything:

          - Whether RDP is enabled (fDenyTSConnections)
          - Whether Network Level Authentication is required (UserAuthentication on RDP-Tcp)
          - The listener security layer (RDP, Negotiate or TLS) and port
          - Group Policy values under HKLM\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services,
            which take precedence over the local values (listed in PolicySettings)
          - Windows Firewall profile state (enabled, default inbound action) from the effective
            policy store, so Group Policy settings are included
          - The built-in "Remote Desktop" and "Remote Desktop (WebSocket)" inbound rules from the
            effective policy store: enabled state, action, local port and remote address scope.
            A rule only counts if its local port includes the configured RDP port
          - Whether anything is listening on the RDP port, and the TermService service state

        Each computer gets a Risk rating and a list of Findings explaining it:

          None         RDP is disabled
          Low          RDP enabled, NLA required, firewall blocks RDP or scopes it to specific
                       addresses
          Medium       RDP enabled and reachable from any address (an allow rule scoped to Any,
                       or a firewall profile that is off or allows all inbound traffic), or the
                       legacy RDP security layer
          High         RDP enabled without Network Level Authentication
          Unknown      the RDP enabled state could not be read
          Unreachable  the computer could not be queried

    .PARAMETER ComputerName
        Computers to audit. Defaults to the local computer. Accepts pipeline input.

    .PARAMETER Credential
        Credential for remote connections.

    .PARAMETER ThrottleLimit
        Maximum number of concurrent remote connections. Default 32.

    .EXAMPLE
        Test-RdpExposure

        Audits the local computer. Does not require elevation.

    .EXAMPLE
        Get-Content .\computers.txt | Test-RdpExposure | Where-Object Risk -in 'High', 'Medium' |
            Select-Object ComputerName, Risk, Findings

        Lists computers where RDP is enabled without NLA or open to any address.

    .OUTPUTS
        WinAdminToolkit.RdpExposure, with Risk, Findings and Notes plus:

          RdpEnabled, NlaRequired, SecurityLayer  effective values after Group Policy
          PolicyManaged, PolicySettings           which of those values Group Policy sets
          Port, Listening, ServiceStatus          listener port, whether it is listening,
                                                  TermService state
          FirewallEnforced                        $true when every firewall profile is on and
                                                  blocks unsolicited inbound traffic by default;
                                                  $false when any profile is off or allows
                                                  inbound traffic by default; empty if the
                                                  profiles could not be read
          FirewallAllowsRdp                       whether an enabled built-in rule allows the
                                                  RDP port; empty if no built-in rule covers it
          FirewallRemoteAddress                   remote addresses those allow rules accept

    .NOTES
        Only the built-in Remote Desktop rule groups are evaluated. When RDP listens on a
        non-default port and no built-in rule opens it, FirewallAllowsRdp is left empty and a
        note says so, because custom allow rules are not evaluated. Network firewalls in front
        of the host are outside the scope of this check.
    #>
    [CmdletBinding()]
    [OutputType('WinAdminToolkit.RdpExposure')]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('CN', 'Name', 'DNSHostName')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = $env:COMPUTERNAME,

        [System.Management.Automation.PSCredential]
        [System.Management.Automation.Credential()]
        $Credential = [System.Management.Automation.PSCredential]::Empty,

        [ValidateRange(1, 1024)]
        [int]$ThrottleLimit = 32
    )

    begin {
        $targets = New-Object -TypeName 'System.Collections.Generic.List[string]'
    }

    process {
        foreach ($name in $ComputerName) {
            $targets.Add($name)
        }
    }

    end {
        $collectorParameters = @{
            ComputerName  = $targets.ToArray()
            FunctionName  = 'Get-RdpConfigurationData'
            Credential    = $Credential
            ThrottleLimit = $ThrottleLimit
        }

        foreach ($envelope in Invoke-ToolkitCollector @collectorParameters) {
            ConvertTo-RdpExposureResult -Envelope $envelope
        }
    }
}
