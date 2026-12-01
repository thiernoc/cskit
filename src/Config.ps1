# Profile management, dataset/scenario loader and schema validation for CsKit
#Requires -Version 7.2

function Get-CsKitProfilePath {
    param([Parameter(Mandatory)][string]$Name)
    $cskitHome = Get-CsKitHome
    return Join-Path (Join-Path $cskitHome 'profiles') "$Name.json"
}

function Get-CsKitProfileList {
    $cskitHome = Get-CsKitHome
    $pDir = Join-Path $cskitHome 'profiles'
    if (-not (Test-Path -LiteralPath $pDir)) { return @() }
    $files = Get-ChildItem -LiteralPath $pDir -Filter '*.json' -File
    $list = foreach ($f in $files) {
        $pName = [System.IO.Path]::GetFileNameWithoutExtension($f.Name)
        $hasSecret = Test-Path -LiteralPath (Join-Path (Join-Path $cskitHome 'secrets') "$pName.clixml")
        $content = try { Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json } catch { $null }
        [PSCustomObject]@{
            Name = $pName
            WrikeApi = $content.wrike.api
            P6Api = $content.p6.api
            P6Database = $content.p6.database
            Protected = [bool]$content.protected
            HasSecret = $hasSecret
        }
    }
    return @($list)
}

function Get-CsKitProfile {
    param([Parameter(Mandatory)][string]$Name)
    $path = Get-CsKitProfilePath $Name
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Profile '$Name' not found at $path"
    }
    return Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
}

function Save-CsKitProfile {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][hashtable]$ProfileData
    )
    $path = Get-CsKitProfilePath $Name
    $json = $ProfileData | ConvertTo-Json -Depth 8
    Set-Content -LiteralPath $path -Value $json -Encoding UTF8
    Write-CsKitVerboseMessage "Saved profile '$Name' to $path"
    return $path
}

function Copy-CsKitProfile {
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )
    $srcPath = Get-CsKitProfilePath $Source
    if (-not (Test-Path -LiteralPath $srcPath)) {
        throw "Source profile '$Source' does not exist."
    }
    $dstPath = Get-CsKitProfilePath $Destination
    Copy-Item -LiteralPath $srcPath -Destination $dstPath -Force

    $cskitHome = Get-CsKitHome
    $srcSec = Join-Path (Join-Path $cskitHome 'secrets') "$Source.clixml"
    $dstSec = Join-Path (Join-Path $cskitHome 'secrets') "$Destination.clixml"
    if (Test-Path -LiteralPath $srcSec) {
        Copy-Item -LiteralPath $srcSec -Destination $dstSec -Force
    }
    Write-CsKitInfo "Copied profile '$Source' to '$Destination'."
}

function Remove-CsKitProfile {
    param([Parameter(Mandatory)][string]$Name)
    $path = Get-CsKitProfilePath $Name
    if (Test-Path -LiteralPath $path) {
        Remove-Item -LiteralPath $path -Force
    }
    $cskitHome = Get-CsKitHome
    $secPath = Join-Path (Join-Path $cskitHome 'secrets') "$Name.clixml"
    if (Test-Path -LiteralPath $secPath) {
        Remove-Item -LiteralPath $secPath -Force
    }
    Write-CsKitInfo "Removed profile '$Name'."
}

function Export-CsKitProfile {
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$OutFile
    )
    $prof = Get-CsKitProfile $Name
    $json = $prof | ConvertTo-Json -Depth 8
    $parent = [System.IO.Path]::GetDirectoryName([System.IO.Path]::GetFullPath($OutFile))
    if ($parent -and !(Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    Set-Content -LiteralPath $OutFile -Value $json -Encoding UTF8
    Write-CsKitInfo "Exported non-secret profile '$Name' to $OutFile"
}

function Import-CsKitProfile {
    param([Parameter(Mandatory)][string]$File)
    if (-not (Test-Path -LiteralPath $File)) {
        throw "File not found: $File"
    }
    $content = Get-Content -LiteralPath $File -Raw -Encoding UTF8 | ConvertFrom-Json
    $name = if ($content.name) { $content.name } else { [System.IO.Path]::GetFileNameWithoutExtension($File) }
    $dst = Get-CsKitProfilePath $name
    Copy-Item -LiteralPath $File -Destination $dst -Force
    Write-CsKitInfo "Imported profile '$name' from $File."
    return $name
}

function Get-CsKitProtectedRules {
    $cskitHome = Get-CsKitHome
    $rulesFile = Join-Path $cskitHome 'protected.json'
    if (Test-Path -LiteralPath $rulesFile) {
        try {
            return Get-Content -LiteralPath $rulesFile -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Write-CsKitWarn "Failed to parse ${rulesFile}: $($_.Exception.Message)"
        }
    }
    return $null
}

function Find-CsKitDataset {
    param(
        [string]$DatasetId = 'standard',
        [string]$DatasetFile
    )
    if ($DatasetFile) {
        if (-not (Test-Path -LiteralPath $DatasetFile)) {
            throw "Dataset file not found: $DatasetFile"
        }
        $data = Get-Content -LiteralPath $DatasetFile -Raw -Encoding UTF8 | ConvertFrom-Json
        return @{ Source = 'file'; Path = (Resolve-Path $DatasetFile).Path; Data = $data }
    }

    # 1. User datasets in CSKIT_HOME/datasets/<id>.json
    $cskitHome = Get-CsKitHome
    $userPath = Join-Path (Join-Path $cskitHome 'datasets') "$DatasetId.json"
    if (Test-Path -LiteralPath $userPath) {
        $data = Get-Content -LiteralPath $userPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return @{ Source = 'user'; Path = $userPath; Data = $data }
    }

    # 2. Shipped datasets in <ModuleRoot>/datasets/<id>.json
    $moduleRoot = Split-Path $PSScriptRoot -Parent
    $shippedPath = Join-Path (Join-Path $moduleRoot 'datasets') "$DatasetId.json"
    if (Test-Path -LiteralPath $shippedPath) {
        $data = Get-Content -LiteralPath $shippedPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return @{ Source = 'shipped'; Path = $shippedPath; Data = $data }
    }

    throw "Dataset '$DatasetId' not found in user ($userPath) or shipped ($shippedPath) locations."
}

function Find-CsKitScenarioPack {
    param(
        [string]$PackId = 'standard',
        [string]$PackFile
    )
    if ($PackFile) {
        if (-not (Test-Path -LiteralPath $PackFile)) {
            throw "Scenario pack file not found: $PackFile"
        }
        $data = Get-Content -LiteralPath $PackFile -Raw -Encoding UTF8 | ConvertFrom-Json
        return @{ Source = 'file'; Path = (Resolve-Path $PackFile).Path; Data = $data }
    }

    # 1. User pack in CSKIT_HOME/scenarios/<id>.json
    $cskitHome = Get-CsKitHome
    $userPath = Join-Path (Join-Path $cskitHome 'scenarios') "$PackId.json"
    if (Test-Path -LiteralPath $userPath) {
        $data = Get-Content -LiteralPath $userPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return @{ Source = 'user'; Path = $userPath; Data = $data }
    }

    # 2. Shipped pack in <ModuleRoot>/scenarios/<id>.json
    $moduleRoot = Split-Path $PSScriptRoot -Parent
    $shippedPath = Join-Path (Join-Path $moduleRoot 'scenarios') "$PackId.json"
    if (Test-Path -LiteralPath $shippedPath) {
        $data = Get-Content -LiteralPath $shippedPath -Raw -Encoding UTF8 | ConvertFrom-Json
        return @{ Source = 'shipped'; Path = $shippedPath; Data = $data }
    }

    throw "Scenario pack '$PackId' not found in user ($userPath) or shipped ($shippedPath) locations."
}

function Test-CsKitJson {
    param(
        [Parameter(Mandatory)]$Object,
        [Parameter(Mandatory)][ValidateSet('dataset', 'scenario')][string]$Kind,
        [string]$FilePath
    )
    $errors = [System.Collections.Generic.List[string]]::new()
    $prefix = if ($FilePath) { "$FilePath : " } else { "" }

    if ($Kind -eq 'dataset') {
        if (-not $Object.meta) { $errors.Add("${prefix}Missing required property 'meta'.") }
        else {
            if (-not $Object.meta.name) { $errors.Add("${prefix}meta.name is required.") }
            if (-not $Object.meta.version) { $errors.Add("${prefix}meta.version is required.") }
            if (-not $Object.meta.baseDate) { $errors.Add("${prefix}meta.baseDate is required.") }
            elseif ($Object.meta.baseDate -notmatch '^\d{4}-\d{2}-\d{2}$') {
                $errors.Add("${prefix}meta.baseDate '$($Object.meta.baseDate)' must be in format YYYY-MM-DD.")
            }
        }
        if (-not $Object.folders -or @($Object.folders).Count -eq 0) {
            $errors.Add("${prefix}Missing or empty required property 'folders'.")
        } else {
            for ($i = 0; $i -lt @($Object.folders).Count; $i++) {
                $f = $Object.folders[$i]
                if (-not $f.key) { $errors.Add("${prefix}folders[$i].key is required.") }
            }
        }
        if (-not $Object.tasks -or @($Object.tasks).Count -eq 0) {
            $errors.Add("${prefix}Missing or empty required property 'tasks'.")
        } else {
            for ($i = 0; $i -lt @($Object.tasks).Count; $i++) {
                $t = $Object.tasks[$i]
                if (-not $t.key) { $errors.Add("${prefix}tasks[$i].key is required.") }
            }
        }
    } elseif ($Kind -eq 'scenario') {
        if (-not $Object.meta) { $errors.Add("${prefix}Missing required property 'meta'.") }
        if (-not $Object.scenarios -or @($Object.scenarios).Count -eq 0) {
            $errors.Add("${prefix}Missing or empty required property 'scenarios'.")
        } else {
            for ($i = 0; $i -lt @($Object.scenarios).Count; $i++) {
                $s = $Object.scenarios[$i]
                if (-not $s.id) { $errors.Add("${prefix}scenarios[$i].id is required.") }
                if (-not $s.title) { $errors.Add("${prefix}scenarios[$i].title is required.") }
                $ops = if ($s.operations) { $s.operations } else { $s.ops }
                if (-not $ops -or @($ops).Count -eq 0) {
                    $errors.Add("${prefix}scenarios[$i] ($($s.id)) must have operations.")
                }
            }
        }
    }

    if ($errors.Count -gt 0) {
        throw ($errors -join "`n")
    }
}
