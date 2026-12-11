#Requires -Version 7.2
BeforeAll {
    $script:Psd1 = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $script:Psd1 -Force
}

Describe 'Rate gate' {
    It 'spaces sequential slots at 1/rate' {
        $gate = New-CsKitRateGate -WritesPerSecond 20
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        1..10 | ForEach-Object { Wait-CsKitRateSlot -Gate $gate }
        $sw.ElapsedMilliseconds | Should -BeGreaterOrEqual 400
    }
    It 'spaces slots across parallel runspaces' {
        $gate = New-CsKitRateGate -WritesPerSecond 20
        $psd1 = $script:Psd1
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        1..10 | ForEach-Object -ThrottleLimit 4 -Parallel {
            if (-not (Get-Module CsKit)) { Import-Module $using:psd1 -WarningAction SilentlyContinue }
            Wait-CsKitRateSlot -Gate $using:gate
        }
        $sw.ElapsedMilliseconds | Should -BeGreaterOrEqual 400
    }
}

Describe 'Dependency grouping' {
    It 'separates independent chains and keeps dataset order inside a group' {
        $deps = @(
            [pscustomobject]@{ Seq = 0; PredKey = 'A'; SuccKey = 'B' }
            [pscustomobject]@{ Seq = 1; PredKey = 'D'; SuccKey = 'E' }
            [pscustomobject]@{ Seq = 2; PredKey = 'B'; SuccKey = 'C' }
        )
        $groups = @(Get-CsKitDependencyGroups -Dependencies $deps)
        $groups.Count | Should -Be 2
        @($groups[0].Deps | ForEach-Object Seq) | Should -Be @(0, 2)
        @($groups[1].Deps | ForEach-Object Seq) | Should -Be @(1)
    }
    It 'merges groups joined by a later link' {
        $deps = @(
            [pscustomobject]@{ Seq = 0; PredKey = 'X'; SuccKey = 'Y' }
            [pscustomobject]@{ Seq = 1; PredKey = 'Z'; SuccKey = 'W' }
            [pscustomobject]@{ Seq = 2; PredKey = 'Y'; SuccKey = 'Z' }
        )
        $groups = @(Get-CsKitDependencyGroups -Dependencies $deps)
        $groups.Count | Should -Be 1
        @($groups[0].Deps | ForEach-Object Seq) | Should -Be @(0, 1, 2)
    }
    It 'returns nothing for no dependencies' {
        @(Get-CsKitDependencyGroups -Dependencies @()).Count | Should -Be 0
    }
}

Describe 'Invoke-CsKitWrikeParallel in-process (ThrottleLimit 1)' {
    BeforeAll {
        $script:Cfg = @{ wrike = @{ api = 'https://mock.example/api/v4'; token = 'mock_token_123' }; limits = @{ wrikeWritesPerSecond = 5 } }
    }
    It 'creates folders and returns results in Seq order' {
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith { [pscustomobject]@{ data = @([pscustomobject]@{ id = 'NEW_' + $Path.Split('/')[2] }) } }
        $jobs = @(
            [pscustomobject]@{ Kind = 'folder'; Index = 1; Key = 'F2'; ParentId = 'P2'; Title = 'two' }
            [pscustomobject]@{ Kind = 'folder'; Index = 0; Key = 'F1'; ParentId = 'P1'; Title = 'one' }
        )
        $res = @(Invoke-CsKitWrikeParallel -Jobs $jobs -Config $script:Cfg -ThrottleLimit 1)
        $res.Count | Should -Be 2
        $res[0].Key | Should -Be 'F1'
        $res[0].Id | Should -Be 'NEW_P1'
        $res[1].Key | Should -Be 'F2'
    }
    It 'counts a 403 on an existing link as created' {
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith {
            $ex = [System.Exception]::new('HTTP 403 not_allowed')
            $ex.Data['StatusCode'] = 403
            throw $ex
        }
        Mock -ModuleName CsKit -CommandName Find-WrikeDependency -MockWith { [pscustomobject]@{ id = 'DEP1' } }
        $job = [pscustomobject]@{ Kind = 'depgroup'; Index = 0; Deps = @([pscustomobject]@{ Seq = 0; PredKey = 'T1'; SuccKey = 'T2'; PredId = 'W1'; SuccId = 'W2'; RelType = 'FinishToStart' }) }
        $res = @(Invoke-CsKitWrikeParallel -Jobs @($job) -Config $script:Cfg -ThrottleLimit 1)
        $res.Count | Should -Be 1
        $res[0].Id | Should -Be 'ok'
        $res[0].Note | Should -Be '403-existing'
        $res[0].Key | Should -Be 'T1->T2'
    }
    It 'records other errors' {
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith { throw 'boom' }
        $job = [pscustomobject]@{ Kind = 'depgroup'; Index = 0; Deps = @([pscustomobject]@{ Seq = 0; PredKey = 'T1'; SuccKey = 'T2'; PredId = 'W1'; SuccId = 'W2'; RelType = 'FinishToStart' }) }
        $res = @(Invoke-CsKitWrikeParallel -Jobs @($job) -Config $script:Cfg -ThrottleLimit 1)
        $res[0].Id | Should -BeNullOrEmpty
        $res[0].Error | Should -BeLike '*boom*'
    }
}