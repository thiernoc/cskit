#Requires -Version 7.2
BeforeAll {
    Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1') -Force
    $script:Cfg = @{ wrike = @{ api = 'https://mock.example/api/v4'; token = 'mock_token_123' }; limits = @{ wrikeWritesPerSecond = 5; wrikeBatchInFlight = 2 } }
}

Describe 'ConvertTo-CsKitBatchOperation' {
    It 'builds TaskCreate with nested dates and item type' {
        $job = [pscustomobject]@{ Kind = 'task'; Index = 0; Key = 'T1'; ParentId = 'F1'; Title = 'A'; ItemTypeId = 'IT1'; Body = @{ title = 'A'; dates = '{"type":"Planned","start":"2026-12-01","due":"2026-12-03"}' } }
        $op = ConvertTo-CsKitBatchOperation -Job $job
        $op.type | Should -Be 'TaskCreate'
        $op.clientId | Should -BeExactly 'T1'
        $op.input.folderId | Should -Be 'F1'
        $op.input.customItemTypeId | Should -Be 'IT1'
        $op.input.dates.due | Should -Be '2026-12-03'
    }
    It 'builds FolderCreate' {
        $op = ConvertTo-CsKitBatchOperation -Job ([pscustomobject]@{ Kind = 'folder'; Index = 0; Key = 'F9'; ParentId = 'R'; Title = 'Lot' })
        $op.type | Should -Be 'FolderCreate'
        $op.input.title | Should -Be 'Lot'
    }
}

Describe 'Invoke-CsKitWrikeBatchCreate' {
    BeforeEach {
        $script:JobOps = @{}
        $script:JobN = 0
        Mock -ModuleName CsKit -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith {
            param($Method, $Path, $Body)
            if ($Method -eq 'POST' -and $Path -eq '/batch') {
                $script:JobN++
                $jid = "JOB$($script:JobN)"
                $script:JobOps[$jid] = @($Body.operations | ConvertFrom-Json)
                return [pscustomobject]@{ data = @([pscustomobject]@{ id = $jid }) }
            }
            if ($Method -eq 'GET' -and $Path -like '/async_job/*') {
                $jid = $Path.Split('/')[-1]
                $res = foreach ($o in $script:JobOps[$jid]) {
                    if ($o.clientId -ceq 'T3') {
                        [pscustomobject]@{ clientId = $o.clientId; status = 'Failed'; errorCode = 'operation_failed'; errorMessage = 'invalid_request'; value = $null }
                    } else {
                        $id = if ($o.clientId -ceq 'T1') { 'uB' } elseif ($o.clientId -ceq 'T2') { 'ub' } else { "ID_$($o.clientId)" }
                        [pscustomobject]@{ clientId = $o.clientId; status = 'Completed'; value = [pscustomobject]@{ id = $id } }
                    }
                }
                return [pscustomobject]@{ data = @([pscustomobject]@{ status = 'Completed'; result = [pscustomobject]@{ operations = @($res) } }) }
            }
            throw "unexpected $Method $Path"
        }
        Mock -ModuleName CsKit -CommandName New-WrikeTaskItem -MockWith { 'ID_FALLBACK' }
    }
    It 'maps by clientId (case-sensitive ids), falls back for failed ops, keeps Seq order across batches' {
        $jobs = 1..5 | ForEach-Object { [pscustomobject]@{ Kind = 'task'; Index = $_ - 1; Key = "T$_"; ParentId = 'F1'; Title = "t$_"; ItemTypeId = $null; Body = @{ title = "t$_" } } }
        $res = @(Invoke-CsKitWrikeBatchCreate -Jobs @($jobs) -Config $script:Cfg -BatchSize 2 -InFlight 2)
        $res.Count | Should -Be 5
        @($res | ForEach-Object Key) | Should -Be @('T1', 'T2', 'T3', 'T4', 'T5')
        $res[0].Id | Should -BeExactly 'uB'
        $res[1].Id | Should -BeExactly 'ub'
        $res[2].Id | Should -Be 'ID_FALLBACK'
        $res[3].Note | Should -Be 'batch'
        $script:JobN | Should -Be 3
    }
    It 'falls back for the whole chunk when submit fails' {
        Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith { throw 'quota exceeded' } -ParameterFilter { $Path -eq '/batch' }
        $jobs = 1..2 | ForEach-Object { [pscustomobject]@{ Kind = 'task'; Index = $_; Key = "K$_"; ParentId = 'F1'; Title = "k$_"; ItemTypeId = $null; Body = @{ title = "k$_" } } }
        $res = @(Invoke-CsKitWrikeBatchCreate -Jobs @($jobs) -Config $script:Cfg -BatchSize 100)
        $res.Count | Should -Be 2
        ($res | Where-Object { $_.Id -ceq 'ID_FALLBACK' }).Count | Should -Be 2
    }
}