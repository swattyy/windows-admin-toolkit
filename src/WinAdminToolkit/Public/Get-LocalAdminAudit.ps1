function Get-LocalAdminAudit {
    <#
    .SYNOPSIS
        Lists local Administrators group members and flags anything not on an allowlist.

    .DESCRIPTION
        Enumerates the local Administrators group (found by its well-known SID, so localized
        group names work) and returns one object per member with a Status of:

          Allowed      matches the allowlist (by name, or by SID for entries starting with S-1-)
          Unexpected   not on the allowlist; review and remove if it is not needed
          Orphaned     an account SID (S-1-5-21-...) that no longer resolves, usually a deleted
                       domain or local account; verify before removing
          Unresolved   any other SID that does not resolve on the computer, such as the Entra ID
                       (S-1-12-1-...) role SIDs that Entra join adds; often legitimate, verify in
                       Entra ID before removing
          Error        the group could not be read by any method
          Unreachable  the computer could not be queried

        Entries you pass in -Allowlist are checked first, so an allowlisted SID is Allowed even
        if it does not resolve.

        Get-LocalGroupMember fails for the entire group when any member SID cannot be resolved.
        When that happens this command falls back to ADSI, then to 'net localgroup', and reports
        which method was used in the Method property.

        Nothing is changed. Use the output to drive cleanup through your normal change process.

    .PARAMETER ComputerName
        Computers to audit. Defaults to the local computer. Accepts pipeline input.

    .PARAMETER Allowlist
        Members that are expected in the group. Each entry is matched with -like, so wildcards work:

          'CONTOSO\Workstation Admins'   a specific domain group
          '*\Domain Admins'              Domain Admins from any domain
          '.\LocalAdmin'                 a local account; '.' is replaced with each target's name
          'S-1-12-1-*'                   entries starting with S-1- are matched against the SID

    .PARAMETER NoDefaultAllowlist
        By default the built-in Administrator account (RID 500) and the Domain Admins group
        (RID 512) are treated as allowed when their SIDs resolve. Use this switch to require that
        they are listed explicitly.

    .PARAMETER UnexpectedOnly
        Return only members whose Status is not Allowed.

    .PARAMETER Credential
        Credential for remote connections.

    .PARAMETER ThrottleLimit
        Maximum number of concurrent remote connections. Default 32.

    .EXAMPLE
        Get-LocalAdminAudit

        Lists local administrators on this computer. Does not require elevation.

    .EXAMPLE
        Get-Content .\computers.txt |
            Get-LocalAdminAudit -Allowlist 'CONTOSO\Workstation Admins', '.\LapsAdmin' -UnexpectedOnly |
            Export-Csv .\unexpected-admins.csv -NoTypeInformation

        Builds a review list of unexpected, orphaned and unresolved administrators across a set
        of computers.

    .OUTPUTS
        WinAdminToolkit.LocalAdminMember
    #>
    [CmdletBinding()]
    [OutputType('WinAdminToolkit.LocalAdminMember')]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('CN', 'Name', 'DNSHostName')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = $env:COMPUTERNAME,

        [string[]]$Allowlist = @(),

        [switch]$NoDefaultAllowlist,

        [switch]$UnexpectedOnly,

        [System.Management.Automation.PSCredential]
        [System.Management.Automation.Credential()]
        $Credential = [System.Management.Automation.PSCredential]::Empty,

        [ValidateRange(1, 1024)]
        [int]$ThrottleLimit = 32
    )

    begin {
        $targets = New-Object -TypeName 'System.Collections.Generic.List[string]'
        $patterns = @($Allowlist | Where-Object { $_ })
        # Built-in Administrator (RID 500) and Domain Admins (RID 512). These defaults only apply
        # to members that resolve, so an orphaned RID 500/512 SID from an old domain still shows.
        $defaultPatterns = if ($NoDefaultAllowlist) { @() } else { @('S-1-5-21-*-500', 'S-1-5-21-*-512') }

        $matchesAny = {
            param([string[]]$PatternList, [string]$MemberName, [string]$MemberSid)
            foreach ($pattern in $PatternList) {
                $target = if ($pattern -like 'S-1-*') { $MemberSid } else { $MemberName }
                if ($target -and ($target -like $pattern)) {
                    return $true
                }
            }
            $false
        }
    }

    process {
        foreach ($name in $ComputerName) {
            $targets.Add($name)
        }
    }

    end {
        $collectorParameters = @{
            ComputerName  = $targets.ToArray()
            FunctionName  = 'Get-LocalAdminMemberData'
            Dependency    = @('Get-LocalGroupMemberAdsi', 'Invoke-NetLocalGroup', 'ConvertFrom-NetLocalGroupOutput')
            Credential    = $Credential
            ThrottleLimit = $ThrottleLimit
        }

        foreach ($envelope in Invoke-ToolkitCollector @collectorParameters) {
            $data = $envelope.Data

            if (-not $envelope.Succeeded -or -not $data.Method) {
                $status = if ($envelope.Succeeded) { 'Error' } else { 'Unreachable' }
                $notes = if ($envelope.Succeeded) { @($data.Notes) } else { @($envelope.ErrorMessage) }
                [pscustomobject]@{
                    PSTypeName      = 'WinAdminToolkit.LocalAdminMember'
                    ComputerName    = $envelope.ComputerName
                    Group           = if ($data) { $data.GroupName } else { $null }
                    Member          = $null
                    SID             = $null
                    ObjectClass     = $null
                    PrincipalSource = $null
                    Status          = $status
                    Method          = $null
                    Notes           = $notes
                }
                continue
            }

            $localName = if ($data.LocalName) { [string]$data.LocalName } else { [string]$envelope.ComputerName }
            $expanded = @($patterns | ForEach-Object { $_ -replace '^\.\\', "$localName\" })

            foreach ($member in @($data.Members)) {
                if (-not $member) { continue }

                $memberName = [string]$member.Name
                $memberSid = [string]$member.SID
                if (-not $memberSid -and $memberName -match '^S-1-\d+(-\d+)+$') {
                    $memberSid = $memberName
                }
                # A member whose name is still a raw SID could not be translated to an account.
                $isUnresolved = $memberName -match '^S-1-\d+(-\d+)+$'

                $status = if (& $matchesAny $expanded $memberName $memberSid) { 'Allowed' }
                elseif ($isUnresolved -and $memberSid -like 'S-1-5-21-*') { 'Orphaned' }
                elseif ($isUnresolved) { 'Unresolved' }
                elseif (& $matchesAny $defaultPatterns $memberName $memberSid) { 'Allowed' }
                else { 'Unexpected' }
                if ($UnexpectedOnly -and $status -eq 'Allowed') {
                    continue
                }

                [pscustomobject]@{
                    PSTypeName      = 'WinAdminToolkit.LocalAdminMember'
                    ComputerName    = $envelope.ComputerName
                    Group           = $data.GroupName
                    Member          = $memberName
                    SID             = $memberSid
                    ObjectClass     = $member.ObjectClass
                    PrincipalSource = $member.PrincipalSource
                    Status          = $status
                    Method          = $data.Method
                    Notes           = @($data.Notes)
                }
            }
        }
    }
}
