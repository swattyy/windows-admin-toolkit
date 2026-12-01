function ConvertFrom-NetLocalGroupOutput {
    <#
    .SYNOPSIS
        Parses 'net localgroup <name>' output into member objects.

    .DESCRIPTION
        Members are the non-empty lines between the dashed separator and the final status line
        ("The command completed successfully." in English; localized elsewhere, so it is
        identified by position, not text). Local accounts are listed without a prefix and get
        the computer name added. A best-effort SID lookup is attempted for each name.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [AllowEmptyCollection()]
        [string[]]$InputObject,

        [Parameter(Mandatory)]
        [string]$ComputerName
    )

    $afterSeparator = $false
    $lines = New-Object -TypeName 'System.Collections.Generic.List[string]'
    foreach ($line in $InputObject) {
        if (-not $afterSeparator) {
            if ($line -match '^-{10,}\s*$') { $afterSeparator = $true }
            continue
        }
        if (-not [string]::IsNullOrWhiteSpace($line)) {
            $lines.Add($line.Trim())
        }
    }

    if (-not $afterSeparator) {
        throw 'Unrecognized net localgroup output: separator line not found.'
    }

    # The last non-empty line is the status message, not a member.
    for ($i = 0; $i -lt $lines.Count - 1; $i++) {
        $entry = $lines[$i]
        $isSid = $entry -match '^S-1-\d+(-\d+)+$'
        $name = if ($isSid -or $entry.Contains('\')) { $entry } else { '{0}\{1}' -f $ComputerName, $entry }

        $sid = $null
        if ($isSid) {
            $sid = $entry
        }
        else {
            try {
                $sid = ([System.Security.Principal.NTAccount]::new($name)).Translate([System.Security.Principal.SecurityIdentifier]).Value
            }
            catch {
                Write-Verbose "Could not resolve a SID for '$name'."
            }
        }

        $source = if ($isSid -and $entry -like 'S-1-12-1-*') { 'AzureAD' }
        elseif ($isSid) { 'Unknown' }
        elseif ($name -like "$ComputerName\*") { 'Local' }
        elseif ($name -like 'AzureAD\*') { 'AzureAD' }
        else { 'ActiveDirectory' }

        [pscustomobject]@{
            Name            = $name
            SID             = $sid
            ObjectClass     = 'Unknown'
            PrincipalSource = $source
        }
    }
}
