function Test-RemoteDesktopSession {
    <#
    .SYNOPSIS
        Returns $true when the current PowerShell process runs in a Remote Desktop session.

    .DESCRIPTION
        Two signals are combined, and either one is enough:

          - SM_REMOTESESSION (SystemInformation.TerminalServerSession), which Windows reports for
            the session the process belongs to.
          - The SESSIONNAME environment variable (RDP-Tcp#N). It is copied into the process
            environment at start-up, so it is missing in processes started without the logon
            environment and is not updated after a console/RDP reconnect; it is only a fallback.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if ("$env:SESSIONNAME" -like 'RDP-*') {
        return $true
    }

    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        return [bool][System.Windows.Forms.SystemInformation]::TerminalServerSession
    }
    catch {
        Write-Verbose "SM_REMOTESESSION unavailable: $($_.Exception.Message)"
        return $false
    }
}
