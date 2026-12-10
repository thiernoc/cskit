#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}
Describe 'Relation type normalisation' {
    It 'maps <In> to P6 <Out>' -ForEach @(
        @{ In = 'FinishToStart'; Out = 'Finish to Start' }
        @{ In = 'Finish to Start'; Out = 'Finish to Start' }
        @{ In = 'FS'; Out = 'Finish to Start' }
        @{ In = 'finish_to_finish'; Out = 'Finish to Finish' }
        @{ In = 'StartToStart'; Out = 'Start to Start' }
        @{ In = 'sf'; Out = 'Start to Finish' }
    ) {
        ConvertTo-P6RelationType $In | Should -BeExactly $Out
    }
    It 'maps <In> to Wrike <Out>' -ForEach @(
        @{ In = 'Finish to Start'; Out = 'FinishToStart' }
        @{ In = 'FinishToFinish'; Out = 'FinishToFinish' }
        @{ In = 'ss'; Out = 'StartToStart' }
        @{ In = 'Start to Finish'; Out = 'StartToFinish' }
    ) {
        ConvertTo-WrikeRelationType $In | Should -BeExactly $Out
    }
    It 'throws on unknown types' {
        { ConvertTo-P6RelationType 'Bogus' } | Should -Throw '*Unknown relation type*'
        { ConvertTo-WrikeRelationType 'Bogus' } | Should -Throw '*Unknown rel*tion type*'
    }
}
Describe 'Operations send native relation types' {
    BeforeAll {
        $script:P6Calls = [System.Collections.Generic.List[object]]::new()
        $script:WCalls = [System.Collections.Generic.List[object]]::new()
        Mock -ModuleName CsKit -CommandName Invoke-P6Api -MockWith {
            param($Method, $Path, $Body)
            $script:P6Calls.Add([pscustomobject]@{ Method = $Method; Path = $Path; Body = $Body })
            return [pscustomobject]@{ ObjectId = 9999 }
        }
        Mock -ModuleName CsKit -CommandName Get-NewObjectId -MockWith { return 8888 }
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith {
            param($Method, $Path, $Body)
            $script:WCalls.Add([pscustomobject]@{ Method = $Method; Path = $Path; Body = $Body })
            return [pscustomobject]@{ data = @([pscustomobject]@{ id = 'DEP_NEW' }) }
        }
        $script:Manifest = [ordered]@{
            keys = [ordered]@{
                'T001' = @{ wrikeId = 'W_TASK_1'; p6ObjectId = 1001 }
                'T002' = @{ wrikeId = 'W_TASK_2'; p6ObjectId = 1002 }
            }
        }
        $script:Cfg = @{ wrike = @{}; p6 = @{}; limits = @{}; protected = $false }
    }
    It 'createRelationship sends "Finish to Start" to P6 for op type FinishToStart' {
        $op = @{ side = 'p6'; op = 'createRelationship'; pred = 'T001'; succ = 'T002'; type = 'FinishToStart'; lagHours = 0 }
        $res = Invoke-CsKitOperation -Operation $op -Manifest $script:Manifest -Config $script:Cfg -P6ProjectObjectId 100
        $res.status | Should -Be 'ok'
        $call = $script:P6Calls | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq '/relationship' } | Select-Object -Last 1
        $call.Body.Type | Should -BeExactly 'Finish to Start'
    }
    It 'addDependency sends "FinishToStart" to Wrike for op type "Finish to Start"' {
        $op = @{ side = 'wrike'; op = 'addDependency'; pred = 'T001'; succ = 'T002'; type = 'Finish to Start' }
        $res = Invoke-CsKitOperation -Operation $op -Manifest $script:Manifest -Config $script:Cfg -P6ProjectObjectId 100
        $res.status | Should -Be 'ok'
        $call = $script:WCalls | Where-Object { $_.Method -eq 'POST' -and $_.Path -eq '/tasks/W_TASK_2/dependencies' } | Select-Object -Last 1
        $call.Body.relationType | Should -BeExactly 'FinishToStart'
    }
}