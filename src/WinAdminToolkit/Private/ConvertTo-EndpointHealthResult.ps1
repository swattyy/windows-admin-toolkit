function ConvertTo-EndpointHealthResult {
    <#
    .SYNOPSIS
        Turns a collector envelope into a WinAdminToolkit.EndpointHealth object and evaluates thresholds.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Envelope,

        [Parameter(Mandatory)]
        [double]$MinimumFreePercent,

        [Parameter(Mandatory)]
        [int]$MaximumPatchAgeDays,

        [Parameter(Mandatory)]
        [int]$MaximumUptimeDays,

        [switch]$IncludePendingFileRename
    )

    $data = $Envelope.Data
    $issues = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $notes = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $rebootReasons = New-Object -TypeName 'System.Collections.Generic.List[string]'

    if (-not $Envelope.Succeeded) {
        $notes.Add([string]$Envelope.ErrorMessage)
        $data = [pscustomobject]@{}
    }
    else {
        foreach ($note in @($data.Notes)) {
            if ($note) { $notes.Add([string]$note) }
        }

        if ($data.BitLockerProtection -eq 'Off') {
            $detail = if ($data.BitLockerVolumeStatus -eq 'FullyEncrypted') { ' (volume is encrypted but protection is suspended)' } else { '' }
            $issues.Add("BitLocker protection is off on $($data.SystemDrive)$detail.")
        }

        if ($null -ne $data.SystemDriveFreePercent -and $data.SystemDriveFreePercent -lt $MinimumFreePercent) {
            $issues.Add("System drive free space is $($data.SystemDriveFreePercent)% (minimum $MinimumFreePercent%).")
        }

        if ($data.DiskHealth -eq 'Warning' -or $data.DiskHealth -eq 'Unhealthy') {
            $issues.Add("Physical disk health is $($data.DiskHealth).")
        }

        if ($data.LastUpdateInstalled) {
            $patchAge = [int][math]::Floor(((Get-Date) - [datetime]$data.LastUpdateInstalled).TotalDays)
            if ($patchAge -gt $MaximumPatchAgeDays) {
                $issues.Add("Last update was installed $patchAge days ago (maximum $MaximumPatchAgeDays).")
            }
        }

        foreach ($reason in @($data.PendingRebootReasons)) {
            if ($reason) { $rebootReasons.Add([string]$reason) }
        }
        if ($IncludePendingFileRename -and $data.PendingFileRename) {
            $rebootReasons.Add('Pending file rename operations')
        }
        if ($rebootReasons.Count -gt 0) {
            $issues.Add("Reboot pending: $($rebootReasons -join ', ').")
        }

        if ($null -ne $data.UptimeDays -and $data.UptimeDays -gt $MaximumUptimeDays) {
            $issues.Add("Uptime is $($data.UptimeDays) days (maximum $MaximumUptimeDays).")
        }
    }

    $status = if (-not $Envelope.Succeeded) { 'Unreachable' }
    elseif ($issues.Count -gt 0) { 'Attention' }
    elseif ($notes.Count -gt 0) { 'Incomplete' }
    else { 'OK' }

    [pscustomobject]@{
        PSTypeName                 = 'WinAdminToolkit.EndpointHealth'
        ComputerName               = $Envelope.ComputerName
        Status                     = $status
        OSName                     = $data.OSName
        OSVersion                  = $data.OSVersion
        LastBootTime               = $data.LastBootTime
        UptimeDays                 = $data.UptimeDays
        SystemDrive                = $data.SystemDrive
        SystemDriveSizeGB          = $data.SystemDriveSizeGB
        SystemDriveFreeGB          = $data.SystemDriveFreeGB
        SystemDriveFreePercent     = $data.SystemDriveFreePercent
        BitLockerProtection        = $data.BitLockerProtection
        BitLockerVolumeStatus      = $data.BitLockerVolumeStatus
        BitLockerEncryptionPercent = $data.BitLockerEncryptionPercent
        DiskHealth                 = $data.DiskHealth
        PhysicalDisks              = @($data.PhysicalDisks | Where-Object { $_ })
        LastUpdateInstalled        = $data.LastUpdateInstalled
        LastHotFixId               = $data.LastHotFixId
        PendingReboot              = if ($Envelope.Succeeded) { $rebootReasons.Count -gt 0 } else { $null }
        PendingRebootReasons       = $rebootReasons.ToArray()
        PendingFileRename          = $data.PendingFileRename
        Issues                     = $issues.ToArray()
        Notes                      = $notes.ToArray()
        CollectedAt                = Get-Date
    }
}
