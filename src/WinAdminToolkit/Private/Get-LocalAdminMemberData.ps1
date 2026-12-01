function Get-LocalAdminMemberData {
    <#
    .SYNOPSIS
        Lists members of the local Administrators group on the computer it runs on. Read-only.

    .DESCRIPTION
        Collector for Get-LocalAdminAudit. Tries three methods in order and records which one worked:

          1. Get-LocalGroupMember. Fast and structured, but it throws for the whole group when a
             member's SID cannot be resolved (for example a deleted domain account, an Entra ID
             role SID on an Entra-joined device, or after the computer has lost its domain
             trust). The error is typically "Failed to compare two elements in the array" or
             error 1789.
          2. ADSI (WinNT provider). Returns unresolvable SIDs instead of failing.
          3. net.exe localgroup. Last resort; text output, names only.

        The group is looked up by its well-known SID (S-1-5-32-544), so this works on
        non-English Windows where the group has a localized name.

        Remote execution sends this function together with Get-LocalGroupMemberAdsi,
        Invoke-NetLocalGroup and ConvertFrom-NetLocalGroupOutput.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $groupSid = 'S-1-5-32-544'
    $groupName = 'Administrators'
    $notes = New-Object -TypeName 'System.Collections.Generic.List[string]'

    try {
        $account = ([System.Security.Principal.SecurityIdentifier]::new($groupSid)).Translate([System.Security.Principal.NTAccount])
        $groupName = $account.Value.Split('\')[-1]
    }
    catch {
        $notes.Add("Could not translate $groupSid to a group name; using '$groupName'.")
    }

    $members = @()
    $method = $null

    try {
        $members = @(Get-LocalGroupMember -SID $groupSid -ErrorAction Stop | ForEach-Object {
                [pscustomobject]@{
                    Name            = [string]$_.Name
                    SID             = [string]$_.SID
                    ObjectClass     = [string]$_.ObjectClass
                    PrincipalSource = [string]$_.PrincipalSource
                }
            })
        $method = 'Get-LocalGroupMember'
    }
    catch {
        $notes.Add("Get-LocalGroupMember failed, using fallback: $($_.Exception.Message)")
    }

    if (-not $method) {
        try {
            $members = @(Get-LocalGroupMemberAdsi -GroupName $groupName -ErrorAction Stop)
            $method = 'ADSI'
        }
        catch {
            $notes.Add("ADSI query failed, using fallback: $($_.Exception.Message)")
        }
    }

    if (-not $method) {
        try {
            $output = Invoke-NetLocalGroup -GroupName $groupName -ErrorAction Stop
            $members = @(ConvertFrom-NetLocalGroupOutput -InputObject $output -ComputerName $env:COMPUTERNAME)
            $method = 'net localgroup'
        }
        catch {
            $notes.Add("net localgroup failed: $($_.Exception.Message)")
        }
    }

    [pscustomobject]@{
        LocalName = $env:COMPUTERNAME
        GroupName = $groupName
        Method    = $method
        Members   = $members
        Notes     = $notes.ToArray()
    }
}
