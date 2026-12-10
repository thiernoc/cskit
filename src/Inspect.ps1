# Project inspection, link checking and inventory tools for CsKit
#Requires -Version 7.2

function Invoke-CsKitCheck {
    param(
        [Parameter(Mandatory)][string]$Project,
        [hashtable]$Config,
        [string]$WorkDir,
        [string]$ManifestFile
    )
    $mPath = if ($ManifestFile) { (Resolve-Path $ManifestFile).Path } else { Get-LatestManifest -Project $Project -WorkDir $WorkDir }
    if (-not $mPath -or -not (Test-Path -LiteralPath $mPath)) {
        throw "No manifest found for project '$Project'."
    }
    $manifest = Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json

    # Connect to clients
    Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond
    Connect-P6Client -ApiBase $Config.p6.api -Token $Config.p6.token -Database $Config.p6.database -AuthMode $Config.p6.authMode

    $p6Oid = Resolve-CsKitP6ProjectOid -Manifest $manifest
    $p6Links = if ($p6Oid -gt 0) { Get-P6ProjectLinks -ProjectObjectId $p6Oid } else { $null }

    $rows = [System.Collections.Generic.List[object]]::new()
    $keys = if ($manifest.keys) { @($manifest.keys.PSObject.Properties) } else { @() }

    foreach ($p in $keys) {
        $k = $p.Name
        $entry = $p.Value

        $wId = $entry.wrikeId
        $p6ObjId = $entry.p6ObjectId

        # Cross-reference with P6 UDF links if available
        if (-not $wId -and $p6ObjId -and $p6Links) {
            if ($p6Links.ActToWrike.ContainsKey([long]$p6ObjId)) { $wId = $p6Links.ActToWrike[[long]$p6ObjId] }
            elseif ($p6Links.WbsToWrike.ContainsKey([long]$p6ObjId)) { $wId = $p6Links.WbsToWrike[[long]$p6ObjId] }
        }
        if (-not $p6ObjId -and $wId -and $p6Links) {
            if ($p6Links.WrikeToAct.ContainsKey("$wId")) { $p6ObjId = $p6Links.WrikeToAct["$wId"] }
            elseif ($p6Links.WrikeToWbs.ContainsKey("$wId")) { $p6ObjId = $p6Links.WrikeToWbs["$wId"] }
        }

        $isLinked = [bool]($wId -and $p6ObjId)
        $rows.Add([PSCustomObject]@{
            Key = $k
            WrikeId = $(if ($wId) { $wId } else { '—' })
            P6ObjectId = $(if ($p6ObjId) { $p6ObjId } else { '—' })
            Status = $(if ($isLinked) { 'Linked' } else { 'Unlinked' })
        })
    }

    $linkedCount = ($rows | Where-Object { $_.Status -eq 'Linked' }).Count
    $unlinkedCount = $rows.Count - $linkedCount

    if (-not $script:JsonOutput) {
        $rows | Format-Table -AutoSize
        Write-CsKitInfo "Check finished: $linkedCount/$($rows.Count) items linked ($unlinkedCount unlinked)."
    }

    return [ordered]@{
        status = 'ok'
        project = $Project
        total = $rows.Count
        linked = $linkedCount
        unlinked = $unlinkedCount
        items = $rows
    }
}

function Invoke-CsKitInventory {
    param(
        [string]$Project,
        [string]$SpaceId,
        [switch]$AllSpaces,
        [string]$Out = 'inventory.csv',
        [hashtable]$Config
    )
    Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond

    $linkFieldIds = @()
    if ($Config.wrike.fieldIds) {
        if ($Config.wrike.fieldIds.primaveraObjectId) { $linkFieldIds += $Config.wrike.fieldIds.primaveraObjectId }
        if ($Config.wrike.fieldIds.primaveraActivityId) { $linkFieldIds += $Config.wrike.fieldIds.primaveraActivityId }
    }

    $activeItemType = if ($Config.wrike.itemTypeIds) { $Config.wrike.itemTypeIds[0] } else { $null }

    $spacesToScan = [System.Collections.Generic.List[object]]::new()
    if ($SpaceId) {
        $spacesToScan.Add([PSCustomObject]@{ id = $SpaceId; title = "Space $SpaceId" })
    } elseif ($AllSpaces) {
        $r = Invoke-WrikeApi GET '/spaces' $null
        foreach ($s in $r.data) { $spacesToScan.Add($s) }
    } else {
        # Scan root folder for project
        $mPath = Get-LatestManifest -Project $Project
        if ($mPath) {
            $m = Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($m.wrikeRootId) {
                $spacesToScan.Add([PSCustomObject]@{ id = $m.wrikeRootId; title = $Project })
            }
        }
        if ($spacesToScan.Count -eq 0) {
            $r = Invoke-WrikeApi GET '/spaces' $null
            foreach ($s in $r.data) { $spacesToScan.Add($s) }
        }
    }

    $allRows = [System.Collections.Generic.List[object]]::new()
    $fieldsParam = [uri]::EscapeDataString((J @('customItemTypeId', 'customFields')))

    foreach ($sp in $spacesToScan) {
        Write-CsKitInfo "Scanning space/folder: $($sp.title) ($($sp.id))..."
        $token = $null
        $tasks = [System.Collections.Generic.List[object]]::new()

        do {
            $url = "/spaces/$($sp.id)/tasks?descendants=true&subTasks=true&pageSize=1000&fields=$fieldsParam"
            if ($token) { $url += "&nextPageToken=$token" }
            $r = $null
            try {
                $r = Invoke-WrikeApi GET $url $null
            } catch {
                # Fallback to /folders/.../tasks if /spaces/ is not valid
                $url2 = "/folders/$($sp.id)/tasks?descendants=true&subTasks=true&pageSize=1000&fields=$fieldsParam"
                if ($token) { $url2 += "&nextPageToken=$token" }
                $r = Invoke-WrikeApi GET $url2 $null
            }

            if ($r -and $r.data) {
                foreach ($t in $r.data) { $tasks.Add($t) }
            }
            $token = if ($r) { $r.nextPageToken } else { $null }
        } while ($token)

        foreach ($t in $tasks) {
            $hasLink = $false
            if ($t.customFields) {
                foreach ($cf in $t.customFields) {
                    if ($linkFieldIds -ccontains $cf.id -and $cf.value) {
                        $hasLink = $true; break
                    }
                }
            }

            $classification = if ($activeItemType -and $t.customItemTypeId -ceq $activeItemType) { 'converted' }
                              elseif (-not $t.customItemTypeId -and $hasLink) { 'empty-linked' }
                              elseif (-not $t.customItemTypeId) { 'empty-unlinked' }
                              else { 'other' }

            $allRows.Add([PSCustomObject]@{
                Space = $sp.title
                SpaceId = $sp.id
                TaskId = $t.id
                Title = $t.title
                CustomItemTypeId = $t.customItemTypeId
                Class = $classification
                Linked = $hasLink
            })
        }
    }

    # Export CSV
    $allRows | Export-Csv -LiteralPath $Out -Encoding UTF8
    Write-CsKitInfo "Inventory written to $Out ($($allRows.Count) tasks scanned)."

    if (-not $script:JsonOutput) {
        $allRows | Group-Object Space, Class | Sort-Object Name | Select-Object Count, Name | Format-Table -AutoSize
    }

    return [ordered]@{
        status = 'ok'
        totalTasks = $allRows.Count
        outputFile = $Out
        summary = @($allRows | Group-Object Class | Select-Object Name, Count)
    }
}
