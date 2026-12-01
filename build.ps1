#Requires -Version 5.1
<#
.SYNOPSIS
    Runs PSScriptAnalyzer and the Pester test suite. Used by CI and for local checks.

.DESCRIPTION
    Analyze  Invoke-ScriptAnalyzer over src, tests and this script with PSScriptAnalyzerSettings.psd1.
             Fails on any Error or Warning finding and prints everything else.
    Test     Invoke-Pester over tests, writing NUnit results and JaCoCo coverage to ./out.

    Tool versions are pinned (see $pesterVersion and $analyzerVersion) so local runs and CI use
    the same rules. Tests mock every call that reads or changes system configuration, so neither
    task needs administrator rights.

.PARAMETER Task
    All (default), Analyze, or Test.

.PARAMETER Bootstrap
    Install the pinned Pester and PSScriptAnalyzer versions for the current user from the
    PowerShell Gallery if they are missing.

.EXAMPLE
    ./build.ps1 -Bootstrap

.EXAMPLE
    ./build.ps1 -Task Test
#>
[CmdletBinding()]
param(
    [ValidateSet('All', 'Analyze', 'Test')]
    [string]$Task = 'All',

    [switch]$Bootstrap
)

$ErrorActionPreference = 'Stop'
$pesterVersion = [version]'5.9.1'
$analyzerVersion = [version]'1.25.0'
$outputPath = Join-Path -Path $PSScriptRoot -ChildPath 'out'
$failed = $false

function Test-ModuleVersion {
    param([string]$Name, [version]$Version)
    [bool](Get-Module -Name $Name -ListAvailable | Where-Object { $_.Version -eq $Version })
}

if ($Bootstrap) {
    if ($PSVersionTable.PSEdition -ne 'Core') {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    }
    if (-not (Test-ModuleVersion -Name Pester -Version $pesterVersion)) {
        Write-Output "Installing Pester $pesterVersion for the current user..."
        # -SkipPublisherCheck: Windows PowerShell 5.1 ships Pester 3.4 signed by a different publisher.
        Install-Module -Name Pester -RequiredVersion $pesterVersion -Scope CurrentUser -Repository PSGallery -Force -SkipPublisherCheck
    }
    if (-not (Test-ModuleVersion -Name PSScriptAnalyzer -Version $analyzerVersion)) {
        Write-Output "Installing PSScriptAnalyzer $analyzerVersion for the current user..."
        Install-Module -Name PSScriptAnalyzer -RequiredVersion $analyzerVersion -Scope CurrentUser -Repository PSGallery -Force
    }
}

if (-not (Test-Path -Path $outputPath)) {
    $null = New-Item -Path $outputPath -ItemType Directory
}

# Load the pinned Pester before anything else. PSScriptAnalyzer resolves Describe/It/Should while
# it analyzes the tests, which would otherwise auto-load the newest installed Pester and block the
# pinned version from loading in the same session.
if (Test-ModuleVersion -Name Pester -Version $pesterVersion) {
    Get-Module -Name Pester | Remove-Module -Force
    Import-Module -Name Pester -RequiredVersion $pesterVersion -Force
}
elseif ($Task -in 'All', 'Test') {
    throw "Pester $pesterVersion is required. Run ./build.ps1 -Bootstrap."
}

if ($Task -in 'All', 'Analyze') {
    if (-not (Test-ModuleVersion -Name PSScriptAnalyzer -Version $analyzerVersion)) {
        throw "PSScriptAnalyzer $analyzerVersion is required. Run ./build.ps1 -Bootstrap."
    }
    Import-Module -Name PSScriptAnalyzer -RequiredVersion $analyzerVersion
    $settings = Join-Path -Path $PSScriptRoot -ChildPath 'PSScriptAnalyzerSettings.psd1'
    $targets = @('src', 'tests', 'build.ps1') | ForEach-Object { Join-Path -Path $PSScriptRoot -ChildPath $_ }

    $findings = @(foreach ($target in $targets) {
            Invoke-ScriptAnalyzer -Path $target -Recurse -Settings $settings
        })

    if ($findings.Count -gt 0) {
        $findings |
            Sort-Object -Property Severity, ScriptName, Line |
            Format-Table -Property Severity, RuleName, ScriptName, Line, Message -AutoSize -Wrap |
            Out-String -Width 220 |
            Write-Output
    }

    $errorCount = @($findings | Where-Object Severity -EQ 'Error').Count
    $warningCount = @($findings | Where-Object Severity -EQ 'Warning').Count
    $infoCount = @($findings | Where-Object Severity -EQ 'Information').Count
    Write-Output "PSScriptAnalyzer $analyzerVersion`: $errorCount error(s), $warningCount warning(s), $infoCount information."
    if ($errorCount + $warningCount -gt 0) {
        $failed = $true
    }
}

if ($Task -in 'All', 'Test') {
    $configuration = New-PesterConfiguration
    $configuration.Run.Path = Join-Path -Path $PSScriptRoot -ChildPath 'tests'
    $configuration.Run.PassThru = $true
    $configuration.Output.Verbosity = 'Detailed'
    $configuration.TestResult.Enabled = $true
    $configuration.TestResult.OutputFormat = 'NUnitXml'
    $configuration.TestResult.OutputPath = Join-Path -Path $outputPath -ChildPath 'testResults.xml'
    $configuration.CodeCoverage.Enabled = $true
    $configuration.CodeCoverage.Path = Join-Path -Path $PSScriptRoot -ChildPath 'src'
    $configuration.CodeCoverage.OutputPath = Join-Path -Path $outputPath -ChildPath 'coverage.xml'

    $result = Invoke-Pester -Configuration $configuration
    $coverage = if ($result.CodeCoverage) { '{0:N1}%' -f $result.CodeCoverage.CoveragePercent } else { 'n/a' }
    Write-Output ("Pester {0} on PowerShell {1}: {2} passed, {3} failed, {4} skipped. Coverage {5}." -f
        $pesterVersion, $PSVersionTable.PSVersion, $result.PassedCount, $result.FailedCount, $result.SkippedCount, $coverage)
    if ($result.Result -ne 'Passed') {
        $failed = $true
    }
}

if ($failed) {
    exit 1
}
