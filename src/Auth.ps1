# Authentication, secret storage, environment parsing and credential resolution for CsKit
#Requires -Version 7.2

function Get-CsKitHome {
    if ($env:CSKIT_HOME -and $env:CSKIT_HOME.Trim()) {
        $homePath = $env:CSKIT_HOME.Trim()
    } elseif ($IsWindows -and $env:APPDATA) {
        $homePath = Join-Path $env:APPDATA 'cskit'
    } else {
        $homePath = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)) '.cskit'
    }

    $subDirs = 'profiles', 'secrets', 'datasets', 'scenarios', 'runs'
    foreach ($sd in $subDirs) {
        $target = Join-Path $homePath $sd
        if (-not (Test-Path -LiteralPath $target)) {
            New-Item -ItemType Directory -Path $target -Force | Out-Null
        }
    }
    return [System.IO.Path]::GetFullPath($homePath)
}

function Test-IsWindows {
    return [System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)
}

function Save-CsKitSecret {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'DPAPI Export-Clixml requires SecureString conversion')]
    param(
        [Parameter(Mandatory)]
        [string]$ProfileName,
        [Parameter(Mandatory)]
        [hashtable]$Secrets
    )
    if (-not (Test-IsWindows)) {
        throw "Secure secret storage via DPAPI is supported on Windows only. On non-Windows platforms, please use environment variables or --credentials instead."
    }

    $cskitHome = Get-CsKitHome
    $secretDir = Join-Path $cskitHome 'secrets'
    $secretFile = Join-Path $secretDir "$ProfileName.clixml"

    $secureMap = [ordered]@{}
    foreach ($k in $Secrets.Keys) {
        $val = $Secrets[$k]
        if ($val) {
            $secStr = ConvertTo-SecureString -String "$val" -AsPlainText -Force
            $secureMap[$k] = $secStr
            Register-CsKitSecret "$val"
        }
    }

    $secureMap | Export-Clixml -LiteralPath $secretFile -Force
    Write-CsKitVerboseMessage "Saved secrets for profile '$ProfileName' to $secretFile"
}

function Get-CsKitSecret {
    param(
        [Parameter(Mandatory)]
        [string]$ProfileName
    )
    $cskitHome = Get-CsKitHome
    $secretFile = Join-Path (Join-Path $cskitHome 'secrets') "$ProfileName.clixml"
    if (-not (Test-Path -LiteralPath $secretFile)) {
        return @{}
    }
    if (-not (Test-IsWindows)) {
        throw "Reading secrets from clixml is supported on Windows only. On non-Windows platforms, use environment variables or --credentials."
    }

    try {
        $secureMap = Import-Clixml -LiteralPath $secretFile
        $plainMap = @{}
        foreach ($k in $secureMap.Keys) {
            $secStr = $secureMap[$k]
            if ($secStr -is [System.Security.SecureString]) {
                $plain = [System.Net.NetworkCredential]::new('', $secStr).Password
                $plainMap[$k] = $plain
                Register-CsKitSecret $plain
            }
        }
        return $plainMap
    } catch {
        Write-CsKitWarn "Failed to read DPAPI secrets for '$ProfileName': $($_.Exception.Message)"
        return @{}
    }
}

function ConvertFrom-CsKitEnvContent {
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string[]]$Lines,
        [string]$Section
    )
    $sectionsFound = [System.Collections.Generic.List[string]]::new()
    $currentSection = ''

    # First pass: find sections
    foreach ($line in $Lines) {
        if ($null -eq $line) { continue }
        $l = $line.Trim().TrimStart([char]0xFEFF)
        if ($l -match '^\[\s*([^\]]+)\s*\]' -or $l -match '^#+\s*\[\s*([^\]]+)\s*\]' -or $l -match '^#+\s*={3,}\s*([^=]+)\s*={3,}') {
            $secName = $Matches[1].Trim()
            if (-not $sectionsFound.Contains($secName)) {
                $sectionsFound.Add($secName)
            }
        }
    }

    if ($sectionsFound.Count -gt 1 -and -not $Section) {
        throw "The credential file contains multiple sections ($($sectionsFound -join ', ')). You must specify --section <name>."
    }

    if ($sectionsFound.Count -gt 0 -and $Section) {
        # Check if case-insensitive match exists
        $matched = $sectionsFound | Where-Object { $_ -like $Section -or $_ -eq $Section }
        if (-not $matched) {
            throw "Section '$Section' not found in credential file. Available sections: $($sectionsFound -join ', ')"
        }
    }

    $map = @{}
    $inTargetSection = if ($sectionsFound.Count -gt 0 -and $Section) { $false } else { $true }

    foreach ($line in $Lines) {
        if ($null -eq $line) { continue }
        $l = $line.Trim().TrimStart([char]0xFEFF)
        if (-not $l -or ($l.StartsWith('#') -and -not ($l -match '^#+\s*\[') -and -not ($l -match '^#+\s*={3,}'))) {
            continue
        }

        # Check section header
        if ($l -match '^\[\s*([^\]]+)\s*\]' -or $l -match '^#+\s*\[\s*([^\]]+)\s*\]' -or $l -match '^#+\s*={3,}\s*([^=]+)\s*={3,}') {
            $currentSection = $Matches[1].Trim()
            if ($Section) {
                $inTargetSection = ($currentSection -eq $Section)
            }
            continue
        }

        if (-not $inTargetSection) { continue }

        # Match KEY=VALUE (allowing spaces around =)
        if ($l -match '^(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$') {
            $key = $Matches[1].Trim()
            $val = $Matches[2].Trim()

            # Handle quotes and comments
            if ($val -match '^"([^"]*)"\s*(?:#.*)?$') {
                $val = $Matches[1]
            } elseif ($val -match "^'([^']*)'\s*(?:#.*)?$") {
                $val = $Matches[1]
            } else {
                $val = ($val -replace '\s+#.*$', '').Trim()
                if ($val.Length -ge 2 -and (($val[0] -eq '"' -and $val[-1] -eq '"') -or ($val[0] -eq "'" -and $val[-1] -eq "'"))) {
                    $val = $val.Substring(1, $val.Length - 2)
                }
            }
            $map[$key] = $val
        }
    }
    return $map
}

function Import-EnvFile {
    param(
        [Parameter(Mandatory)]
        [string]$Path,
        [string]$Section
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        throw "Credential file not found: $Path"
    }

    $lines = Get-Content -LiteralPath $Path -Encoding UTF8
    return ConvertFrom-CsKitEnvContent -Lines $lines -Section $Section
}

function ConvertTo-CsKitProfileSettings {
    param(
        [hashtable]$EnvMap
    )
    $res = @{
        Profile = [ordered]@{
            wrike = [ordered]@{}
            p6 = [ordered]@{ udf = [ordered]@{} }
            limits = [ordered]@{ wrikeWritesPerSecond = 5; wrikeConcurrency = 4 }
            protected = $false
        }
        Secrets = [ordered]@{}
    }

    if ($EnvMap.ContainsKey('WRIKE_API')) { $res.Profile.wrike['api'] = $EnvMap['WRIKE_API'] }
    if ($EnvMap.ContainsKey('WRIKE_TOKEN')) { $res.Secrets['wrike.token'] = $EnvMap['WRIKE_TOKEN'] }
    elseif ($EnvMap.ContainsKey('WRIKE_TOKEN_DEV')) { $res.Secrets['wrike.token'] = $EnvMap['WRIKE_TOKEN_DEV'] }

    if ($EnvMap.ContainsKey('PRIMAVERA_API')) { $res.Profile.p6['api'] = $EnvMap['PRIMAVERA_API'] }
    elseif ($EnvMap.ContainsKey('PRIMAVERA_API_DEV')) { $res.Profile.p6['api'] = $EnvMap['PRIMAVERA_API_DEV'] }

    if ($EnvMap.ContainsKey('PRIMAVERA_TOKEN')) { $res.Secrets['p6.token'] = $EnvMap['PRIMAVERA_TOKEN'] }
    elseif ($EnvMap.ContainsKey('PRIMAVERA_TOKEN_DEV')) { $res.Secrets['p6.token'] = $EnvMap['PRIMAVERA_TOKEN_DEV'] }

    if ($EnvMap.ContainsKey('PRIMAVERA_BD')) { $res.Profile.p6['database'] = $EnvMap['PRIMAVERA_BD'] }
    if ($EnvMap.ContainsKey('PRIMAVERA_EPS_ID')) { $res.Profile.p6['epsId'] = $EnvMap['PRIMAVERA_EPS_ID'] }
    if ($EnvMap.ContainsKey('PRIMAVERA_EPS_TO_SYNC')) {
        $raw = "$($EnvMap['PRIMAVERA_EPS_TO_SYNC'])"
        $res.Profile.p6['epsToSync'] = @($raw -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }

    if ($EnvMap.ContainsKey('PRIMAVERA_UDF_ACTIVITY_ID')) { $res.Profile.p6.udf['activity'] = $EnvMap['PRIMAVERA_UDF_ACTIVITY_ID'] }
    if ($EnvMap.ContainsKey('PRIMAVERA_UDF_WBS_ID')) { $res.Profile.p6.udf['wbs'] = $EnvMap['PRIMAVERA_UDF_WBS_ID'] }
    if ($EnvMap.ContainsKey('PRIMAVERA_UDF_PROJECT_ID')) { $res.Profile.p6.udf['project'] = $EnvMap['PRIMAVERA_UDF_PROJECT_ID'] }
    if ($EnvMap.ContainsKey('PRIMAVERA_UDF_ENTREPRENEUR_ID')) { $res.Profile.p6.udf['entrepreneur'] = $EnvMap['PRIMAVERA_UDF_ENTREPRENEUR_ID'] }

    return $res
}

function Resolve-CsKitConfig {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword','CredentialsFile', Justification='File path, not a secret')]
    param(
        [string]$ProfileName,
        [string]$CredentialsFile,
        [string]$Section,
        [switch]$NoPrompt
    )
    # Tier 1: Profile from CSKIT_HOME or direct path
    $profData = $null
    $profSecrets = @{}
    if ($ProfileName) {
        $cskitHome = Get-CsKitHome
        $pPath = if (Test-Path -LiteralPath $ProfileName -PathType Leaf) { (Resolve-Path -LiteralPath $ProfileName).Path }
                 elseif (Test-Path -LiteralPath "$ProfileName.json" -PathType Leaf) { (Resolve-Path -LiteralPath "$ProfileName.json").Path }
                 else { Join-Path (Join-Path $cskitHome 'profiles') "$ProfileName.json" }
        if (-not (Test-Path -LiteralPath $pPath -PathType Leaf)) {
            throw "Profile '$ProfileName' not found: $pPath"
        }
        $profData = Get-Content -LiteralPath $pPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $profNameOnly = [System.IO.Path]::GetFileNameWithoutExtension($pPath)
        $profSecrets = Get-CsKitSecret -ProfileName $profNameOnly
    }

    # Tier 2: Credentials file
    $fileEnv = @{}
    if ($CredentialsFile) {
        $fileEnv = Import-EnvFile -Path $CredentialsFile -Section $Section
    }

    # Helper to resolve a single value following the 4-tier precedence:
    # Profile -> Credentials File -> Env Var -> Interactive Prompt
    function Resolve-Value([string]$profVal, [string[]]$envKeys, [string]$promptLabel, [bool]$isSecret = $false) {
        if ($profVal) { return $profVal }
        foreach ($ek in $envKeys) {
            if ($fileEnv.ContainsKey($ek) -and $fileEnv[$ek]) { return $fileEnv[$ek] }
        }
        foreach ($ek in $envKeys) {
            $val = [Environment]::GetEnvironmentVariable($ek)
            if ($val) { return $val }
        }
        if (-not $NoPrompt -and [Environment]::UserInteractive -and -not [Console]::IsInputRedirected) {
            if ($isSecret) {
                $sec = Read-Host "$promptLabel" -AsSecureString
                if ($sec) { return [System.Net.NetworkCredential]::new('', $sec).Password }
            } else {
                return (Read-Host "$promptLabel")
            }
        }
        return $null
    }

    # Build resolved config hashtable
    $resolved = [ordered]@{
        ProfileName = $ProfileName
        wrike = [ordered]@{
            api = (Resolve-Value ($profData.wrike.api) @('WRIKE_API') 'Wrike API URL')
            token = (Resolve-Value ($profSecrets['wrike.token']) @('WRIKE_TOKEN', 'WRIKE_TOKEN_DEV') 'Wrike API Token' $true)
            itemTypeTitle = $profData.wrike.itemTypeTitle
            itemTypeIds = @($profData.wrike.itemTypeIds)
            fieldIds = [ordered]@{}
            statusIds = [ordered]@{}
        }
        p6 = [ordered]@{
            api = (Resolve-Value ($profData.p6.api) @('PRIMAVERA_API', 'PRIMAVERA_API_DEV') 'Primavera P6 REST API URL')
            token = (Resolve-Value ($profSecrets['p6.token']) @('PRIMAVERA_TOKEN', 'PRIMAVERA_TOKEN_DEV') 'Primavera P6 Token' $true)
            database = (Resolve-Value ($profData.p6.database) @('PRIMAVERA_BD') 'Primavera Database Name')
            epsId = (Resolve-Value ($profData.p6.epsId) @('PRIMAVERA_EPS_ID') 'Primavera EPS ID')
            epsToSync = @()
            udf = [ordered]@{}
            entrepreneurUdfTypeId = $profData.p6.entrepreneurUdfTypeId
            percentCompleteType = $(if ($profData.p6.percentCompleteType) { $profData.p6.percentCompleteType } else { 'Physical' })
            authMode = $(if ($profData.p6.authMode) { $profData.p6.authMode } else { 'authToken' })
        }
        app = [ordered]@{
            url = $(if ($profData.app.url) { $profData.app.url } else { 'https://localhost:7015' })
        }
        limits = [ordered]@{
            wrikeWritesPerSecond = $(if ($profData.limits.wrikeWritesPerSecond) { [int]$profData.limits.wrikeWritesPerSecond } else { 5 })
            wrikeConcurrency = $(if ($profData.limits.wrikeConcurrency) { [int]$profData.limits.wrikeConcurrency } else { 4 })
            wrikeBatchInFlight = $(if ($profData.limits.wrikeBatchInFlight) { [int]$profData.limits.wrikeBatchInFlight } else { 3 })
            wrikeBatchSize = $(if ($null -ne $profData.limits.wrikeBatchSize) { [int]$profData.limits.wrikeBatchSize } else { 100 })
        }
        protected = [bool]$profData.protected
    }

    if ($resolved.wrike.token) { Register-CsKitSecret $resolved.wrike.token }
    if ($resolved.p6.token) { Register-CsKitSecret $resolved.p6.token }

    # Copy fields and statuses
    if ($profData.wrike.fieldIds) {
        $profData.wrike.fieldIds.PSObject.Properties | ForEach-Object { $resolved.wrike.fieldIds[$_.Name] = "$($_.Value)" }
    }
    if ($profData.wrike.statusIds) {
        $profData.wrike.statusIds.PSObject.Properties | ForEach-Object { $resolved.wrike.statusIds[$_.Name] = "$($_.Value)" }
    }
    if ($profData.p6.udf) {
        $profData.p6.udf.PSObject.Properties | ForEach-Object { $resolved.p6.udf[$_.Name] = "$($_.Value)" }
    }
    if ($fileEnv.ContainsKey('PRIMAVERA_UDF_ACTIVITY_ID')) { $resolved.p6.udf['activity'] = $fileEnv['PRIMAVERA_UDF_ACTIVITY_ID'] }
    if ($fileEnv.ContainsKey('PRIMAVERA_UDF_WBS_ID')) { $resolved.p6.udf['wbs'] = $fileEnv['PRIMAVERA_UDF_WBS_ID'] }
    if ($fileEnv.ContainsKey('PRIMAVERA_UDF_PROJECT_ID')) { $resolved.p6.udf['project'] = $fileEnv['PRIMAVERA_UDF_PROJECT_ID'] }
    if ($fileEnv.ContainsKey('PRIMAVERA_UDF_ENTREPRENEUR_ID')) { $resolved.p6.udf['entrepreneur'] = $fileEnv['PRIMAVERA_UDF_ENTREPRENEUR_ID'] }

    if ($profData.p6.epsToSync) {
        $resolved.p6.epsToSync = @($profData.p6.epsToSync)
    } elseif ($fileEnv.ContainsKey('PRIMAVERA_EPS_TO_SYNC')) {
        $resolved.p6.epsToSync = @("$($fileEnv['PRIMAVERA_EPS_TO_SYNC'])" -split '[,;]' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }

    return $resolved
}
