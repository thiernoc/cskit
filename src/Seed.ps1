# Seeding logic for Wrike and P6 test projects
#Requires -Version 7.2

function Get-CsKitUnionRoot {
    param([Parameter(Mandatory)][hashtable]$Parent, [Parameter(Mandatory)][string]$Key)
    $k = $Key
    while ($Parent[$k] -ne $k) {
        $Parent[$k] = $Parent[$Parent[$k]]
        $k = $Parent[$k]
    }
    return $k
}

function Get-CsKitDependencyGroups {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Dependencies)
    $parent = @{}
    foreach ($d in $Dependencies) {
        foreach ($k in @("$($d.PredKey)", "$($d.SuccKey)")) { if (-not $parent.ContainsKey($k)) { $parent[$k] = $k } }
        $ra = Get-CsKitUnionRoot -Parent $parent -Key "$($d.PredKey)"
        $rb = Get-CsKitUnionRoot -Parent $parent -Key "$($d.SuccKey)"
        if ($ra -ne $rb) { $parent[$ra] = $rb }
    }
    $groups = [ordered]@{}
    foreach ($d in $Dependencies) {
        $root = Get-CsKitUnionRoot -Parent $parent -Key "$($d.PredKey)"
        if (-not $groups.Contains($root)) { $groups[$root] = [System.Collections.Generic.List[object]]::new() }
        $groups[$root].Add($d)
    }
    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($g in $groups.Values) { $out.Add([pscustomobject]@{ Count = $g.Count; Deps = $g.ToArray() }) }
    return $out.ToArray()
}

function Invoke-CsKitWrikeJob {
    param([Parameter(Mandatory)]$Job)
    if ($Job.Kind -eq 'depgroup') {
        foreach ($d in $Job.Deps) {
            $r = [ordered]@{ Seq = $d.Seq; Kind = 'dep'; Key = "$($d.PredKey)->$($d.SuccKey)"; Id = $null; Error = $null; Note = $null; RelType = $d.RelType; Title = $null }
            try {
                Invoke-WrikeApi POST "/tasks/$($d.SuccId)/dependencies" @{ predecessorId = $d.PredId; relationType = $d.RelType } | Out-Null
                $r.Id = 'ok'
            } catch {
                $ex = $_.Exception
                if ($ex.Data['StatusCode'] -eq 403 -and (Find-WrikeDependency -PredecessorId $d.PredId -SuccessorId $d.SuccId)) {
                    $r.Id = 'ok'
                    $r.Note = '403-existing'
                } else {
                    $r.Error = $ex.Message
                }
            }
            [pscustomobject]$r
        }
        return
    }
    $r = [ordered]@{ Seq = $Job.Index; Kind = $Job.Kind; Key = $Job.Key; Id = $null; Error = $null; Note = $null; RelType = $null; Title = $Job.Title }
    try {
        if ($Job.Kind -eq 'folder') {
            $r.Id = (Invoke-WrikeApi POST "/folders/$($Job.ParentId)/folders" @{ title = $Job.Title }).data[0].id
        } else {
            $r.Id = New-WrikeTaskItem -FolderId $Job.ParentId -Body $Job.Body -ItemTypeId $Job.ItemTypeId
        }
    } catch {
        $r.Error = $_.Exception.Message
    }
    [pscustomobject]$r
}

function Invoke-CsKitWrikeParallel {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Jobs,
        [Parameter(Mandatory)]$Config,
        [hashtable]$Gate,
        [int]$ThrottleLimit = 1
    )
    if ($Jobs.Count -eq 0) { return }
    $n = [Math]::Min([Math]::Max(1, $ThrottleLimit), $Jobs.Count)
    if ($n -le 1) {
        $all = foreach ($j in $Jobs) { Invoke-CsKitWrikeJob -Job $j }
        return @($all) | Where-Object { $null -ne $_ } | Sort-Object -Property Seq -Stable
    }
    $wps = if ($Config.limits -and $Config.limits.wrikeWritesPerSecond) { [int]$Config.limits.wrikeWritesPerSecond } else { 5 }
    if (-not $Gate) { $Gate = New-CsKitRateGate -WritesPerSecond $wps }
    $buckets = [System.Collections.Generic.List[object]]::new()
    $loads = [long[]]::new($n)
    for ($b = 0; $b -lt $n; $b++) { $buckets.Add([System.Collections.Generic.List[object]]::new()) }
    $weighted = $Jobs | Sort-Object -Property @{ Expression = { if ($_.Kind -eq 'depgroup') { @($_.Deps).Count } else { 1 } } } -Descending -Stable
    foreach ($j in $weighted) {
        $min = 0
        for ($b = 1; $b -lt $n; $b++) { if ($loads[$b] -lt $loads[$min]) { $min = $b } }
        $buckets[$min].Add($j)
        $loads[$min] += $(if ($j.Kind -eq 'depgroup') { @($j.Deps).Count } else { 1 })
    }
    $psd1 = Join-Path (Get-Module CsKit).ModuleBase 'CsKit.psd1'
    $api = $Config.wrike.api
    $tok = $Config.wrike.token
    $all = $buckets | ForEach-Object -ThrottleLimit $n -Parallel {
        $bucket = $_
        if (-not (Get-Module CsKit)) { Import-Module $using:psd1 -WarningAction SilentlyContinue }
        Initialize-WrikeClient -ApiBase $using:api -Token $using:tok -WritesPerSecond $using:wps -RateGate $using:Gate
        foreach ($j in $bucket) { Invoke-CsKitWrikeJob -Job $j }
    }
    return @($all) | Where-Object { $null -ne $_ } | Sort-Object -Property Seq -Stable
}

function New-CsKitDepPipeline {
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Groups)
    $ord = [System.StringComparer]::Ordinal
    $p = @{
        Groups      = $Groups
        Need        = [int[]]::new($Groups.Count)
        Dispatched  = [bool[]]::new($Groups.Count)
        KeyToGroups = [System.Collections.Generic.Dictionary[string, System.Collections.Generic.List[int]]]::new($ord)
        TaskIds     = [System.Collections.Generic.Dictionary[string, string]]::new($ord)
        Queue       = [System.Collections.Concurrent.BlockingCollection[object]]::new()
        Out         = [System.Collections.Concurrent.ConcurrentQueue[object]]::new()
        Workers     = [System.Collections.Generic.List[object]]::new()
        Expected    = 0
    }
    for ($g = 0; $g -lt $Groups.Count; $g++) {
        $keys = [System.Collections.Generic.HashSet[string]]::new($ord)
        foreach ($d in $Groups[$g].Deps) { [void]$keys.Add("$($d.PredKey)"); [void]$keys.Add("$($d.SuccKey)"); $p.Expected++ }
        $p.Need[$g] = $keys.Count
        foreach ($k in $keys) {
            if (-not $p.KeyToGroups.ContainsKey($k)) { $p.KeyToGroups[$k] = [System.Collections.Generic.List[int]]::new() }
            $p.KeyToGroups[$k].Add($g)
        }
    }
    return $p
}

function Send-CsKitPipelineGroup {
    param([Parameter(Mandatory)][hashtable]$Pipeline, [Parameter(Mandatory)][int]$Index)
    if ($Pipeline.Dispatched[$Index]) { return }
    $Pipeline.Dispatched[$Index] = $true
    $deps = [System.Collections.Generic.List[object]]::new()
    foreach ($d in $Pipeline.Groups[$Index].Deps) {
        $pk = "$($d.PredKey)"; $sk = "$($d.SuccKey)"
        if ($Pipeline.TaskIds.ContainsKey($pk) -and $Pipeline.TaskIds.ContainsKey($sk)) {
            $deps.Add([pscustomobject]@{ Seq = $d.Seq; PredKey = $pk; SuccKey = $sk; PredId = $Pipeline.TaskIds[$pk]; SuccId = $Pipeline.TaskIds[$sk]; RelType = $d.RelType })
        } else {
            $Pipeline.Expected--
        }
    }
    if ($deps.Count -gt 0) { $Pipeline.Queue.Add([pscustomobject]@{ Kind = 'depgroup'; Index = $Index; Deps = $deps.ToArray() }) }
}

function Add-CsKitPipelineResults {
    param([Parameter(Mandatory)][hashtable]$Pipeline, [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Results)
    foreach ($r in $Results) {
        if ($r.Kind -ne 'task' -or -not $r.Id) { continue }
        $k = "$($r.Key)"
        if ($Pipeline.TaskIds.ContainsKey($k)) { continue }
        $Pipeline.TaskIds[$k] = "$($r.Id)"
        if (-not $Pipeline.KeyToGroups.ContainsKey($k)) { continue }
        foreach ($g in $Pipeline.KeyToGroups[$k]) {
            $Pipeline.Need[$g]--
            if ($Pipeline.Need[$g] -le 0) { Send-CsKitPipelineGroup -Pipeline $Pipeline -Index $g }
        }
    }
}

function Start-CsKitDepWorkers {
    param([Parameter(Mandatory)][hashtable]$Pipeline, [Parameter(Mandatory)]$Config, [Parameter(Mandatory)][hashtable]$Gate, [int]$Count = 4)
    $psd1 = Join-Path (Get-Module CsKit).ModuleBase 'CsKit.psd1'
    $wps = if ($Config.limits -and $Config.limits.wrikeWritesPerSecond) { [int]$Config.limits.wrikeWritesPerSecond } else { 5 }
    $n = [Math]::Max(1, $Count)
    for ($i = 0; $i -lt $n; $i++) {
        $w = Start-ThreadJob -ThrottleLimit ($n + 1) -ArgumentList $psd1, $Config.wrike.api, $Config.wrike.token, $wps, $Gate, $Pipeline.Queue, $Pipeline.Out -ScriptBlock {
            param($psd1, $api, $tok, $wps, $gate, $queue, $out)
            Import-Module $psd1 -WarningAction SilentlyContinue
            Initialize-WrikeClient -ApiBase $api -Token $tok -WritesPerSecond $wps -RateGate $gate
            foreach ($job in $queue.GetConsumingEnumerable()) {
                foreach ($r in @(Invoke-CsKitWrikeJob -Job $job)) { if ($null -ne $r) { $out.Enqueue($r) } }
            }
        }
        $Pipeline.Workers.Add($w)
    }
}

function Complete-CsKitDepPipeline {
    param([Parameter(Mandatory)][hashtable]$Pipeline)
    for ($g = 0; $g -lt $Pipeline.Groups.Count; $g++) {
        if (-not $Pipeline.Dispatched[$g]) { Send-CsKitPipelineGroup -Pipeline $Pipeline -Index $g }
    }
    $Pipeline.Queue.CompleteAdding()
    if ($Pipeline.Workers.Count -eq 0) {
        foreach ($job in $Pipeline.Queue.GetConsumingEnumerable()) {
            foreach ($r in @(Invoke-CsKitWrikeJob -Job $job)) { if ($null -ne $r) { $Pipeline.Out.Enqueue($r) } }
        }
    } else {
        $null = $Pipeline.Workers | Wait-Job
        foreach ($w in $Pipeline.Workers) {
            if ($w.State -eq 'Failed') { Write-CsKitWarn "Dependency worker failed: $($w.ChildJobs[0].JobStateInfo.Reason.Message)" }
            Receive-Job -Job $w -ErrorAction SilentlyContinue | Out-Null
            Remove-Job -Job $w -Force
        }
    }
    $results = [System.Collections.Generic.List[object]]::new()
    $item = $null
    while ($Pipeline.Out.TryDequeue([ref]$item)) { $results.Add($item) }
    if ($results.Count -lt $Pipeline.Expected) {
        Write-CsKitWarn "$($Pipeline.Expected - $results.Count) dependency(ies) were not processed (worker failure)."
    }
    return @($results) | Sort-Object -Property Seq -Stable
}

function ConvertTo-CsKitBatchOperation {
    param([Parameter(Mandatory)]$Job)
    if ($Job.Kind -eq 'folder') {
        return [ordered]@{ type = 'FolderCreate'; clientId = "$($Job.Key)"; input = [ordered]@{ folderId = $Job.ParentId; title = $Job.Title } }
    }
    $in = [ordered]@{ folderId = $Job.ParentId }
    foreach ($k in $Job.Body.Keys) {
        $v = $Job.Body[$k]
        if ($k -in 'dates', 'customFields' -and $v -is [string]) { $v = ConvertFrom-Json -InputObject $v -AsHashtable }
        $in[$k] = $v
    }
    if ($Job.ItemTypeId) { $in['customItemTypeId'] = $Job.ItemTypeId }
    return [ordered]@{ type = 'TaskCreate'; clientId = "$($Job.Key)"; input = $in }
}

function Invoke-CsKitWrikeBatchCreate {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Jobs,
        [Parameter(Mandatory)]$Config,
        [hashtable]$Gate,
        [int]$ThrottleLimit = 1,
        [int]$BatchSize = 100,
        [int]$InFlight = 3,
        [hashtable]$Pipeline
    )
    if ($Jobs.Count -eq 0) { return }
    $size = [Math]::Min(100, [Math]::Max(1, $BatchSize))
    $fly = [Math]::Min(10, [Math]::Max(1, $InFlight))
    $byKey = [System.Collections.Generic.Dictionary[string, object]]::new([System.StringComparer]::Ordinal)
    foreach ($j in $Jobs) { $byKey["$($j.Key)"] = $j }
    $results = [System.Collections.Generic.List[object]]::new()
    $fallback = [System.Collections.Generic.List[object]]::new()
    $chunks = [System.Collections.Generic.List[object]]::new()
    for ($i = 0; $i -lt $Jobs.Count; $i += $size) { $chunks.Add(@($Jobs[$i..([Math]::Min($i + $size, $Jobs.Count) - 1)])) }
    for ($c = 0; $c -lt $chunks.Count; $c += $fly) {
        $pending = [System.Collections.Generic.List[object]]::new()
        for ($k = $c; $k -lt [Math]::Min($c + $fly, $chunks.Count); $k++) {
            $chunk = $chunks[$k]
            try {
                $jid = Submit-WrikeBatch -Operations @($chunk | ForEach-Object { ConvertTo-CsKitBatchOperation -Job $_ })
                $pending.Add([pscustomobject]@{ JobId = $jid; Chunk = $chunk })
            } catch {
                Write-CsKitWarn "Batch submit failed ($($_.Exception.Message)); $($chunk.Count) item(s) fall back to single requests."
                foreach ($x in $chunk) { $fallback.Add($x) }
            }
        }
        foreach ($p in $pending) {
            $job = Wait-WrikeAsyncJob -JobId $p.JobId
            $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            $batchOk = [System.Collections.Generic.List[object]]::new()
            foreach ($op in @($job.result.operations)) {
                $cid = "$($op.clientId)"
                if (-not $byKey.ContainsKey($cid) -or -not $seen.Add($cid)) { continue }
                $src = $byKey[$cid]
                if ($op.value -and $op.value.id) {
                    $okR = [pscustomobject]@{ Seq = $src.Index; Kind = $src.Kind; Key = $src.Key; Id = "$($op.value.id)"; Error = $null; Note = 'batch'; RelType = $null; Title = $src.Title }
                    $results.Add($okR)
                    $batchOk.Add($okR)
                } else {
                    Write-CsKitVerboseMessage "Batch op $cid failed ($($op.errorCode) $($op.errorMessage)); retrying as single request."
                    $fallback.Add($src)
                }
            }
            foreach ($x in $p.Chunk) { if (-not $seen.Contains("$($x.Key)")) { $fallback.Add($x) } }
            if ($Pipeline -and $batchOk.Count -gt 0) { Add-CsKitPipelineResults -Pipeline $Pipeline -Results $batchOk.ToArray() }
        }
    }
    if ($fallback.Count -gt 0) {
        Write-CsKitWarn "$($fallback.Count) item(s) created through the single-request path after batch failure."
        $fbOk = [System.Collections.Generic.List[object]]::new()
        foreach ($r in @(Invoke-CsKitWrikeParallel -Jobs $fallback.ToArray() -Config $Config -Gate $Gate -ThrottleLimit $ThrottleLimit)) { $results.Add($r); if ($r.Id) { $fbOk.Add($r) } }
        if ($Pipeline -and $fbOk.Count -gt 0) { Add-CsKitPipelineResults -Pipeline $Pipeline -Results $fbOk.ToArray() }
    }
    return @($results) | Sort-Object -Property Seq -Stable
}

function Invoke-CsKitWrikeCreate {
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Jobs,
        [Parameter(Mandatory)]$Config,
        [hashtable]$Gate,
        [int]$ThrottleLimit = 1,
        [int]$Batch = 0,
        [hashtable]$Pipeline
    )
    if ($Batch -gt 0) {
        $fly = if ($Config.limits -and $Config.limits.wrikeBatchInFlight) { [int]$Config.limits.wrikeBatchInFlight } else { 3 }
        return Invoke-CsKitWrikeBatchCreate -Jobs $Jobs -Config $Config -Gate $Gate -ThrottleLimit $ThrottleLimit -BatchSize $Batch -InFlight $fly -Pipeline $Pipeline
    }
    return Invoke-CsKitWrikeParallel -Jobs $Jobs -Config $Config -Gate $Gate -ThrottleLimit $ThrottleLimit
}

function Resolve-CsKitBatchSize {
    param([int]$Batch = -1, $Config)
    $b = $Batch
    if ($b -lt 0) {
        $b = 100
        if ($Config -and $Config.limits -and $null -ne $Config.limits.wrikeBatchSize -and "$($Config.limits.wrikeBatchSize)" -ne '') { $b = [int]$Config.limits.wrikeBatchSize }
    }
    return [int][Math]::Min(100, [Math]::Max(0, $b))
}

function Invoke-CsKitSeed {
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][ValidateSet('wrike-to-p6', 'p6-to-wrike')][string]$Direction,
        [string]$Dataset = 'standard',
        [string]$DatasetFile,
        [string]$RootFolderId,
        [string]$RootLink,
        [long]$P6ProjectObjectId,
        [switch]$AllowExisting,
        [switch]$DryRun,
        [switch]$NoPrompt,
        [hashtable]$Config,
        [string]$WorkDir,
        [string]$ResumeManifest,
        [int]$Batch = -1
    )
    # 1. Load dataset
    $datasetInfo = Find-CsKitDataset -DatasetId $Dataset -DatasetFile $DatasetFile
    $data = $datasetInfo.Data
    Test-CsKitJson -Object $data -Kind 'dataset' -FilePath $datasetInfo.Path
    $Batch = Resolve-CsKitBatchSize -Batch $Batch -Config $Config

    # 2. Safety check
    Assert-WriteAllowed -Config $Config -Project $Project -NoPrompt:$NoPrompt -DryRun:$DryRun

    # 3. Context & Manifest
    $ctx = Initialize-CsKitRunContext -Project $Project -WorkDir $WorkDir -Config $Config -Direction $Direction
    $manifest = $ctx.Manifest
    $manifest.datasetId = $Dataset

    $baseDate = if ($data.meta -and $data.meta.baseDate) { [datetime]::ParseExact($data.meta.baseDate, 'yyyy-MM-dd', $null) } else { (Get-Date).Date }

    $counts = [ordered]@{ folders = 0; tasks = 0; dependencies = 0 }
    $warnings = [System.Collections.Generic.List[string]]::new()

    if ($DryRun) {
        Write-CsKitInfo "[DRY-RUN] Planning seed for project '$Project' ($Direction)"
        Write-CsKitInfo "[DRY-RUN] Dataset: $($datasetInfo.Source) ($($datasetInfo.Path))"
        Write-CsKitInfo "[DRY-RUN] Folders to create: $(@($data.folders).Count)"
        Write-CsKitInfo "[DRY-RUN] Tasks to create: $(@($data.tasks).Count)"
        Write-CsKitInfo "[DRY-RUN] Dependencies to create: $(@($data.dependencies).Count)"

        $counts.folders = @($data.folders).Count
        $counts.tasks = @($data.tasks).Count
        $counts.dependencies = @($data.dependencies).Count

        return [ordered]@{
            status = 'ok'
            mode = 'dry-run'
            project = $Project
            direction = $Direction
            counts = $counts
            manifest = $ctx.ManifestPath
            warnings = @($warnings)
        }
    }

    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    if ($Direction -eq 'wrike-to-p6') {
        # Initialize Wrike
        $wConc = 4
        if ($Config.limits -and $null -ne $Config.limits.wrikeConcurrency -and "$($Config.limits.wrikeConcurrency)" -ne '') { $wConc = [Math]::Max(1, [int]$Config.limits.wrikeConcurrency) }
        $wGate = $null
        if ($wConc -gt 1) {
            $wGate = New-CsKitRateGate -WritesPerSecond ([double]$(if ($Config.limits -and $Config.limits.wrikeWritesPerSecond) { $Config.limits.wrikeWritesPerSecond } else { 5 }))
            Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond -RateGate $wGate
        } else {
            Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond
        }
        Write-CsKitInfo "Wrike seeding: concurrency $wConc$(if ($Batch -gt 0) { ", batch $Batch" })."

        # Resolve Wrike root
        $rootId = Resolve-WrikeRootFolder -RootFolderId $RootFolderId -RootLink $RootLink
        $rootInfo = Get-WrikeFolderInfo -FolderId $rootId
        $manifest.wrikeRootId = $rootId

        Write-CsKitInfo "Target Wrike root: '$($rootInfo.Title)' ($rootId) [subfolders: $($rootInfo.ChildFolderCount), tasks: $($rootInfo.TaskCount)]"

        if (-not $AllowExisting -and ($rootInfo.ChildFolderCount -gt 0 -or $rootInfo.TaskCount -gt 0)) {
            throw "Target Wrike root '$($rootInfo.Title)' is not empty ($($rootInfo.ChildFolderCount) folders, $($rootInfo.TaskCount) tasks). Pass --allow-existing to seed anyway."
        }

        # Resolve Item Type
        $itemTypeId = Get-WrikeItemTypeId -CustomItemTypeId ($Config.wrike.itemTypeIds | Select-Object -First 1) -CustomItemTypeTitle $Config.wrike.itemTypeTitle
        $manifest.itemTypeId = $itemTypeId

        # Seed Folders (level by level: parents before children)
        $folderMap = @{}
        $fByKey = @{}
        $folderIndex = @{}
        $fi = 0
        foreach ($f in $data.folders) { $fByKey[$f.key] = $f; $folderIndex[$f.key] = $fi; $fi++ }
        $levelOf = @{}
        foreach ($f in $data.folders) {
            $lvl = 1; $p = $f.parent; $guard = 0
            while ($p -and $fByKey.ContainsKey($p) -and $guard -lt 1000) { $lvl++; $p = $fByKey[$p].parent; $guard++ }
            $levelOf[$f.key] = $lvl
        }
        $maxLvl = 0
        foreach ($v in $levelOf.Values) { if ($v -gt $maxLvl) { $maxLvl = $v } }
        for ($lvl = 1; $lvl -le $maxLvl; $lvl++) {
            $folderJobs = [System.Collections.Generic.List[object]]::new()
            foreach ($f in $data.folders) {
                if ($levelOf[$f.key] -ne $lvl) { continue }
                $parentId = if ($f.parent -and $folderMap.ContainsKey($f.parent)) { $folderMap[$f.parent] } else { $rootId }
                $title = if ($f.title) { $f.title } else { $f.name }
                $folderJobs.Add([pscustomobject]@{ Kind = 'folder'; Index = $folderIndex[$f.key]; Key = $f.key; ParentId = $parentId; Title = $title })
            }
            foreach ($r in @(Invoke-CsKitWrikeCreate -Jobs $folderJobs.ToArray() -Config $Config -Gate $wGate -ThrottleLimit $wConc -Batch $Batch)) {
                if ($r.Id) {
                    $folderMap[$r.Key] = $r.Id
                    $manifest.keys[$r.Key] = @{ wrikeId = $r.Id; p6ObjectId = $null }
                    $counts.folders++
                    Write-CsKitVerboseMessage "Created folder $($r.Key) '$($r.Title)' -> $($r.Id)"
                } else {
                    $manifest.errors += "Folder $($r.Key): $($r.Error)"
                    Write-CsKitWarn "Failed to create folder $($r.Key): $($r.Error)"
                }
            }
        }
        Save-CsKitManifest -Manifest $manifest -Path $ctx.ManifestPath

        # Seed Tasks
        $taskMap = @{}
        $cfIds = $Config.wrike.fieldIds
        $stIds = $Config.wrike.statusIds
        $taskJobs = [System.Collections.Generic.List[object]]::new()
        $taskSeq = 0

        foreach ($t in $data.tasks) {
            if ($t.p6Only) { continue }
            $parentFolderId = if ($t.folder -and $folderMap.ContainsKey($t.folder)) { $folderMap[$t.folder] } else { $rootId }
            $title = if ($t.title) { $t.title } else { $t.name }

            $body = @{ title = $title }
            if ($t.dates) {
                $datesObj = [ordered]@{ type = if ($t.dates.type) { $t.dates.type } else { 'Planned' } }
                if ($null -ne $t.dates.startOffset) { $datesObj.start = $baseDate.AddDays([int]$t.dates.startOffset).ToString('yyyy-MM-dd') }
                if ($null -ne $t.dates.dueOffset) { $datesObj.due = $baseDate.AddDays([int]$t.dates.dueOffset).ToString('yyyy-MM-dd') }
                elseif ($null -ne $t.dates.finishOffset) { $datesObj.due = $baseDate.AddDays([int]$t.dates.finishOffset).ToString('yyyy-MM-dd') }
                elseif ($null -ne $t.dates.startOffset -and $null -ne $t.dates.durationDays) { $datesObj.due = $baseDate.AddDays([int]$t.dates.startOffset + [int]$t.dates.durationDays).ToString('yyyy-MM-dd') }
                if ($datesObj.type -eq 'Milestone' -and $datesObj.due -and -not $datesObj.start) { $datesObj.start = $datesObj.due }
                if ($t.dates.workOnWeekends) { $datesObj.workOnWeekends = $true }
                if ($datesObj.type -ne 'Backlog') { $body['dates'] = (J $datesObj) }
            }

            if ($t.status -and $stIds -and $stIds.Contains($t.status)) {
                $body['customStatus'] = $stIds[$t.status]
            }

            $cfs = @()
            if ($t.entrepreneur -and $cfIds -and $cfIds.Contains('entrepreneur') -and $cfIds.entrepreneur) {
                $cfs += @{ id = $cfIds.entrepreneur; value = "$($t.entrepreneur)" }
            }
            if ($null -ne $t.percent -and $cfIds -and $cfIds.Contains('avancement') -and $cfIds.avancement) {
                $cfs += @{ id = $cfIds.avancement; value = "$($t.percent)" }
            }
            if ($cfs.Count -gt 0) {
                $body['customFields'] = (J @($cfs))
            }

            $taskJobs.Add([pscustomobject]@{ Kind = 'task'; Index = $taskSeq; Key = $t.key; ParentId = $parentFolderId; Body = $body; ItemTypeId = $itemTypeId; Title = $title })
            $taskSeq++
        }
        $depPipeline = $null
        if ($Batch -gt 0 -and $wConc -gt 1 -and $wGate -and $data.dependencies) {
            $jobKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
            foreach ($tj in $taskJobs) { [void]$jobKeys.Add("$($tj.Key)") }
            $preDeps = [System.Collections.Generic.List[object]]::new()
            $depSeq = 0
            foreach ($d in $data.dependencies) {
                $predKey = if ($d.predecessor) { $d.predecessor } else { $d.pred }
                $succKey = if ($d.successor) { $d.successor } else { $d.succ }
                $relType = if ($d.relationType) { $d.relationType } else { $d.type }
                if (-not $relType) { $relType = 'FinishToStart' }
                if ($jobKeys.Contains("$predKey") -and $jobKeys.Contains("$succKey")) {
                    try {
                        $preDeps.Add([pscustomobject]@{ Seq = $depSeq; PredKey = "$predKey"; SuccKey = "$succKey"; RelType = (ConvertTo-WrikeRelationType $relType) })
                    } catch {
                        $manifest.errors += "Dependency ${predKey}->${succKey}: $($_.Exception.Message)"
                    }
                }
                $depSeq++
            }
            $depPipeline = New-CsKitDepPipeline -Groups @(Get-CsKitDependencyGroups -Dependencies $preDeps.ToArray())
            Start-CsKitDepWorkers -Pipeline $depPipeline -Config $Config -Gate $wGate -Count $wConc
            Write-CsKitInfo "Dependencies: $($preDeps.Count) in $($depPipeline.Groups.Count) group(s), started as their tasks are created ($wConc workers)."
        }
        try {
            $taskResults = @(Invoke-CsKitWrikeCreate -Jobs $taskJobs.ToArray() -Config $Config -Gate $wGate -ThrottleLimit $wConc -Batch $Batch -Pipeline $depPipeline)
        } catch {
            if ($depPipeline) { $depPipeline.Queue.CompleteAdding() }
            throw
        }
        foreach ($r in $taskResults) {
            if ($r.Id) {
                $taskMap[$r.Key] = $r.Id
                if ($manifest.keys.Contains($r.Key)) { $manifest.keys[$r.Key].wrikeId = $r.Id } else { $manifest.keys[$r.Key] = @{ wrikeId = $r.Id; p6ObjectId = $null } }
                $counts.tasks++
                Write-CsKitVerboseMessage "Created task $($r.Key) '$($r.Title)' -> $($r.Id)"
            } else {
                $manifest.errors += "Task $($r.Key): $($r.Error)"
                Write-CsKitWarn "Failed to create task $($r.Key): $($r.Error)"
            }
        }
        Save-CsKitManifest -Manifest $manifest -Path $ctx.ManifestPath

        # Seed Dependencies (pipeline: started during task creation)
        if ($depPipeline) {
            foreach ($r in @(Complete-CsKitDepPipeline -Pipeline $depPipeline)) {
                $label = $r.Key -replace '->', ' -> '
                if ($r.Id) {
                    $counts.dependencies++
                    if ($r.Note -eq '403-existing') {
                        Write-CsKitWarn "Dependency $label returned 403 but already exists (an earlier retried attempt succeeded); counted as created."
                    } else {
                        Write-CsKitVerboseMessage "Created dependency $label ($($r.RelType))"
                    }
                } else {
                    $manifest.errors += "Dependency $($r.Key): $($r.Error)"
                }
            }
        }
        # Seed Dependencies (each connected group sequential in one worker; groups in parallel)
        if ($data.dependencies -and -not $depPipeline) {
            $validDeps = [System.Collections.Generic.List[object]]::new()
            $depSeq = 0
            foreach ($d in $data.dependencies) {
                $predKey = if ($d.predecessor) { $d.predecessor } else { $d.pred }
                $succKey = if ($d.successor) { $d.successor } else { $d.succ }
                $relType = if ($d.relationType) { $d.relationType } else { $d.type }
                if (-not $relType) { $relType = 'FinishToStart' }
                if ($taskMap.ContainsKey($predKey) -and $taskMap.ContainsKey($succKey)) {
                    try {
                        $wType = ConvertTo-WrikeRelationType $relType
                        $validDeps.Add([pscustomobject]@{ Seq = $depSeq; PredKey = $predKey; SuccKey = $succKey; PredId = $taskMap[$predKey]; SuccId = $taskMap[$succKey]; RelType = $wType })
                    } catch {
                        $manifest.errors += "Dependency ${predKey}->${succKey}: $($_.Exception.Message)"
                    }
                }
                $depSeq++
            }
            $depGroups = @(Get-CsKitDependencyGroups -Dependencies $validDeps.ToArray())
            $depJobs = [System.Collections.Generic.List[object]]::new()
            for ($g = 0; $g -lt $depGroups.Count; $g++) { $depJobs.Add([pscustomobject]@{ Kind = 'depgroup'; Index = $g; Deps = $depGroups[$g].Deps }) }
            Write-CsKitInfo "Dependencies: $($validDeps.Count) in $($depGroups.Count) independent group(s)."
            foreach ($r in @(Invoke-CsKitWrikeParallel -Jobs $depJobs.ToArray() -Config $Config -Gate $wGate -ThrottleLimit $wConc)) {
                $label = $r.Key -replace '->', ' -> '
                if ($r.Id) {
                    $counts.dependencies++
                    if ($r.Note -eq '403-existing') {
                        Write-CsKitWarn "Dependency $label returned 403 but already exists (an earlier retried attempt succeeded); counted as created."
                    } else {
                        Write-CsKitVerboseMessage "Created dependency $label ($($r.RelType))"
                    }
                } else {
                    $manifest.errors += "Dependency $($r.Key): $($r.Error)"
                }
            }
        }

    } else {
        # Direction: p6-to-wrike
        Connect-P6Client -ApiBase $Config.p6.api -Token $Config.p6.token -Database $Config.p6.database -AuthMode $Config.p6.authMode

        $proj = if ($P6ProjectObjectId) { Get-P6ProjectByObjectId -ObjectId $P6ProjectObjectId } else { Find-P6Project -NameOrId $Project }
        $p6Oid = [long]$proj.ObjectId
        $manifest.p6ProjectObjectId = $p6Oid
        Write-CsKitInfo "Target P6 project: '$($proj.Name)' (ObjectId $p6Oid, Id $($proj.Id))"

        $existingActs = @(Get-P6Entities 'activity' 'ObjectId' "ProjectObjectId:eq:'$p6Oid'")
        $existingWbs = @(Get-P6Entities 'wbs' 'ObjectId' "ProjectObjectId:eq:'$p6Oid'")

        if (-not $AllowExisting -and ($existingActs.Count -gt 0 -or $existingWbs.Count -gt 0)) {
            throw "Target P6 project '$($proj.Name)' is not empty ($($existingWbs.Count) WBS, $($existingActs.Count) activities). Pass --allow-existing to seed anyway."
        }

        # Seed WBS
        $wbsMap = @{}
        foreach ($w in $data.folders) {
            $parentWbs = if ($w.parent -and $wbsMap.ContainsKey($w.parent)) { $wbsMap[$w.parent] } else { $p6Oid }
            $wbsName = if ($w.name) { $w.name } else { $w.title }
            $wbsCode = if ($w.code) { $w.code } else { $w.key }

            $body = [ordered]@{ ProjectObjectId = $p6Oid; ParentObjectId = $parentWbs; Code = $wbsCode; Name = $wbsName }
            try {
                $r = Invoke-P6Api POST '/wbs' $body
                $oid = Get-NewObjectId $r
                if (-not $oid) {
                    $oid = [long](@(Get-P6Entities 'wbs' 'ObjectId,Code,ParentObjectId' "ProjectObjectId:eq:'$p6Oid' :and: Code:eq:'$(QP6 $wbsCode)'")[0].ObjectId)
                }
                $wbsMap[$w.key] = $oid
                $manifest.keys[$w.key] = @{ wrikeId = $null; p6ObjectId = $oid }
                $counts.folders++
                Write-CsKitVerboseMessage "Created WBS $($w.key) [$wbsCode] '$wbsName' -> $oid"
            } catch {
                $manifest.errors += "WBS $($w.key): $($_.Exception.Message)"
                Write-CsKitWarn "Failed to create WBS $($w.key): $($_.Exception.Message)"
            }
        }
        Save-CsKitManifest -Manifest $manifest -Path $ctx.ManifestPath

        # Seed Activities
        $actMap = @{}
        foreach ($a in $data.tasks) {
            $wbsOid = if ($a.folder -and $wbsMap.ContainsKey($a.folder)) { $wbsMap[$a.folder] } elseif ($a.wbs -and $wbsMap.ContainsKey($a.wbs)) { $wbsMap[$a.wbs] } else { $null }
            $actName = if ($a.name) { $a.name } else { $a.title }
            $actId = if ($a.p6Id) { $a.p6Id } elseif ($a.id) { $a.id } else { $a.key }
            $actType = if ($a.type) { $a.type } else { 'Task Dependent' }

            $body = [ordered]@{ ProjectObjectId = $p6Oid; Id = $actId; Name = $actName; Type = $actType }
            if ($wbsOid) { $body.WBSObjectId = $wbsOid }

            if ($a.dates) {
                if ($null -ne $a.dates.startOffset) {
                    $body.PlannedStartDate = ConvertTo-P6Date ($baseDate.AddDays([int]$a.dates.startOffset).AddHours(8))
                }
                if ($null -ne $a.dates.finishOffset) {
                    $body.PlannedFinishDate = ConvertTo-P6Date ($baseDate.AddDays([int]$a.dates.finishOffset).AddHours(17))
                } elseif ($null -ne $a.dates.dueOffset) {
                    $body.PlannedFinishDate = ConvertTo-P6Date ($baseDate.AddDays([int]$a.dates.dueOffset).AddHours(17))
                }
                if ($null -ne $a.dates.durationHours) {
                    $body.PlannedDuration = [double]$a.dates.durationHours
                }
            }

            try {
                $r = Invoke-P6Api POST '/activity' $body
                $oid = Get-NewObjectId $r
                if (-not $oid) {
                    $oid = [long](@(Get-P6Entities 'activity' 'ObjectId,Id' "ProjectObjectId:eq:'$p6Oid' :and: Id:eq:'$(QP6 $actId)'")[0].ObjectId)
                }
                $actMap[$a.key] = $oid
                if ($manifest.keys.Contains($a.key)) {
                    $manifest.keys[$a.key].p6ObjectId = $oid
                } else {
                    $manifest.keys[$a.key] = @{ wrikeId = $null; p6ObjectId = $oid }
                }
                $counts.tasks++
                Write-CsKitVerboseMessage "Created Activity $($a.key) [$actId] '$actName' -> $oid"

                # Status / Percent / Entrepreneur extras
                if ($a.status -in 'inProgress', 'completed') {
                    $actualStart = if ($null -ne $a.actualStartOffset) { $baseDate.AddDays([int]$a.actualStartOffset).AddHours(8) } else { (Get-Date).Date.AddDays(-7).AddHours(8) }
                    $u = [ordered]@{ ObjectId = $oid; ActualStartDate = (ConvertTo-P6Date $actualStart) }
                    if ($a.status -eq 'completed') {
                        $actualFinish = if ($null -ne $a.actualFinishOffset) { $baseDate.AddDays([int]$a.actualFinishOffset).AddHours(17) } else { (Get-Date).Date.AddDays(-1).AddHours(17) }
                        $u.ActualFinishDate = (ConvertTo-P6Date $actualFinish)
                        $u.Status = 'Completed'
                    } else {
                        $u.Status = 'In Progress'
                    }
                    try { Invoke-P6Api PUT '/activity' $u | Out-Null } catch { $manifest.errors += "Activity $($a.key) status: $($_.Exception.Message)" }
                }

                if ($null -ne $a.percent -and $Config.p6.percentCompleteType) {
                    try {
                        Invoke-P6Api PUT '/activity' @{ ObjectId = $oid; PercentCompleteType = $Config.p6.percentCompleteType; PhysicalPercentComplete = ([double]$a.percent / 100) } | Out-Null
                    } catch {}
                }

                if ($a.entrepreneur -and $Config.p6.entrepreneurUdfTypeId) {
                    try {
                        Invoke-P6Api POST '/udfValue' @{ UDFTypeObjectId = [long]$Config.p6.entrepreneurUdfTypeId; ForeignObjectId = $oid; Text = "$($a.entrepreneur)" } | Out-Null
                    } catch {}
                }

            } catch {
                $manifest.errors += "Activity $($a.key): $($_.Exception.Message)"
                Write-CsKitWarn "Failed to create activity $($a.key): $($_.Exception.Message)"
            }
        }
        Save-CsKitManifest -Manifest $manifest -Path $ctx.ManifestPath

        # Seed Relationships
        if ($data.dependencies) {
            foreach ($d in $data.dependencies) {
                $predKey = if ($d.predecessor) { $d.predecessor } else { $d.pred }
                $succKey = if ($d.successor) { $d.successor } else { $d.succ }
                $relType = if ($d.relationType) { $d.relationType } else { $d.type }
                if (-not $relType) { $relType = 'FinishToStart' }
                $lag = if ($null -ne $d.lagHours) { [double]$d.lagHours } else { 0 }

                if ($actMap.ContainsKey($predKey) -and $actMap.ContainsKey($succKey)) {
                    $p = $actMap[$predKey]
                    $s = $actMap[$succKey]
                    try {
                        $relType = ConvertTo-P6RelationType $relType
                        Invoke-P6Api POST '/relationship' @{ PredecessorActivityObjectId = $p; SuccessorActivityObjectId = $s; Type = $relType; Lag = $lag } | Out-Null
                        $counts.dependencies++
                        Write-CsKitVerboseMessage "Created relationship $predKey -> $succKey ($relType)"
                    } catch {
                        $manifest.errors += "Relationship ${predKey}->${succKey}: $($_.Exception.Message)"
                    }
                }
            }
        }
    }

    $sw.Stop()
    Add-CsKitPerfLog -PerfLogPath $ctx.PerfLogPath -Phase 'Seed' -DurationSeconds $sw.Elapsed.TotalSeconds -Details @{ Direction = $Direction; Folders = $counts.folders; Tasks = $counts.tasks; Deps = $counts.dependencies }
    Save-CsKitManifest -Manifest $manifest -Path $ctx.ManifestPath

    Write-CsKitInfo "Seeding complete for project '$Project' ($Direction)."
    Write-CsKitInfo "Folders/WBS: $($counts.folders), Tasks/Activities: $($counts.tasks), Dependencies: $($counts.dependencies)"
    Write-CsKitInfo "Manifest saved: $($ctx.ManifestPath)"

    return [ordered]@{
        status = if ($manifest.errors.Count -eq 0) { 'ok' } else { 'warning' }
        project = $Project
        direction = $Direction
        counts = $counts
        manifest = $ctx.ManifestPath
        runDir = $ctx.RunDir
        warnings = @($warnings)
    }
}
