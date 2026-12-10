# Primavera P6 EPPM REST API client and helpers for CsKit
#Requires -Version 7.2

$script:P6Api = $null
$script:P6Session = $null
$script:P6Delay = 300
$script:P6Database = $null

function ConvertTo-P6Date {
    param([Parameter(Mandatory)][datetime]$Date)
    return $Date.ToString('yyyy-MM-ddTHH:mm:ss')
}

function QP6 {
    param([string]$Text)
    if ($null -eq $Text) { return '' }
    return $Text -replace "'", "''"
}

function Get-NewObjectId {
    param($Result)
    try {
        $first = @($Result)[0]
        if ($first -is [psobject] -and $first.PSObject.Properties['ObjectId']) {
            return [long]$first.ObjectId
        }
        if ("$first" -match '^\d+$') {
            return [long]$first
        }
    } catch {}
    return $null
}

function Connect-P6Client {
    param(
        [Parameter(Mandatory)][string]$ApiBase,
        [Parameter(Mandatory)][string]$Token,
        [Parameter(Mandatory)][string]$Database,
        [ValidateSet('authToken', 'basic')][string]$AuthMode = 'authToken',
        [int]$DelayMs = 300
    )
    $script:P6Api = $ApiBase.TrimEnd('/')
    $script:P6Delay = $DelayMs
    $script:P6Database = $Database
    Register-CsKitSecret $Token

    $headers = if ($AuthMode -eq 'basic') {
        @{ Authorization = "Basic $Token" }
    } else {
        @{ authToken = $Token }
    }

    $loginUrl = "$script:P6Api/login?DatabaseName=$([uri]::EscapeDataString($Database))"
    Write-CsKitVerboseMessage "Connecting to P6 database '$Database' at $(Protect-Secret $loginUrl)"

    $session = $null
    try {
        Invoke-RestMethod -Method POST -Uri $loginUrl -Headers $headers -SessionVariable session | Out-Null
        $script:P6Session = $session
        Write-CsKitInfo "Primavera P6 login successful (Database: $Database)"
    } catch {
        $msg = Protect-Secret $_.Exception.Message
        throw "Failed to login to P6 ($loginUrl): $msg"
    }
}

function Invoke-P6Api {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Path,
        $Body
    )
    $uri = "$script:P6Api$Path"
    $bodyJson = $null
    $contentType = $null

    if ($null -ne $Body) {
        $bodyJson = ConvertTo-Json -InputObject @($Body) -Depth 8 -Compress
        $contentType = 'application/json; charset=utf-8'
    }

    return Invoke-CsKitRest -Method $Method -Uri $uri -WebSession $script:P6Session -Body $bodyJson -ContentType $contentType -DelayMs $script:P6Delay -MaxRetries 5 -Service 'Primavera P6'
}

function Get-P6Entities {
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][string]$Fields,
        [Parameter(Mandatory)][string]$Filter
    )
    $q = "/$Entity?Fields=$Fields&Filter=$([uri]::EscapeDataString($Filter))"
    try {
        return @(Invoke-P6Api GET $q $null)
    } catch {
        # Fallback to alternate filter syntax
        $alt = ($Filter -replace ":eq:('?[^' ]+'?)", ' = $1') -replace ' :and: ', ' and '
        if ($alt -eq $Filter) { throw }
        return @(Invoke-P6Api GET "/$Entity?Fields=$Fields&Filter=$([uri]::EscapeDataString($alt))" $null)
    }
}

function Find-P6Project {
    param([Parameter(Mandatory)][string]$NameOrId)
    $p = @(Get-P6Entities 'project' 'ObjectId,Id,Name' "Name:eq:'$(QP6 $NameOrId)'")
    if (-not $p.Count) {
        $p = @(Get-P6Entities 'project' 'ObjectId,Id,Name' "Id:eq:'$(QP6 $NameOrId)'")
    }
    if (-not $p.Count) {
        throw "No P6 project with Name or Id '$NameOrId' found in database '$script:P6Database'."
    }
    if ($p.Count -gt 1) {
        throw "Multiple P6 projects match '$NameOrId'. Specify project ObjectId."
    }
    return $p[0]
}

function Get-P6ProjectByObjectId {
    param([Parameter(Mandatory)][long]$ObjectId)
    $res = @(Get-P6Entities 'project' 'ObjectId,Id,Name' "ObjectId:eq:'$ObjectId'")
    if ($res.Count -ge 1) { return $res[0] }
    return $null
}

function Get-P6ProjectLinks {
    param([Parameter(Mandatory)][long]$ProjectObjectId)
    $ord = [System.StringComparer]::Ordinal
    $links = [PSCustomObject]@{
        WrikeToAct = [System.Collections.Generic.Dictionary[string, long]]::new($ord)
        ActToWrike = @{}
        WrikeToWbs = [System.Collections.Generic.Dictionary[string, long]]::new($ord)
        WbsToWrike = @{}
        ProjectLink = $null
        Activities = 0
        Wbs = 0
    }

    $acts = @(Get-P6Entities 'activity' 'ObjectId' "ProjectObjectId:eq:'$ProjectObjectId'")
    $wbs = @(Get-P6Entities 'wbs' 'ObjectId' "ProjectObjectId:eq:'$ProjectObjectId'")
    $links.Activities = $acts.Count
    $links.Wbs = $wbs.Count

    $aIds = [System.Collections.Generic.HashSet[long]]::new()
    $acts | ForEach-Object { [void]$aIds.Add([long]$_.ObjectId) }
    $wIds = [System.Collections.Generic.HashSet[long]]::new()
    $wbs | ForEach-Object { [void]$wIds.Add([long]$_.ObjectId) }

    $udf = @(Get-P6Entities 'udfValue' 'ForeignObjectId,Text,UDFTypeObjectId' "ProjectObjectId:eq:'$ProjectObjectId' :and: UDFTypeTitle:eq:'WrikeID'")
    foreach ($u in $udf) {
        if (-not $u.Text) { continue }
        $fo = [long]$u.ForeignObjectId
        if ($aIds.Contains($fo)) {
            $links.WrikeToAct[$u.Text] = $fo
            $links.ActToWrike[$fo] = $u.Text
        } elseif ($wIds.Contains($fo)) {
            $links.WrikeToWbs[$u.Text] = $fo
            $links.WbsToWrike[$fo] = $u.Text
        } elseif ($fo -eq $ProjectObjectId) {
            $links.ProjectLink = $u.Text
        }
    }
    return $links
}

function Find-P6ProjectByWrikeRoot {
    param([Parameter(Mandatory)][string]$RootId)
    try {
        $u = @(Get-P6Entities 'udfValue' 'ForeignObjectId,Text' "UDFTypeTitle:eq:'WrikeID' :and: Text:eq:'$(QP6 $RootId)'")
        foreach ($x in $u) {
            if ($x.Text -cne $RootId) { continue }
            $p = Get-P6ProjectByObjectId ([long]$x.ForeignObjectId)
            if ($p) { return $p }
        }
    } catch {
        Write-CsKitWarn "P6 project lookup by Wrike root ID failed: $($_.Exception.Message)"
    }
    return $null
}

function ConvertTo-P6RelationType {
    param([Parameter(Mandatory)][string]$Type)
    $k = ($Type -replace '[\s_-]', '').ToLowerInvariant()
    switch ($k) {
        { $_ -in 'finishtostart', 'fs' } { return 'Finish to Start' }
        { $_ -in 'finishtofinish', 'ff' } { return 'Finish to Finish' }
        { $_ -in 'starttostart', 'ss' } { return 'Start to Start' }
        { $_ -in 'starttofinish', 'sf' } { return 'Start to Finish' }
    }
    throw "Unknown relation type '$Type'. Expected FS/FF/SS/SF, 'Finish to Start' or 'FinishToStart'."
}

function Resolve-CsKitP6ProjectOid {
    param([Parameter(Mandatory)]$Manifest)
    if ($Manifest.p6ProjectObjectId) { return [long]$Manifest.p6ProjectObjectId }
    if ($Manifest.wrikeRootId) {
        $p = Find-P6ProjectByWrikeRoot -RootId "$($Manifest.wrikeRootId)"
        if ($p) {
            Write-CsKitInfo "Resolved P6 project '$($p.Name)' (ObjectId $($p.ObjectId)) from Wrike root $($Manifest.wrikeRootId)."
            return [long]$p.ObjectId
        }
        Write-CsKitWarn "No P6 project is linked to Wrike root $($Manifest.wrikeRootId) yet (has the CalendarSync transfer run?)."
    }
    return [long]0
}

function Remove-P6Batch {
    param(
        [Parameter(Mandatory)][string]$Entity,
        [Parameter(Mandatory)][long[]]$Ids
    )
    $n = 0
    for ($i = 0; $i -lt $Ids.Count; $i += 50) {
        $chunkIds = @($Ids[$i..([math]::Min($i + 49, $Ids.Count - 1))])
        $chunk = @($chunkIds | ForEach-Object { @{ ObjectId = $_ } })
        try {
            Invoke-P6Api DELETE "/$Entity" $chunk | Out-Null
            $n += $chunk.Count
        } catch {
            # Fallback to single deletes using ?ObjectId= query string
            foreach ($cid in $chunkIds) {
                try {
                    Invoke-P6Api DELETE "/$Entity`?ObjectId=$cid" $null | Out-Null
                    $n++
                } catch {
                    Write-CsKitWarn "Failed to delete $Entity ${cid}: $($_.Exception.Message)"
                }
            }
        }
    }
    return $n
}
