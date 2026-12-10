#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'Write pacing subtracts call time' {
    BeforeEach {
        $script:Sleeps = [System.Collections.Generic.List[int]]::new()
        Mock -ModuleName CsKit -CommandName Start-Sleep -MockWith { $script:Sleeps.Add([int]$Milliseconds) }
    }

    It 'sleeps only the remaining time after a fast write' {
        Mock -ModuleName CsKit -CommandName Invoke-RestMethod -MockWith { [pscustomobject]@{ data = @() } }
        Invoke-CsKitRest -Method POST -Uri 'https://mock.example/x' -Body 'a=1' -DelayMs 200 -Service 'Test' | Out-Null
        $script:Sleeps.Count | Should -Be 1
        $script:Sleeps[0] | Should -BeGreaterThan 0
        $script:Sleeps[0] | Should -BeLessOrEqual 200
    }

    It 'does not sleep when the write took longer than DelayMs' {
        Mock -ModuleName CsKit -CommandName Invoke-RestMethod -MockWith {
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            while ($sw.ElapsedMilliseconds -lt 250) { }
            [pscustomobject]@{ data = @() }
        }
        Invoke-CsKitRest -Method POST -Uri 'https://mock.example/x' -Body 'a=1' -DelayMs 200 -Service 'Test' | Out-Null
        $script:Sleeps.Count | Should -Be 0
    }

    It 'never sleeps after a GET' {
        Mock -ModuleName CsKit -CommandName Invoke-RestMethod -MockWith { [pscustomobject]@{ data = @() } }
        Invoke-CsKitRest -Method GET -Uri 'https://mock.example/x' -DelayMs 200 -Service 'Test' | Out-Null
        $script:Sleeps.Count | Should -Be 0
    }
}