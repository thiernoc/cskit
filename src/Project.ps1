# Run folder, manifest and results CSV management for CsKit
#Requires -Version 7.2

$script:ToolVersion = '0.1.0'
$script:MasterCsvHeader = 'Project;Round;Scenario;Group;Title;Expected;Watch for;Suggested action;Applied by script (Y/N);Difference shown (Y/N);Tab;Values shown (W | P6);Actions offered;Action chosen;Apply result;Writes counted OK (Y/N);Next update = 0 (Y/N);Status (OK/KO/?);Notes;Profile;Database;ToolVersion'

function Resolve-CsKitProjectName {
    param(
        [string]$Project,
        [switch]$NoPrompt
    )
    if ($Project -and $Project.Trim()) {
        return $Project.Trim()
    }
    if ($NoPrompt -or [Console]::IsInputRedirected -or -not [Environment]::UserInteractive) {
        Write-CsKitErr "Project name is required. Specify --project <name>."
        Set-CsKitExitCode 4
        throw "Project name required with --no-prompt (exit 4)"
    }
    if ([Environment]::UserInteractive) {
        $typed = Read-Host "Enter project name"
        if ($typed -and $typed.Trim()) {
            return $typed.Trim()
        }
    }
    Write-CsKitErr "Project name cannot be empty."
    Set-CsKitExitCode 4
    throw "Project name cannot be empty (exit 4)"
}

function Initialize-CsKitRunContext {
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$WorkDir,
        [hashtable]$Config,
        [string]$Direction = 'wrike-to-p6'
    )
    $cskitHome = Get-CsKitHome
    $baseWorkDir = if ($WorkDir) { [System.IO.Path]::GetFullPath($WorkDir) } else { Join-Path $cskitHome 'runs' }
    $stamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $runDir = Join-Path (Join-Path $baseWorkDir $Project) $stamp

    $dirs = @($runDir, (Join-Path $runDir 'changes'), (Join-Path $runDir 'evidence'))
    foreach ($d in $dirs) {
        if (-not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
    }

    $wrikeHost = try { if ($Config.wrike.api) { ([uri]$Config.wrike.api).Host } else { '' } } catch { '' }
    $p6Host = try { if ($Config.p6.api) { ([uri]$Config.p6.api).Host } else { '' } } catch { '' }

    $manifest = [ordered]@{
        version = $script:ToolVersion
        toolVersion = $script:ToolVersion
        createdAt = (Get-Date).ToString('o')
        project = $Project
        profile = $(if ($Config.ProfileName) { $Config.ProfileName } else { 'default' })
        hosts = [ordered]@{
            wrike = $wrikeHost
            p6 = $p6Host
        }
        p6Database = $(if ($Config.p6.database) { $Config.p6.database } else { '' })
        direction = $Direction
        datasetId = 'standard'
        wrikeRootId = $null
        p6ProjectObjectId = $null
        itemTypeId = $null
        keys = [ordered]@{}
        generatorProgress = [ordered]@{}
        errors = @()
    }

    $manifestPath = Join-Path $runDir 'manifest.json'
    $perfLogPath = Join-Path $runDir 'perf.log'
    $resultsCsvPath = Join-Path $runDir 'results.csv'

    # Initialize results.csv with header if not exists
    if (-not (Test-Path -LiteralPath $resultsCsvPath)) {
        Set-Content -LiteralPath $resultsCsvPath -Value $script:MasterCsvHeader -Encoding UTF8
    }

    # Initialize perf.log
    Add-Content -LiteralPath $perfLogPath -Value "=== CsKit Run Started: $((Get-Date).ToString('o')) Project: $Project ===" -Encoding UTF8

    Save-CsKitManifest -Manifest $manifest -Path $manifestPath

    return [PSCustomObject]@{
        Project = $Project
        Stamp = $stamp
        RunDir = $runDir
        ManifestPath = $manifestPath
        PerfLogPath = $perfLogPath
        ResultsCsvPath = $resultsCsvPath
        Manifest = $manifest
    }
}

function Save-CsKitManifest {
    param(
        [Parameter(Mandatory)][hashtable]$Manifest,
        [Parameter(Mandatory)][string]$Path
    )
    $json = $Manifest | ConvertTo-Json -Depth 10
    Set-Content -LiteralPath $Path -Value $json -Encoding UTF8
    Write-CsKitVerboseMessage "Updated manifest: $Path"
}

function Get-LatestManifest {
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$WorkDir
    )
    $cskitHome = Get-CsKitHome
    $baseWorkDir = if ($WorkDir) { [System.IO.Path]::GetFullPath($WorkDir) } else { Join-Path $cskitHome 'runs' }
    $projDir = Join-Path $baseWorkDir $Project
    if (-not (Test-Path -LiteralPath $projDir)) { return $null }

    $manifestFiles = Get-ChildItem -LiteralPath $projDir -Filter 'manifest.json' -Recurse -File
    if (-not $manifestFiles -or $manifestFiles.Count -eq 0) { return $null }

    $latest = $manifestFiles | Sort-Object FullName -Descending | Select-Object -First 1
    return $latest.FullName
}

function Add-CsKitPerfLog {
    param(
        [Parameter(Mandatory)][string]$PerfLogPath,
        [Parameter(Mandatory)][string]$Phase,
        [Parameter(Mandatory)][double]$DurationSeconds,
        [hashtable]$Details
    )
    $detailStr = if ($Details) { " | " + (($Details.Keys | ForEach-Object { "$_=$($Details[$_])" }) -join ' ') } else { "" }
    $line = "{0:yyyy-MM-dd HH:mm:ss.fff} [{1}] {2:F2}s{3}" -f (Get-Date), $Phase, $DurationSeconds, $detailStr
    Add-Content -LiteralPath $PerfLogPath -Value $line -Encoding UTF8
}

function Add-CsKitResultRow {
    param(
        [Parameter(Mandatory)][string]$ResultsCsvPath,
        [Parameter(Mandatory)][hashtable]$Row
    )
    # The 22 columns
    $cols = @(
        $Row['Project'],
        $Row['Round'],
        $Row['Scenario'],
        $Row['Group'],
        $Row['Title'],
        $Row['Expected'],
        $Row['Watch for'],
        $Row['Suggested action'],
        $Row['Applied by script (Y/N)'],
        $Row['Difference shown (Y/N)'],
        $Row['Tab'],
        $Row['Values shown (W | P6)'],
        $Row['Actions offered'],
        $Row['Action chosen'],
        $Row['Apply result'],
        $Row['Writes counted OK (Y/N)'],
        $Row['Next update = 0 (Y/N)'],
        $Row['Status (OK/KO/?)'],
        $Row['Notes'],
        $Row['Profile'],
        $Row['Database'],
        $Row['ToolVersion']
    )

    $escaped = $cols | ForEach-Object {
        $val = if ($null -eq $_) { '' } else { "$_" }
        if ($val.Contains(';') -or $val.Contains('"') -or $val.Contains("`n")) {
            '"' + ($val.Replace('"', '""')) + '"'
        } else {
            $val
        }
    }
    $line = $escaped -join ';'
    Add-Content -LiteralPath $ResultsCsvPath -Value $line -Encoding UTF8
}
