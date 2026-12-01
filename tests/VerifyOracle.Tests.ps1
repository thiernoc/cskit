#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $script:candFixture = Join-Path $PSScriptRoot 'fixtures/fake-candidates.json'
    $script:testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-oracle-" + [System.Guid]::NewGuid().ToString())
    $env:CSKIT_HOME = $script:testDir

    # Create dummy run with manifest for project
    $ctx = Initialize-CsKitRunContext -Project 'ORACLE_PROJ' -WorkDir $script:testDir -Config @{ ProfileName = 'fake' } -Direction 'wrike-to-p6'
    $ctx.Manifest.keys['T001'] = @{ wrikeId = 'W001'; p6ObjectId = 101 }
    $ctx.Manifest.keys['T051'] = @{ wrikeId = 'W051'; p6ObjectId = 151 }
    $ctx.Manifest.keys['T099'] = @{ wrikeId = 'W099'; p6ObjectId = 199 }
    Save-CsKitManifest -Manifest $ctx.Manifest -Path $ctx.ManifestPath
}

AfterAll {
    if (Test-Path -LiteralPath $script:testDir) {
        Remove-Item -LiteralPath $script:testDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Oracle changes verification' {
    It 'correctly classifies DETECTED, MISSED, and UNEXPECTED on candidate fixtures' {
        # Plan contains:
        # T001 (present in candidates -> DETECTED)
        # T051 (present in candidates -> DETECTED)
        # T099 (NOT present in candidates -> MISSED)
        # Candidates also has UNEXPECTED_ITEM_999 (NOT in plan -> UNEXPECTED)
        $plan = [ordered]@{
            meta = @{ project = 'ORACLE_PROJ' }
            changes = @(
                @{ itemKey = 'T001'; field = 'title' },
                @{ itemKey = 'T051'; field = 'dates' },
                @{ itemKey = 'T099'; field = 'status' }
            )
        }
        $planPath = Join-Path $script:testDir 'oracle-plan.json'
        Set-Content -LiteralPath $planPath -Value ($plan | ConvertTo-Json -Depth 5) -Encoding UTF8

        $res = Invoke-CsKitVerifyChanges -Project 'ORACLE_PROJ' -PlanFile $planPath -CandidatesFile $script:candFixture -WorkDir $script:testDir

        $res.detected | Should -Be 2
        $res.missed | Should -Be 1
        $res.unexpected | Should -Be 1

        # Precision = Detected / (Detected + Unexpected) = 2 / (2 + 1) = 66.67%
        $res.precision | Should -Be 66.67
        # Recall = Detected / (Detected + Missed) = 2 / (2 + 1) = 66.67%
        $res.recall | Should -Be 66.67

        Test-Path -LiteralPath $res.verifyMd | Should -BeTrue
        Test-Path -LiteralPath $res.verifyCsv | Should -BeTrue
    }
}
