function Get-LocalIPAddress {
    <#
    .SYNOPSIS
        Returns every unicast IP address assigned to a local network interface.
    #>
    [CmdletBinding()]
    [OutputType([System.Net.IPAddress])]
    param()

    try {
        foreach ($interface in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            foreach ($unicast in $interface.GetIPProperties().UnicastAddresses) {
                $unicast.Address
            }
        }
    }
    catch {
        Write-Verbose "Network interfaces unavailable: $($_.Exception.Message)"
    }
}
