function Get-EndpointHealth {
    <#
    .SYNOPSIS
        Reports BitLocker, disk, patch, reboot and uptime health for one or more Windows computers.

    .DESCRIPTION
        Collects a point-in-time health snapshot and evaluates it against simple thresholds.
        Checks performed (all read-only):

          - BitLocker protection status of the system drive (Get-BitLockerVolume, falling back
            to the Win32_EncryptableVolume CIM class)
          - System drive size, free space and free percentage
          - Physical disk health (Get-PhysicalDisk, falling back to Win32_DiskDrive status)
          - Date of the most recently installed update (Win32_QuickFixEngineering)
          - Pending reboot: Component Based Servicing (RebootPending, RebootInProgress,
            PackagesPending), Windows Update RebootRequired, a pending computer rename, and a
            pending domain join (Netlogon JoinDomain or AvoidSpnSet)
          - Pending file rename operations, reported in PendingFileRename only (see
            -IncludePendingFileRename)
          - Last boot time and uptime

        The local computer (its names, localhost, or a loopback or local IP address) is queried
        directly. Remote computers are queried in parallel through
        Invoke-Command (WinRM); nothing needs to be installed on them. A computer that cannot be
        reached still produces a result with Status 'Unreachable', so fleet reports show gaps.

        Status is one of:
          OK          every check ran and passed
          Attention   at least one check failed (see Issues)
          Incomplete  no failures, but some checks could not run (see Notes)
          Unreachable the computer could not be queried

    .PARAMETER ComputerName
        Computers to query. Defaults to the local computer. Accepts pipeline input, including
        objects with a Name or DNSHostName property (for example from Get-ADComputer).

    .PARAMETER Credential
        Credential for remote connections. Not used for the local computer.

    .PARAMETER MinimumFreePercent
        Free space on the system drive below this percentage is reported as an issue. Default 15.

    .PARAMETER MaximumPatchAgeDays
        A most recent update older than this many days is reported as an issue. Default 35.

    .PARAMETER MaximumUptimeDays
        Uptime longer than this many days is reported as an issue. Default 30.

    .PARAMETER IncludePendingFileRename
        Count PendingFileRenameOperations as a pending-reboot reason. Off by default because
        installers, antivirus and cleanup tasks leave delete-on-reboot entries there on most
        machines, so the value alone would mark healthy computers as needing attention.

    .PARAMETER ThrottleLimit
        Maximum number of concurrent remote connections. Default 32.

    .EXAMPLE
        Get-EndpointHealth

        Checks the local computer. Run elevated to include BitLocker status.

    .EXAMPLE
        Get-Content .\computers.txt | Get-EndpointHealth -Credential (Get-Credential) |
            Where-Object Status -ne 'OK' | Select-Object ComputerName, Status, Issues

        Checks a list of computers and shows only the ones that need attention.

    .EXAMPLE
        Get-EndpointHealth -ComputerName WKS-01, WKS-02 | Export-EndpointHealthReport -Path C:\Reports

        Writes CSV and HTML reports for two computers.

    .OUTPUTS
        WinAdminToolkit.EndpointHealth

    .NOTES
        BitLocker status requires elevation (locally) or administrative rights on the target.
        Win32_QuickFixEngineering reports servicing-stack and cumulative updates, not Defender
        definition or driver updates.
    #>
    [CmdletBinding()]
    [OutputType('WinAdminToolkit.EndpointHealth')]
    param(
        [Parameter(Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('CN', 'Name', 'DNSHostName')]
        [ValidateNotNullOrEmpty()]
        [string[]]$ComputerName = $env:COMPUTERNAME,

        [System.Management.Automation.PSCredential]
        [System.Management.Automation.Credential()]
        $Credential = [System.Management.Automation.PSCredential]::Empty,

        [ValidateRange(0, 100)]
        [double]$MinimumFreePercent = 15,

        [ValidateRange(1, 3650)]
        [int]$MaximumPatchAgeDays = 35,

        [ValidateRange(1, 3650)]
        [int]$MaximumUptimeDays = 30,

        [switch]$IncludePendingFileRename,

        [ValidateRange(1, 1024)]
        [int]$ThrottleLimit = 32
    )

    begin {
        $targets = New-Object -TypeName 'System.Collections.Generic.List[string]'
    }

    process {
        foreach ($name in $ComputerName) {
            $targets.Add($name)
        }
    }

    end {
        $collectorParameters = @{
            ComputerName  = $targets.ToArray()
            FunctionName  = 'Get-EndpointHealthData'
            Credential    = $Credential
            ThrottleLimit = $ThrottleLimit
        }

        foreach ($envelope in Invoke-ToolkitCollector @collectorParameters) {
            ConvertTo-EndpointHealthResult -Envelope $envelope -MinimumFreePercent $MinimumFreePercent `
                -MaximumPatchAgeDays $MaximumPatchAgeDays -MaximumUptimeDays $MaximumUptimeDays `
                -IncludePendingFileRename:$IncludePendingFileRename
        }
    }
}
