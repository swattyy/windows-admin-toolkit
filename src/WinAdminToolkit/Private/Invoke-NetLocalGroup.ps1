function Invoke-NetLocalGroup {
    <#
    .SYNOPSIS
        Runs 'net.exe localgroup <name>' and returns its output lines.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$GroupName
    )

    $output = & "$env:SystemRoot\System32\net.exe" localgroup $GroupName 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "net.exe localgroup exited with code ${LASTEXITCODE}: $($output -join ' ')"
    }
    $output | ForEach-Object { [string]$_ }
}
