function Invoke-RdpHardeningChange {
    <#
    .SYNOPSIS
        Applies one RDP hardening change on the computer it runs on and reports each step.

    .DESCRIPTION
        Only called by Set-RdpHardening after ShouldProcess has approved the change, which is why
        it passes -Confirm:$false to the cmdlets it calls (avoids a second prompt). Must stay
        self-contained because Invoke-ToolkitCollector sends its text to remote computers.

        RequireNla is a single registry write; if it fails, the function throws and nothing has
        changed.

        DisableRdp writes fDenyTSConnections = 1 first, because that is the step that actually
        turns RDP off. If that write fails the function throws and nothing has changed. The
        firewall step runs afterwards and never throws: its outcome is returned in
        FirewallError, so a firewall problem is reported as a partial change rather than as a
        failure that hides the fact that RDP is already off.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('RequireNla', 'DisableRdp')]
        [string]$Change
    )

    $rulesDisabled = 0
    $firewallError = $null

    switch ($Change) {
        'RequireNla' {
            Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server\WinStations\RDP-Tcp' `
                -Name 'UserAuthentication' -Value 1 -ErrorAction Stop -Confirm:$false
        }
        'DisableRdp' {
            Set-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' `
                -Name 'fDenyTSConnections' -Value 1 -ErrorAction Stop -Confirm:$false

            # Local (persistent store) rules in the built-in Remote Desktop and Remote Desktop
            # (WebSocket) groups. Rules delivered by Group Policy cannot be changed here; the
            # caller re-reads the effective state afterwards and reports them.
            try {
                $rules = @(Get-NetFirewallRule -Group '@FirewallAPI.dll,-28752', '@FirewallAPI.dll,-28782' -ErrorAction SilentlyContinue |
                        Where-Object { [string]$_.Direction -eq 'Inbound' -and [string]$_.Enabled -eq 'True' })
                if ($rules.Count -gt 0) {
                    Disable-NetFirewallRule -InputObject $rules -ErrorAction Stop -Confirm:$false
                    $rulesDisabled = $rules.Count
                }
            }
            catch {
                $firewallError = $_.Exception.Message
            }
        }
    }

    [pscustomobject]@{
        Change                = $Change
        FirewallRulesDisabled = $rulesDisabled
        FirewallError         = $firewallError
    }
}
