# Scale dataset generator, change plan generator, executor and oracle verifier for CsKit
#Requires -Version 7.2

function ConvertFrom-CsKitMixSpec {
    param(
        [string]$MixSpec,
        [hashtable]$Defaults
    )
    $result = @{} + $Defaults
    if (-not $MixSpec) { return $result }
    $parts = $MixSpec -split '[,;]'
    foreach ($p in $parts) {
        if ($p -match '^\s*([A-Za-z0-9_]+)\s*=\s*(\d+(?:\.\d+)?)\s*$') {
            $result[$Matches[1]] = [double]$Matches[2]
        }
    }
    return $result
}

function New-CsKitScaleDataset {
    param(
        [Parameter(Mandatory)][int]$Folders,
        [Parameter(Mandatory)][int]$Depth,
        [Parameter(Mandatory)][int]$Tasks,
        [Parameter(Mandatory)][int]$Deps,
        [int]$Seed = 42,
        [string]$MixSpec,
        [string]$BaseDate = '2026-11-30',
        [string]$ProjectName = 'ScaleProject',
        [int]$DepCluster = 50
    )
    $rng = [System.Random]::new($Seed)

    $defaultMix = @{
        milestones = 5.0
        inProgress = 15.0
        completed = 10.0
        multiParent = 2.0
        subtasks = 3.0
        longNames = 1.0
        specialChars = 2.0
        weekendDates = 3.0
    }
    $mix = ConvertFrom-CsKitMixSpec -MixSpec $MixSpec -Defaults $defaultMix

    # 1. Build Folders tree
    $folderList = [System.Collections.Generic.List[object]]::new()
    $leafFolders = [System.Collections.Generic.List[string]]::new()

    # Ensure at least 1 folder
    $totalFolders = [math]::Max(1, $Folders)
    $maxDepth = [math]::Max(1, $Depth)

    # Queue of parent folder keys per depth
    $foldersByDepth = @{}
    for ($d = 1; $d -le $maxDepth; $d++) { $foldersByDepth[$d] = [System.Collections.Generic.List[string]]::new() }

    # Top-level root folders
    $topCount = [math]::Min($totalFolders, [math]::Max(1, [math]::Ceiling($totalFolders / $maxDepth)))
    for ($i = 1; $i -le $topCount; $i++) {
        $fKey = "F{0:D2}" -f $i
        $folderList.Add([ordered]@{
            key = $fKey
            parent = $null
            title = "{0:D2} - Section $i" -f $i
            name = "{0:D2} - Section $i" -f $i
            code = "$i"
            useCases = "Scale level 1"
        })
        $foldersByDepth[1].Add($fKey)
    }

    # Remaining folders distributed down to depth
    $currentFIndex = $topCount + 1
    $curDepth = 2
    while ($currentFIndex -le $totalFolders) {
        $parentCandidates = $foldersByDepth[$curDepth - 1]
        if ($parentCandidates.Count -eq 0) {
            $curDepth = 1
            $parentCandidates = $foldersByDepth[1]
        }
        $parentKey = $parentCandidates[$rng.Next(0, $parentCandidates.Count)]
        $fKey = "F{0:D2}_{1}" -f $currentFIndex, $curDepth
        $folderList.Add([ordered]@{
            key = $fKey
            parent = $parentKey
            title = ("Lot {0:D3} (D{1})" -f $currentFIndex, $curDepth)
            name = ("Lot {0:D3} (D{1})" -f $currentFIndex, $curDepth)
            code = "$currentFIndex"
            useCases = "Scale level $curDepth"
        })
        $foldersByDepth[$curDepth].Add($fKey)
        $currentFIndex++
        $curDepth = if ($curDepth -lt $maxDepth) { $curDepth + 1 } else { 2 }
    }

    # Identify leaf folders (folders with no children)
    $parentKeys = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($f in $folderList) { if ($f.parent) { [void]$parentKeys.Add($f.parent) } }
    foreach ($f in $folderList) {
        if (-not $parentKeys.Contains($f.key)) {
            $leafFolders.Add($f.key)
        }
    }
    if ($leafFolders.Count -eq 0) { $leafFolders.Add($folderList[0].key) }

    # 2. Build Tasks
    $taskList = [System.Collections.Generic.List[object]]::new()
    $totalTasks = [math]::Max(1, $Tasks)

    # Edge cases library
    $accentNames = @("Échafaudage & Maçonnerie", "Bétonnière & Préchauffage", "Coulée de béton armé", "Étanchéité toiture")
    $emojiNames = @("🏗️ Levage éléments préfabriqués", "⚡ Raccordement électrique", "🚪 Pose menuiseries", "🔧 Tuyauterie")
    $quoteNames = @('Pose "Type B" & finition', "Isolation 'Standard'", "Ancrage ""Spécial""")
    $longNameTemplate = "Travaux d'ingénierie préliminaire et validation d'assurance qualité avec inspections régulières et certification 120"

    # Pre-calculate counts based on mix percentages to ensure within ±2%
    $milestoneCount = [int][math]::Round(($mix['milestones'] / 100.0) * $totalTasks)
    $inProgCount = [int][math]::Round(($mix['inProgress'] / 100.0) * $totalTasks)
    $compCount = [int][math]::Round(($mix['completed'] / 100.0) * $totalTasks)
    $weekendCount = [int][math]::Round(($mix['weekendDates'] / 100.0) * $totalTasks)
    $longNameCount = if ($mix.ContainsKey('longNames')) { [int][math]::Round(($mix['longNames'] / 100.0) * $totalTasks) } else { 0 }
    $specialCharCount = if ($mix.ContainsKey('specialChars')) { [int][math]::Round(($mix['specialChars'] / 100.0) * $totalTasks) } else { 0 }
    $subtasksCount = if ($mix.ContainsKey('subtasks')) { [int][math]::Round(($mix['subtasks'] / 100.0) * $totalTasks) } else { 0 }
    $multiParentCount = if ($mix.ContainsKey('multiParent')) { [int][math]::Round(($mix['multiParent'] / 100.0) * $totalTasks) } else { 0 }

    # Create shuffled task indices for traits
    $indices = [System.Collections.Generic.List[int]]::new()
    for ($i = 0; $i -lt $totalTasks; $i++) { $indices.Add($i) }
    # Fisher-Yates shuffle
    for ($i = $totalTasks - 1; $i -gt 0; $i--) {
        $j = $rng.Next(0, $i + 1)
        $tmp = $indices[$i]; $indices[$i] = $indices[$j]; $indices[$j] = $tmp
    }

    $milestoneSet = [System.Collections.Generic.HashSet[int]]::new()
    for ($i = 0; $i -lt [math]::Min($milestoneCount, $totalTasks); $i++) { [void]$milestoneSet.Add($indices[$i]) }

    $statusSet = @{}
    $curIdx = 0
    for ($i = 0; $i -lt [math]::Min($inProgCount, $totalTasks); $i++) {
        $statusSet[$indices[$curIdx]] = 'inProgress'
        $curIdx++
    }
    for ($i = 0; $i -lt [math]::Min($compCount, $totalTasks - $curIdx); $i++) {
        $statusSet[$indices[$curIdx]] = 'completed'
        $curIdx++
    }

    $weekendSet = [System.Collections.Generic.HashSet[int]]::new()
    for ($i = 0; $i -lt [math]::Min($weekendCount, $totalTasks); $i++) {
        [void]$weekendSet.Add($rng.Next(0, $totalTasks))
    }

    $longNameSet = [System.Collections.Generic.HashSet[int]]::new()
    $specialCharSet = [System.Collections.Generic.HashSet[int]]::new()
    for ($i = 0; $i -lt [math]::Min($longNameCount, $totalTasks); $i++) {
        [void]$longNameSet.Add($rng.Next(0, $totalTasks))
    }
    for ($i = 0; $i -lt [math]::Min($specialCharCount, $totalTasks); $i++) {
        $pick = $rng.Next(0, $totalTasks)
        if (-not $longNameSet.Contains($pick)) {
            [void]$specialCharSet.Add($pick)
        }
    }

    $subtaskSet = [System.Collections.Generic.HashSet[int]]::new()
    for ($i = 0; $i -lt [math]::Min($subtasksCount, $totalTasks); $i++) {
        [void]$subtaskSet.Add($rng.Next(1, $totalTasks))
    }

    $multiParentSet = [System.Collections.Generic.HashSet[int]]::new()
    for ($i = 0; $i -lt [math]::Min($multiParentCount, $totalTasks); $i++) {
        [void]$multiParentSet.Add($rng.Next(0, $totalTasks))
    }

    for ($tIdx = 0; $tIdx -lt $totalTasks; $tIdx++) {
        $tKey = "T{0:D4}" -f ($tIdx + 1)
        $folder = $leafFolders[$tIdx % $leafFolders.Count]

        $isMilestone = $milestoneSet.Contains($tIdx)
        $status = if ($statusSet.ContainsKey($tIdx)) { $statusSet[$tIdx] } else { 'notStarted' }
        $isWeekend = $weekendSet.Contains($tIdx)

        # Title variation
        $title = if ($longNameSet.Contains($tIdx)) { $longNameTemplate }
                 elseif ($specialCharSet.Contains($tIdx)) {
                     $specialOptions = $accentNames + $emojiNames + $quoteNames
                     $specialOptions[$rng.Next(0, $specialOptions.Length)]
                 }
                 else { "Activité {0:D4} $ProjectName" -f ($tIdx + 1) }

        $startOffset = ($tIdx % 100) * 2
        $durationDays = if ($isMilestone) { 0 } else { $rng.Next(1, 10) }
        $dueOffset = $startOffset + $durationDays

        $dates = [ordered]@{
            type = if ($isMilestone) { 'Milestone' } else { 'Planned' }
            startOffset = $startOffset
            dueOffset = $dueOffset
            durationDays = $durationDays
            workOnWeekends = $isWeekend
        }

        $type = if ($isMilestone) { 'Finish Milestone' } else { 'Task Dependent' }
        $percent = switch ($status) {
            'completed' { 100 }
            'inProgress' { 50 }
            default { 0 }
        }

        $superTaskKey = if ($subtaskSet.Contains($tIdx) -and $tIdx -gt 0) {
            "T{0:D4}" -f $rng.Next(1, $tIdx + 1)
        } else { $null }

        $extraParentFolder = if ($multiParentSet.Contains($tIdx) -and $folderList.Count -gt 1) {
            $otherFolders = @($folderList | Where-Object { $_.key -ne $folder } | ForEach-Object key)
            if ($otherFolders.Count -gt 0) { $otherFolders[$rng.Next(0, $otherFolders.Count)] } else { $null }
        } else { $null }

        $taskObj = [ordered]@{
            key = $tKey
            folder = $folder
            wbs = $folder
            title = $title
            name = $title
            id = "A{0:D4}" -f ($tIdx + 1)
            p6Id = "A{0:D4}" -f ($tIdx + 1)
            status = $status
            type = $type
            percent = $percent
            entrepreneur = $(if ($tIdx % 5 -eq 0) { "ENT-{0}" -f (($tIdx % 3) + 1) } else { $null })
            dates = $dates
        }

        if ($superTaskKey) { $taskObj['superTask'] = $superTaskKey }
        if ($extraParentFolder) { $taskObj['extraParent'] = $extraParentFolder }

        if ($status -in 'inProgress', 'completed') {
            $taskObj['actualStartOffset'] = $startOffset - 10
            if ($status -eq 'completed') {
                $taskObj['actualFinishOffset'] = $startOffset - 2
            }
        }

        $taskList.Add($taskObj)
    }

    # 3. Build Dependencies (GUARANTEED ACYCLIC by ordering $predIdx < $succIdx)
    $depList = [System.Collections.Generic.List[object]]::new()
    # Dependencies only link tasks inside the same block of $clusterSize consecutive tasks.
    # DepCluster <= 1 means one block = all tasks, which reproduces the legacy output exactly.
    $clusterSize = if ($DepCluster -gt 1) { $DepCluster } else { $totalTasks }
    $maxPossible = [long]0
    for ($blockStart = 0; $blockStart -lt $totalTasks; $blockStart += $clusterSize) {
        $blockLen = [long][math]::Min($clusterSize, $totalTasks - $blockStart)
        $maxPossible += [long]($blockLen * ($blockLen - 1) / 2)
    }
    $totalDeps = [int][math]::Min([long]$Deps, $maxPossible)
    $createdPairs = [System.Collections.Generic.HashSet[string]]::new()

    $relTypes = @('FinishToStart', 'FinishToStart', 'FinishToStart', 'StartToStart', 'FinishToFinish', 'StartToFinish')
    $lagOptions = @(0, 0, 8, 16, -8)

    # Primary linear chain on subsets of tasks
    for ($i = 0; $i -lt [math]::Min($totalDeps, $totalTasks - 1); $i++) {
        if ([math]::Floor($i / $clusterSize) -ne [math]::Floor(($i + 1) / $clusterSize)) { continue }
        $p = $taskList[$i].key
        $s = $taskList[$i + 1].key
        $pairKey = "$p->$s"
        if (-not $createdPairs.Contains($pairKey)) {
            [void]$createdPairs.Add($pairKey)
            $rType = $relTypes[$rng.Next(0, $relTypes.Length)]
            $lag = $lagOptions[$rng.Next(0, $lagOptions.Length)]
            $depList.Add([ordered]@{
                predecessor = $p; pred = $p
                successor = $s; succ = $s
                relationType = $rType; type = $rType
                lagHours = $lag
                useCases = "Scale chain"
            })
        }
    }

    # Extra acyclic dependencies ($pIdx < $sIdx)
    while ($depList.Count -lt $totalDeps) {
        $pIdx = $rng.Next(0, $totalTasks - 1)
        $blockEnd = [int][math]::Min($totalTasks, ([math]::Floor($pIdx / $clusterSize) + 1) * $clusterSize)
        if ($pIdx + 1 -ge $blockEnd) { continue }
        $sIdx = $rng.Next($pIdx + 1, $blockEnd)
        $p = $taskList[$pIdx].key
        $s = $taskList[$sIdx].key
        $pairKey = "$p->$s"
        if (-not $createdPairs.Contains($pairKey)) {
            [void]$createdPairs.Add($pairKey)
            $rType = $relTypes[$rng.Next(0, $relTypes.Length)]
            $lag = $lagOptions[$rng.Next(0, $lagOptions.Length)]
            $depList.Add([ordered]@{
                predecessor = $p; pred = $p
                successor = $s; succ = $s
                relationType = $rType; type = $rType
                lagHours = $lag
                useCases = "Scale random acyclic"
            })
        }
    }

    return [ordered]@{
        meta = [ordered]@{
            name = "$ProjectName"
            version = "1.0.0"
            baseDate = $BaseDate
            description = "Scale dataset: $totalFolders folders, $totalTasks tasks, $($depList.Count) deps (seed=$Seed)"
        }
        folders = $folderList
        tasks = $taskList
        dependencies = $depList
    }
}

function Export-CsKitDatasetFile {
    param(
        [Parameter(Mandatory)][string]$OutFile,
        [Parameter(Mandatory)][int]$Folders,
        [Parameter(Mandatory)][int]$Depth,
        [Parameter(Mandatory)][int]$Tasks,
        [Parameter(Mandatory)][int]$Deps,
        [int]$Seed = 42,
        [string]$MixSpec,
        [string]$ProjectName = 'ScaleProject',
        [int]$DepCluster = 50
    )
    $ds = New-CsKitScaleDataset -Folders $Folders -Depth $Depth -Tasks $Tasks -Deps $Deps -Seed $Seed -MixSpec $MixSpec -ProjectName $ProjectName -DepCluster $DepCluster
    Test-CsKitJson -Object $ds -Kind 'dataset' -FilePath $OutFile

    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutFile))
    if ($parent -and !(Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $json = $ds | ConvertTo-Json -Depth 10
    Set-Content -LiteralPath $OutFile -Value $json -Encoding UTF8
    Write-CsKitInfo "Dataset file written to $OutFile ($Folders folders, $Tasks tasks, $Deps dependencies)."
    return $OutFile
}

function New-CsKitChangePlan {
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][int]$Count,
        [Parameter(Mandatory)][ValidateSet('wrike', 'p6', 'both')][string]$Side,
        [string]$MixSpec,
        [int]$Seed = 42,
        [switch]$AllowDeletes,
        [switch]$AllowOverlap,
        [Parameter(Mandatory)][string]$OutFile,
        [string]$WorkDir
    )
    $mPath = Get-LatestManifest -Project $Project -WorkDir $WorkDir
    if (-not $mPath -or -not (Test-Path -LiteralPath $mPath)) {
        throw "No manifest found for project '$Project'. Cannot generate changes without existing items."
    }
    $manifest = Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $existingKeys = @($manifest.keys.PSObject.Properties.Name)
    if ($existingKeys.Count -eq 0) {
        throw "Manifest contains no item keys."
    }

    $rng = [System.Random]::new($Seed)
    $defaultMix = @{ rename = 30.0; dates = 25.0; status = 15.0; move = 10.0; create = 10.0; dependency = 10.0 }
    $mix = if ($MixSpec) {
        ConvertFrom-CsKitMixSpec -MixSpec $MixSpec -Defaults @{ rename = 0.0; dates = 0.0; status = 0.0; move = 0.0; create = 0.0; dependency = 0.0 }
    } else {
        $defaultMix
    }

    $opsPool = [System.Collections.Generic.List[string]]::new()
    for ($i = 0; $i -lt [int]$mix['rename']; $i++) { $opsPool.Add('rename') }
    for ($i = 0; $i -lt [int]$mix['dates']; $i++) { $opsPool.Add('dates') }
    for ($i = 0; $i -lt [int]$mix['status']; $i++) { $opsPool.Add('status') }
    for ($i = 0; $i -lt [int]$mix['move']; $i++) { $opsPool.Add('move') }
    for ($i = 0; $i -lt [int]$mix['create']; $i++) { $opsPool.Add('create') }
    for ($i = 0; $i -lt [int]$mix['dependency']; $i++) { $opsPool.Add('dependency') }
    if ($AllowDeletes) {
        $delCount = if ($MixSpec -and $mix.ContainsKey('delete')) { [int]$mix['delete'] } elseif ($MixSpec) { 0 } else { 10 }
        for ($i = 0; $i -lt $delCount; $i++) { $opsPool.Add('delete') }
    }
    if ($opsPool.Count -eq 0) {
        foreach ($k in $defaultMix.Keys) {
            for ($i = 0; $i -lt [int]$defaultMix[$k]; $i++) { $opsPool.Add($k) }
        }
    }

    $usedKeys = [System.Collections.Generic.HashSet[string]]::new()
    $planItems = [System.Collections.Generic.List[object]]::new()

    for ($idx = 1; $idx -le $Count; $idx++) {
        $opType = $opsPool[$rng.Next(0, $opsPool.Count)]

        # Pick random unused key if no overlap
        $availableKeys = if ($AllowOverlap) { $existingKeys } else { @($existingKeys | Where-Object { -not $usedKeys.Contains($_) }) }
        if ($availableKeys.Count -eq 0) {
            Write-CsKitWarn "No more unused keys available. Generated $idx items."
            break
        }
        $targetKey = $availableKeys[$rng.Next(0, $availableKeys.Count)]
        [void]$usedKeys.Add($targetKey)

        $changeItem = [ordered]@{
            id = "CHG-{0:D3}" -f $idx
            itemKey = $targetKey
            side = $Side
            opType = $opType
            field = $null
            rowType = 'task'
            expectedAction = 'Wrike / Primavera'
            operations = @()
        }

        switch ($opType) {
            'rename' {
                $changeItem.field = 'title'
                $changeItem.expectedAction = 'Wrike / Primavera'
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'renameTask'; task = $targetKey; title = "Renamed Wrike $targetKey" }
                }
                if ($Side -in 'p6', 'both') {
                    $newName = if ($Side -eq 'both') { "Renamed P6 Conflicting $targetKey" } else { "Renamed P6 $targetKey" }
                    $ops += @{ side = 'p6'; op = 'renameActivity'; task = $targetKey; name = $newName }
                }
                $changeItem.operations = $ops
            }
            'dates' {
                $changeItem.field = 'dates'
                # If Not Started task has shifted dates in P6, app displays "A modifier manuellement"
                $changeItem.expectedAction = 'None'
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'shiftTaskDates'; task = $targetKey; startDays = 3; dueDays = 3 }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'shiftActivityDates'; task = $targetKey; days = 5 }
                }
                $changeItem.operations = $ops
            }
            'status' {
                $changeItem.field = 'status'
                $changeItem.expectedAction = 'Wrike / Primavera'
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'setStatus'; task = $targetKey; status = 'inProgress' }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'setActivityStatus'; task = $targetKey; status = 'Completed' }
                }
                $changeItem.operations = $ops
            }
            'delete' {
                $changeItem.field = 'deletion'
                $changeItem.expectedAction = 'Conserver / Retirer'
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'deleteTask'; task = $targetKey }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'deleteActivity'; task = $targetKey }
                }
                $changeItem.operations = $ops
            }
            'move' {
                $changeItem.field = 'parent'
                $changeItem.expectedAction = 'Wrike / Primavera'
                $destFolder = ($existingKeys | Where-Object { $_ -ne $targetKey -and $_ -match '^F' } | Select-Object -First 1)
                if (-not $destFolder) { $destFolder = $targetKey }
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'moveTask'; task = $targetKey; toFolder = $destFolder }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'moveActivity'; task = $targetKey; toFolder = $destFolder }
                }
                $changeItem.operations = $ops
            }
            'create' {
                $changeItem.field = 'creation'
                $changeItem.expectedAction = 'Conserver / Retirer'
                $targetFolder = ($existingKeys | Where-Object { $_ -match '^F' } | Select-Object -First 1)
                if (-not $targetFolder) { $targetFolder = $existingKeys[0] }
                $newRef = "N{0:D3}" -f $idx
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'createTask'; folder = $targetFolder; title = "Nouvelle tâche $newRef"; ref = $newRef; startDays = 0; dueDays = 5 }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'createActivity'; folder = $targetFolder; name = "Nouvelle activité $newRef"; ref = $newRef; startDays = 0; dueDays = 5 }
                }
                $changeItem.operations = $ops
            }
            'dependency' {
                $changeItem.field = 'dependencies'
                $changeItem.expectedAction = 'Wrike / Primavera'
                $otherTask = ($existingKeys | Where-Object { $_ -ne $targetKey -and $_ -match '^T' } | Select-Object -First 1)
                if (-not $otherTask) { $otherTask = $targetKey }
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'addDependency'; pred = $targetKey; succ = $otherTask; type = 'FinishToStart' }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'createRelationship'; pred = $targetKey; succ = $otherTask; type = 'FinishToStart'; lagHours = 0 }
                }
                $changeItem.operations = $ops
            }
            default {
                # General field update
                $changeItem.field = 'entrepreneur'
                $changeItem.expectedAction = 'Wrike / Primavera'
                $ops = @()
                if ($Side -in 'wrike', 'both') {
                    $ops += @{ side = 'wrike'; op = 'setEntrepreneur'; task = $targetKey; value = 'ENT-TEST-MOD' }
                }
                if ($Side -in 'p6', 'both') {
                    $ops += @{ side = 'p6'; op = 'setEntrepreneur'; task = $targetKey; value = 'ENT-TEST-MOD-P6' }
                }
                $changeItem.operations = $ops
            }
        }
        $planItems.Add($changeItem)
    }

    $plan = [ordered]@{
        meta = [ordered]@{
            project = $Project
            createdAt = (Get-Date).ToString('o')
            count = $planItems.Count
            side = $Side
            seed = $Seed
        }
        changes = $planItems
    }

    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutFile))
    if ($parent -and !(Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $json = $plan | ConvertTo-Json -Depth 10
    Set-Content -LiteralPath $OutFile -Value $json -Encoding UTF8
    Write-CsKitInfo "Change plan written to $OutFile ($($planItems.Count) changes, side=$Side)."
    return $OutFile
}

function Invoke-CsKitVerifyChanges {
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$PlanFile,
        [string]$CandidatesFile,
        [switch]$Fetch,
        [hashtable]$Config,
        [string]$WorkDir
    )
    if (-not (Test-Path -LiteralPath $PlanFile)) {
        throw "Plan file not found: $PlanFile"
    }
    $plan = Get-Content -LiteralPath $PlanFile -Raw -Encoding UTF8 | ConvertFrom-Json

    $candidates = $null
    if ($Fetch) {
        $mPath = Get-LatestManifest -Project $Project -WorkDir $WorkDir
        $manifest = Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $p6Oid = $manifest.p6ProjectObjectId
        $appUrl = if ($Config.app -and $Config.app.url) { $Config.app.url } else { 'https://localhost:7015' }
        $url = "$appUrl/api/updates/projects/$p6Oid/candidates?includeRelations=true"
        Write-CsKitInfo "Fetching candidate changes from $url..."
        $r = Invoke-RestMethod -Uri $url -SkipCertificateCheck
        $candidates = $r
    } elseif ($CandidatesFile) {
        if (-not (Test-Path -LiteralPath $CandidatesFile)) {
            throw "Candidates file not found: $CandidatesFile"
        }
        $candidates = Get-Content -LiteralPath $CandidatesFile -Raw -Encoding UTF8 | ConvertFrom-Json
    } else {
        throw "Provide --candidates <file.json> or --fetch to retrieve candidate changes."
    }

    $cList = if ($candidates -is [System.Collections.IEnumerable] -and -not ($candidates -is [string])) { @($candidates) }
             elseif ($candidates.candidates) { @($candidates.candidates) }
             elseif ($candidates.items) { @($candidates.items) }
             else { @($candidates) }

    # Map candidate rows
    $matchedCandidates = [System.Collections.Generic.HashSet[int]]::new()
    $detected = 0
    $missed = 0
    $reportRows = [System.Collections.Generic.List[object]]::new()

    foreach ($chg in $plan.changes) {
        $key = $chg.itemKey
        $field = $chg.field

        # Search matching candidate
        $foundIndex = -1
        for ($i = 0; $i -lt $cList.Count; $i++) {
            if ($matchedCandidates.Contains($i)) { continue }
            $cand = $cList[$i]
            $matchKey = ($cand.itemKey -eq $key -or $cand.key -eq $key -or $cand.title -match $key -or $cand.name -match $key -or $cand.itemId -match $key)
            if ($matchKey) {
                $foundIndex = $i
                break
            }
        }

        if ($foundIndex -ge 0) {
            [void]$matchedCandidates.Add($foundIndex)
            $detected++
            $reportRows.Add([PSCustomObject]@{
                Item = $key
                Field = $field
                Classification = 'DETECTED'
                Details = "Matched candidate at index $foundIndex"
            })
        } else {
            $missed++
            $reportRows.Add([PSCustomObject]@{
                Item = $key
                Field = $field
                Classification = 'MISSED'
                Details = "No matching candidate found in app response"
            })
        }
    }

    $unexpected = $cList.Count - $matchedCandidates.Count
    for ($i = 0; $i -lt $cList.Count; $i++) {
        if (-not $matchedCandidates.Contains($i)) {
            $cand = $cList[$i]
            $label = if ($cand.itemKey) { $cand.itemKey } elseif ($cand.title) { $cand.title } else { "Candidate #$i" }
            $reportRows.Add([PSCustomObject]@{
                Item = $label
                Field = $(if ($cand.field) { $cand.field } else { 'unknown' })
                Classification = 'UNEXPECTED'
                Details = "App returned candidate not present in change plan"
            })
        }
    }

    $precision = if (($detected + $unexpected) -gt 0) { [math]::Round(($detected / ($detected + $unexpected)) * 100, 2) } else { 0.0 }
    $recall = if (($detected + $missed) -gt 0) { [math]::Round(($detected / ($detected + $missed)) * 100, 2) } else { 0.0 }

    # Write verify.md and verify.csv in run folder
    $mPath = Get-LatestManifest -Project $Project -WorkDir $WorkDir
    $runDir = if ($mPath) { Split-Path $mPath -Parent } else { Get-CsKitHome }
    $verifyMdPath = Join-Path $runDir 'verify.md'
    $verifyCsvPath = Join-Path $runDir 'verify.csv'

    # Build verify.md
    $md = @"
# Oracle Verification Report: $Project

**Execution Date:** $((Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))  
**Plan:** $PlanFile  

### Metrics
- **DETECTED:** $detected
- **MISSED:** $missed
- **UNEXPECTED:** $unexpected
- **Precision:** $precision%
- **Recall:** $recall%

### Details
| Item | Field | Classification | Details |
|:-----|:------|:--------------:|:--------|
"@
    foreach ($row in $reportRows) {
        $md += "`n| $($row.Item) | $($row.Field) | **$($row.Classification)** | $($row.Details) |"
    }
    Set-Content -LiteralPath $verifyMdPath -Value $md -Encoding UTF8

    # Build verify.csv
    $reportRows | Export-Csv -LiteralPath $verifyCsvPath -Encoding UTF8

    Write-CsKitInfo "Verification complete: DETECTED=$detected, MISSED=$missed, UNEXPECTED=$unexpected"
    Write-CsKitInfo "Precision: $precision%, Recall: $recall%"
    Write-CsKitInfo "Reports saved: $verifyMdPath, $verifyCsvPath"

    return [ordered]@{
        status = 'ok'
        detected = $detected
        missed = $missed
        unexpected = $unexpected
        precision = $precision
        recall = $recall
        verifyMd = $verifyMdPath
        verifyCsv = $verifyCsvPath
    }
}
