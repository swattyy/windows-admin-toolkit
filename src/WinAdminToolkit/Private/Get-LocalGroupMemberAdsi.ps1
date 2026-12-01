function Get-LocalGroupMemberAdsi {
    <#
    .SYNOPSIS
        Enumerates a local group through the ADSI WinNT provider.

    .DESCRIPTION
        Unlike Get-LocalGroupMember, this does not fail when a member SID cannot be resolved;
        such members come back with the SID as their name and PrincipalSource 'Unknown'
        ('AzureAD' for Entra ID SIDs, which start with S-1-12-1-).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$GroupName
    )

    # One unreadable property must not abort the whole enumeration.
    $read = {
        param($Object, [string]$Property)
        try {
            $Object.GetType().InvokeMember($Property, 'GetProperty', $null, $Object, $null)
        }
        catch {
            $null
        }
    }

    $group = [ADSI]"WinNT://$env:COMPUTERNAME/$GroupName,group"
    foreach ($member in @($group.psbase.Invoke('Members'))) {
        $adsPath = [string](& $read $member 'ADsPath')
        $class = [string](& $read $member 'Class')
        $sidBytes = & $read $member 'objectSid'
        $sid = if ($sidBytes) { ([System.Security.Principal.SecurityIdentifier]::new([byte[]]$sidBytes, 0)).Value } else { $null }

        # ADsPath forms: WinNT://DOMAIN/name, WinNT://WORKGROUP/COMPUTER/name, or WinNT://S-1-5-...
        $segments = @(($adsPath -replace '^WinNT://', '').Split('/') | Where-Object { $_ })
        if ($segments.Count -ge 2) {
            $authority = $segments[$segments.Count - 2]
            $name = '{0}\{1}' -f $authority, $segments[$segments.Count - 1]
        }
        else {
            $authority = $null
            $name = $segments[0]
        }

        $source = if ($sid -like 'S-1-12-1-*') { 'AzureAD' }
        elseif ($name -eq $sid) { 'Unknown' }
        elseif ($authority -eq $env:COMPUTERNAME) { 'Local' }
        else { 'ActiveDirectory' }

        [pscustomobject]@{
            Name            = $name
            SID             = $sid
            ObjectClass     = $class
            PrincipalSource = $source
        }
    }
}
