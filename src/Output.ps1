# Output, logging and secret protection helpers for CsKit
#Requires -Version 7.2

$script:JsonOutput = $false
$script:VerboseMode = $false
$script:LogFilePath = $null
$script:ExitCode = 0
$script:RegisteredSecrets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)

function Set-CsKitOutputMode {
    param(
        [switch]$Json,
        [switch]$Verbose,
        [string]$LogFile
    )
    $script:JsonOutput = [bool]$Json
    $script:VerboseMode = [bool]$Verbose
    if ($LogFile) {
        $resolved = [System.IO.Path]::GetFullPath($LogFile)
        $parent = [System.IO.Path]::GetDirectoryName($resolved)
        if ($parent -and !(Test-Path -LiteralPath $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        $script:LogFilePath = $resolved
    }
}

function Register-CsKitSecret {
    param([string]$Secret)
    if ($Secret -and $Secret.Trim().Length -ge 4) {
        [void]$script:RegisteredSecrets.Add($Secret.Trim())
    }
}

function Protect-Secret {
    param(
        [string]$Text,
        [string[]]$Secrets
    )
    if ($null -eq $Text) { return '' }
    $masked = $Text

    # Redact explicit tokens
    $allSecrets = [System.Collections.Generic.HashSet[string]]::new($script:RegisteredSecrets, [System.StringComparer]::Ordinal)
    if ($Secrets) {
        foreach ($s in $Secrets) {
            if ($s -and $s.Trim().Length -ge 4) { [void]$allSecrets.Add($s.Trim()) }
        }
    }
    foreach ($s in $allSecrets) {
        if ($masked.Contains($s)) {
            $masked = $masked.Replace($s, '***REDACTED***')
        }
    }

    # Redact standard credential patterns in headers, query strings and URLs
    $masked = [regex]::Replace($masked, '(?i)(Bearer\s+)[A-Za-z0-9_\-\.]{8,}', '$1***REDACTED***')
    $masked = [regex]::Replace($masked, '(?i)(Basic\s+)[A-Za-z0-9+/=]{8,}', '$1***REDACTED***')
    $masked = [regex]::Replace($masked, '(?i)(authToken\s*[:=]\s*)[^\s,;&"]+', '$1***REDACTED***')
    $masked = [regex]::Replace($masked, '(?i)(token|password|secret|apikey|access_token)=([^&#\s"''<>]+)', '$1=***REDACTED***')

    return $masked
}

function Write-CsKitLog {
    param([string]$Message)
    if ($script:LogFilePath) {
        $safeMsg = Protect-Secret $Message
        $timestamp = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff')
        Add-Content -LiteralPath $script:LogFilePath -Value "[$timestamp] $safeMsg" -Encoding utf8
    }
}

function Write-CsKitInfo {
    param([string]$Message, [switch]$NoNewline)
    Write-CsKitLog "[INFO] $Message"
    if (-not $script:JsonOutput) {
        if ($NoNewline) {
            Write-Host (Protect-Secret $Message) -NoNewline
        } else {
            Write-Host (Protect-Secret $Message)
        }
    }
}

function Write-CsKitWarn {
    param([string]$Message)
    Write-CsKitLog "[WARN] $Message"
    if (-not $script:JsonOutput) {
        Write-Warning (Protect-Secret $Message)
    }
}

function Write-CsKitErr {
    param([string]$Message)
    Write-CsKitLog "[ERROR] $Message"
    if (-not $script:JsonOutput) {
        [Console]::ForegroundColor = [ConsoleColor]::Red
        [Console]::Error.WriteLine((Protect-Secret $Message))
        [Console]::ResetColor()
    }
}

function Write-CsKitVerboseMessage {
    param([string]$Message)
    Write-CsKitLog "[DEBUG] $Message"
    if ($script:VerboseMode -and -not $script:JsonOutput) {
        Write-Verbose (Protect-Secret $Message) -Verbose
    }
}

function Format-CsKitJson {
    param(
        [Parameter(Mandatory)]
        $Payload
    )
    if ($Payload -is [System.Array]) {
        # Select hashtable / psobject from array
        $actual = $Payload | Where-Object { $_ -is [System.Collections.IDictionary] -or $_ -is [psobject] } | Select-Object -Last 1
        if ($actual) { $Payload = $actual } else { $Payload = $Payload[-1] }
    }
    # Ensure standard top-level structure: status, counts, files, warnings
    if ($Payload -is [System.Collections.IDictionary]) {
        if (-not $Payload.Contains('status')) {
            $Payload['status'] = if ($script:ExitCode -eq 0) { 'ok' } else { 'error' }
        }
        if (-not $Payload.Contains('counts')) {
            $Payload['counts'] = @{}
        }
        if (-not $Payload.Contains('files')) {
            $Payload['files'] = @()
        }
        if (-not $Payload.Contains('warnings')) {
            $Payload['warnings'] = @()
        }
    }

    $raw = $Payload | ConvertTo-Json -Depth 10 -Compress
    $safeJson = Protect-Secret $raw
    [Console]::WriteLine($safeJson)
}

function Set-CsKitExitCode {
    param([int]$Code)
    $script:ExitCode = $Code
}

function Get-CsKitExitCode {
    return $script:ExitCode
}
