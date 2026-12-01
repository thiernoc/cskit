#!/usr/bin/env pwsh
#Requires -Version 7.2
<#
.SYNOPSIS
  Uninstalls the CsKit PowerShell module and cleans up the profile alias.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# Determine user module directory
$paths = $env:PSModulePath -split [System.IO.Path]::PathSeparator
$userModDir = $paths | Where-Object {
    $_ -notmatch 'Program Files|System32|WindowsPowerShell' -and (Test-Path -LiteralPath $_ -ErrorAction SilentlyContinue)
} | Select-Object -First 1

if (-not $userModDir) {
    if ($IsWindows) {
        $userModDir = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::MyDocuments)) 'PowerShell\Modules'
    } else {
        $userModDir = Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)) '.local/share/powershell/Modules'
    }
}

$targetModDir = Join-Path $userModDir 'CsKit'
if (Test-Path -LiteralPath $targetModDir) {
    Remove-Item -LiteralPath $targetModDir -Recurse -Force
    Write-Host "Removed module directory: $targetModDir"
}

# Remove alias from profile
$profileFile = $PROFILE.CurrentUserCurrentHost
if (-not $profileFile) { $profileFile = $PROFILE }
if (Test-Path -LiteralPath $profileFile) {
    $content = Get-Content -LiteralPath $profileFile -Raw -Encoding UTF8
    $cleaned = [regex]::Replace($content, '(?s)\r?\n# >>> CsKit CLI initialization >>>.*?# <<< CsKit CLI initialization <<<\r?\n', '')
    if ($cleaned -ne $content) {
        Set-Content -LiteralPath $profileFile -Value $cleaned -Encoding UTF8
        Write-Host "Removed 'cskit' function alias from $profileFile"
    }
}

Write-Host "CsKit uninstalled."
