function Export-EndpointHealthReport {
    <#
    .SYNOPSIS
        Writes Get-EndpointHealth results to a CSV file and a standalone HTML report.

    .DESCRIPTION
        Collects all pipeline input, then writes:

          - <BaseName>.csv   one row per computer; array properties (Issues, Notes, PhysicalDisks,
                             PendingRebootReasons) are joined with '; ' so the file opens cleanly
                             in Excel or imports with Import-Csv
          - <BaseName>.html  a single self-contained page (inline CSS, no scripts, no external
                             resources) with a status summary and one row per computer

        Several values come from the audited computers (OS name, disk models, error text), so
        neither file trusts them. Every value in the HTML report is HTML-encoded. In the CSV, a
        text value that starts with =, +, -, @, a tab or a carriage return is prefixed with a
        single quote so Excel and other spreadsheet programs show it as text instead of running
        it as a formula (CSV injection). Numbers are written unchanged.

        The output directory is created if it does not exist. Supports -WhatIf and -Confirm.

    .PARAMETER InputObject
        Objects from Get-EndpointHealth.

    .PARAMETER Path
        Output directory. Defaults to the current location.

    .PARAMETER BaseName
        File name without extension. Defaults to EndpointHealth-<yyyyMMdd-HHmmss>.

    .PARAMETER Format
        Csv, Html, or both (default).

    .PARAMETER Title
        Heading and page title for the HTML report.

    .EXAMPLE
        Get-EndpointHealth | Export-EndpointHealthReport

        Writes EndpointHealth-<timestamp>.csv and .html to the current directory.

    .EXAMPLE
        Get-Content .\computers.txt | Get-EndpointHealth |
            Export-EndpointHealthReport -Path D:\Reports -BaseName 'daily-health' -Format Html

        Writes only the HTML report.

    .OUTPUTS
        System.IO.FileInfo for each file written.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([System.IO.FileInfo])]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [psobject[]]$InputObject,

        [ValidateNotNullOrEmpty()]
        [string]$Path = '.',

        [ValidateNotNullOrEmpty()]
        [string]$BaseName = ('EndpointHealth-{0:yyyyMMdd-HHmmss}' -f (Get-Date)),

        [ValidateSet('Csv', 'Html')]
        [string[]]$Format = @('Csv', 'Html'),

        [ValidateNotNullOrEmpty()]
        [string]$Title = 'Endpoint Health Report'
    )

    begin {
        $rows = New-Object -TypeName 'System.Collections.Generic.List[object]'
    }

    process {
        foreach ($item in $InputObject) {
            $rows.Add($item)
        }
    }

    end {
        if ($rows.Count -eq 0) {
            Write-Warning 'No input objects received; nothing to export.'
            return
        }

        $directory = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
            if (-not $PSCmdlet.ShouldProcess($directory, 'Create report directory')) {
                return
            }
            $null = New-Item -ItemType Directory -Path $directory -Force -WhatIf:$false -Confirm:$false
        }

        $encode = { param($Value) [System.Net.WebUtility]::HtmlEncode([string]$Value) }
        $flatten = {
            param($Value)
            if ($null -eq $Value) { return '' }
            if ($Value -is [datetime]) { return $Value.ToString('yyyy-MM-dd HH:mm:ss') }
            if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string]) {
                $Value = @($Value | Where-Object { $null -ne $_ }) -join '; '
            }
            # OWASP CSV injection guidance: make spreadsheet programs treat formula-like text as text.
            if ($Value -is [string] -and $Value -match "^[=+\-@`t`r]") {
                return "'" + $Value
            }
            return $Value
        }

        if ($Format -contains 'Csv') {
            $csvPath = Join-Path -Path $directory -ChildPath "$BaseName.csv"
            if ($PSCmdlet.ShouldProcess($csvPath, 'Write CSV report')) {
                $flatRows = foreach ($row in $rows) {
                    $record = [ordered]@{}
                    foreach ($property in $row.PSObject.Properties) {
                        $record[$property.Name] = & $flatten $property.Value
                    }
                    [pscustomobject]$record
                }
                $flatRows | Export-Csv -LiteralPath $csvPath -NoTypeInformation -Encoding UTF8 -WhatIf:$false -Confirm:$false
                Get-Item -LiteralPath $csvPath
            }
        }

        if ($Format -contains 'Html') {
            $htmlPath = Join-Path -Path $directory -ChildPath "$BaseName.html"
            if ($PSCmdlet.ShouldProcess($htmlPath, 'Write HTML report')) {
                $statusOrder = @('Attention', 'Unreachable', 'Incomplete', 'OK')
                $summary = foreach ($group in ($rows | Group-Object -Property Status)) {
                    '<div class="card"><b>{0}</b>{1}</div>' -f $group.Count, (& $encode $group.Name)
                }

                $sorted = $rows | Sort-Object -Property @{ Expression = {
                        $index = [array]::IndexOf($statusOrder, [string]$_.Status)
                        if ($index -lt 0) { 99 } else { $index }
                    }
                }, ComputerName

                $body = foreach ($row in $sorted) {
                    $findings = @(@($row.Issues) + @($row.Notes) | Where-Object { $_ })
                    $findingsHtml = if ($findings.Count -gt 0) {
                        '<ul>' + (($findings | ForEach-Object { '<li>' + (& $encode $_) + '</li>' }) -join '') + '</ul>'
                    }
                    else { '' }
                    $lastUpdate = if ($row.LastUpdateInstalled) { ([datetime]$row.LastUpdateInstalled).ToString('yyyy-MM-dd') } else { '' }
                    $statusClass = 'status-' + ([string]$row.Status).ToLowerInvariant()
                    $values = @($row.ComputerName, $row.Status, $row.BitLockerProtection, $row.SystemDriveFreePercent,
                        $row.DiskHealth, $lastUpdate, $row.PendingReboot, $row.UptimeDays)
                    $cells = @(foreach ($value in $values) { '<td>{0}</td>' -f (& $encode $value) })
                    $cells[1] = $cells[1] -replace '^<td>', '<td class="status">'

                    '<tr class="{0}">{1}<td>{2}</td></tr>' -f (& $encode $statusClass), ($cells -join ''), $findingsHtml
                }

                $html = @"
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>$(& $encode $Title)</title>
<style>
body { font-family: "Segoe UI", Arial, sans-serif; margin: 24px 16px; color: #1f2328; background: #ffffff; }
h1 { font-size: 20px; margin: 0 0 4px; }
.meta { color: #59636e; font-size: 13px; margin-bottom: 16px; }
.summary { display: flex; flex-wrap: wrap; gap: 12px; margin-bottom: 16px; }
.card { border: 1px solid #d1d9e0; border-radius: 6px; padding: 8px 14px; font-size: 13px; min-width: 90px; }
.card b { display: block; font-size: 20px; }
.table-wrap { overflow-x: auto; }
table { border-collapse: collapse; width: 100%; font-size: 13px; }
th, td { border: 1px solid #d1d9e0; padding: 6px 8px; text-align: left; vertical-align: top; }
th { background: #f6f8fa; white-space: nowrap; }
td.status { font-weight: 600; }
tr.status-ok td.status { color: #1a7f37; }
tr.status-attention td.status { color: #9a6700; }
tr.status-incomplete td.status { color: #59636e; }
tr.status-unreachable td.status { color: #cf222e; }
ul { margin: 0; padding-left: 18px; }
</style>
</head>
<body>
<h1>$(& $encode $Title)</h1>
<div class="meta">Generated $((Get-Date).ToString('yyyy-MM-dd HH:mm')) by WinAdminToolkit &middot; $($rows.Count) computer(s)</div>
<div class="summary">$($summary -join '')</div>
<div class="table-wrap">
<table>
<thead><tr><th>Computer</th><th>Status</th><th>BitLocker</th><th>Free %</th><th>Disk health</th><th>Last update</th><th>Reboot pending</th><th>Uptime (days)</th><th>Issues and notes</th></tr></thead>
<tbody>
$($body -join "`n")
</tbody>
</table>
</div>
</body>
</html>
"@
                [System.IO.File]::WriteAllText($htmlPath, $html, (New-Object -TypeName System.Text.UTF8Encoding -ArgumentList $false))
                Get-Item -LiteralPath $htmlPath
            }
        }
    }
}
