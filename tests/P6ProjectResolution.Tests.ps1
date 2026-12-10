#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $script:SavedHome = $env:CSKIT_HOME
    $script:Dir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-p6res-" + [guid]::NewGuid())
    $env:CSKIT_HOME = $script:Dir
    $script:Cfg = @{
        ProfileName = 'fake'
        wrike = @{ api = 'https://mock.wrike.com/api/v4'; token = 'mock_wrike_token_123'; fieldIds = @{}; statusIds = @{}; itemTypeIds = @() }
        p6 = @{ api = 'https://mock.p6.com/mocktenant/test/p6ws/restapi'; token = 'mock_p6_token_123'; database = 'MockDB'; authMode = 'authToken' }
        limits = @{ wrikeWritesPerSecond = 5 }
        protected = $false
    }
    Mock -ModuleName CsKit -CommandName Connect-P6Client -MockWith { }
    Mock -ModuleName CsKit -CommandName Initialize-WrikeClient -MockWith { }
}
AfterAll {
    $env:CSKIT_HOME = $script:SavedHome
    if (Test-Path -LiteralPath $script:Dir) { Remove-Item -LiteralPath $script:Dir -Recurse -Force -ErrorAction SilentlyContinue }
}
Describe 'Resolve-CsKitP6ProjectOid' {
    It 'returns the manifest value without querying P6' {
        Mock -ModuleName CsKit -CommandName Find-P6ProjectByWrikeRoot -MockWith { throw 'should not be called' }
        Resolve-CsKitP6ProjectOid -Manifest ([pscustomobject]@{ p6ProjectObjectId = 555; wrikeRootId = 'ROOT_1' }) | Should -Be 555
    }
    It 'resolves from the Wrike root when the manifest has no P6 project' {
        Mock -ModuleName CsKit -CommandName Find-P6ProjectByWrikeRoot -MockWith { [pscustomobject]@{ ObjectId = 100; Name = 'P'; Id = 'P' } }
        Resolve-CsKitP6ProjectOid -Manifest ([pscustomobject]@{ p6ProjectObjectId = $null; wrikeRootId = 'ROOT_1' }) | Should -Be 100
    }
    It 'returns 0 when no P6 project is linked yet' {
        Mock -ModuleName CsKit -CommandName Find-P6ProjectByWrikeRoot -MockWith { $null }
        Resolve-CsKitP6ProjectOid -Manifest ([pscustomobject]@{ p6ProjectObjectId = $null; wrikeRootId = 'ROOT_1' }) | Should -Be 0
    }
}
Describe 'check after a wrike-to-p6 transfer' {
    It 'finds the P6 project from the Wrike root and counts the link' {
        Mock -ModuleName CsKit -CommandName Find-P6ProjectByWrikeRoot -MockWith { [pscustomobject]@{ ObjectId = 100; Name = 'P'; Id = 'P' } }
        Mock -ModuleName CsKit -CommandName Get-P6ProjectLinks -MockWith {
            $w2a = [System.Collections.Generic.Dictionary[string, long]]::new([System.StringComparer]::Ordinal)
            $w2a['W_TASK_1'] = 1001
            $a2w = @{}; $a2w[[long]1001] = 'W_TASK_1'
            [pscustomobject]@{ WrikeToAct = $w2a; ActToWrike = $a2w; WrikeToWbs = [System.Collections.Generic.Dictionary[string, long]]::new([System.StringComparer]::Ordinal); WbsToWrike = @{}; ProjectLink = 'ROOT_1'; Activities = 1; Wbs = 0 }
        }
        $ctx = Initialize-CsKitRunContext -Project 'W2P_CHECK' -WorkDir $script:Dir -Config $script:Cfg -Direction 'wrike-to-p6'
        $ctx.Manifest.wrikeRootId = 'ROOT_1'
        $ctx.Manifest.keys['T001'] = @{ wrikeId = 'W_TASK_1'; p6ObjectId = $null }
        Save-CsKitManifest -Manifest $ctx.Manifest -Path $ctx.ManifestPath
        $res = Invoke-CsKitCheck -Project 'W2P_CHECK' -Config $script:Cfg -WorkDir $script:Dir
        $res.linked | Should -Be 1
        Should -Invoke Get-P6ProjectLinks -ModuleName CsKit -Times 1 -ParameterFilter { $ProjectObjectId -eq 100 }
    }
}
Describe 'Wrike-only scenario on a p6-to-wrike project' {
    It 'connects P6 and resolves the Wrike ID through the P6 links' {
        $script:WCalls = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith {
            param($Method, $Path, $Body)
            $script:WCalls.Add([pscustomobject]@{ Method = $Method; Path = $Path; Body = $Body })
            [pscustomobject]@{ data = @([pscustomobject]@{ id = 'W_TASK_1'; title = 'Old' }) }
        }
        Mock -ModuleName CsKit -CommandName Get-P6ProjectLinks -MockWith {
            $a2w = @{}; $a2w[[long]1001] = 'W_TASK_1'
            [pscustomobject]@{ WrikeToAct = @{}; ActToWrike = $a2w; WrikeToWbs = @{}; WbsToWrike = @{}; ProjectLink = $null; Activities = 1; Wbs = 0 }
        }
        $ctx = Initialize-CsKitRunContext -Project 'P2W_SCN' -WorkDir $script:Dir -Config $script:Cfg -Direction 'p6-to-wrike'
        $ctx.Manifest.p6ProjectObjectId = 100
        $ctx.Manifest.keys['T001'] = @{ wrikeId = $null; p6ObjectId = 1001 }
        Save-CsKitManifest -Manifest $ctx.Manifest -Path $ctx.ManifestPath
        $pack = [ordered]@{ meta = @{ version = '1' }; scenarios = @(@{ id = 'X01'; title = 'rename'; operations = @(@{ side = 'wrike'; op = 'renameTask'; task = 'T001'; title = 'New' }) }) }
        $packPath = Join-Path $script:Dir 'pack-x01.json'
        Set-Content -LiteralPath $packPath -Value ($pack | ConvertTo-Json -Depth 6) -Encoding UTF8
        $res = Invoke-CsKitScenario -Project 'P2W_SCN' -PackFile $packPath -ScenarioId 'X01' -Config $script:Cfg -WorkDir $script:Dir -NoPrompt
        $res.status | Should -Be 'ok'
        Should -Invoke Connect-P6Client -ModuleName CsKit -Times 1
        ($script:WCalls | Where-Object { $_.Method -eq 'PUT' -and $_.Path -eq '/tasks/W_TASK_1' }) | Should -Not -BeNullOrEmpty
    }
}
