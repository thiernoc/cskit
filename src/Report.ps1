# Report compiler and summary generator for CsKit
#Requires -Version 7.2

function Invoke-CsKitReport {
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$WorkDir,
        [string]$OutFile
    )
    $cskitHome = Get-CsKitHome
    $baseWorkDir = if ($WorkDir) { [System.IO.Path]::GetFullPath($WorkDir) } else { Join-Path $cskitHome 'runs' }
    $projDir = Join-Path $baseWorkDir $Project

    if (-not (Test-Path -LiteralPath $projDir)) {
        throw "No run history found for project '$Project' at $projDir"
    }

    $csvFiles = Get-ChildItem -LiteralPath $projDir -Filter 'results.csv' -Recurse -File
    if (-not $csvFiles -or $csvFiles.Count -eq 0) {
        throw "No results.csv files found for project '$Project'."
    }

    $allRows = [System.Collections.Generic.List[object]]::new()
    foreach ($csv in $csvFiles) {
        $lines = Get-Content -LiteralPath $csv.FullName -Encoding UTF8
        if ($lines.Count -le 1) { continue }
        $header = $lines[0].Split(';')
        for ($i = 1; $i -lt $lines.Count; $i++) {
            $cols = $lines[$i].Split(';')
            $rowObj = [ordered]@{}
            for ($c = 0; $c -lt [math]::Min($header.Length, $cols.Length); $c++) {
                $rowObj[$header[$c].Trim('"')] = $cols[$c].Trim('"')
            }
            $allRows.Add([PSCustomObject]$rowObj)
        }
    }

    # Summary stats
    $totalScenarios = $allRows.Count
    $okCount = ($allRows | Where-Object { $_.'Status (OK/KO/?)' -eq 'OK' }).Count
    $koCount = ($allRows | Where-Object { $_.'Status (OK/KO/?)' -eq 'KO' }).Count
    $pendingCount = $totalScenarios - ($okCount + $koCount)

    # Generate Markdown report
    $reportMdPath = if ($OutFile) { $OutFile } else { Join-Path $projDir "report-$((Get-Date).ToString('yyyyMMdd-HHmmss')).md" }
    $md = @"
# CsKit Test Execution Report: $Project

**Generated:** $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  
**Runs Analyzed:** $($csvFiles.Count)  
**Total Executions:** $totalScenarios  

### Summary
- **Passed (OK):** $okCount
- **Failed (KO):** $koCount
- **Pending/Unverified (?):** $pendingCount

### Detailed Results
| Scenario | Round | Title | Expected | Result | Status | Notes |
|:---------|:------|:------|:---------|:-------|:------:|:------|
"@
    foreach ($r in $allRows) {
        $md += "`n| $($r.Scenario) | $($r.Round) | $($r.Title) | $($r.Expected) | $($r.'Apply result') | **$($r.'Status (OK/KO/?)')** | $($r.Notes) |"
    }

    Set-Content -LiteralPath $reportMdPath -Value $md -Encoding UTF8
    Write-CsKitInfo "Report generated: $reportMdPath"

    return [ordered]@{
        status = 'ok'
        project = $Project
        totalScenarios = $totalScenarios
        okCount = $okCount
        koCount = $koCount
        pendingCount = $pendingCount
        reportFile = $reportMdPath
    }
}
