#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-chg-" + [System.Guid]::NewGuid().ToString())
    $env:CSKIT_HOME = $testDir

    # Create dummy run with manifest for project
    $ctx = Initialize-CsKitRunContext -Project 'CHG_PROJ' -WorkDir $testDir -Config @{ ProfileName = 'fake' } -Direction 'wrike-to-p6'
    for ($i = 1; $i -le 20; $i++) {
        $ctx.Manifest.keys["T{0:D4}" -f $i] = @{ wrikeId = "W$i"; p6ObjectId = 100 + $i }
    }
    Save-CsKitManifest -Manifest $ctx.Manifest -Path $ctx.ManifestPath
}

AfterAll {
    if (Test-Path -LiteralPath $testDir) {
        Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Change plan generator' {
    It 'generates deterministic plans with the same seed' {
        $out1 = Join-Path $testDir 'plan1.json'
        $out2 = Join-Path $testDir 'plan2.json'

        New-CsKitChangePlan -Project 'CHG_PROJ' -Count 5 -Side 'both' -Seed 42 -OutFile $out1 -WorkDir $testDir
        New-CsKitChangePlan -Project 'CHG_PROJ' -Count 5 -Side 'both' -Seed 42 -OutFile $out2 -WorkDir $testDir

        $p1 = Get-Content -LiteralPath $out1 -Raw | ConvertFrom-Json
        $p2 = Get-Content -LiteralPath $out2 -Raw | ConvertFrom-Json

        ($p1.changes | ConvertTo-Json -Depth 10) | Should -Be ($p2.changes | ConvertTo-Json -Depth 10)
    }

    It 'never targets missing or deleted keys' {
        $outFile = Join-Path $testDir 'plan-keys.json'
        New-CsKitChangePlan -Project 'CHG_PROJ' -Count 8 -Side 'wrike' -Seed 101 -OutFile $outFile -WorkDir $testDir

        $plan = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $plan.changes.Count | Should -Be 8
        foreach ($chg in $plan.changes) {
            $chg.itemKey | Should -Match '^T\d{4}$'
        }
    }

    It 'omits deletions when --allow-deletes is false' {
        $outFile = Join-Path $testDir 'plan-no-del.json'
        New-CsKitChangePlan -Project 'CHG_PROJ' -Count 10 -Side 'wrike' -Seed 7 -OutFile $outFile -WorkDir $testDir

        $plan = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $deletions = @($plan.changes | Where-Object { $_.opType -eq 'delete' })
        $deletions.Count | Should -Be 0
    }

    It 'creates paired conflicting changes when side is both' {
        $outFile = Join-Path $testDir 'plan-both.json'
        New-CsKitChangePlan -Project 'CHG_PROJ' -Count 4 -Side 'both' -Seed 55 -OutFile $outFile -WorkDir $testDir

        $plan = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        foreach ($chg in $plan.changes) {
            $chg.side | Should -Be 'both'
            $chg.operations.Count | Should -BeGreaterOrEqual 2
            $sides = @($chg.operations | ForEach-Object side)
            $sides | Should -Contain 'wrike'
            $sides | Should -Contain 'p6'
        }
    }
}
