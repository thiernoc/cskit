#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $fixtureProf = Join-Path $PSScriptRoot 'fixtures/fake-profile.json'
    $testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-cli-" + [System.Guid]::NewGuid().ToString())
    $env:CSKIT_HOME = $testDir

    # Install fake profile into CSKIT_HOME/profiles/fake.json
    $pDir = Join-Path $testDir 'profiles'
    New-Item -ItemType Directory -Path $pDir -Force | Out-Null
    Copy-Item -LiteralPath $fixtureProf -Destination (Join-Path $pDir 'fake.json') -Force
}

AfterAll {
    if (Test-Path -LiteralPath $testDir) {
        Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'CLI Dispatcher, Exit Codes and --json Output' {
    It 'returns exit code 0 on --help' {
        $code = Invoke-CsKit @('--help')
        $code | Should -Be 0
    }

    It 'returns exit code 4 when project name is missing with --no-prompt' {
        $code = Invoke-CsKit @('check', '--no-prompt', '--profile', 'fake')
        $code | Should -Be 4
    }

    It 'returns exit code 2 when protected target writes are attempted with --no-prompt' {
        # Create protected profile
        $p = Get-Content -LiteralPath (Join-Path $testDir 'profiles/fake.json') -Raw | ConvertFrom-Json
        $p.protected = $true
        Set-Content -LiteralPath (Join-Path $testDir 'profiles/fake-prot.json') -Value ($p | ConvertTo-Json -Depth 8) -Encoding UTF8

        $code = Invoke-CsKit @('seed', '--project', 'PROT_PROJ', '--direction', 'wrike-to-p6', '--profile', 'fake-prot', '--no-prompt')
        $code | Should -Be 2
    }

    It 'returns exit code 3 when deletion confirmation is required with --no-prompt' {
        $code = Invoke-CsKit @('cleanup', '--project', 'DEL_PROJ', '--side', 'wrike', '--allow-deletes', '--no-prompt', '--profile', 'fake')
        $code | Should -Be 3
    }

    It 'executes dry-run seed with fake profile returning exit 0 and valid JSON' {
        $oldOut = [Console]::Out
        $sw = [System.IO.StringWriter]::new()
        [Console]::SetOut($sw)
        try {
            $code = Invoke-CsKit @('seed', '--project', 'DRYRUN', '--direction', 'wrike-to-p6', '--dry-run', '--profile', 'fake', '--no-prompt', '--json')
        } finally {
            [Console]::SetOut($oldOut)
        }

        $code | Should -Be 0
        $outputStr = $sw.ToString().Trim()
        $outputStr.Length | Should -BeGreaterThan 0

        # Must parse as single JSON object
        $parsed = $outputStr | ConvertFrom-Json
        $parsed.status | Should -Be 'ok'
        $parsed.mode | Should -Be 'dry-run'
        $parsed.project | Should -Be 'DRYRUN'
        $parsed.counts.folders | Should -BeGreaterThan 0
        $parsed.counts.tasks | Should -BeGreaterThan 0
    }

    It 'forwards --root-link to Invoke-CsKitSeed' {
        Mock Invoke-CsKitSeed -ModuleName CsKit { return [ordered]@{ status = 'ok' } }

        $code = Invoke-CsKit @('seed', '--project', 'ROOT_PROJ', '--direction', 'wrike-to-p6', '--root-link', 'https://www.wrike.com/open.htm?id=123456', '--profile', 'fake', '--no-prompt')

        $code | Should -Be 0
        Should -Invoke Invoke-CsKitSeed -ModuleName CsKit -Times 1 -ParameterFilter { $RootLink -eq 'https://www.wrike.com/open.htm?id=123456' }
    }

    It 'forwards --root-link from generate to Invoke-CsKitSeed' {
        Mock Invoke-CsKitSeed -ModuleName CsKit { return [ordered]@{ status = 'ok' } }

        $code = Invoke-CsKit @('generate', '--project', 'ROOT_GEN', '--direction', 'wrike-to-p6', '--root-link', 'https://www.wrike.com/open.htm?id=123456', '--folders', '2', '--depth', '1', '--tasks', '4', '--deps', '2', '--profile', 'fake', '--no-prompt')

        $code | Should -Be 0
        Should -Invoke Invoke-CsKitSeed -ModuleName CsKit -Times 1 -ParameterFilter { $RootLink -eq 'https://www.wrike.com/open.htm?id=123456' }
    }

    It 'returns exit code 1 and names the unknown option before resolving config' {
        $oldOut = [Console]::Out
        $sw = [System.IO.StringWriter]::new()
        [Console]::SetOut($sw)
        try {
            $code = Invoke-CsKit @('generate', '--project', 'TYPO_PROJ', '--direction', 'wrike-to-p6', '--profil', 'fake', '--no-prompt', '--json')
        } finally {
            [Console]::SetOut($oldOut)
        }

        $code | Should -Be 1
        ($sw.ToString().Trim() | ConvertFrom-Json).error | Should -Match 'Unknown option\(s\): --profil'
    }
}
