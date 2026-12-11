# CsKit - Standalone CLI to seed, change, inspect and clean Wrike <-> Primavera P6 test projects
#Requires -Version 7.2

$srcFiles = @(
    'Output.ps1',
    'Auth.ps1',
    'Config.ps1',
    'Safety.ps1',
    'Http.ps1',
    'Wrike.ps1',
    'P6.ps1',
    'Project.ps1',
    'Seed.ps1',
    'Scenario.ps1',
    'Generate.ps1',
    'Inspect.ps1',
    'Cleanup.ps1',
    'Report.ps1',
    'Doctor.ps1'
)

foreach ($sf in $srcFiles) {
    $fullPath = Join-Path (Join-Path $PSScriptRoot 'src') $sf
    if (Test-Path -LiteralPath $fullPath) {
        . $fullPath
    } else {
        throw "CsKit component not found: $fullPath"
    }
}

function Show-CsKitHelp {
    param([string]$Subcommand)
    $text = ''
    if ($Subcommand) {
        switch ($Subcommand) {
            'init' {
                $text = @"
Usage: cskit init [--name <name>] [--from-env <file>] [--section <text>]

Initializes or imports a profile, saves non-secret settings and DPAPI secrets,
and optionally discovers custom item types, fields, and P6 UDFs.
For flat .env files (without section headers), --section is optional.
"@
            }
            'profile' {
                $text = @"
Usage: cskit profile <list | show <n> | copy <src> <dst> | remove <n> | export <n> --out <file> | import <file>>

Manages environment profiles stored in CSKIT_HOME/profiles/.
"@
            }
            'doctor' {
                $text = @"
Usage: cskit doctor [--profile <name>]

Checks PowerShell version, profile completeness, Wrike and P6 connectivity,
custom item types, fields, and UDFs. Prints PASS/WARN/FAIL status.
"@
            }
            'seed' {
                $text = @"
 Usage: cskit seed --project <name> --direction wrike-to-p6|p6-to-wrike [--root-link <url> | --root-folder-id <id>] [--dataset <id>] [--dataset-file <file>] [--allow-existing] [--batch [n]] [--no-batch]

Seeds a test project with standard or custom datasets. Refuses non-empty targets unless --allow-existing.
wrike-to-p6 requires --root-link (Wrike permalink) or --root-folder-id (Wrike folder ID).
"@
            }
            'generate' {
                $text = @"
 Usage: cskit generate --project <name> --direction ... [--root-link <url> | --root-folder-id <id>] --folders <n> --depth <n> --tasks <n> --deps <n> [--seed <int>] [--dep-cluster <n>] [--batch <n>] [--no-batch] [--resume]

Directly generates and seeds a balanced, deterministic test hierarchy.
wrike-to-p6 requires --root-link (Wrike permalink) or --root-folder-id (Wrike folder ID).
"@
            }
            'dataset' {
                $text = @"
Usage: cskit dataset generate --out <file> --folders <n> --depth <n> --tasks <n> --deps <n> [--seed <int>] [--dep-cluster <n>] [--mix <spec>]

Generates a standalone dataset JSON file without making any API calls.
"@
            }
            'changes' {
                $text = @"
Usage: cskit changes <generate | apply | verify> [options]

  changes generate --project <n> --count <n> --side wrike|p6|both [--mix <spec>] [--seed <int>] [--allow-deletes] --out <file>
  changes apply --project <n> --plan <file> [--dry-run]
  changes verify --project <n> --plan <file> [--candidates <file.json>] [--fetch]
"@
            }
            'scenario' {
                $text = @"
Usage: cskit scenario --project <name> (--list | --id <ids> | --pack <id> --round <name>) [--force] [--allow-deletes]

Executes test scenarios against a seeded project, tracking changes for undoability.
"@
            }
            'undo' {
                $text = @"
Usage: cskit undo --project <name> --change <file>

Reverses operations recorded in a change log file.
"@
            }
            'check' {
                $text = @"
Usage: cskit check --project <name>

Verifies link status key by key between Wrike and Primavera P6.
"@
            }
            'inventory' {
                $text = @"
Usage: cskit inventory (--project <name> | --space <id> | --all-spaces) [--out <file.csv>]

Scans spaces and folders, classifying tasks by item type and link status.
"@
            }
            'cleanup' {
                $text = @"
Usage: cskit cleanup --project <name> --side wrike|p6 [--all] --allow-deletes [--yes]

Cleans up test data from Wrike or P6. Requires --allow-deletes and confirmation.
"@
            }
            'report' {
                $text = @"
Usage: cskit report --project <name> [--out <file.md>]

Compiles test run CSVs and produces a Markdown summary report.
"@
            }
            default {
                $text = "Unknown command '$Subcommand'. Run 'cskit --help' for command list."
            }
        }
    } else {
        $text = @"
cskit - CalendarSync test project CLI (v$script:ToolVersion)

USAGE:
  cskit <command> [subcommand] [options]

SETUP COMMANDS:
  init          Wizard to configure or import profiles and discover IDs
  profile       Manage connection profiles (list, show, copy, remove, export, import)
  doctor        Health check of environment, credentials and APIs

WORK COMMANDS:
  check         Verify link status key by key between Wrike and P6
  seed          Seed a project with a dataset (wrike-to-p6 or p6-to-wrike)
  generate      Directly generate and seed a scale test project
  dataset       Generate dataset JSON files without API calls (dataset generate)
  changes       Generate, apply and verify test change plans (generate, apply, verify)
  scenario      Run sync test scenarios or list catalog (--list, --id, --round)
  undo          Undo applied changes using a change log
  inventory     Scan and classify tasks by item type and link status
  cleanup       Remove test project items on Wrike or P6 side
  report        Compile test results into a Markdown summary

GLOBAL OPTIONS:
  --profile <name>         Profile to load from CSKIT_HOME
  --credentials <file>     Credential/env file to read
  --section <text>         Section name in credential file (optional for flat .env files)
  --workdir <dir>          Base work directory for runs (default: CSKIT_HOME/runs)
  --dry-run                Simulate actions without making write API calls
  --yes                    Skip interactive confirmations (except protected target)
  --no-prompt              Non-interactive mode (fails if input required)
  --json                   Output single JSON object on stdout
  --verbose                Enable verbose diagnostic logging
  --log <file>             Write run log to file
  --help, -h               Show help for cskit or a specific command
"@
    }
    if ($text) { [Console]::WriteLine($text) }
}

function Invoke-CsKit {
    [CmdletBinding()]
    param(
        [Parameter(ValueFromRemainingArguments)]$ArgsList
    )
    Set-CsKitExitCode 0
    if (-not $ArgsList -or $ArgsList.Count -eq 0 -or $ArgsList[0] -in '-h', '--help', 'help') {
        Show-CsKitHelp
        return 0
    }

    # Manual command line parser
    $command = $ArgsList[0]
    $params = @{}
    $positional = [System.Collections.Generic.List[string]]::new()
    # Normalized option keys (lowercase, dashes removed).
    $knownOptions = @(
        'json', 'verbose', 'log', 'dryrun', 'yes', 'noprompt', 'profile', 'credentials', 'section', 'workdir', 'help', 'h',
        'name', 'fromenv', 'file', 'out', 'project', 'direction', 'dataset', 'datasetfile', 'rootlink', 'rootfolderid',
        'allowexisting', 'allowdeletes', 'allowoverlap', 'resume', 'batch', 'nobatch', 'folders', 'depth', 'tasks', 'deps', 'seed',
        'mix', 'depcluster', 'count', 'side', 'plan', 'candidates', 'fetch', 'manifest', 'force', 'change', 'id', 'list', 'pack', 'round',
        'space', 'allspaces', 'all'
    )
    $unknownOptions = [System.Collections.Generic.List[string]]::new()

    for ($i = 1; $i -lt $ArgsList.Count; $i++) {
        $arg = $ArgsList[$i]
        if ($arg -match '^--?([A-Za-z0-9_-]+)(?:=(.*))?$') {
            $key = $Matches[1].ToLower().Replace('-', '')
            if ($key -notin $knownOptions) { $unknownOptions.Add($arg) }
            $inlineVal = $Matches[2]
            if ($null -ne $inlineVal) {
                $params[$key] = $inlineVal
            } elseif ($i + 1 -lt $ArgsList.Count -and -not ($ArgsList[$i + 1] -match '^--?[A-Za-z]')) {
                $params[$key] = $ArgsList[$i + 1]
                $i++
            } else {
                $params[$key] = $true
            }
        } else {
            $positional.Add($arg)
        }
    }

    # Extract global flags
    $jsonMode = [bool]$params['json']
    $verboseMode = [bool]$params['verbose']
    $logFile = $params['log']
    $dryRun = [bool]$params['dryrun']
    $yes = [bool]$params['yes']
    $noPrompt = [bool]$params['noprompt']
    $profileName = $params['profile']
    $credFile = $params['credentials']
    $section = $params['section']
    $workDir = $params['workdir']

    Set-CsKitOutputMode -Json:$jsonMode -Verbose:$verboseMode -LogFile $logFile

    if ($params['help'] -or $params['h']) {
        Show-CsKitHelp -Subcommand $command
        return 0
    }

    if ($unknownOptions.Count -gt 0) {
        $msg = "Unknown option(s): $($unknownOptions -join ', '). Run 'cskit $command --help' for valid options."
        if ($jsonMode) {
            Format-CsKitJson @{ status = 'error'; error = $msg; exitCode = 1 }
        } else {
            Write-CsKitErr "Error: $msg"
        }
        Set-CsKitExitCode 1
        return 1
    }

    # Resolve config for commands that need it
    $cfg = $null
    $commandsRequiringConfig = @('doctor', 'check', 'seed', 'generate', 'scenario', 'undo', 'cleanup', 'inventory', 'changes')
    if ($command -in $commandsRequiringConfig -or $profileName -or $credFile) {
        try {
            $cfg = Resolve-CsKitConfig -ProfileName $profileName -CredentialsFile $credFile -Section $section -NoPrompt:$noPrompt
        } catch {
            if (-not $jsonMode) { Write-CsKitErr "Configuration error: $($_.Exception.Message)" }
            else { Format-CsKitJson @{ status = 'error'; error = $_.Exception.Message } }
            Set-CsKitExitCode 4
            return 4
        }
    }

    $result = $null

    try {
        switch ($command) {
            'init' {
                $name = if ($params['name']) { $params['name'] } elseif ($positional.Count -ge 1) { $positional[0] } else { 'default' }
                $fromEnv = $params['fromenv']

                $profData = [ordered]@{
                    name = $name
                    wrike = [ordered]@{ api = 'https://www.wrike.com/api/v4'; itemTypeTitle = ''; itemTypeIds = @(); fieldIds = [ordered]@{}; statusIds = [ordered]@{} }
                    p6 = [ordered]@{ api = ''; database = ''; epsId = ''; epsToSync = @(); udf = [ordered]@{}; entrepreneurUdfTypeId = ''; percentCompleteType = 'Physical'; authMode = 'authToken' }
                    app = [ordered]@{ url = 'https://localhost:7015' }
                    limits = [ordered]@{ wrikeWritesPerSecond = 5; wrikeConcurrency = 4 }
                    protected = $false
                }
                $secretsData = [ordered]@{}

                if ($fromEnv) {
                    $envMap = Import-EnvFile -Path $fromEnv -Section $section
                    $mapped = ConvertTo-CsKitProfileSettings -EnvMap $envMap
                    $profData = $mapped.Profile
                    $profData['name'] = $name
                    $secretsData = $mapped.Secrets
                    Write-CsKitInfo "Imported profile settings from $fromEnv"
                }

                # Save profile and secrets
                $pPath = Save-CsKitProfile -Name $name -ProfileData $profData
                if ($secretsData.Count -gt 0 -and (Test-IsWindows)) {
                    Save-CsKitSecret -ProfileName $name -Secrets $secretsData
                }

                $result = [ordered]@{
                    status = 'ok'
                    profile = $name
                    profileFile = $pPath
                    secretsSaved = ($secretsData.Count -gt 0)
                }
            }

            'profile' {
                $sub = if ($positional.Count -ge 1) { $positional[0] } else { 'list' }
                switch ($sub) {
                    'list' {
                        $list = Get-CsKitProfileList
                        if (-not $jsonMode) { $list | Format-Table -AutoSize }
                        $result = [ordered]@{ status = 'ok'; profiles = $list }
                    }
                    'show' {
                        $target = if ($positional.Count -ge 2) { $positional[1] } else { $profileName }
                        if (-not $target) { throw "Specify profile name: cskit profile show <name>" }
                        $p = Get-CsKitProfile -Name $target
                        if (-not $jsonMode) { $p | ConvertTo-Json -Depth 6 | Write-Host }
                        $result = [ordered]@{ status = 'ok'; profile = $p }
                    }
                    'copy' {
                        if ($positional.Count -lt 3) { throw "Usage: cskit profile copy <src> <dst>" }
                        Copy-CsKitProfile -Source $positional[1] -Destination $positional[2]
                        $result = [ordered]@{ status = 'ok'; source = $positional[1]; destination = $positional[2] }
                    }
                    'remove' {
                        $target = if ($positional.Count -ge 2) { $positional[1] } else { $profileName }
                        if (-not $target) { throw "Specify profile name: cskit profile remove <name>" }
                        Remove-CsKitProfile -Name $target
                        $result = [ordered]@{ status = 'ok'; removed = $target }
                    }
                    'export' {
                        $target = if ($positional.Count -ge 2) { $positional[1] } else { $profileName }
                        $outFile = $params['out']
                        if (-not $target -or -not $outFile) { throw "Usage: cskit profile export <name> --out <file>" }
                        Export-CsKitProfile -Name $target -OutFile $outFile
                        $result = [ordered]@{ status = 'ok'; exported = $target; file = $outFile }
                    }
                    'import' {
                        $file = if ($positional.Count -ge 2) { $positional[1] } else { $params['file'] }
                        if (-not $file) { throw "Usage: cskit profile import <file>" }
                        $importedName = Import-CsKitProfile -File $file
                        $result = [ordered]@{ status = 'ok'; imported = $importedName }
                    }
                    default {
                        throw "Unknown profile action '$sub'."
                    }
                }
            }

            'doctor' {
                $docRes = Invoke-CsKitDoctor -ProfileName $profileName -Config $cfg
                $result = $docRes
            }

            'check' {
                $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                $result = Invoke-CsKitCheck -Project $proj -Config $cfg -WorkDir $workDir -ManifestFile $params['manifest']
            }

            'seed' {
                $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                $dir = $params['direction']
                if (-not $dir) { throw "Direction required (--direction wrike-to-p6 | p6-to-wrike)." }
                $dataset = if ($params['dataset']) { $params['dataset'] } else { 'standard' }
                $batchSize = 100
                if ($params.ContainsKey('nobatch')) { $batchSize = 0 }
                elseif ($params.ContainsKey('batch')) { $batchSize = if ($params['batch'] -is [bool]) { 100 } else { [Math]::Min(100, [Math]::Max(1, [int]$params['batch'])) } }
                $result = Invoke-CsKitSeed -Project $proj -Direction $dir -Dataset $dataset -DatasetFile $params['datasetfile'] -RootFolderId $params['rootfolderid'] -RootLink $params['rootlink'] -AllowExisting:$params['allowexisting'] -DryRun:$dryRun -NoPrompt:$noPrompt -Config $cfg -WorkDir $workDir -ResumeManifest $params['resume'] -Batch $batchSize
            }

            'generate' {
                $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                $dir = if ($params['direction']) { $params['direction'] } else { 'wrike-to-p6' }
                $f = if ($params['folders']) { [int]$params['folders'] } else { 5 }
                $d = if ($params['depth']) { [int]$params['depth'] } else { 2 }
                $t = if ($params['tasks']) { [int]$params['tasks'] } else { 20 }
                $deps = if ($params['deps']) { [int]$params['deps'] } else { 10 }
                $seedVal = if ($params['seed']) { [int]$params['seed'] } else { 42 }

                # Confirm if > 1000 items
                $totalItems = $f + $t + $deps
                if ($totalItems -gt 1000 -and -not $yes) {
                    if ($noPrompt) {
                        Write-CsKitErr "Generating > 1,000 items requires confirmation. Pass --yes to confirm non-interactively."
                        Set-CsKitExitCode 3
                        return 3
                    }
                    $typed = Read-Host "Scale generation will create $totalItems items. Type YES to proceed"
                    if ($typed -ne 'YES') { throw "Scale generation cancelled by user." }
                }

                # Generate scale dataset in memory and seed it
                $depCluster = if ($params.ContainsKey('depcluster') -and "$($params['depcluster'])" -ne '') { [int]$params['depcluster'] } else { 50 }
                $scaleDs = New-CsKitScaleDataset -Folders $f -Depth $d -Tasks $t -Deps $deps -Seed $seedVal -MixSpec $params['mix'] -ProjectName $proj -DepCluster $depCluster
                $ctx = Initialize-CsKitRunContext -Project $proj -WorkDir $workDir -Config $cfg -Direction $dir
                $dsPath = if ($params['out']) { [System.IO.Path]::GetFullPath($params['out']) } else { Join-Path $ctx.RunDir 'generated-dataset.json' }
                Set-Content -LiteralPath $dsPath -Value ($scaleDs | ConvertTo-Json -Depth 10) -Encoding UTF8
                if ($params['out']) {
                    $runDs = Join-Path $ctx.RunDir 'generated-dataset.json'
                    if ($dsPath -ne $runDs) {
                        Copy-Item -LiteralPath $dsPath -Destination $runDs -Force
                    }
                }

                $batchSize = 100
                if ($params.ContainsKey('nobatch')) { $batchSize = 0 }
                elseif ($params.ContainsKey('batch')) { $batchSize = if ($params['batch'] -is [bool]) { 100 } else { [Math]::Min(100, [Math]::Max(1, [int]$params['batch'])) } }
                $result = Invoke-CsKitSeed -Project $proj -Direction $dir -DatasetFile $dsPath -RootFolderId $params['rootfolderid'] -RootLink $params['rootlink'] -AllowExisting:$params['allowexisting'] -DryRun:$dryRun -NoPrompt:$noPrompt -Config $cfg -WorkDir $workDir -Batch $batchSize
            }

            'dataset' {
                $sub = if ($positional.Count -ge 1) { $positional[0] } else { 'generate' }
                if ($sub -eq 'generate') {
                    $out = $params['out']
                    if (-not $out) { throw "Specify --out <file> for generated dataset." }
                    $projName = if ($params['project']) { $params['project'] } else { 'ScaleProject' }
                    $f = if ($params['folders']) { [int]$params['folders'] } else { 5 }
                    $d = if ($params['depth']) { [int]$params['depth'] } else { 2 }
                    $t = if ($params['tasks']) { [int]$params['tasks'] } else { 20 }
                    $deps = if ($params['deps']) { [int]$params['deps'] } else { 10 }
                    $seedVal = if ($params['seed']) { [int]$params['seed'] } else { 42 }

                    $depCluster = if ($params.ContainsKey('depcluster') -and "$($params['depcluster'])" -ne '') { [int]$params['depcluster'] } else { 50 }
                    Export-CsKitDatasetFile -OutFile $out -Folders $f -Depth $d -Tasks $t -Deps $deps -Seed $seedVal -MixSpec $params['mix'] -ProjectName $projName -DepCluster $depCluster
                    $result = [ordered]@{ status = 'ok'; outFile = $out; folders = $f; tasks = $t; deps = $deps }
                } else {
                    throw "Unknown dataset action '$sub'."
                }
            }

            'changes' {
                $sub = if ($positional.Count -ge 1) { $positional[0] } else { 'generate' }
                switch ($sub) {
                    'generate' {
                        $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                        $count = if ($params['count']) { [int]$params['count'] } else { 5 }
                        $side = if ($params['side']) { $params['side'] } else { 'both' }
                        $outFile = $params['out']
                        if (-not $outFile) { throw "Specify --out <file> for change plan." }
                        $seedVal = if ($params['seed']) { [int]$params['seed'] } else { 42 }

                        New-CsKitChangePlan -Project $proj -Count $count -Side $side -MixSpec $params['mix'] -Seed $seedVal -AllowDeletes:$params['allowdeletes'] -AllowOverlap:$params['allowoverlap'] -OutFile $outFile -WorkDir $workDir
                        $result = [ordered]@{ status = 'ok'; project = $proj; count = $count; side = $side; outFile = $outFile }
                    }
                    'apply' {
                        $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                        $planFile = $params['plan']
                        if (-not $planFile) { throw "Specify --plan <file>." }
                        # Load plan and execute as a scenario batch
                        $plan = Get-Content -LiteralPath $planFile -Raw -Encoding UTF8 | ConvertFrom-Json
                        $planScenarios = [System.Collections.Generic.List[object]]::new()
                        foreach ($c in $plan.changes) {
                            $planScenarios.Add([PSCustomObject]@{
                                Id = $c.id
                                Round = 'changes'
                                Group = 'changes'
                                Title = "$($c.opType) on $($c.itemKey)"
                                Expected = "Change applied ($($c.field))"
                                WatchFor = ''
                                SuggestedAction = $c.expectedAction
                                Destructive = ($c.opType -eq 'delete')
                                Operations = @($c.operations)
                            })
                        }
                        # Create temporary scenario pack and run it
                        $tmpPack = [ordered]@{
                            meta = [ordered]@{ version = "1.0.0" }
                            scenarios = $planScenarios
                        }
                        $tmpPackPath = [System.IO.Path]::GetTempFileName() + ".json"
                        Set-Content -LiteralPath $tmpPackPath -Value ($tmpPack | ConvertTo-Json -Depth 10) -Encoding UTF8
                        try {
                            $result = Invoke-CsKitScenario -Project $proj -PackFile $tmpPackPath -Round 'changes' -DryRun:$dryRun -AllowDeletes:$params['allowdeletes'] -Yes:$yes -NoPrompt:$noPrompt -Config $cfg -WorkDir $workDir
                        } finally {
                            if (Test-Path -LiteralPath $tmpPackPath) { Remove-Item -LiteralPath $tmpPackPath -Force }
                        }
                    }
                    'verify' {
                        $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                        $planFile = $params['plan']
                        if (-not $planFile) { throw "Specify --plan <file>." }
                        $result = Invoke-CsKitVerifyChanges -Project $proj -PlanFile $planFile -CandidatesFile $params['candidates'] -Fetch:$params['fetch'] -Config $cfg -WorkDir $workDir
                    }
                    default {
                        throw "Unknown changes action '$sub'."
                    }
                }
            }

            'scenario' {
                $proj = if ($params['project']) { Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt } else { $null }
                $scIds = if ($params['id']) { @($params['id'] -split '[,;]') } else { $null }
                $result = Invoke-CsKitScenario -Project $proj -List:$params['list'] -ScenarioId $scIds -Pack $(if ($params['pack']) { $params['pack'] } else { 'standard' }) -Round $params['round'] -ManifestFile $params['manifest'] -Force:$params['force'] -AllowDeletes:$params['allowdeletes'] -Yes:$yes -NoPrompt:$noPrompt -DryRun:$dryRun -Config $cfg -WorkDir $workDir
            }

            'undo' {
                $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                $changeFile = $params['change']
                if (-not $changeFile) { throw "Specify --change <file> to undo." }
                $result = Invoke-CsKitUndo -Project $proj -ChangeLogFile $changeFile -DryRun:$dryRun -AllowDeletes:$params['allowdeletes'] -Yes:$yes -NoPrompt:$noPrompt -Config $cfg
            }

            'inventory' {
                $proj = $params['project']
                $space = $params['space']
                $allSpaces = [bool]$params['allspaces']
                $outFile = if ($params['out']) { $params['out'] } else { 'inventory.csv' }
                $result = Invoke-CsKitInventory -Project $proj -SpaceId $space -AllSpaces:$allSpaces -Out $outFile -Config $cfg
            }

            'cleanup' {
                $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                $side = $params['side']
                if (-not $side) { throw "Side required (--side wrike | p6)." }
                $result = Invoke-CsKitCleanup -Project $proj -Side $side -All:$params['all'] -AllowDeletes:$params['allowdeletes'] -Yes:$yes -NoPrompt:$noPrompt -DryRun:$dryRun -Config $cfg -WorkDir $workDir -ManifestFile $params['manifest']
            }

            'report' {
                $proj = Resolve-CsKitProjectName -Project $params['project'] -NoPrompt:$noPrompt
                $result = Invoke-CsKitReport -Project $proj -WorkDir $workDir -OutFile $params['out']
            }

            default {
                throw "Unknown command '$command'. Run 'cskit --help' for available commands."
            }
        }

        if ($jsonMode -and $result) {
            Format-CsKitJson -Payload $result
        }
        return (Get-CsKitExitCode)

    } catch {
        $msg = Protect-Secret $_.Exception.Message
        $code = Get-CsKitExitCode
        if ($code -eq 0) {
            # Determine appropriate exit code
            if ($msg -match 'Refused by safety') { $code = 2 }
            elseif ($msg -match 'Confirmation required') { $code = 3 }
            elseif ($msg -match 'required with --no-prompt' -or $msg -match 'incomplete' -or $msg -match 'cannot be empty') { $code = 4 }
            else { $code = 1 }
            Set-CsKitExitCode $code
        }

        if ($jsonMode) {
            Format-CsKitJson @{ status = 'error'; error = $msg; exitCode = $code }
        } else {
            Write-CsKitErr "Error: $msg"
        }
        return $code
    }
}

Export-ModuleMember -Function * -Alias *
