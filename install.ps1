#!/usr/bin/env pwsh
#Requires -Version 7.2
<#
.SYNOPSIS
  Installs the CsKit PowerShell module and alias for the current user.
.DESCRIPTION
  Copies CsKit module files to the user's personal PowerShell module folder
  and registers a 'cskit' function in the user profile. No admin rights required.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$sourceDir = $PSScriptRoot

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
Write-Host "Installing CsKit module to: $targetModDir"

if (-not (Test-Path -LiteralPath $targetModDir)) {
    New-Item -ItemType Directory -Path $targetModDir -Force | Out-Null
}

# Copy module assets
$itemsToCopy = @('CsKit.psd1', 'CsKit.psm1', 'cskit.ps1', 'src', 'templates', 'datasets', 'scenarios')
foreach ($item in $itemsToCopy) {
    $srcItem = Join-Path $sourceDir $item
    if (Test-Path -LiteralPath $srcItem) {
        Copy-Item -LiteralPath $srcItem -Destination $targetModDir -Recurse -Force
    }
}

# Add alias/function to user profile
$profileFile = $PROFILE.CurrentUserCurrentHost
if (-not $profileFile) { $profileFile = $PROFILE }
$profileDir = [System.IO.Path]::GetDirectoryName($profileFile)
if (-not (Test-Path -LiteralPath $profileDir)) {
    New-Item -ItemType Directory -Path $profileDir -Force | Out-Null
}
if (-not (Test-Path -LiteralPath $profileFile)) {
    New-Item -ItemType File -Path $profileFile -Force | Out-Null
}

$cskitSnippet = @"

# >>> CsKit CLI initialization >>>
function cskit {
    Import-Module CsKit -DisableNameChecking -ErrorAction SilentlyContinue
    Invoke-CsKit @args
}
# <<< CsKit CLI initialization <<<
"@

$profileContent = Get-Content -LiteralPath $profileFile -Raw -ErrorAction SilentlyContinue
if ($profileContent -notmatch '# >>> CsKit CLI initialization >>>') {
    Add-Content -LiteralPath $profileFile -Value $cskitSnippet -Encoding UTF8
    Write-Host "Added 'cskit' function to user profile: $profileFile"
} else {
    Write-Host "Profile already contains 'cskit' function alias."
}

Write-Host "Installation successful! Restart your shell or run: Import-Module CsKit"
