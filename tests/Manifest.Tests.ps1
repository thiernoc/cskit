#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $script:testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-run-" + [System.Guid]::NewGuid().ToString())
}

AfterAll {
    if (Test-Path -LiteralPath $script:testDir) {
        Remove-Item -LiteralPath $script:testDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Project context, Manifest and Results CSV' {
    It 'refuses empty project name in non-interactive mode' {
        { Resolve-CsKitProjectName -Project '' -NoPrompt } | Should -Throw '*required with --no-prompt*'
        (Get-CsKitExitCode) | Should -Be 4
    }

    It 'initializes run directory with manifest, perf.log, and results.csv' {
        $cfg = @{
            ProfileName = 'test-profile'
            wrike = @{ api = 'https://mock.wrike.com/api/v4' }
            p6 = @{ api = 'https://mock.p6.com/test/p6ws/restapi'; database = 'TestDB' }
        }
        $ctx = Initialize-CsKitRunContext -Project 'PROJ_01' -WorkDir $script:testDir -Config $cfg -Direction 'wrike-to-p6'

        Test-Path -LiteralPath $ctx.ManifestPath | Should -BeTrue
        Test-Path -LiteralPath $ctx.PerfLogPath | Should -BeTrue
        Test-Path -LiteralPath $ctx.ResultsCsvPath | Should -BeTrue

        # Check results.csv columns (22 columns delimited by ;)
        $header = (Get-Content -LiteralPath $ctx.ResultsCsvPath -Head 1).Split(';')
        $header.Count | Should -Be 22
        $header[0] | Should -Be 'Project'
        $header[19] | Should -Be 'Profile'
        $header[20] | Should -Be 'Database'
        $header[21] | Should -Be 'ToolVersion'
    }

    It 'saves and reloads manifest successfully' {
        $mPath = Join-Path $script:testDir 'test-manifest.json'
        $manifest = [ordered]@{
            version = '0.1.0'
            toolVersion = '0.1.0'
            project = 'PROJ_01'
            keys = [ordered]@{
                'T001' = @{ wrikeId = 'W101'; p6ObjectId = 201 }
            }
        }
        Save-CsKitManifest -Manifest $manifest -Path $mPath
        $loaded = Get-Content -LiteralPath $mPath -Raw | ConvertFrom-Json
        $loaded.project | Should -Be 'PROJ_01'
        $loaded.keys.T001.wrikeId | Should -Be 'W101'
        $loaded.keys.T001.p6ObjectId | Should -Be 201
    }
}
