function Set-RdpHardening {
    <#
    .SYNOPSIS
        Requires Network Level Authentication for RDP and/or disables RDP. Supports -WhatIf.

    .DESCRIPTION
        The only command in the module that changes system state. For each computer it first
        runs Test-RdpExposure, then applies only the changes that are actually needed:

          -RequireNla   sets UserAuthentication = 1 on the RDP-Tcp listener
          -DisableRdp   sets fDenyTSConnections = 1, then disables the enabled inbound rules in
                        the built-in "Remote Desktop" and "Remote Desktop (WebSocket)" firewall
                        groups

        ConfirmImpact is High, so PowerShell prompts before every change unless you pass
        -Confirm:$false. Use -WhatIf to preview. After a change it runs Test-RdpExposure again,
        so Applied means the effective setting changed, not just that a value was written.

        Each change produces one result object with a Result of:

          Applied           the change was made and the effective setting is now compliant
          AlreadyCompliant  nothing needed to change
          PolicyManaged     Group Policy sets this value (under HKLM\SOFTWARE\Policies) to a
                            conflicting value. A policy value takes precedence over the local
                            value for as long as the policy applies, so nothing was written; fix
                            the GPO instead
          PartiallyApplied  -DisableRdp turned RDP off, but disabling the firewall rules failed or
                            an enabled rule still allows the RDP port (see Message)
          NotEffective      the local value was written but the effective setting did not change,
                            for example because a policy now overrides it
          Unverified        the change was made but the state could not be read back

        Errors (nothing was changed) go to the error stream.

        Lockout guard: -DisableRdp refuses to run when this PowerShell process is in a Remote
        Desktop session and the target is, or cannot be ruled out as, this computer, unless
        -IgnoreActiveRdpSession is specified. The target counts as this computer when it is
        '.', localhost, a loopback address, one of its names (with any DNS suffix) or local IP
        addresses, or a DNS name that resolves to one of those; a name that cannot be resolved
        also counts. The session check uses SM_REMOTESESSION and the SESSIONNAME environment
        variable of this process. It cannot see an RDP connection made by another process or user
        (for example, when this console session is itself reached through a chain of jump hosts),
        so it is a guard against mistakes, not a guarantee.

    .PARAMETER ComputerName
        Computers to change. Defaults to the local computer. Accepts pipeline input, including
        the output of Test-RdpExposure.

    .PARAMETER RequireNla
        Require Network Level Authentication.

    .PARAMETER DisableRdp
        Disable Remote Desktop connections and the built-in Remote Desktop firewall rules.

    .PARAMETER Credential
        Credential for remote connections.

    .PARAMETER IgnoreActiveRdpSession
        Allow -DisableRdp on the local computer even when you are connected to it over RDP.
        You will not be able to reconnect over RDP after disconnecting.

    .EXAMPLE
        Set-RdpHardening -RequireNla -WhatIf

        Shows whether NLA would be enabled on the local computer without changing anything.

    .EXAMPLE
        Test-RdpExposure -ComputerName (Get-Content .\computers.txt) |
            Where-Object { $_.RdpEnabled -and -not $_.NlaRequired } |
            Set-RdpHardening -RequireNla

        Requires NLA on every computer where RDP is enabled without it, prompting for each one.

    .OUTPUTS
        PSCustomObject with ComputerName, Change, Result and Message.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('CN', 'Name', 'DNSHostName')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = $env:COMPUTERNAME,

        [switch]$RequireNla,

        [switch]$DisableRdp,

        [System.Management.Automation.PSCredential]
        [System.Management.Automation.Credential()]
        $Credential = [System.Management.Automation.PSCredential]::Empty,

        [switch]$IgnoreActiveRdpSession
    )

    begin {
        if (-not $RequireNla -and -not $DisableRdp) {
            throw 'Specify -RequireNla, -DisableRdp, or both.'
        }

        $policyPrecedence = 'The policy value takes precedence over the local value for as long as the policy applies, so a local change would have no effect. Change the GPO instead.'
    }

    process {
        foreach ($computer in $ComputerName) {
            $state = Test-RdpExposure -ComputerName $computer -Credential $Credential
            if ($state.Risk -eq 'Unreachable' -or $state.Risk -eq 'Unknown') {
                Write-Error -Message "Skipping ${computer}: current RDP state could not be read. $($state.Notes -join ' ')" `
                    -Category ConnectionError -TargetObject $computer
                continue
            }

            $target = $state.ComputerName
            $policySettings = @($state.PolicySettings)
            $changes = @()
            if ($RequireNla) {
                $changes += [pscustomobject]@{
                    Name           = 'RequireNla'
                    Setting        = 'UserAuthentication'
                    Needed         = ($state.NlaRequired -ne $true)
                    PolicyConflict = ($state.NlaRequired -ne $true -and $policySettings -contains 'UserAuthentication')
                    PolicyMessage  = "Group Policy turns off 'Require user authentication for remote connections by using Network Level Authentication' (UserAuthentication). $policyPrecedence"
                    Compliant      = 'Network Level Authentication is already required.'
                    Operation      = 'Require Network Level Authentication for RDP (UserAuthentication = 1)'
                }
            }
            if ($DisableRdp) {
                $changes += [pscustomobject]@{
                    Name           = 'DisableRdp'
                    Setting        = 'fDenyTSConnections'
                    Needed         = ($state.RdpEnabled -ne $false -or $state.FirewallAllowsRdp -eq $true)
                    PolicyConflict = ($state.RdpEnabled -eq $true -and $policySettings -contains 'fDenyTSConnections')
                    PolicyMessage  = "Group Policy turns on 'Allow users to connect remotely by using Remote Desktop Services' (fDenyTSConnections = 0). $policyPrecedence"
                    Compliant      = 'RDP and its built-in firewall rules are already disabled.'
                    Operation      = 'Disable Remote Desktop (fDenyTSConnections = 1) and its inbound firewall rules'
                }
            }

            foreach ($change in $changes) {
                if (-not $change.Needed) {
                    [pscustomobject]@{ ComputerName = $target; Change = $change.Name; Result = 'AlreadyCompliant'; Message = $change.Compliant }
                    continue
                }

                if ($change.PolicyConflict) {
                    [pscustomobject]@{ ComputerName = $target; Change = $change.Name; Result = 'PolicyManaged'; Message = $change.PolicyMessage }
                    continue
                }

                if ($change.Name -eq 'DisableRdp' -and -not $IgnoreActiveRdpSession -and
                    (Test-RemoteDesktopSession) -and (Test-IsLocalComputer -ComputerName $computer -Conservative)) {
                    $refusal = "Refusing to disable RDP on ${computer}: this is a Remote Desktop session and $computer is, or could not be ruled out as, this computer. Use -IgnoreActiveRdpSession to override."
                    if ($WhatIfPreference) {
                        Write-Warning $refusal
                    }
                    else {
                        Write-Error -Message $refusal -Category InvalidOperation -TargetObject $computer
                    }
                    continue
                }

                if (-not $PSCmdlet.ShouldProcess($target, $change.Operation)) {
                    continue
                }

                $collectorParameters = @{
                    ComputerName = @($computer)
                    FunctionName = 'Invoke-RdpHardeningChange'
                    Parameters   = @{ Change = $change.Name }
                    Credential   = $Credential
                }
                $envelope = @(Invoke-ToolkitCollector @collectorParameters)[0]
                if (-not $envelope.Succeeded) {
                    Write-Error -Message "Failed to apply $($change.Name) on ${computer}: $($envelope.ErrorMessage)" `
                        -Category NotSpecified -TargetObject $computer
                    continue
                }

                # Read the effective state back so the result reflects what is enforced now.
                $after = Test-RdpExposure -ComputerName $computer -Credential $Credential
                $overridden = if (@($after.PolicySettings) -contains $change.Setting) { ' Group Policy sets this value and takes precedence.' } else { '' }

                if ($change.Name -eq 'RequireNla') {
                    $result, $message = if ($after.Risk -eq 'Unreachable' -or $null -eq $after.NlaRequired) {
                        'Unverified', "UserAuthentication was set to 1, but the effective setting could not be read back. $($after.Notes -join ' ')".Trim()
                    }
                    elseif ($after.NlaRequired) {
                        'Applied', 'Network Level Authentication is now required.'
                    }
                    else {
                        'NotEffective', "UserAuthentication was set to 1, but Network Level Authentication is still not required.$overridden"
                    }
                }
                else {
                    $firewallError = [string]$envelope.Data.FirewallError
                    $firewallNote = if ($firewallError) { " Disabling the Remote Desktop firewall rules failed: $firewallError" } else { '' }
                    $result, $message = if ($after.Risk -eq 'Unreachable' -or $null -eq $after.RdpEnabled) {
                        'Unverified', "fDenyTSConnections was set to 1, but the effective setting could not be read back.$firewallNote"
                    }
                    elseif ($after.RdpEnabled) {
                        'NotEffective', "fDenyTSConnections was set to 1, but RDP is still enabled.$overridden$firewallNote"
                    }
                    elseif ($firewallError) {
                        'PartiallyApplied', "RDP is disabled.$firewallNote"
                    }
                    elseif ($after.FirewallAllowsRdp -eq $true) {
                        'PartiallyApplied', 'RDP is disabled, but an enabled firewall rule still allows the RDP port (it may be delivered by Group Policy).'
                    }
                    else {
                        'Applied', "RDP is disabled and $([int]$envelope.Data.FirewallRulesDisabled) built-in firewall rule(s) were disabled."
                    }
                }

                [pscustomobject]@{ ComputerName = $target; Change = $change.Name; Result = $result; Message = $message }
            }
        }
    }
}
