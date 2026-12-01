function Get-LocalComputerName {
    <#
    .SYNOPSIS
        Returns the names this computer answers to: localhost, the NetBIOS name, the DNS host
        name and its FQDN. Reads local configuration only; nothing is looked up on the network.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $names = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $names.Add('localhost')
    if ($env:COMPUTERNAME) { $names.Add($env:COMPUTERNAME) }

    try {
        $properties = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
        if ($properties.HostName) {
            $names.Add($properties.HostName)
            if ($properties.DomainName) {
                $names.Add('{0}.{1}' -f $properties.HostName, $properties.DomainName)
            }
        }
    }
    catch {
        Write-Verbose "IP global properties unavailable: $($_.Exception.Message)"
    }

    try {
        $names.Add([System.Net.Dns]::GetHostName())
    }
    catch {
        Write-Verbose "Host name unavailable: $($_.Exception.Message)"
    }

    $names | Where-Object { $_ } | Sort-Object -Unique
}
