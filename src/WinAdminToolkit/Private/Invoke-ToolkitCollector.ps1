function Invoke-ToolkitCollector {
    <#
    .SYNOPSIS
        Runs a private collector function locally, or on remote computers through Invoke-Command.

    .DESCRIPTION
        Collector functions gather raw facts from one computer and return a single object.
        For the local computer the collector is called directly. For remote computers the
        collector and the helper functions it depends on are serialized into one script block,
        so nothing has to be installed on the target, and Invoke-Command fans the work out in
        parallel (up to ThrottleLimit connections).

        Every requested computer yields exactly one envelope object with the properties
        ComputerName, Succeeded, Data and ErrorMessage, so callers can report unreachable
        computers instead of silently dropping them.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string[]]$ComputerName,

        [Parameter(Mandatory)]
        [string]$FunctionName,

        [string[]]$Dependency = @(),

        [hashtable]$Parameters = @{},

        [System.Management.Automation.PSCredential]
        [System.Management.Automation.Credential()]
        $Credential = [System.Management.Automation.PSCredential]::Empty,

        [ValidateRange(1, 1024)]
        [int]$ThrottleLimit = 32
    )

    $remote = New-Object -TypeName 'System.Collections.Generic.List[string]'

    foreach ($name in $ComputerName) {
        if (-not (Test-IsLocalComputer -ComputerName $name)) {
            $remote.Add($name)
            continue
        }

        try {
            $data = & $FunctionName @Parameters
            [pscustomobject]@{
                ComputerName = $env:COMPUTERNAME
                Succeeded    = $true
                Data         = $data
                ErrorMessage = $null
            }
        }
        catch {
            [pscustomobject]@{
                ComputerName = $env:COMPUTERNAME
                Succeeded    = $false
                Data         = $null
                ErrorMessage = $_.Exception.Message
            }
        }
    }

    if ($remote.Count -eq 0) {
        return
    }

    # Rebuild the collector and its helpers as plain text so the remote side needs no module.
    $definitions = foreach ($functionToSend in @($Dependency) + @($FunctionName)) {
        $command = Get-Command -Name $functionToSend -CommandType Function -ErrorAction Stop
        "function $functionToSend {`n$($command.Definition)`n}"
    }
    $bootstrap = @(
        '$collectorParameters = $args[0]'
        'if ($null -eq $collectorParameters) { $collectorParameters = @{} }'
        "$FunctionName @collectorParameters"
    ) -join "`n"
    $scriptBlock = [scriptblock]::Create((@($definitions) + $bootstrap) -join "`n`n")

    $invokeParameters = @{
        ComputerName  = $remote.ToArray()
        ScriptBlock   = $scriptBlock
        ArgumentList  = @($Parameters)
        ThrottleLimit = $ThrottleLimit
        ErrorAction   = 'SilentlyContinue'
        ErrorVariable = 'remoteErrors'
    }
    if ($Credential -ne [System.Management.Automation.PSCredential]::Empty) {
        $invokeParameters['Credential'] = $Credential
    }

    $remoteErrors = @()
    $results = @(Invoke-Command @invokeParameters)

    foreach ($name in $remote) {
        # Avoid Select-Object -First here: it stops the pipeline with an exception that leaks into
        # callers' -ErrorVariable on Windows PowerShell 5.1.
        $found = @($results | Where-Object { $_.PSComputerName -eq $name })
        if ($found.Count -gt 0) {
            [pscustomobject]@{
                ComputerName = $name
                Succeeded    = $true
                Data         = $found[0]
                ErrorMessage = $null
            }
            continue
        }

        $message = Get-CollectorErrorMessage -ErrorRecord $remoteErrors -ComputerName $name -RequestedComputerName $remote.ToArray()
        if (-not $message) {
            $message = 'No data returned. The computer may be offline, WinRM may be disabled, or access was denied.'
        }

        [pscustomobject]@{
            ComputerName = $name
            Succeeded    = $false
            Data         = $null
            ErrorMessage = $message
        }
    }
}
