BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'TestHelpers.ps1')
}

Describe 'Imaging answer file template' {
    BeforeAll {
        $script:TemplatePath = Join-Path -Path (Get-ToolkitRepoRoot) -ChildPath 'imaging/autounattend.template.xml'
    }

    It 'exists and is well-formed XML' {
        $script:TemplatePath | Should -Exist
        { [xml](Get-Content -Path $script:TemplatePath -Raw) } | Should -Not -Throw
    }

    It 'contains no product key' {
        $text = Get-Content -Path $script:TemplatePath -Raw
        $xml = [xml]$text
        $xml.GetElementsByTagName('ProductKey').Count | Should -Be 0
        $text | Should -Not -Match '[A-Z0-9]{5}(-[A-Z0-9]{5}){4}'
    }

    It 'uses only placeholder credentials' {
        $xml = [xml](Get-Content -Path $script:TemplatePath -Raw)
        $passwords = @($xml.GetElementsByTagName('Password'))
        $passwords.Count | Should -BeGreaterThan 0
        foreach ($password in $passwords) {
            $password.GetElementsByTagName('Value')[0].InnerText | Should -Match '^PLACEHOLDER_'
        }
        foreach ($account in $xml.GetElementsByTagName('LocalAccount')) {
            $account.GetElementsByTagName('Name')[0].InnerText | Should -Match '^PLACEHOLDER_'
        }
    }

    It 'does not partition or wipe disks unless the commented example is enabled' {
        $xml = [xml](Get-Content -Path $script:TemplatePath -Raw)
        $xml.GetElementsByTagName('WillWipeDisk').Count | Should -Be 0
        $xml.GetElementsByTagName('DiskConfiguration').Count | Should -Be 0
    }

    It 'is the only answer file git will track' {
        # build.ps1 runs with $ErrorActionPreference = 'Stop', under which Windows PowerShell 5.1
        # turns any stderr from git into a terminating error. A ZIP download or git archive export
        # has no .git, so check for it first and keep git's errors non-terminating here.
        $ErrorActionPreference = 'Continue'
        $root = Get-ToolkitRepoRoot
        $insideRepository = $false
        if ((Test-Path -Path (Join-Path -Path $root -ChildPath '.git')) -and
            (Get-Command -Name git -CommandType Application -ErrorAction SilentlyContinue)) {
            try {
                $workTree = & git -C $root rev-parse --is-inside-work-tree 2>$null
                $insideRepository = $LASTEXITCODE -eq 0 -and "$workTree" -eq 'true'
            }
            catch {
                $insideRepository = $false
            }
        }
        if (-not $insideRepository) {
            Set-ItResult -Skipped -Because 'this is not a git checkout, or git is not installed'
            return
        }

        foreach ($path in 'autounattend.xml', 'Autounattend.xml', 'docs/autounattend.xml', 'imaging/autounattend.xml',
            'imaging/unattend.xml', 'imaging/lab-autounattend.xml', 'imaging/lab.local.xml') {
            $null = & git -C $root check-ignore -q --no-index $path
            $LASTEXITCODE | Should -Be 0 -Because "$path may hold a password and must be ignored"
        }
        $null = & git -C $root check-ignore -q --no-index 'imaging/autounattend.template.xml'
        $LASTEXITCODE | Should -Be 1 -Because 'the template must stay tracked'
    }
}
