function Resolve-HostAddress {
    <#
    .SYNOPSIS
        Resolves a host name to its IP addresses through DNS. Throws when the name does not resolve.
    #>
    [CmdletBinding()]
    [OutputType([System.Net.IPAddress[]])]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    [System.Net.Dns]::GetHostAddresses($Name)
}
