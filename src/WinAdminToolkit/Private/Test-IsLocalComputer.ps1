function Test-IsLocalComputer {
    <#
    .SYNOPSIS
        Returns $true when a computer name refers to the machine this code is running on.

    .DESCRIPTION
        Without network lookups this recognizes '.', 'localhost', loopback addresses
        (127.0.0.0/8, ::1, with or without [brackets]), the unspecified addresses (0.0.0.0, ::),
        the NetBIOS name, the DNS host name and its FQDN, a trailing-dot form of any of them, and
        every IP address assigned to a local network interface. This exact match is what the
        collectors use to decide whether to run a command locally or through remoting.

        -Conservative is for safety checks, which should err on the side of "this might be the
        computer I am on". It also treats any name that starts with a local name followed by a
        dot as local (WKS-01.other.test on WKS-01), and resolves the name through DNS so aliases
        (CNAME or extra A/AAAA records) that point at this computer are recognized. A name that
        cannot be resolved is treated as local.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [string]$ComputerName,

        [switch]$Conservative
    )

    $name = $ComputerName.Trim()
    if ($name -eq '.') {
        return $true
    }
    $name = $name.TrimEnd('.')
    if ($name -match '^\[(.+)\]$') {
        $name = $Matches[1]
    }

    foreach ($localName in @(Get-LocalComputerName)) {
        if (-not $localName) { continue }
        if ($name -eq $localName) {
            return $true
        }
        if ($Conservative -and $name -like ([System.Management.Automation.WildcardPattern]::Escape($localName) + '.*')) {
            return $true
        }
    }

    $isLocalAddress = {
        param([System.Net.IPAddress]$Address)
        if ($Address.IsIPv4MappedToIPv6) {
            $Address = $Address.MapToIPv4()
        }
        if ([System.Net.IPAddress]::IsLoopback($Address) -or
            $Address.Equals([System.Net.IPAddress]::Any) -or
            $Address.Equals([System.Net.IPAddress]::IPv6Any)) {
            return $true
        }
        $bytes = $Address.GetAddressBytes() -join '.'
        foreach ($localAddress in @(Get-LocalIPAddress)) {
            if ($localAddress -and ($localAddress.GetAddressBytes() -join '.') -eq $bytes) {
                return $true
            }
        }
        $false
    }

    $parsed = $null
    if ([System.Net.IPAddress]::TryParse($name, [ref]$parsed)) {
        return [bool](& $isLocalAddress $parsed)
    }

    if ($Conservative) {
        try {
            $resolved = @(Resolve-HostAddress -Name $name)
        }
        catch {
            Write-Verbose "Could not resolve '$name'; treating it as the local computer. $($_.Exception.Message)"
            return $true
        }
        if ($resolved.Count -eq 0) {
            return $true
        }
        foreach ($address in $resolved) {
            if (& $isLocalAddress $address) {
                return $true
            }
        }
    }

    $false
}
