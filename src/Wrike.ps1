# Wrike REST API client and operations for CsKit
#Requires -Version 7.2

$script:WApi = 'https://www.wrike.com/api/v4'
$script:WToken = $null
$script:WHeaders = @{}
$script:WDelay = 200
$script:WItemTypeMode = 'param'
$script:WItemTypeVerified = $false
$script:WGate = $null

function J($o) {
    ConvertTo-Json -InputObject $o -Compress -Depth 8
}

function New-CsKitRateGate {
    param([double]$WritesPerSecond = 5)
    $wps = if ($WritesPerSecond -gt 0) { $WritesPerSecond } else { 5 }
    $gate = [hashtable]::Synchronized(@{})
    $gate['IntervalTicks'] = [long]([TimeSpan]::TicksPerSecond / $wps)
    $gate['Next'] = [long]0
    return $gate
}

function Wait-CsKitRateSlot {
    param([Parameter(Mandatory)][hashtable]$Gate)
    $slot = [long]0
    [System.Threading.Monitor]::Enter($Gate.SyncRoot)
    try {
        $now = [DateTime]::UtcNow.Ticks
        $slot = [Math]::Max([long]$now, [long]$Gate['Next'])
        $Gate['Next'] = $slot + [long]$Gate['IntervalTicks']
    } finally {
        [System.Threading.Monitor]::Exit($Gate.SyncRoot)
    }
    $waitMs = [int](($slot - [DateTime]::UtcNow.Ticks) / [TimeSpan]::TicksPerMillisecond)
    if ($waitMs -gt 0) { Start-Sleep -Milliseconds $waitMs }
}

function Initialize-WrikeClient {
    param(
        [string]$ApiBase = 'https://www.wrike.com/api/v4',
        [Parameter(Mandatory)][string]$Token,
        [int]$WritesPerSecond = 5,
        [hashtable]$RateGate
    )
    if (-not $Token) {
        throw "Wrike token is required. Set via profile, credentials file or WRIKE_TOKEN environment variable."
    }
    $script:WApi = $ApiBase.TrimEnd('/')
    $script:WToken = $Token
    Register-CsKitSecret $Token
    $script:WHeaders = @{ Authorization = "Bearer $Token" }
    $script:WGate = $RateGate
    $script:WDelay = if ($RateGate) { 0 } elseif ($WritesPerSecond -gt 0) { [math]::Ceiling(1000 / $WritesPerSecond) } else { 200 }
}

function Invoke-WrikeApi {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        [hashtable]$Body
    )
    if ($script:WGate -and $Method -ne 'GET') { Wait-CsKitRateSlot -Gate $script:WGate }
    $uri = "$script:WApi$Path"
    $contentType = if ($Body) { 'application/x-www-form-urlencoded; charset=utf-8' } else { $null }
    return Invoke-CsKitRest -Method $Method -Uri $uri -Headers $script:WHeaders -Body $Body -ContentType $contentType -DelayMs $script:WDelay -MaxRetries 7 -Service 'Wrike'
}

function Resolve-WrikeRootFolder {
    param(
        [string]$RootFolderId,
        [string]$RootLink
    )
    if ($RootFolderId) { return $RootFolderId }
    if (-not $RootLink) {
        throw "Provide -RootFolderId or -RootLink (permalink of the Wrike project or root folder)."
    }

    $num = $null
    foreach ($rx in 'id=(\d+)', '/folder/(\d+)', '/(\d{6,})(?:[/?#]|$)', '^(\d+)$') {
        if ($RootLink -match $rx) { $num = $Matches[1]; break }
    }
    if (-not $num) {
        throw "No numeric folder ID could be extracted from: $RootLink"
    }

    $id = $null
    try {
        $encodedUrl = [uri]::EscapeDataString("https://www.wrike.com/open.htm?id=$num")
        $r = Invoke-WrikeApi GET "/folders?permalink=$encodedUrl" $null
        if ($r.data -and @($r.data).Count -ge 1) { $id = $r.data[0].id }
    } catch {}

    if (-not $id) {
        try {
            $r = Invoke-WrikeApi GET "/ids?ids=[$num]&type=ApiV2Folder" $null
            if ($r.data -and @($r.data).Count -ge 1) { $id = $r.data[0].id }
        } catch {}
    }

    if (-not $id) {
        throw "No Wrike folder found for link or ID $num (verify access rights and token)."
    }
    return $id
}

function Get-WrikeFolderInfo {
    param([Parameter(Mandatory)][string]$FolderId)
    $f = (Invoke-WrikeApi GET "/folders/$FolderId" $null).data[0]
    $tasks = @((Invoke-WrikeApi GET "/folders/$FolderId/tasks?descendants=true&pageSize=1000" $null).data)
    return [PSCustomObject]@{
        Id = $f.id
        Title = $f.title
        ChildFolderCount = @($f.childIds).Count
        TaskCount = $tasks.Count
        ChildIds = @($f.childIds)
    }
}

function Get-WrikeTasksInFolder {
    param(
        [Parameter(Mandatory)][string]$FolderId,
        [string[]]$Fields = @('customItemTypeId', 'customFields', 'superTaskIds')
    )
    $tasks = [System.Collections.Generic.List[object]]::new()
    $token = $null
    $fieldsParam = [uri]::EscapeDataString((J @($Fields)))

    do {
        $path = "/folders/$FolderId/tasks?descendants=true&subTasks=true&pageSize=1000&fields=$fieldsParam"
        if ($token) { $path += "&nextPageToken=$token" }
        $r = Invoke-WrikeApi GET $path $null
        if ($r.data) {
            foreach ($item in $r.data) { $tasks.Add($item) }
        }
        $token = $r.nextPageToken
    } while ($token)

    return @($tasks)
}

function Get-WrikeItemTypeId {
    param(
        [string]$CustomItemTypeId,
        [string]$CustomItemTypeTitle
    )
    if ($CustomItemTypeId) { return $CustomItemTypeId }
    if (-not $CustomItemTypeTitle) { return $null }

    try {
        $types = @((Invoke-WrikeApi GET '/custom_item_types' $null).data)
        $hit = @($types | Where-Object { $_.title -eq $CustomItemTypeTitle })
        if ($hit.Count -eq 1) {
            Write-CsKitVerboseMessage "Resolved item type '$CustomItemTypeTitle' -> $($hit[0].id)"
            return $hit[0].id
        }
        if ($hit.Count -gt 1) {
            throw "Multiple item types found with title '$CustomItemTypeTitle'. Specify customItemTypeId explicitly."
        }
        Write-CsKitWarn "No item type found with title '$CustomItemTypeTitle'."
        return $null
    } catch {
        Write-CsKitWarn "Could not resolve item type '$CustomItemTypeTitle': $($_.Exception.Message)"
        return $null
    }
}

function Set-WrikeTaskFields {
    param(
        [Parameter(Mandatory)][string]$TaskId,
        [Parameter(Mandatory)][hashtable]$Fields
    )
    $update = @{}
    foreach ($k in 'dates', 'description', 'customStatus', 'status', 'customFields') {
        if ($Fields.ContainsKey($k)) { $update[$k] = $Fields[$k] }
    }
    if ($Fields.ContainsKey('superTasks')) {
        $update['addSuperTasks'] = $Fields['superTasks']
    }
    if ($update.Count -gt 0) {
        Invoke-WrikeApi PUT "/tasks/$TaskId" $update | Out-Null
    }
}

function New-WrikeTaskItem {
    param(
        [Parameter(Mandatory)][string]$FolderId,
        [Parameter(Mandatory)][hashtable]$Body,
        [string]$ItemTypeId
    )
    if (-not $ItemTypeId) {
        $res = Invoke-WrikeApi POST "/folders/$FolderId/tasks" $Body
        return $res.data[0].id
    }

    if ($script:WItemTypeMode -eq 'param') {
        $b2 = @{} + $Body
        $b2['customItemTypeId'] = $ItemTypeId
        try {
            $id = (Invoke-WrikeApi POST "/folders/$FolderId/tasks" $b2).data[0].id
            if ($script:WItemTypeVerified) { return $id }

            try {
                $t = (Invoke-WrikeApi GET "/tasks/$id`?fields=$([uri]::EscapeDataString('["customItemTypeId"]'))" $null).data[0]
                if ($t.PSObject.Properties['customItemTypeId'] -and $t.customItemTypeId -ceq $ItemTypeId) {
                    $script:WItemTypeVerified = $true
                    Write-CsKitVerboseMessage "Item type verified via param on $id"
                    return $id
                }
                Write-CsKitWarn "Task $id created without expected item type. Deleting and switching to /instantiate."
                Invoke-WrikeApi DELETE "/tasks/$id" $null | Out-Null
            } catch {
                $script:WItemTypeVerified = $true
                return $id
            }
        } catch {
            if ($_.Exception.Data['StatusCode'] -ne 400) { throw }
            Write-CsKitWarn "POST /folders/.../tasks refused customItemTypeId. Switching to /instantiate."
        }
        $script:WItemTypeMode = 'instantiate'
    }

    $r = Invoke-WrikeApi POST "/custom_item_types/$ItemTypeId/instantiate" @{ parentId = $FolderId; title = $Body.title }
    $id = $r.data[0].id
    Set-WrikeTaskFields -TaskId $id -Fields $Body
    $script:WItemTypeVerified = $true
    return $id
}

function Submit-WrikeBatch {
    param([Parameter(Mandatory)][object[]]$Operations)
    $r = Invoke-WrikeApi POST '/batch' @{ operations = (ConvertTo-Json -InputObject @($Operations) -Depth 8 -Compress) }
    return "$($r.data[0].id)"
}

function Wait-WrikeAsyncJob {
    param([Parameter(Mandatory)][string]$JobId, [int]$PollMs = 2000, [int]$TimeoutSec = 900)
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    do {
        Start-Sleep -Milliseconds $PollMs
        if ($script:WGate) { Wait-CsKitRateSlot -Gate $script:WGate }
        $j = (Invoke-WrikeApi GET "/async_job/$JobId" $null).data[0]
    } while ($j.status -in 'InQueue', 'InProgress' -and $sw.Elapsed.TotalSeconds -lt $TimeoutSec)
    return $j
}

function ConvertTo-WrikeRelationType {
    param([Parameter(Mandatory)][string]$Type)
    $k = ($Type -replace '[\s_-]', '').ToLowerInvariant()
    switch ($k) {
        { $_ -in 'finishtostart', 'fs' } { return 'FinishToStart' }
        { $_ -in 'finishtofinish', 'ff' } { return 'FinishToFinish' }
        { $_ -in 'starttostart', 'ss' } { return 'StartToStart' }
        { $_ -in 'starttofinish', 'sf' } { return 'StartToFinish' }
    }
    throw "Unknown relation type '$Type'. Expected FS/FF/SS/SF, 'Finish to Start' or 'FinishToStart'."
}

function Find-WrikeDependency {
    param(
        [Parameter(Mandatory)][string]$PredecessorId,
        [Parameter(Mandatory)][string]$SuccessorId
    )
    try {
        $deps = @((Invoke-WrikeApi GET "/tasks/$SuccessorId/dependencies" $null).data)
        $hit = $deps | Where-Object { $_.predecessorId -ceq $PredecessorId -and $_.successorId -ceq $SuccessorId }
        return $hit
    } catch {
        return $null
    }
}
