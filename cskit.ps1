#!/usr/bin/env pwsh
#Requires -Version 7.2
<#
.SYNOPSIS
  Launcher script for CsKit CLI.
.DESCRIPTION
  Invokes CsKit module commands from the command line.
.EXAMPLE
  pwsh ./cskit.ps1 --help
  pwsh ./cskit.ps1 seed --project DEMO --direction wrike-to-p6 --dry-run
#>
[CmdletBinding()]
param(
    [Parameter(ValueFromRemainingArguments)]
    [string[]]$CommandArgs
)

$scriptDir = $PSScriptRoot
$modulePath = Join-Path $scriptDir 'CsKit.psd1'

# Reload so a CsKit already loaded in this session is not reused.
Import-Module $modulePath -Force -DisableNameChecking

$code = Invoke-CsKit @CommandArgs
exit $code
