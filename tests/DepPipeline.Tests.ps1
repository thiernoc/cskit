#Requires -Version 7.2
BeforeAll { Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1') -Force }
Describe 'Dependency pipeline readiness' {
    BeforeEach {
        $deps = @(
            [pscustomobject]@{ Seq = 0; PredKey = 'A'; SuccKey = 'B'; RelType = 'FinishToStart' }
            [pscustomobject]@{ Seq = 1; PredKey = 'C'; SuccKey = 'D'; RelType = 'StartToStart' }
        )
        $script:P = New-CsKitDepPipeline -Groups @(Get-CsKitDependencyGroups -Dependencies $deps)
    }
    It 'dispatches a group only when all its tasks exist, with case-sensitive ids' {
        Add-CsKitPipelineResults -Pipeline $script:P -Results @([pscustomobject]@{ Kind = 'task'; Key = 'A'; Id = 'uB' }, [pscustomobject]@{ Kind = 'task'; Key = 'C'; Id = 'x1' })
        $script:P.Queue.Count | Should -Be 0
        Add-CsKitPipelineResults -Pipeline $script:P -Results @([pscustomobject]@{ Kind = 'task'; Key = 'B'; Id = 'ub' })
        $script:P.Queue.Count | Should -Be 1
        $job = $script:P.Queue.Take()
        $job.Deps[0].PredId | Should -BeExactly 'uB'
        $job.Deps[0].SuccId | Should -BeExactly 'ub'
    }
    It 'ignores folder results and duplicate keys' {
        Add-CsKitPipelineResults -Pipeline $script:P -Results @([pscustomobject]@{ Kind = 'folder'; Key = 'A'; Id = 'F' }, [pscustomobject]@{ Kind = 'task'; Key = 'A'; Id = 'T1' }, [pscustomobject]@{ Kind = 'task'; Key = 'A'; Id = 'T1' })
        $script:P.Queue.Count | Should -Be 0
        $script:P.TaskIds['A'] | Should -BeExactly 'T1'
    }
    It 'completes in-process: sends ready deps, skips deps whose task was never created' {
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith { [pscustomobject]@{ data = @([pscustomobject]@{ id = 'DEP' }) } }
        Add-CsKitPipelineResults -Pipeline $script:P -Results @(
            [pscustomobject]@{ Kind = 'task'; Key = 'A'; Id = 'W1' }, [pscustomobject]@{ Kind = 'task'; Key = 'B'; Id = 'W2' }, [pscustomobject]@{ Kind = 'task'; Key = 'C'; Id = 'W3' })
        $res = @(Complete-CsKitDepPipeline -Pipeline $script:P)
        $res.Count | Should -Be 1
        $res[0].Key | Should -Be 'A->B'
        $res[0].Id | Should -Be 'ok'
        Should -Invoke Invoke-WrikeApi -ModuleName CsKit -Times 1 -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/tasks/W2/dependencies' }
    }
}
Describe 'Batch polling goes through the rate gate' {
    AfterAll { Initialize-WrikeClient -ApiBase 'https://mock.example/api/v4' -Token 'mock_token_123' }
    It 'calls Wait-CsKitRateSlot before each poll when a gate is set' {
        Initialize-WrikeClient -ApiBase 'https://mock.example/api/v4' -Token 'mock_token_123' -RateGate (New-CsKitRateGate -WritesPerSecond 100)
        Mock -ModuleName CsKit -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName CsKit -CommandName Wait-CsKitRateSlot -MockWith { }
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith { [pscustomobject]@{ data = @([pscustomobject]@{ status = 'Completed' }) } }
        $j = Wait-WrikeAsyncJob -JobId 'J1' -PollMs 1
        $j.status | Should -Be 'Completed'
        Should -Invoke Wait-CsKitRateSlot -ModuleName CsKit -Times 1
    }
}