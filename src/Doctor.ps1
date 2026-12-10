# Diagnostic and health checks for CsKit environment and profiles
#Requires -Version 7.2

function Invoke-CsKitDoctor {
    param(
        [string]$ProfileName,
        [hashtable]$Config
    )
    $checks = [System.Collections.Generic.List[object]]::new()

    # 1. PowerShell Version Check
    $psVer = $PSVersionTable.PSVersion
    $psStatus = if ($psVer.Major -gt 7 -or ($psVer.Major -eq 7 -and $psVer.Minor -ge 2)) { 'PASS' } else { 'FAIL' }
    $checks.Add([PSCustomObject]@{
        Component = 'PowerShell'
        Check = 'Version >= 7.2'
        Status = $psStatus
        Details = "Detected: $psVer"
    })

    # 2. Profile configuration completeness
    $hasWrikeApi = [bool]($Config.wrike -and $Config.wrike.api)
    $hasWrikeToken = [bool]($Config.wrike -and $Config.wrike.token)
    $hasP6Api = [bool]($Config.p6 -and $Config.p6.api)
    $hasP6Token = [bool]($Config.p6 -and $Config.p6.token)
    $hasP6Db = [bool]($Config.p6 -and $Config.p6.database)

    $profStatus = if ($hasWrikeApi -and $hasWrikeToken -and $hasP6Api -and $hasP6Token -and $hasP6Db) { 'PASS' } else { 'WARN' }
    $missingParts = @()
    if (-not $hasWrikeApi) { $missingParts += 'wrike.api' }
    if (-not $hasWrikeToken) { $missingParts += 'wrike.token' }
    if (-not $hasP6Api) { $missingParts += 'p6.api' }
    if (-not $hasP6Token) { $missingParts += 'p6.token' }
    if (-not $hasP6Db) { $missingParts += 'p6.database' }
    $checks.Add([PSCustomObject]@{
        Component = 'Config'
        Check = 'Profile Credentials & Settings'
        Status = $profStatus
        Details = if ($missingParts.Count -eq 0) { "All required fields set" } else { "Missing: $($missingParts -join ', ')" }
    })

    # 3. Wrike API Connectivity
    if ($hasWrikeApi -and $hasWrikeToken) {
        try {
            Initialize-WrikeClient -ApiBase $Config.wrike.api -Token $Config.wrike.token -WritesPerSecond $Config.limits.wrikeWritesPerSecond
            $res = Invoke-WrikeApi GET '/account' $null
            $checks.Add([PSCustomObject]@{
                Component = 'Wrike'
                Check = 'API Connectivity & Auth'
                Status = 'PASS'
                Details = "Connected (Account: $($res.data[0].name))"
            })
        } catch {
            $checks.Add([PSCustomObject]@{
                Component = 'Wrike'
                Check = 'API Connectivity & Auth'
                Status = 'FAIL'
                Details = "Error: $($_.Exception.Message)"
            })
        }

        # 4. Wrike Item Type Check
        try {
            $types = (Invoke-WrikeApi GET '/custom_item_types' $null).data
            $found = $false
            if ($Config.wrike.itemTypeIds) {
                foreach ($id in $Config.wrike.itemTypeIds) {
                    if ($types | Where-Object { $_.id -ceq $id }) { $found = $true; break }
                }
            }
            if (-not $found -and $Config.wrike.itemTypeTitle) {
                $found = [bool]($types | Where-Object { $_.title -eq $Config.wrike.itemTypeTitle })
            }
            $checks.Add([PSCustomObject]@{
                Component = 'Wrike'
                Check = 'Custom Item Type'
                Status = if ($found) { 'PASS' } else { 'WARN' }
                Details = if ($found) { "Item type resolved" } else { "Item type not found in available $(@($types).Count) types" }
            })
        } catch {
            $checks.Add([PSCustomObject]@{
                Component = 'Wrike'
                Check = 'Custom Item Type'
                Status = 'WARN'
                Details = "Could not verify: $($_.Exception.Message)"
            })
        }
    } else {
        $checks.Add([PSCustomObject]@{
            Component = 'Wrike'
            Check = 'API Connectivity'
            Status = 'WARN'
            Details = "Skipped (missing api or token)"
        })
    }

    # 5. Primavera P6 Connectivity
    if ($hasP6Api -and $hasP6Token -and $hasP6Db) {
        try {
            Connect-P6Client -ApiBase $Config.p6.api -Token $Config.p6.token -Database $Config.p6.database -AuthMode $Config.p6.authMode
            $checks.Add([PSCustomObject]@{
                Component = 'Primavera P6'
                Check = 'API Login & Database'
                Status = 'PASS'
                Details = "Database '$($Config.p6.database)' OK"
            })
        } catch {
            $checks.Add([PSCustomObject]@{
                Component = 'Primavera P6'
                Check = 'API Login & Database'
                Status = 'FAIL'
                Details = "Error: $($_.Exception.Message)"
            })
        }
    } else {
        $checks.Add([PSCustomObject]@{
            Component = 'Primavera P6'
            Check = 'API Login & Database'
            Status = 'WARN'
            Details = "Skipped (missing api, token or database)"
        })
    }

    if (-not $script:JsonOutput) {
        $checks | Format-Table -AutoSize
    }

    $failCount = ($checks | Where-Object { $_.Status -eq 'FAIL' }).Count
    $warnCount = ($checks | Where-Object { $_.Status -eq 'WARN' }).Count

    return [ordered]@{
        status = if ($failCount -gt 0) { 'fail' } elseif ($warnCount -gt 0) { 'warn' } else { 'ok' }
        checks = $checks
        failures = $failCount
        warnings = $warnCount
    }
}
