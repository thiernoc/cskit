# Scenario runner and undo engine for CsKit
#Requires -Version 7.2

function Get-CsKitScenarioCatalog {
    param(
        [string]$Pack = 'standard',
        [string]$PackFile
    )
    $packInfo = Find-CsKitScenarioPack -PackId $Pack -PackFile $PackFile
    $data = $packInfo.Data
    Test-CsKitJson -Object $data -Kind 'scenario' -FilePath $packInfo.Path

    $scenarios = [System.Collections.Generic.List[object]]::new()
    foreach ($sc in $data.scenarios) {
        $ops = if ($sc.operations) { $sc.operations } else { $sc.ops }
        $isDestr = [bool]$sc.destructive
        if (-not $isDestr -and $ops) {
            foreach ($o in $ops) {
                if ($o.op -match 'delete') { $isDestr = $true; break }
            }
        }
        $scenarios.Add([PSCustomObject]@{
            Id = $sc.id
            Round = $(if ($sc.round) { $sc.round } elseif ($sc.group) { $sc.group } else { 'general' })
            Group = $(if ($sc.group) { $sc.group } elseif ($sc.round) { $sc.round } else { 'general' })
            Title = $sc.title
            Expected = $sc.expected
            WatchFor = $(if ($sc.watchFor) { $sc.watchFor } elseif ($sc.observe) { $sc.observe } else { '' })
            SuggestedAction = $(if ($sc.suggestedAction) { $sc.suggestedAction } else { '' })
            Destructive = $isDestr
            Operations = @($ops)
            Source = $packInfo.Source
            SourcePath = $packInfo.Path
        })
    }
    return $scenarios
}

function Invoke-CsKitOperation {
    param(
        [Parameter(Mandatory)]$Operation,
        [string]$ScenarioId = 'manual',
        [hashtable]$Refs = @{},
        [hashtable]$P6Refs = @{},
        $Manifest,
        $P6Links,
        [Parameter(Mandatory)][hashtable]$Config,
        [long]$P6ProjectObjectId = 0
    )
    $op = $Operation
    $e = [ordered]@{
        scenario = $ScenarioId
        side = $op.side
        op = $op.op
        input = $op
        before = $null
        after = $null
        undoable = $true
        ids = [ordered]@{}
        status = 'pending'
    }

    function Resolve-WrikeKey([string]$key) {
        if ($Refs.ContainsKey($key)) { return $Refs[$key] }
        if ($Manifest.keys) {
            $entry = if ($Manifest.keys -is [System.Collections.IDictionary]) {
                if ($Manifest.keys.Contains($key)) { $Manifest.keys[$key] }
            } elseif ($Manifest.keys.PSObject.Properties[$key]) {
                $Manifest.keys.$key
            }
            if ($entry -and $entry.wrikeId) { return $entry.wrikeId }
            if ($P6Links -and $entry -and $entry.p6ObjectId) {
                $p6id = $entry.p6ObjectId
                if ($p6id -and $P6Links.ActToWrike.ContainsKey([long]$p6id)) { return $P6Links.ActToWrike[[long]$p6id] }
                if ($p6id -and $P6Links.WbsToWrike.ContainsKey([long]$p6id)) { return $P6Links.WbsToWrike[[long]$p6id] }
            }
        }
        throw "Cannot resolve Wrike ID for key '$key'"
    }

    function Resolve-P6Key([string]$key, [string]$kind = 'activity') {
        if ($P6Refs.ContainsKey($key)) { return [long]$P6Refs[$key] }
        if ($Manifest.keys) {
            $entry = if ($Manifest.keys -is [System.Collections.IDictionary]) {
                if ($Manifest.keys.Contains($key)) { $Manifest.keys[$key] }
            } elseif ($Manifest.keys.PSObject.Properties[$key]) {
                $Manifest.keys.$key
            }
            if ($entry -and $entry.p6ObjectId) { return [long]$entry.p6ObjectId }
            if ($P6Links) {
                $wId = Resolve-WrikeKey $key
                if ($kind -eq 'activity' -and $P6Links.WrikeToAct.ContainsKey($wId)) { return [long]$P6Links.WrikeToAct[$wId] }
                if ($kind -eq 'wbs' -and $P6Links.WrikeToWbs.ContainsKey($wId)) { return [long]$P6Links.WrikeToWbs[$wId] }
            }
        }
        throw "Cannot resolve P6 $kind ID for key '$key'"
    }

    try {
        if ($op.side -eq 'wrike') {
            switch ($op.op) {
                'renameTask' {
                    $id = Resolve-WrikeKey $op.task
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id; $e.before = @{ title = $t.title }
                    Invoke-WrikeApi PUT "/tasks/$id" @{ title = $op.title } | Out-Null
                    $e.after = @{ title = $op.title }
                }
                'shiftTaskDates' {
                    $id = Resolve-WrikeKey $op.task
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id; $e.before = $t.dates
                    $n = [ordered]@{ type = $t.dates.type }
                    if ($t.dates.start) { $n.start = ([datetime]$t.dates.start).AddDays([int]$op.startDays).ToString('yyyy-MM-dd') }
                    if ($t.dates.due) { $n.due = ([datetime]$t.dates.due).AddDays([int]$op.dueDays).ToString('yyyy-MM-dd') }
                    if ($t.dates.workOnWeekends) { $n.workOnWeekends = $true }
                    Invoke-WrikeApi PUT "/tasks/$id" @{ dates = (J $n) } | Out-Null
                    $e.after = $n
                }
                'setTaskDates' {
                    $id = Resolve-WrikeKey $op.task
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id; $e.before = $t.dates
                    $n = [ordered]@{ type = $op.dates.type }
                    $base = if ($Manifest.baseDate) { [datetime]::ParseExact($Manifest.baseDate, 'yyyy-MM-dd', $null) } else { (Get-Date).Date }
                    if ($null -ne $op.dates.startOffset) { $n.start = $base.AddDays([int]$op.dates.startOffset).ToString('yyyy-MM-dd') }
                    if ($null -ne $op.dates.dueOffset) { $n.due = $base.AddDays([int]$op.dates.dueOffset).ToString('yyyy-MM-dd') }
                    if ($op.dates.workOnWeekends) { $n.workOnWeekends = $true }
                    Invoke-WrikeApi PUT "/tasks/$id" @{ dates = (J $n) } | Out-Null
                    $e.after = $n
                }
                'setStatus' {
                    $id = Resolve-WrikeKey $op.task
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id; $e.before = @{ customStatus = $t.customStatusId }
                    $stId = $Config.wrike.statusIds.($op.status)
                    Invoke-WrikeApi PUT "/tasks/$id" @{ customStatus = $stId } | Out-Null
                    $e.after = @{ customStatus = $stId }
                }
                'setEntrepreneur' {
                    $id = Resolve-WrikeKey $op.task
                    $entId = $Config.wrike.fieldIds.entrepreneur
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id
                    $curVal = (@($t.customFields | Where-Object { $_.id -eq $entId })[0]).value
                    $e.before = @{ value = $curVal }
                    Invoke-WrikeApi PUT "/tasks/$id" @{ customFields = (J @(@{ id = $entId; value = "$($op.value)" })) } | Out-Null
                    $e.after = @{ value = $op.value }
                }
                'createTask' {
                    $fid = Resolve-WrikeKey $op.folder
                    $b = @{ title = $op.title }
                    $tid = New-WrikeTaskItem -FolderId $fid -Body $b -ItemTypeId ($Manifest.itemTypeId)
                    $Refs[$op.ref] = $tid
                    $e.ids['task'] = $tid; $e.ids['ref'] = $op.ref
                    $e.after = @{ title = $op.title }
                }
                'deleteTask' {
                    $id = Resolve-WrikeKey $op.task
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id; $e.before = @{ title = $t.title }; $e.undoable = $false
                    Invoke-WrikeApi DELETE "/tasks/$id" $null | Out-Null
                }
                'moveTask' {
                    $id = Resolve-WrikeKey $op.task
                    $to = Resolve-WrikeKey $op.toFolder
                    $t = (Invoke-WrikeApi GET "/tasks/$id" $null).data[0]
                    $e.ids['task'] = $id; $e.before = @{ parentIds = @($t.parentIds) }
                    $rm = @($t.parentIds | Where-Object { $_ -cne $to })
                    $b = @{ addParents = (J @($to)) }
                    if ($rm.Count -gt 0) { $b['removeParents'] = (J @($rm)) }
                    Invoke-WrikeApi PUT "/tasks/$id" $b | Out-Null
                    $e.after = @{ parentIds = @($to) }
                }
                'addTaskParent' {
                    $id = Resolve-WrikeKey $op.task
                    $to = Resolve-WrikeKey $op.folder
                    $e.ids['task'] = $id; $e.ids['folder'] = $to
                    Invoke-WrikeApi PUT "/tasks/$id" @{ addParents = (J @($to)) } | Out-Null
                }
                'renameFolder' {
                    $id = Resolve-WrikeKey $op.folder
                    $f = (Invoke-WrikeApi GET "/folders/$id" $null).data[0]
                    $e.ids['folder'] = $id; $e.before = @{ title = $f.title }
                    Invoke-WrikeApi PUT "/folders/$id" @{ title = $op.title } | Out-Null
                    $e.after = @{ title = $op.title }
                }
                'moveFolder' {
                    $id = Resolve-WrikeKey $op.folder
                    $to = Resolve-WrikeKey $op.toFolder
                    $f = (Invoke-WrikeApi GET "/folders/$id" $null).data[0]
                    $e.ids['folder'] = $id; $e.before = @{ parentIds = @($f.parentIds) }
                    $rm = @($f.parentIds | Where-Object { $_ -cne $to })
                    $b = @{ addParents = (J @($to)) }
                    if ($rm.Count -gt 0) { $b['removeParents'] = (J @($rm)) }
                    Invoke-WrikeApi PUT "/folders/$id" $b | Out-Null
                    $e.after = @{ parentIds = @($to) }
                }
                'createFolder' {
                    $parentFolderId = Resolve-WrikeKey $op.parent
                    $res = Invoke-WrikeApi POST "/folders/$parentFolderId/folders" @{ title = $op.title }
                    $fid = $res.data[0].id
                    $Refs[$op.ref] = $fid
                    $e.ids['folder'] = $fid; $e.ids['ref'] = $op.ref
                }
                'deleteFolder' {
                    $id = Resolve-WrikeKey $op.folder
                    $f = (Invoke-WrikeApi GET "/folders/$id" $null).data[0]
                    $e.ids['folder'] = $id; $e.before = @{ title = $f.title }; $e.undoable = $false
                    Invoke-WrikeApi DELETE "/folders/$id" $null | Out-Null
                }
                'addDependency' {
                    $p = Resolve-WrikeKey $op.pred
                    $s = Resolve-WrikeKey $op.succ
                    $r = Invoke-WrikeApi POST "/tasks/$s/dependencies" @{ predecessorId = $p; relationType = (ConvertTo-WrikeRelationType $op.type) }
                    $e.ids['dependency'] = $r.data[0].id; $e.ids['pred'] = $p; $e.ids['succ'] = $s
                }
                'deleteDependency' {
                    $p = Resolve-WrikeKey $op.pred
                    $s = Resolve-WrikeKey $op.succ
                    $d = Find-WrikeDependency -PredecessorId $p -SuccessorId $s
                    if (-not $d) { throw "Dependency $p -> $s not found in Wrike." }
                    $e.ids['pred'] = $p; $e.ids['succ'] = $s; $e.before = @{ relationType = $d.relationType }
                    Invoke-WrikeApi DELETE "/dependencies/$($d.id)" $null | Out-Null
                }
                'changeDependencyType' {
                    $p = Resolve-WrikeKey $op.pred
                    $s = Resolve-WrikeKey $op.succ
                    $d = Find-WrikeDependency -PredecessorId $p -SuccessorId $s
                    if (-not $d) { throw "Dependency $p -> $s not found in Wrike." }
                    $e.ids['pred'] = $p; $e.ids['succ'] = $s; $e.before = @{ relationType = $d.relationType }
                    try {
                        Invoke-WrikeApi PUT "/dependencies/$($d.id)" @{ relationType = (ConvertTo-WrikeRelationType $op.type) } | Out-Null
                    } catch {
                        Invoke-WrikeApi DELETE "/dependencies/$($d.id)" $null | Out-Null
                        Invoke-WrikeApi POST "/tasks/$s/dependencies" @{ predecessorId = $p; relationType = (ConvertTo-WrikeRelationType $op.type) } | Out-Null
                    }
                    $e.after = @{ relationType = (ConvertTo-WrikeRelationType $op.type) }
                }
                'makeSubtask' {
                    $id = Resolve-WrikeKey $op.task
                    $par = Resolve-WrikeKey $op.parent
                    $e.ids['task'] = $id; $e.ids['parent'] = $par
                    Invoke-WrikeApi PUT "/tasks/$id" @{ addSuperTasks = (J @($par)) } | Out-Null
                }
                default {
                    Write-CsKitWarn "Wrike operation '$($op.op)' not implemented, skipped."
                }
            }
        } else {
            # P6 side
            switch ($op.op) {
                'renameActivity' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,Name' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ Name = $x.Name }
                    Invoke-P6Api PUT '/activity' @{ ObjectId = $a; Name = $op.name } | Out-Null
                    $e.after = @{ Name = $op.name }
                }
                'shiftActivityDates' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,PlannedStartDate,PlannedFinishDate' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ PlannedStartDate = $x.PlannedStartDate; PlannedFinishDate = $x.PlannedFinishDate }
                    $n = @{ ObjectId = $a }
                    if ($x.PlannedStartDate) { $n['PlannedStartDate'] = ConvertTo-P6Date ([datetime]$x.PlannedStartDate).AddDays([int]$op.days) }
                    if ($x.PlannedFinishDate) { $n['PlannedFinishDate'] = ConvertTo-P6Date ([datetime]$x.PlannedFinishDate).AddDays([int]$op.days) }
                    Invoke-P6Api PUT '/activity' $n | Out-Null
                    $e.after = $n
                }
                'setActivityStatus' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,Status,ActualStartDate,ActualFinishDate' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ Status = $x.Status; ActualStartDate = $x.ActualStartDate; ActualFinishDate = $x.ActualFinishDate }
                    $n = @{ ObjectId = $a; Status = $op.status }
                    if ($op.status -in 'In Progress', 'Completed') {
                        $n['ActualStartDate'] = if ($x.ActualStartDate) { $x.ActualStartDate } else { ConvertTo-P6Date ((Get-Date).Date.AddDays(-7).AddHours(8)) }
                    }
                    if ($op.status -eq 'Completed') {
                        $n['ActualFinishDate'] = ConvertTo-P6Date ((Get-Date).Date.AddDays(-1).AddHours(17))
                    }
                    Invoke-P6Api PUT '/activity' $n | Out-Null
                    $e.after = $n
                }
                'setPercent' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,PhysicalPercentComplete' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ PhysicalPercentComplete = $x.PhysicalPercentComplete }
                    Invoke-P6Api PUT '/activity' @{ ObjectId = $a; PercentCompleteType = $Config.p6.percentCompleteType; PhysicalPercentComplete = ([double]$op.value / 100) } | Out-Null
                    $e.after = @{ PhysicalPercentComplete = $op.value }
                }
                'setActivityType' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,Type' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ Type = $x.Type }
                    Invoke-P6Api PUT '/activity' @{ ObjectId = $a; Type = $op.type } | Out-Null
                    $e.after = @{ Type = $op.type }
                }
                'createActivity' {
                    $w = Resolve-P6Key $op.folder 'wbs'
                    $n = [ordered]@{
                        ProjectObjectId = $P6ProjectObjectId; WBSObjectId = $w; Id = "TST-$($op.ref)"; Name = $op.name; Type = 'Task Dependent'
                    }
                    $r = Invoke-P6Api POST '/activity' $n
                    $oid = Get-NewObjectId $r
                    $P6Refs[$op.ref] = $oid
                    $e.ids['activity'] = $oid; $e.ids['ref'] = $op.ref; $e.after = $n
                }
                'deleteActivity' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,Name,WBSObjectId' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = $x; $e.undoable = $false
                    Invoke-P6Api DELETE "/activity?ObjectId=$a" $null | Out-Null
                }
                'moveActivity' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $to = Resolve-P6Key $op.toFolder 'wbs'
                    $x = @(Get-P6Entities 'activity' 'ObjectId,WBSObjectId' "ObjectId:eq:'$a'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ WBSObjectId = $x.WBSObjectId }
                    Invoke-P6Api PUT '/activity' @{ ObjectId = $a; WBSObjectId = $to } | Out-Null
                    $e.after = @{ WBSObjectId = $to }
                }
                'renameWbs' {
                    $w = Resolve-P6Key $op.folder 'wbs'
                    $x = @(Get-P6Entities 'wbs' 'ObjectId,Name' "ObjectId:eq:'$w'")[0]
                    $e.ids['wbs'] = $w; $e.before = @{ Name = $x.Name }
                    Invoke-P6Api PUT '/wbs' @{ ObjectId = $w; Name = $op.name } | Out-Null
                    $e.after = @{ Name = $op.name }
                }
                'moveWbs' {
                    $w = Resolve-P6Key $op.folder 'wbs'
                    $to = Resolve-P6Key $op.toFolder 'wbs'
                    $x = @(Get-P6Entities 'wbs' 'ObjectId,ParentObjectId' "ObjectId:eq:'$w'")[0]
                    $e.ids['wbs'] = $w; $e.before = @{ ParentObjectId = $x.ParentObjectId }
                    Invoke-P6Api PUT '/wbs' @{ ObjectId = $w; ParentObjectId = $to } | Out-Null
                    $e.after = @{ ParentObjectId = $to }
                }
                'createWbs' {
                    $parentWbs = Resolve-P6Key $op.parent 'wbs'
                    $code = if ($op.code) { $op.code } elseif ($op.ref) { $op.ref } else { "W-$($op.name)" }
                    $body = [ordered]@{ ProjectObjectId = $P6ProjectObjectId; ParentObjectId = $parentWbs; Code = $code; Name = $op.name }
                    $r = Invoke-P6Api POST '/wbs' $body
                    $oid = Get-NewObjectId $r
                    if ($op.ref) { $P6Refs[$op.ref] = $oid }
                    $e.ids['wbs'] = $oid; $e.ids['ref'] = $op.ref; $e.after = $body
                }
                'setWbsCode' {
                    $w = Resolve-P6Key $op.folder 'wbs'
                    $x = @(Get-P6Entities 'wbs' 'ObjectId,Code' "ObjectId:eq:'$w'")[0]
                    $e.ids['wbs'] = $w; $e.before = @{ Code = $x.Code }
                    Invoke-P6Api PUT '/wbs' @{ ObjectId = $w; Code = $op.code } | Out-Null
                    $e.after = @{ Code = $op.code }
                }
                'deleteWbs' {
                    $w = Resolve-P6Key $op.folder 'wbs'
                    $x = @(Get-P6Entities 'wbs' 'ObjectId,Name' "ObjectId:eq:'$w'")[0]
                    $e.ids['wbs'] = $w; $e.before = $x; $e.undoable = $false
                    Invoke-P6Api DELETE "/wbs?ObjectId=$w" $null | Out-Null
                }
                'createRelationship' {
                    $p = Resolve-P6Key $op.pred 'activity'
                    $s = Resolve-P6Key $op.succ 'activity'
                    $lagVal = if ($null -ne $op.lagHours) { [double]$op.lagHours } elseif ($null -ne $op.lag) { [double]$op.lag } else { 0 }
                    $n = [ordered]@{ PredecessorActivityObjectId = $p; SuccessorActivityObjectId = $s; Type = (ConvertTo-P6RelationType $op.type); Lag = $lagVal }
                    $r = Invoke-P6Api POST '/relationship' $n
                    $oid = Get-NewObjectId $r
                    $e.ids['relationship'] = $oid; $e.after = $n
                }
                'deleteRelationship' {
                    $p = Resolve-P6Key $op.pred 'activity'
                    $s = Resolve-P6Key $op.succ 'activity'
                    $r = @(Get-P6Entities 'relationship' 'ObjectId,PredecessorActivityObjectId,SuccessorActivityObjectId,Type,Lag' "SuccessorActivityObjectId:eq:'$s' :and: PredecessorActivityObjectId:eq:'$p'")[0]
                    if (-not $r) { throw "Relationship $p -> $s not found in P6." }
                    $e.ids['relationship'] = [long]$r.ObjectId; $e.before = @{ Type = $r.Type; Lag = $r.Lag }
                    Invoke-P6Api DELETE "/relationship?ObjectId=$($r.ObjectId)" $null | Out-Null
                }
                { $_ -in 'setRelationshipLag', 'setLag' } {
                    $p = Resolve-P6Key $op.pred 'activity'
                    $s = Resolve-P6Key $op.succ 'activity'
                    $r = @(Get-P6Entities 'relationship' 'ObjectId,Lag' "SuccessorActivityObjectId:eq:'$s' :and: PredecessorActivityObjectId:eq:'$p'")[0]
                    if (-not $r) { throw "Relationship $p -> $s not found in P6." }
                    $lagVal = if ($null -ne $op.lagHours) { [double]$op.lagHours } elseif ($null -ne $op.lag) { [double]$op.lag } else { 0 }
                    $e.ids['relationship'] = [long]$r.ObjectId; $e.before = @{ Lag = $r.Lag }
                    Invoke-P6Api PUT '/relationship' @{ ObjectId = [long]$r.ObjectId; Lag = $lagVal } | Out-Null
                    $e.after = @{ Lag = $lagVal }
                }
                'changeRelationshipType' {
                    $p = Resolve-P6Key $op.pred 'activity'
                    $s = Resolve-P6Key $op.succ 'activity'
                    $r = @(Get-P6Entities 'relationship' 'ObjectId,PredecessorActivityObjectId,SuccessorActivityObjectId,Type,Lag' "SuccessorActivityObjectId:eq:'$s' :and: PredecessorActivityObjectId:eq:'$p'")[0]
                    if (-not $r) { throw "Relationship $p -> $s not found in P6." }
                    $e.ids['relationship'] = [long]$r.ObjectId; $e.before = @{ Type = $r.Type; Lag = $r.Lag }
                    try {
                        Invoke-P6Api PUT '/relationship' @{ ObjectId = [long]$r.ObjectId; Type = (ConvertTo-P6RelationType $op.type) } | Out-Null
                    } catch {
                        Invoke-P6Api DELETE "/relationship?ObjectId=$($r.ObjectId)" $null | Out-Null
                        Invoke-P6Api POST '/relationship' @{ PredecessorActivityObjectId = $p; SuccessorActivityObjectId = $s; Type = (ConvertTo-P6RelationType $op.type); Lag = [double]$r.Lag } | Out-Null
                    }
                    $e.after = @{ Type = $op.type }
                }
                'setEntrepreneur' {
                    $a = Resolve-P6Key $op.task 'activity'
                    $udfId = $Config.p6.entrepreneurUdfTypeId
                    $cur = @(Get-P6Entities 'udfValue' 'ForeignObjectId,Text,UDFTypeObjectId' "ForeignObjectId:eq:'$a' :and: UDFTypeObjectId:eq:'$udfId'")[0]
                    $e.ids['activity'] = $a; $e.before = @{ Text = $cur.Text; existed = [bool]$cur }
                    $n = @{ UDFTypeObjectId = [long]$udfId; ForeignObjectId = $a; Text = "$($op.value)" }
                    if ($cur) { Invoke-P6Api PUT '/udfValue' $n | Out-Null } else { Invoke-P6Api POST '/udfValue' $n | Out-Null }
                    $e.after = @{ Text = $op.value }
                }
                default {
                    Write-CsKitWarn "P6 operation '$($op.op)' not implemented, skipped."
                }
            }
        }
        $e.status = 'ok'
    } catch {
        $e.status = 'error'
        $e['error'] = $_.Exception.Message
        Write-CsKitWarn "Operation $($op.op) failed: $($_.Exception.Message)"
    }
    return $e
}

function Undo-CsKitEntry {
    param(
        [Parameter(Mandatory)]$Entry,
        [Parameter(Mandatory)][hashtable]$Config
    )
    $e = $Entry
    $b = $e.before
    if ($e.side -eq 'wrike') {
        switch ($e.op) {
            'renameTask' { Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ title = $b.title } | Out-Null }
            { $_ -in 'shiftTaskDates', 'setTaskDates' } {
                Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ dates = (J $b) } | Out-Null
            }
            'setStatus' { Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ customStatus = $b.customStatus } | Out-Null }
            'setEntrepreneur' { Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ customFields = (J @(@{ id = $Config.wrike.fieldIds.entrepreneur; value = "$($b.value)" })) } | Out-Null }
            'createTask' { Invoke-WrikeApi DELETE "/tasks/$($e.ids.task)" $null | Out-Null }
            'createFolder' { Invoke-WrikeApi DELETE "/folders/$($e.ids.folder)" $null | Out-Null }
            'moveTask' { Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ addParents = (J @($b.parentIds)) } | Out-Null }
            'renameFolder' { Invoke-WrikeApi PUT "/folders/$($e.ids.folder)" @{ title = $b.title } | Out-Null }
            'moveFolder' { Invoke-WrikeApi PUT "/folders/$($e.ids.folder)" @{ addParents = (J @($b.parentIds)) } | Out-Null }
            'addDependency' { Invoke-WrikeApi DELETE "/dependencies/$($e.ids.dependency)" $null | Out-Null }
            'deleteDependency' { Invoke-WrikeApi POST "/tasks/$($e.ids.succ)/dependencies" @{ predecessorId = $e.ids.pred; relationType = $b.relationType } | Out-Null }
            'changeDependencyType' {
                $d = Find-WrikeDependency -PredecessorId $e.ids.pred -SuccessorId $e.ids.succ
                Invoke-WrikeApi PUT "/dependencies/$($d.id)" @{ relationType = $b.relationType } | Out-Null
            }
            'makeSubtask' {
                Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ removeSuperTasks = (J @($e.ids.parent)) } | Out-Null
            }
            'addTaskParent' {
                Invoke-WrikeApi PUT "/tasks/$($e.ids.task)" @{ removeParents = (J @($e.ids.folder)) } | Out-Null
            }
        }
    } else {
        switch ($e.op) {
            'renameActivity' { Invoke-P6Api PUT '/activity' @{ ObjectId = [long]$e.ids.activity; Name = $b.Name } | Out-Null }
            'shiftActivityDates' {
                $n = @{ ObjectId = [long]$e.ids.activity }
                if ($b.PlannedStartDate) { $n['PlannedStartDate'] = $b.PlannedStartDate }
                if ($b.PlannedFinishDate) { $n['PlannedFinishDate'] = $b.PlannedFinishDate }
                Invoke-P6Api PUT '/activity' $n | Out-Null
            }
            'setActivityStatus' {
                $n = @{ ObjectId = [long]$e.ids.activity; Status = $b.Status }
                if ($b.ActualStartDate) { $n['ActualStartDate'] = $b.ActualStartDate }
                if ($b.ActualFinishDate) { $n['ActualFinishDate'] = $b.ActualFinishDate }
                Invoke-P6Api PUT '/activity' $n | Out-Null
            }
            'setPercent' { Invoke-P6Api PUT '/activity' @{ ObjectId = [long]$e.ids.activity; PhysicalPercentComplete = [double]$b.PhysicalPercentComplete } | Out-Null }
            'setActivityType' { Invoke-P6Api PUT '/activity' @{ ObjectId = [long]$e.ids.activity; Type = $b.Type } | Out-Null }
            'createActivity' { Invoke-P6Api DELETE "/activity?ObjectId=$($e.ids.activity)" $null | Out-Null }
            'moveActivity' { Invoke-P6Api PUT '/activity' @{ ObjectId = [long]$e.ids.activity; WBSObjectId = [long]$b.WBSObjectId } | Out-Null }
            'renameWbs' { Invoke-P6Api PUT '/wbs' @{ ObjectId = [long]$e.ids.wbs; Name = $b.Name } | Out-Null }
            'moveWbs' { Invoke-P6Api PUT '/wbs' @{ ObjectId = [long]$e.ids.wbs; ParentObjectId = [long]$b.ParentObjectId } | Out-Null }
            'createWbs' { Invoke-P6Api DELETE "/wbs?ObjectId=$($e.ids.wbs)" $null | Out-Null }
            'setWbsCode' { Invoke-P6Api PUT '/wbs' @{ ObjectId = [long]$e.ids.wbs; Code = $b.Code } | Out-Null }
            'createRelationship' { Invoke-P6Api DELETE "/relationship?ObjectId=$($e.ids.relationship)" $null | Out-Null }
            'deleteRelationship' {
                Invoke-P6Api POST '/relationship' @{ PredecessorActivityObjectId = [long]$e.ids.pred; SuccessorActivityObjectId = [long]$e.ids.succ; Type = $b.Type; Lag = [double]$b.Lag } | Out-Null
            }
            { $_ -in 'setRelationshipLag', 'setLag' } {
                Invoke-P6Api PUT '/relationship' @{ ObjectId = [long]$e.ids.relationship; Lag = [double]$b.Lag } | Out-Null
            }
            'changeRelationshipType' {
                $r = @(Get-P6Entities 'relationship' 'ObjectId' "SuccessorActivityObjectId:eq:'$($e.ids.succ)' :and: PredecessorActivityObjectId:eq:'$($e.ids.pred)'")[0]
                Invoke-P6Api PUT '/relationship' @{ ObjectId = [long]$r.ObjectId; Type = $b.Type } | Out-Null
            }
            'setEntrepreneur' {
                $n = @{ UDFTypeObjectId = [long]$Config.p6.entrepreneurUdfTypeId; ForeignObjectId = [long]$e.ids.activity }
                if ($b.existed) { $n['Text'] = "$($b.Text)"; Invoke-P6Api PUT '/udfValue' $n | Out-Null }
                else { Invoke-P6Api DELETE '/udfValue' $n | Out-Null }
            }
        }
    }
}

function Invoke-CsKitScenario {
    param(
        [Parameter(Mandatory)][string]$Project,
        [switch]$List,
        [string[]]$ScenarioId,
        [string]$Pack = 'standard',
        [string]$PackFile,
        [string]$Round,
        [string]$ManifestFile,
        [switch]$Force,
        [switch]$AllowDeletes,
        [switch]$Yes,
        [switch]$NoPrompt,
        [switch]$DryRun,
        [hashtable]$Config,
        [string]$WorkDir
    )
    $catalog = Get-CsKitScenarioCatalog -Pack $Pack -PackFile $PackFile

    if ($List) {
        $table = $catalog | Select-Object Id, Round, Title, Destructive, Source
        if (-not $script:JsonOutput) {
            $table | Format-Table -AutoSize
        }
        return [ordered]@{
            status = 'ok'
            count = $catalog.Count
            scenarios = $table
        }
    }

    # Select scenarios
    $selected = [System.Collections.Generic.List[object]]::new()
    if ($ScenarioId -and $ScenarioId.Count -gt 0) {
        foreach ($id in $ScenarioId) {
            $hit = $catalog | Where-Object { $_.Id -ieq $id }
            if ($hit) { $selected.Add($hit) }
            else { throw "Scenario ID '$id' not found in pack '$Pack'." }
        }
    } elseif ($Round) {
        $hits = $catalog | Where-Object { $_.Round -ieq $Round -or $_.Group -ieq $Round }
        foreach ($h in $hits) { $selected.Add($h) }
    } else {
        throw "Specify --list, --id <ids>, or --pack <id> --round <name>."
    }

    if ($selected.Count -eq 0) {
        throw "No scenarios selected."
    }

    # Check for destructive scenarios
    $hasDestructive = ($selected | Where-Object { $_.Destructive }).Count -gt 0
    if ($hasDestructive) {
        Assert-DeleteAllowed -OperationDescription "Scenario pack contains destructive operations (deletions)" -AllowDeletes:$AllowDeletes -Yes:$Yes -NoPrompt:$NoPrompt -DryRun:$DryRun
    }

    # Safety check on target
    Assert-WriteAllowed -Config $Config -Project $Project -NoPrompt:$NoPrompt -DryRun:$DryRun

    if ($DryRun) {
        Write-CsKitInfo "[DRY-RUN] Would apply $($selected.Count) scenario(s) to project '$Project':"
        foreach ($s in $selected) {
            Write-CsKitInfo "[DRY-RUN]   Scenario $($s.Id): $($s.Title) ($(@($s.Operations).Count) ops, Destructive: $($s.Destructive))"
        }
        return [ordered]@{
            status = 'ok'
            mode = 'dry-run'
            project = $Project
            count = $selected.Count
            scenarios = @($selected | Select-Object Id, Round, Title, Destructive)
        }
    }

    # Resolve manifest
    $mPath = if ($ManifestFile) { (Resolve-Path $ManifestFile).Path } else { Get-LatestManifest -Project $Project -WorkDir $WorkDir }
    if (-not $mPath -or -not (Test-Path -LiteralPath $mPath)) {
        throw "No manifest found for project '$Project'. Run 'seed' first, or pass --manifest <path>."
    }
    $manifest = Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json

    $runDir = Split-Path $mPath -Parent
    $statePath = Join-Path $runDir "scenario-state.json"
    $state = if (Test-Path -LiteralPath $statePath) {
        Get-Content -LiteralPath $statePath -Raw -Encoding UTF8 | ConvertFrom-Json
    } else {
        [ordered]@{ applied = @() }
    }

    $alreadyApplied = @($selected | Where-Object { $state.applied -contains $_.Id })
    if ($alreadyApplied.Count -gt 0 -and -not $Force) {
        $ids = ($alreadyApplied | ForEach-Object Id) -join ', '
        throw "Scenario(s) already applied: $ids. Use --force to re-apply."
    }

    # Initialize clients
    $needsWrike = ($selected | Where-Object { $_.Operations | Where-Object { $_.side -in 'wrike', 'both' } }).Count -gt 0
    $needsP6 = ($selected | Where-Object { $_.Operations | Where-Object { $_.side -in 'p6', 'both' } }).Count -gt 0

    if ($needsWrike) {
        Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond
    }
    $needsP6Links = $needsP6 -or ($manifest.direction -eq 'p6-to-wrike')
    if ($needsP6Links) {
        Connect-P6Client -ApiBase $Config.p6.api -Token $Config.p6.token -Database $Config.p6.database -AuthMode $Config.p6.authMode
    }

    # Resolve P6 project links
    $p6Oid = if ($needsP6Links) { Resolve-CsKitP6ProjectOid -Manifest $manifest } else { [long]0 }
    $p6Links = if ($p6Oid -gt 0) { Get-P6ProjectLinks -ProjectObjectId $p6Oid } else { $null }

    # Setup key resolution functions
    $refs = @{}
    $p6refs = @{}

    function Resolve-WrikeKey([string]$key) {
        if ($refs.ContainsKey($key)) { return $refs[$key] }
        if ($manifest.keys -and $manifest.keys.PSObject.Properties[$key]) {
            $val = $manifest.keys.$key.wrikeId
            if ($val) { return $val }
        }
        if ($p6Links -and $manifest.keys -and $manifest.keys.PSObject.Properties[$key]) {
            $p6id = $manifest.keys.$key.p6ObjectId
            if ($p6id -and $p6Links.ActToWrike.ContainsKey([long]$p6id)) { return $p6Links.ActToWrike[[long]$p6id] }
            if ($p6id -and $p6Links.WbsToWrike.ContainsKey([long]$p6id)) { return $p6Links.WbsToWrike[[long]$p6id] }
        }
        throw "Cannot resolve Wrike ID for key '$key'"
    }

    function Resolve-P6Key([string]$key, [string]$kind = 'activity') {
        if ($p6refs.ContainsKey($key)) { return [long]$p6refs[$key] }
        if ($manifest.keys -and $manifest.keys.PSObject.Properties[$key]) {
            $val = $manifest.keys.$key.p6ObjectId
            if ($val) { return [long]$val }
        }
        if ($p6Links) {
            $wId = Resolve-WrikeKey $key
            if ($kind -eq 'activity' -and $p6Links.WrikeToAct.ContainsKey($wId)) { return [long]$p6Links.WrikeToAct[$wId] }
            if ($kind -eq 'wbs' -and $p6Links.WrikeToWbs.ContainsKey($wId)) { return [long]$p6Links.WrikeToWbs[$wId] }
        }
        throw "Cannot resolve P6 $kind ID for key '$key'"
    }

    $changeEntries = [System.Collections.Generic.List[object]]::new()
    $changeLogStamp = (Get-Date).ToString('yyyyMMdd-HHmmss')
    $changeLogFile = Join-Path (Join-Path $runDir 'changes') "changes-$changeLogStamp.json"

    foreach ($sc in $selected) {
        Write-CsKitInfo "Applying scenario $($sc.Id): $($sc.Title)..."
        foreach ($op in $sc.Operations) {
            $e = Invoke-CsKitOperation -Operation $op -ScenarioId $sc.Id -Refs $refs -P6Refs $p6refs -Manifest $manifest -P6Links $p6Links -Config $Config -P6ProjectObjectId $p6Oid
            $changeEntries.Add($e)
        }

        # Update scenario state
        if (-not $state.applied.Contains($sc.Id)) {
            $state.applied += $sc.Id
        }

        # Append results row to results.csv
        $resRow = [ordered]@{
            'Project' = $Project
            'Round' = $sc.Round
            'Scenario' = $sc.Id
            'Group' = $sc.Group
            'Title' = $sc.Title
            'Expected' = $sc.Expected
            'Watch for' = $sc.WatchFor
            'Suggested action' = $sc.SuggestedAction
            'Applied by script (Y/N)' = 'Y'
            'Difference shown (Y/N)' = '?'
            'Tab' = ''
            'Values shown (W | P6)' = ''
            'Actions offered' = ''
            'Action chosen' = ''
            'Apply result' = ''
            'Writes counted OK (Y/N)' = '?'
            'Next update = 0 (Y/N)' = '?'
            'Status (OK/KO/?)' = '?'
            'Notes' = ''
            'Profile' = $(if ($Config.ProfileName) { $Config.ProfileName } else { '' })
            'Database' = $(if ($Config.p6.database) { $Config.p6.database } else { '' })
            'ToolVersion' = $script:ToolVersion
        }
        $csvPath = Join-Path $runDir 'results.csv'
        if (Test-Path -LiteralPath $csvPath) {
            Add-CsKitResultRow -ResultsCsvPath $csvPath -Row $resRow
        }
    }

    # Save change log
    $logData = [ordered]@{
        project = $Project
        createdAt = (Get-Date).ToString('o')
        manifest = $mPath
        statePath = $statePath
        p6Project = $p6Oid
        p6Database = $Config.p6.database
        entries = $changeEntries
    }
    $logJson = $logData | ConvertTo-Json -Depth 10
    Set-Content -LiteralPath $changeLogFile -Value $logJson -Encoding UTF8
    Set-Content -LiteralPath $statePath -Value ($state | ConvertTo-Json -Depth 5) -Encoding UTF8

    Write-CsKitInfo "Scenario execution finished. Change log: $changeLogFile"

    return [ordered]@{
        status = 'ok'
        project = $Project
        scenariosApplied = $selected.Count
        changeLog = $changeLogFile
        entriesCount = $changeEntries.Count
    }
}

function Invoke-CsKitUndo {
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$ChangeLogFile,
        [switch]$DryRun,
        [switch]$AllowDeletes,
        [switch]$Yes,
        [switch]$NoPrompt,
        [hashtable]$Config
    )
    if (-not (Test-Path -LiteralPath $ChangeLogFile)) {
        throw "Change log file not found: $ChangeLogFile"
    }

    $log = Get-Content -LiteralPath $ChangeLogFile -Raw -Encoding UTF8 | ConvertFrom-Json
    $entries = @($log.entries | Where-Object { $_.status -eq 'ok' })
    [array]::Reverse($entries)

    Write-CsKitInfo "Undoing $($entries.Count) operation(s) from $(Split-Path $ChangeLogFile -Leaf)..."

    # Check if undo involves deletions (e.g. undoing createTask requires deleting task)
    $hasCreations = ($entries | Where-Object { $_.op -in 'createTask', 'createFolder', 'createActivity', 'createRelationship' }).Count -gt 0
    if ($hasCreations) {
        Assert-DeleteAllowed -OperationDescription "Undo involves deleting created items" -AllowDeletes:$AllowDeletes -Yes:$Yes -NoPrompt:$NoPrompt -DryRun:$DryRun
    }

    if ($DryRun) {
        Write-CsKitInfo "[DRY-RUN] Would undo $($entries.Count) operations."
        return [ordered]@{ status = 'ok'; mode = 'dry-run'; count = $entries.Count }
    }

    if ($entries | Where-Object { $_.side -eq 'wrike' }) {
        Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond
    }
    if ($entries | Where-Object { $_.side -eq 'p6' }) {
        Connect-P6Client -ApiBase $Config.p6.api -Token $Config.p6.token -Database $(if ($log.p6Database) { $log.p6Database } else { $Config.p6.database }) -AuthMode $Config.p6.authMode
    }

    $undone = 0
    foreach ($e in $entries) {
        if (-not $e.undoable) {
            Write-CsKitWarn "Skipping non-undoable entry ($($e.scenario) $($e.side)/$($e.op))."
            continue
        }
        try {
            Undo-CsKitEntry -Entry $e -Config $Config
            $undone++
            Write-CsKitVerboseMessage "Undone $($e.scenario) $($e.side)/$($e.op)"
        } catch {
            Write-CsKitWarn "Failed to undo $($e.scenario) $($e.side)/$($e.op): $($_.Exception.Message)"
        }
    }

    # Clean up state file
    if ($log.statePath -and (Test-Path -LiteralPath $log.statePath)) {
        $st = Get-Content -LiteralPath $log.statePath -Raw -Encoding UTF8 | ConvertFrom-Json
        $scIds = @($entries | ForEach-Object scenario | Select-Object -Unique)
        $st.applied = @($st.applied | Where-Object { $scIds -notcontains $_ })
        Set-Content -LiteralPath $log.statePath -Value ($st | ConvertTo-Json -Depth 5) -Encoding UTF8
    }

    Write-CsKitInfo "Undo complete: $undone operation(s) undone."
    return [ordered]@{ status = 'ok'; undoneCount = $undone }
}
