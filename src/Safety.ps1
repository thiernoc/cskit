# Safety gates, protected target rules and confirmation prompts for CsKit
#Requires -Version 7.2

function Test-IsProtectedTarget {
    param(
        [hashtable]$Config,
        [string]$Project
    )
    # 1. Profile explicitly flagged as protected
    if ($Config.protected -eq $true) {
        return @{ IsProtected = $true; Reason = "Profile is marked protected = true." }
    }

    # 2. Check P6 API path environment segment
    if ($Config.p6 -and $Config.p6.api) {
        try {
            $uri = [uri]$Config.p6.api
            $segments = @($uri.AbsolutePath.Trim('/').Split('/') | Where-Object { $_ })
            $p6wsIndex = -1
            for ($i = 0; $i -lt $segments.Count; $i++) {
                if ($segments[$i] -ieq 'p6ws') { $p6wsIndex = $i; break }
            }
            if ($p6wsIndex -ge 0) {
                # e.g., /tenant/p6ws/restapi has 1 segment before p6ws -> NO environment segment
                # /tenant/test/p6ws/restapi has 2 segments before p6ws -> environment is "test"
                if ($p6wsIndex -le 1) {
                    return @{ IsProtected = $true; Reason = "P6 API path '$($uri.AbsolutePath)' has no environment segment (production pattern)." }
                }
            }
        } catch {}
    }

    # 3. Check protected.json rules
    $rulesObj = Get-CsKitProtectedRules
    if ($rulesObj -and $rulesObj.rules) {
        foreach ($r in $rulesObj.rules) {
            $pattern = $r.pattern
            if (-not $pattern) { continue }

            if ($r.type -eq 'database' -and $Config.p6 -and $Config.p6.database) {
                if ($Config.p6.database -match $pattern) {
                    return @{ IsProtected = $true; Reason = "P6 database '$($Config.p6.database)' matches protected rule: $($r.description)" }
                }
            }
            if ($r.type -eq 'url') {
                if ($Config.p6 -and $Config.p6.api -and $Config.p6.api -match $pattern) {
                    return @{ IsProtected = $true; Reason = "P6 API URL matches protected rule: $($r.description)" }
                }
                if ($Config.wrike -and $Config.wrike.api -and $Config.wrike.api -match $pattern) {
                    return @{ IsProtected = $true; Reason = "Wrike API URL matches protected rule: $($r.description)" }
                }
            }
            if ($r.type -eq 'wrikeHost' -and $Config.wrike -and $Config.wrike.api) {
                if ($Config.wrike.api -match $pattern) {
                    return @{ IsProtected = $true; Reason = "Wrike host matches protected rule: $($r.description)" }
                }
            }
        }
    }

    return @{ IsProtected = $false; Reason = $null }
}

function Assert-WriteAllowed {
    param(
        [Parameter(Mandatory)][hashtable]$Config,
        [Parameter(Mandatory)][string]$Project,
        [switch]$NoPrompt,
        [switch]$DryRun
    )
    if ($DryRun) { return }

    $check = Test-IsProtectedTarget -Config $Config -Project $Project
    if ($check.IsProtected) {
        if ($NoPrompt -or [Console]::IsInputRedirected -or -not [Environment]::UserInteractive) {
            Write-CsKitErr "SAFETY REFUSAL: Target is PROTECTED ($($check.Reason)). Writes refused with --no-prompt."
            Set-CsKitExitCode 2
            throw "Refused by safety: protected target with --no-prompt (exit 2)"
        }
        # Interactive confirmation: must re-type the project name
        # Note: --yes NEVER bypasses this as per requirement!
        Write-CsKitWarn "WARNING: Target is PROTECTED ($($check.Reason))."
        $typed = Read-Host "To confirm writes, retype the project name '$Project'"
        if ($typed -cne $Project) {
            Write-CsKitErr "SAFETY REFUSAL: Project name confirmation mismatched. Expected '$Project', got '$typed'."
            Set-CsKitExitCode 2
            throw "Refused by safety: confirmation failed (exit 2)"
        }
        Write-CsKitInfo "Protected target write confirmed by user."
    }
}

function Assert-DeleteAllowed {
    param(
        [Parameter(Mandatory)][string]$OperationDescription,
        [switch]$AllowDeletes,
        [switch]$Yes,
        [switch]$NoPrompt,
        [switch]$DryRun
    )
    if ($DryRun) { return }

    if (-not $AllowDeletes) {
        Write-CsKitErr "SAFETY REFUSAL: Deletion operation ($OperationDescription) requires --allow-deletes."
        Set-CsKitExitCode 2
        throw "Refused by safety: --allow-deletes required (exit 2)"
    }

    if ($Yes) {
        Write-CsKitVerboseMessage "Deletion confirmed via --yes."
        return
    }

    if ($NoPrompt -or [Console]::IsInputRedirected -or -not [Environment]::UserInteractive) {
        Write-CsKitErr "SAFETY REFUSAL: Deletion confirmation required with --no-prompt. Pass --yes to confirm non-interactively."
        Set-CsKitExitCode 3
        throw "Confirmation required with --no-prompt (exit 3)"
    }

    $typed = Read-Host "Deletions requested ($OperationDescription). Type DELETE to confirm"
    if ($typed -ne 'DELETE') {
        Write-CsKitWarn "Deletion cancelled by user."
        Set-CsKitExitCode 1
        throw "Deletion aborted by user."
    }
}
