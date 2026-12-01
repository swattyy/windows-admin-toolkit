function Get-EndpointHealthData {
    <#
    .SYNOPSIS
        Collects raw health facts from the computer it runs on. Read-only.

    .DESCRIPTION
        Collector for Get-EndpointHealth. It must stay self-contained (no calls to other
        module functions) because Invoke-ToolkitCollector sends its text to remote computers.
        Every check is isolated: a failure is recorded in Notes and the remaining checks still run.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param()

    $notes = New-Object -TypeName 'System.Collections.Generic.List[string]'

    # Operating system, uptime, system drive letter
    $os = $null
    try {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
    }
    catch {
        $notes.Add("Operating system query failed: $($_.Exception.Message)")
    }

    $systemDrive = if ($os -and $os.SystemDrive) { [string]$os.SystemDrive } else { [string]$env:SystemDrive }
    $lastBoot = $null
    $uptimeDays = $null
    if ($os -and $os.LastBootUpTime) {
        $lastBoot = [datetime]$os.LastBootUpTime
        $uptimeDays = [math]::Round(((Get-Date) - $lastBoot).TotalDays, 1)
    }

    # System drive capacity
    $sizeGB = $null
    $freeGB = $null
    $freePercent = $null
    try {
        $volume = Get-CimInstance -ClassName Win32_LogicalDisk -Filter "DeviceID='$systemDrive'" -ErrorAction Stop
        if ($volume -and $volume.Size) {
            $sizeGB = [math]::Round($volume.Size / 1GB, 1)
            $freeGB = [math]::Round($volume.FreeSpace / 1GB, 1)
            $freePercent = [math]::Round(($volume.FreeSpace / $volume.Size) * 100, 1)
        }
        else {
            $notes.Add("System drive $systemDrive was not found.")
        }
    }
    catch {
        $notes.Add("Disk space query failed: $($_.Exception.Message)")
    }

    # BitLocker on the system drive. Both sources need elevation.
    $bitLockerProtection = 'Unknown'
    $bitLockerVolumeStatus = $null
    $bitLockerPercent = $null
    try {
        $blv = Get-BitLockerVolume -MountPoint $systemDrive -ErrorAction Stop
        $bitLockerProtection = [string]$blv.ProtectionStatus
        $bitLockerVolumeStatus = [string]$blv.VolumeStatus
        $bitLockerPercent = $blv.EncryptionPercentage
    }
    catch {
        $firstError = $_.Exception.Message.Trim()
        try {
            $encryptable = Get-CimInstance -Namespace 'root/cimv2/Security/MicrosoftVolumeEncryption' `
                -ClassName Win32_EncryptableVolume -Filter "DriveLetter='$systemDrive'" -ErrorAction Stop
            if ($encryptable) {
                $bitLockerProtection = switch ([int]$encryptable.ProtectionStatus) {
                    0 { 'Off' }
                    1 { 'On' }
                    default { 'Unknown' }
                }
            }
            else {
                $notes.Add("BitLocker: no encryptable volume found for $systemDrive.")
            }
        }
        catch {
            $notes.Add("BitLocker status unavailable (run elevated): $firstError")
        }
    }

    # Physical disk health, with a SMART-status fallback for older systems
    $diskHealth = 'Unknown'
    $physicalDisks = @()
    $diskHealthNoted = $false
    try {
        $disks = @(Get-PhysicalDisk -ErrorAction Stop)
        $states = @(foreach ($disk in $disks) {
                switch ([string]$disk.HealthStatus) {
                    '0' { 'Healthy' }
                    '1' { 'Warning' }
                    '2' { 'Unhealthy' }
                    '5' { 'Unknown' }
                    default { [string]$disk.HealthStatus }
                }
            })
        $physicalDisks = @(for ($i = 0; $i -lt $disks.Count; $i++) {
                '{0} ({1}): {2}' -f $disks[$i].FriendlyName, $disks[$i].MediaType, $states[$i]
            })
        if ($states -contains 'Unhealthy') { $diskHealth = 'Unhealthy' }
        elseif ($states -contains 'Warning') { $diskHealth = 'Warning' }
        elseif ($states.Count -gt 0 -and @($states | Where-Object { $_ -ne 'Healthy' }).Count -eq 0) { $diskHealth = 'Healthy' }
    }
    catch {
        try {
            $drives = @(Get-CimInstance -ClassName Win32_DiskDrive -ErrorAction Stop)
            $states = @(foreach ($drive in $drives) {
                    switch ([string]$drive.Status) {
                        'OK' { 'Healthy' }
                        'Pred Fail' { 'Unhealthy' }
                        'Error' { 'Unhealthy' }
                        'NonRecover' { 'Unhealthy' }
                        'Degraded' { 'Warning' }
                        'Stressed' { 'Warning' }
                        default { 'Unknown' }
                    }
                })
            $physicalDisks = @(for ($i = 0; $i -lt $drives.Count; $i++) {
                    '{0}: {1}' -f $drives[$i].Model, $states[$i]
                })
            if ($states -contains 'Unhealthy') { $diskHealth = 'Unhealthy' }
            elseif ($states -contains 'Warning') { $diskHealth = 'Warning' }
            elseif ($states.Count -gt 0 -and @($states | Where-Object { $_ -ne 'Healthy' }).Count -eq 0) { $diskHealth = 'Healthy' }
        }
        catch {
            $notes.Add("Disk health unavailable: $($_.Exception.Message)")
            $diskHealthNoted = $true
        }
    }
    if ($diskHealth -eq 'Unknown' -and -not $diskHealthNoted) {
        if ($physicalDisks.Count -eq 0) {
            $notes.Add('Disk health unknown: no physical disks were reported.')
        }
        else {
            $notes.Add('Disk health unknown: at least one disk did not report a health state.')
        }
    }

    # Most recent installed update (Win32_QuickFixEngineering lists servicing packages)
    $lastUpdate = $null
    $lastHotFixId = $null
    try {
        $hotFixes = @(Get-CimInstance -ClassName Win32_QuickFixEngineering -ErrorAction Stop)
        $dated = @(foreach ($hotFix in $hotFixes) {
                $installed = $null
                if ($hotFix.InstalledOn -is [datetime]) {
                    $installed = $hotFix.InstalledOn
                }
                elseif ($hotFix.InstalledOn) {
                    $parsed = [datetime]::MinValue
                    $ok = [datetime]::TryParse([string]$hotFix.InstalledOn, [System.Globalization.CultureInfo]::InvariantCulture,
                        [System.Globalization.DateTimeStyles]::AssumeLocal, [ref]$parsed)
                    if ($ok) { $installed = $parsed }
                }
                if ($installed) {
                    [pscustomobject]@{ HotFixID = [string]$hotFix.HotFixID; InstalledOn = $installed }
                }
            })
        if ($dated.Count -gt 0) {
            $newest = @($dated | Sort-Object -Property InstalledOn -Descending)[0]
            $lastUpdate = $newest.InstalledOn
            $lastHotFixId = $newest.HotFixID
        }
        else {
            $notes.Add('No installed update with a readable install date was found.')
        }
    }
    catch {
        $notes.Add("Update history query failed: $($_.Exception.Message)")
    }

    # Pending reboot indicators. Each key below exists only while a restart is outstanding.
    $rebootReasons = New-Object -TypeName 'System.Collections.Generic.List[string]'
    $rebootKeys = [ordered]@{
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'    = 'Component Based Servicing'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootInProgress' = 'Component Based Servicing reboot in progress'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending'  = 'Component Based Servicing packages pending'
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'   = 'Windows Update'
        'HKLM:\SYSTEM\CurrentControlSet\Services\Netlogon\JoinDomain'                                = 'Domain join'
        'HKLM:\SYSTEM\CurrentControlSet\Services\Netlogon\AvoidSpnSet'                               = 'Domain join (SPN update)'
    }
    foreach ($key in $rebootKeys.Keys) {
        if (Test-Path -Path $key) {
            $rebootReasons.Add($rebootKeys[$key])
        }
    }

    # A rename takes effect at the next restart: the configured name differs from the active one.
    $computerNameKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName'
    $activeName = Get-ItemProperty -Path "$computerNameKey\ActiveComputerName" -Name 'ComputerName' -ErrorAction SilentlyContinue
    $pendingName = Get-ItemProperty -Path "$computerNameKey\ComputerName" -Name 'ComputerName' -ErrorAction SilentlyContinue
    if ($activeName -and $pendingName -and $activeName.ComputerName -and $pendingName.ComputerName -and
        $activeName.ComputerName -ne $pendingName.ComputerName) {
        $rebootReasons.Add("Computer rename to $($pendingName.ComputerName)")
    }

    # PendingFileRenameOperations is reported separately. Installers, AV and cleanup tasks leave
    # delete-on-reboot entries here constantly, so on its own it is weak evidence of a needed restart.
    $sessionManager = Get-ItemProperty -Path 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' `
        -Name 'PendingFileRenameOperations' -ErrorAction SilentlyContinue
    $pendingFileRename = [bool]($sessionManager -and @($sessionManager.PendingFileRenameOperations | Where-Object { $_ }).Count -gt 0)

    [pscustomobject]@{
        OSName                     = if ($os) { [string]$os.Caption } else { $null }
        OSVersion                  = if ($os) { [string]$os.Version } else { $null }
        LastBootTime               = $lastBoot
        UptimeDays                 = $uptimeDays
        SystemDrive                = $systemDrive
        SystemDriveSizeGB          = $sizeGB
        SystemDriveFreeGB          = $freeGB
        SystemDriveFreePercent     = $freePercent
        BitLockerProtection        = $bitLockerProtection
        BitLockerVolumeStatus      = $bitLockerVolumeStatus
        BitLockerEncryptionPercent = $bitLockerPercent
        DiskHealth                 = $diskHealth
        PhysicalDisks              = $physicalDisks
        LastUpdateInstalled        = $lastUpdate
        LastHotFixId               = $lastHotFixId
        PendingRebootReasons       = $rebootReasons.ToArray()
        PendingFileRename          = $pendingFileRename
        Notes                      = $notes.ToArray()
    }
}
