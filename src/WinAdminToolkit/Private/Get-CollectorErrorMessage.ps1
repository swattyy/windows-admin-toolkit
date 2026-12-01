function Get-CollectorErrorMessage {
    <#
    .SYNOPSIS
        Picks the error message that belongs to one computer from the errors of a fan-out
        Invoke-Command. Returns nothing when no error belongs to it.

    .DESCRIPTION
        Errors raised inside the remote script block carry the computer in
        OriginInfo.PSComputerName; connection failures carry it in TargetObject. Both are compared
        exactly first. Only when no record identifies the computer does it look for the name as a
        whole word in the message text, skipping records that belong to another requested computer,
        so WKS-1 is never given the error for WKS-10 or WKS-1.contoso.com.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$ErrorRecord,

        [Parameter(Mandatory)]
        [string]$ComputerName,

        [string[]]$RequestedComputerName = @()
    )

    $records = @($ErrorRecord | Where-Object { $null -ne $_ })

    $ownerOf = {
        param($Record)
        $originProperty = $Record.PSObject.Properties['OriginInfo']
        if ($originProperty -and $originProperty.Value -and $originProperty.Value.PSComputerName) {
            return [string]$originProperty.Value.PSComputerName
        }
        [string]$Record.TargetObject
    }
    $messageOf = {
        param($Record)
        if ($Record.Exception -and $Record.Exception.Message) { [string]$Record.Exception.Message } else { [string]$Record }
    }

    foreach ($record in $records) {
        if ((& $ownerOf $record) -eq $ComputerName) {
            return (& $messageOf $record)
        }
    }

    # Whole-word match: not preceded by a name character, not followed by one or by ".<label>".
    $pattern = '(?<![\w.-]){0}(?![\w-]|\.\w)' -f [regex]::Escape($ComputerName)
    foreach ($record in $records) {
        $owner = & $ownerOf $record
        if ($owner -and $RequestedComputerName -contains $owner) {
            continue
        }
        $message = & $messageOf $record
        if ($message -match $pattern) {
            return $message
        }
    }
}
