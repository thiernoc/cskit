# Project cleanup engine for Wrike and P6
#Requires -Version 7.2

function Invoke-CsKitCleanup {
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][ValidateSet('wrike', 'p6')][string]$Side,
        [switch]$All,
        [switch]$AllowDeletes,
        [switch]$Yes,
        [switch]$NoPrompt,
        [switch]$DryRun,
        [string]$RootFolderId,
        [string]$RootLink,
        [long]$P6ProjectObjectId,
        [hashtable]$Config,
        [string]$WorkDir,
        [string]$ManifestFile
    )
    # 1. Safety check
    Assert-DeleteAllowed -OperationDescription "Cleanup $Side for project '$Project'" -AllowDeletes:$AllowDeletes -Yes:$Yes -NoPrompt:$NoPrompt -DryRun:$DryRun
    Assert-WriteAllowed -Config $Config -Project $Project -NoPrompt:$NoPrompt -DryRun:$DryRun

    $mPath = if ($ManifestFile) { (Resolve-Path $ManifestFile).Path } else { Get-LatestManifest -Project $Project -WorkDir $WorkDir }
    $manifest = if ($mPath -and (Test-Path -LiteralPath $mPath)) {
        Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json
    } else { $null }

    $counts = [ordered]@{ deleted = 0; errors = 0 }

    if ($DryRun) {
        Write-CsKitInfo "[DRY-RUN] Planning cleanup for $Side on project '$Project' (All=$All)"
        return [ordered]@{ status = 'ok'; mode = 'dry-run'; side = $Side; project = $Project }
    }

    if ($Side -eq 'wrike') {
        Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond

        $root = $RootFolderId
        if (-not $root -and $RootLink) {
            $root = Resolve-WrikeRootFolder -RootLink $RootLink
        } elseif (-not $root -and $manifest -and $manifest.wrikeRootId) {
            $root = $manifest.wrikeRootId
        }

        if (-not $root) {
            throw "Wrike root folder not found for project '$Project'. Specify --root-folder-id or --root-link."
        }

        if ($All) {
            $tasks = Get-WrikeTasksInFolder -FolderId $root
            Write-CsKitInfo "Deleting $($tasks.Count) task(s) under root folder $root..."
            foreach ($t in $tasks) {
                try {
                    Invoke-WrikeApi DELETE "/tasks/$($t.id)" $null | Out-Null
                    $counts.deleted++
                } catch {
                    $counts.errors++
                    Write-CsKitWarn "Failed to delete task $($t.id): $($_.Exception.Message)"
                }
            }

            # Delete child folders
            $rf = (Invoke-WrikeApi GET "/folders/$root" $null).data[0]
            if ($rf.childIds) {
                foreach ($cfId in $rf.childIds) {
                    try {
                        Invoke-WrikeApi DELETE "/folders/$cfId" $null | Out-Null
                        $counts.deleted++
                    } catch {
                        $counts.errors++
                    }
                }
            }
        } else {
            # Manifest-only deletion
            if (-not $manifest) { throw "No manifest found for project '$Project'. Pass --all to clean all items under root." }
            $wrikeIds = [System.Collections.Generic.List[string]]::new()
            if ($manifest.keys) {
                foreach ($prop in $manifest.keys.PSObject.Properties) {
                    if ($prop.Value.wrikeId) { $wrikeIds.Add($prop.Value.wrikeId) }
                }
            }
            # Delete in reverse order
            [array]::Reverse($wrikeIds)
            foreach ($wid in $wrikeIds) {
                try {
                    Invoke-WrikeApi DELETE "/tasks/$wid" $null | Out-Null
                    $counts.deleted++
                } catch {
                    try {
                        Invoke-WrikeApi DELETE "/folders/$wid" $null | Out-Null
                        $counts.deleted++
                    } catch {
                        $counts.errors++
                    }
                }
            }
        }
    } else {
        # P6 side cleanup
        Connect-P6Client -ApiBase $Config.p6.api -Token $Config.p6.token -Database $Config.p6.database -AuthMode $Config.p6.authMode

        $projOid = if ($P6ProjectObjectId) { $P6ProjectObjectId } elseif ($manifest -and $manifest.p6ProjectObjectId) { [long]$manifest.p6ProjectObjectId } else {
            $p = Find-P6Project -NameOrId $Project
            [long]$p.ObjectId
        }

        if ($All) {
            $acts = @(Get-P6Entities 'activity' 'ObjectId' "ProjectObjectId:eq:'$projOid'" | ForEach-Object { [long]$_.ObjectId })
            $wbsList = @(Get-P6Entities 'wbs' 'ObjectId,ParentObjectId' "ProjectObjectId:eq:'$projOid'")

            # Sort WBS by depth descending
            $parentMap = @{}
            $wbsList | ForEach-Object { $parentMap[[long]$_.ObjectId] = [long]$_.ParentObjectId }
            function Get-WbsDepth([long]$id) {
                $d = 0
                while ($parentMap.ContainsKey($id)) { $id = $parentMap[$id]; $d++ }
                return $d
            }
            $sortedWbs = @($wbsList | Sort-Object { - (Get-WbsDepth ([long]$_.ObjectId)) } | ForEach-Object { [long]$_.ObjectId })

            Write-CsKitInfo "Cleaning P6 project ${projOid}: $($acts.Count) activities, $($sortedWbs.Count) WBS nodes..."
            $deletedActs = Remove-P6Batch -Entity 'activity' -Ids $acts
            $deletedWbs = Remove-P6Batch -Entity 'wbs' -Ids $sortedWbs
            $counts.deleted = $deletedActs + $deletedWbs
        } else {
            if (-not $manifest) { throw "No manifest found for project '$Project'. Pass --all to clean all activities and WBS." }
            $p6Ids = [System.Collections.Generic.List[long]]::new()
            if ($manifest.keys) {
                foreach ($prop in $manifest.keys.PSObject.Properties) {
                    if ($prop.Value.p6ObjectId) { $p6Ids.Add([long]$prop.Value.p6ObjectId) }
                }
            }
            # Delete activities first, then wbs
            $deleted = Remove-P6Batch -Entity 'activity' -Ids $p6Ids.ToArray()
            $counts.deleted = $deleted
        }
    }

    Write-CsKitInfo "Cleanup finished for $Side. Deleted: $($counts.deleted) items, Errors: $($counts.errors)."
    return [ordered]@{
        status = 'ok'
        project = $Project
        side = $Side
        deletedCount = $counts.deleted
        errorCount = $counts.errors
    }
}
