#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force

    $script:MockWrikeCalls = [System.Collections.Generic.List[object]]::new()
    $script:MockP6Calls = [System.Collections.Generic.List[object]]::new()

    Mock -ModuleName CsKit -CommandName Invoke-WrikeApi -MockWith {
        param($Method, $Path, $Body)
        $call = [pscustomobject]@{ Method = $Method; Path = $Path; Body = $Body }
        $script:MockWrikeCalls.Add($call)

        if ($Method -eq 'GET') {
            if ($Path -like '/tasks/*') {
                return [pscustomobject]@{
                    data = @(
                        [pscustomobject]@{
                            id = 'W_TASK_1'
                            title = 'Original Task Title'
                            dates = @{ type = 'Planned'; start = '2026-11-30'; due = '2026-12-05' }
                            customStatusId = 'ST_NOT_ST'
                            customFields = @(@{ id = 'ENT_FIELD_ID'; value = 'ORIG_ENT' })
                            parentIds = @('W_FOLDER_1')
                        }
                    )
                }
            }
            if ($Path -like '/folders/*') {
                return [pscustomobject]@{
                    data = @(
                        [pscustomobject]@{
                            id = 'W_FOLDER_1'
                            title = 'Original Folder Title'
                            parentIds = @('ROOT_FOLDER')
                        }
                    )
                }
            }
            if ($Path -like '*/dependencies*') {
                return [pscustomobject]@{
                    data = @(
                        [pscustomobject]@{
                            id = 'DEP_101'
                            predecessorId = 'W_TASK_1'
                            successorId = 'W_TASK_2'
                            relationType = 'FinishToStart'
                        }
                    )
                }
            }
        }
        return [pscustomobject]@{ data = @([pscustomobject]@{ id = 'W_GEN_ID' }) }
    }

    Mock -ModuleName CsKit -CommandName New-WrikeTaskItem -MockWith {
        param($FolderId, $Body, $ItemTypeId)
        $script:MockWrikeCalls.Add([pscustomobject]@{ Method = 'POST'; Path = "/folders/$FolderId/tasks"; Body = $Body })
        return 'W_TASK_NEW'
    }

    Mock -ModuleName CsKit -CommandName Find-WrikeDependency -MockWith {
        param($PredecessorId, $SuccessorId)
        return [pscustomobject]@{
            id = 'DEP_101'
            predecessorId = $PredecessorId
            successorId = $SuccessorId
            relationType = 'FinishToStart'
        }
    }

    Mock -ModuleName CsKit -CommandName Invoke-P6Api -MockWith {
        param($Method, $Path, $Body)
        $call = [pscustomobject]@{ Method = $Method; Path = $Path; Body = $Body }
        $script:MockP6Calls.Add($call)
        return [pscustomobject]@{ ObjectId = 9999 }
    }

    Mock -ModuleName CsKit -CommandName Get-P6Entities -MockWith {
        param($Entity, $Fields, $Filter)
        if ($Entity -eq 'activity') {
            return @(
                [pscustomobject]@{
                    ObjectId = 1001
                    Name = 'Original Activity'
                    Type = 'Task Dependent'
                    WBSObjectId = 2001
                    Status = 'Not Started'
                    PlannedStartDate = '2026-11-30T08:00:00'
                    PlannedFinishDate = '2026-12-05T17:00:00'
                    ActualStartDate = $null
                    ActualFinishDate = $null
                    PercentComplete = 0
                    PhysicalPercentComplete = 0
                }
            )
        }
        if ($Entity -eq 'wbs') {
            return @(
                [pscustomobject]@{
                    ObjectId = 2001
                    Name = 'Original WBS'
                    Code = 'W01'
                    ParentObjectId = 2000
                }
            )
        }
        if ($Entity -eq 'relationship') {
            return @(
                [pscustomobject]@{
                    ObjectId = 5001
                    PredecessorActivityObjectId = 1001
                    SuccessorActivityObjectId = 1002
                    Type = 'FinishToStart'
                    Lag = 0
                }
            )
        }
        if ($Entity -eq 'udfValue') {
            return @(
                [pscustomobject]@{
                    ObjectId = 7001
                    ForeignObjectId = 1001
                    Text = 'ORIG_UDF_TEXT'
                    UDFTypeObjectId = 999
                }
            )
        }
        return @()
    }

    Mock -ModuleName CsKit -CommandName Get-NewObjectId -MockWith {
        param($Result)
        return 8888
    }

    $script:TestManifest = [ordered]@{
        baseDate = '2026-11-30'
        itemTypeId = 'ITEM_TYPE_01'
        keys = [ordered]@{
            'T001' = @{ wrikeId = 'W_TASK_1'; p6ObjectId = 1001 }
            'T002' = @{ wrikeId = 'W_TASK_2'; p6ObjectId = 1002 }
            'F01'  = @{ wrikeId = 'W_FOLDER_1'; p6ObjectId = 2001 }
            'F02'  = @{ wrikeId = 'W_FOLDER_2'; p6ObjectId = 2002 }
        }
    }

    $script:TestConfig = @{
        wrike = @{
            api = 'https://mock.wrike.com/api/v4'
            token = 'mock_wrike_token_123'
            fieldIds = @{ entrepreneur = 'ENT_FIELD_ID' }
            statusIds = @{ inProgress = 'ST_IN_PROG'; completed = 'ST_COMP' }
            itemTypeIds = @('ITEM_TYPE_01')
        }
        p6 = @{
            api = 'https://mock.p6.com/mocktenant/test/p6ws/restapi'
            token = 'mock_p6_token_123'
            database = 'MockDB'
            entrepreneurUdfTypeId = '999'
            percentCompleteType = 'Physical'
            authMode = 'authToken'
        }
        limits = @{
            wrikeWritesPerSecond = 5
            wrikeConcurrency = 1
        }
        protected = $false
    }
}

Describe 'Invoke-CsKitOperation dispatching' {
    BeforeEach {
        $script:MockWrikeCalls.Clear()
        $script:MockP6Calls.Clear()
    }

    It 'dispatches every Wrike operation to its own handler and does not reach setEntrepreneur unless intended' {
        $wrikeOps = @(
            @{ op = 'renameTask'; input = @{ side = 'wrike'; op = 'renameTask'; task = 'T001'; title = 'New Title' }; target = '/tasks/'; method = 'PUT' },
            @{ op = 'shiftTaskDates'; input = @{ side = 'wrike'; op = 'shiftTaskDates'; task = 'T001'; startDays = 2; dueDays = 2 }; target = '/tasks/'; method = 'PUT' },
            @{ op = 'setTaskDates'; input = @{ side = 'wrike'; op = 'setTaskDates'; task = 'T001'; dates = @{ type = 'Planned'; startOffset = 1; dueOffset = 3 } }; target = '/tasks/'; method = 'PUT' },
            @{ op = 'setStatus'; input = @{ side = 'wrike'; op = 'setStatus'; task = 'T001'; status = 'inProgress' }; target = '/tasks/'; method = 'PUT' },
            @{ op = 'createTask'; input = @{ side = 'wrike'; op = 'createTask'; folder = 'F01'; title = 'New Task'; ref = 'N01' }; target = '/tasks'; method = 'POST' },
            @{ op = 'deleteTask'; input = @{ side = 'wrike'; op = 'deleteTask'; task = 'T001' }; target = '/tasks/'; method = 'DELETE' },
            @{ op = 'moveTask'; input = @{ side = 'wrike'; op = 'moveTask'; task = 'T001'; toFolder = 'F02' }; target = '/tasks/'; method = 'PUT' },
            @{ op = 'addTaskParent'; input = @{ side = 'wrike'; op = 'addTaskParent'; task = 'T001'; folder = 'F02' }; target = '/tasks/'; method = 'PUT' },
            @{ op = 'renameFolder'; input = @{ side = 'wrike'; op = 'renameFolder'; folder = 'F01'; title = 'New F Title' }; target = '/folders/'; method = 'PUT' },
            @{ op = 'moveFolder'; input = @{ side = 'wrike'; op = 'moveFolder'; folder = 'F01'; toFolder = 'F02' }; target = '/folders/'; method = 'PUT' },
            @{ op = 'createFolder'; input = @{ side = 'wrike'; op = 'createFolder'; parent = 'F01'; title = 'New Subfolder'; ref = 'F03' }; target = '/folders/'; method = 'POST' },
            @{ op = 'deleteFolder'; input = @{ side = 'wrike'; op = 'deleteFolder'; folder = 'F01' }; target = '/folders/'; method = 'DELETE' },
            @{ op = 'addDependency'; input = @{ side = 'wrike'; op = 'addDependency'; pred = 'T001'; succ = 'T002'; type = 'FinishToStart' }; target = '/tasks/W_TASK_2/dependencies'; method = 'POST' },
            @{ op = 'deleteDependency'; input = @{ side = 'wrike'; op = 'deleteDependency'; pred = 'T001'; succ = 'T002' }; target = '/dependencies/DEP_101'; method = 'DELETE' },
            @{ op = 'changeDependencyType'; input = @{ side = 'wrike'; op = 'changeDependencyType'; pred = 'T001'; succ = 'T002'; type = 'StartToStart' }; target = '/dependencies/DEP_101'; method = 'PUT' },
            @{ op = 'makeSubtask'; input = @{ side = 'wrike'; op = 'makeSubtask'; task = 'T002'; parent = 'T001' }; target = '/tasks/W_TASK_2'; method = 'PUT' },
            @{ op = 'setEntrepreneur'; input = @{ side = 'wrike'; op = 'setEntrepreneur'; task = 'T001'; value = 'ENT_TEST' }; target = '/tasks/'; method = 'PUT'; isEnt = $true }
        )

        foreach ($case in $wrikeOps) {
            $script:MockWrikeCalls.Clear()
            $res = Invoke-CsKitOperation -Operation $case.input -Manifest $script:TestManifest -Config $script:TestConfig -P6ProjectObjectId 100

            $res.status | Should -Be 'ok' -Because "Op $($case.op) should succeed"
            $res.op | Should -Be $case.op

            # Check API calls
            $matchedCall = $script:MockWrikeCalls | Where-Object { $_.Path -like "*$($case.target)*" -and $_.Method -eq $case.method }
            $matchedCall | Should -Not -BeNullOrEmpty -Because "Op $($case.op) should call $($case.method) $($case.target)"

            # Assert that non-setEntrepreneur ops NEVER touch customFields
            $entCall = $script:MockWrikeCalls | Where-Object { $_.Body -and $_.Body.ContainsKey('customFields') }
            if ($case.isEnt) {
                $entCall | Should -Not -BeNullOrEmpty
            } else {
                $entCall | Should -BeNullOrEmpty -Because "Op $($case.op) should never touch customFields"
            }
        }
    }

    It 'dispatches every P6 operation to its own handler and does not reach setEntrepreneur unless intended' {
        $p6Ops = @(
            @{ op = 'renameActivity'; input = @{ side = 'p6'; op = 'renameActivity'; task = 'T001'; name = 'New Act' }; target = '/activity'; method = 'PUT' },
            @{ op = 'shiftActivityDates'; input = @{ side = 'p6'; op = 'shiftActivityDates'; task = 'T001'; days = 4 }; target = '/activity'; method = 'PUT' },
            @{ op = 'setActivityStatus'; input = @{ side = 'p6'; op = 'setActivityStatus'; task = 'T001'; status = 'Completed' }; target = '/activity'; method = 'PUT' },
            @{ op = 'setPercent'; input = @{ side = 'p6'; op = 'setPercent'; task = 'T001'; value = 75 }; target = '/activity'; method = 'PUT' },
            @{ op = 'setActivityType'; input = @{ side = 'p6'; op = 'setActivityType'; task = 'T001'; type = 'Finish Milestone' }; target = '/activity'; method = 'PUT' },
            @{ op = 'createActivity'; input = @{ side = 'p6'; op = 'createActivity'; folder = 'F01'; name = 'New P6 Act'; ref = 'A01' }; target = '/activity'; method = 'POST' },
            @{ op = 'deleteActivity'; input = @{ side = 'p6'; op = 'deleteActivity'; task = 'T001' }; target = '/activity?ObjectId='; method = 'DELETE' },
            @{ op = 'moveActivity'; input = @{ side = 'p6'; op = 'moveActivity'; task = 'T001'; toFolder = 'F02' }; target = '/activity'; method = 'PUT' },
            @{ op = 'renameWbs'; input = @{ side = 'p6'; op = 'renameWbs'; folder = 'F01'; name = 'New WBS Name' }; target = '/wbs'; method = 'PUT' },
            @{ op = 'moveWbs'; input = @{ side = 'p6'; op = 'moveWbs'; folder = 'F01'; toFolder = 'F02' }; target = '/wbs'; method = 'PUT' },
            @{ op = 'createWbs'; input = @{ side = 'p6'; op = 'createWbs'; parent = 'F01'; name = 'New Sub WBS'; ref = 'W02' }; target = '/wbs'; method = 'POST' },
            @{ op = 'setWbsCode'; input = @{ side = 'p6'; op = 'setWbsCode'; folder = 'F01'; code = 'W01-MOD' }; target = '/wbs'; method = 'PUT' },
            @{ op = 'deleteWbs'; input = @{ side = 'p6'; op = 'deleteWbs'; folder = 'F01' }; target = '/wbs?ObjectId='; method = 'DELETE' },
            @{ op = 'createRelationship'; input = @{ side = 'p6'; op = 'createRelationship'; pred = 'T001'; succ = 'T002'; type = 'FinishToStart'; lagHours = 0 }; target = '/relationship'; method = 'POST' },
            @{ op = 'deleteRelationship'; input = @{ side = 'p6'; op = 'deleteRelationship'; pred = 'T001'; succ = 'T002' }; target = '/relationship?ObjectId='; method = 'DELETE' },
            @{ op = 'setRelationshipLag'; input = @{ side = 'p6'; op = 'setRelationshipLag'; pred = 'T001'; succ = 'T002'; lagHours = 12 }; target = '/relationship'; method = 'PUT' },
            @{ op = 'setLag'; input = @{ side = 'p6'; op = 'setLag'; pred = 'T001'; succ = 'T002'; lagHours = 12 }; target = '/relationship'; method = 'PUT' },
            @{ op = 'changeRelationshipType'; input = @{ side = 'p6'; op = 'changeRelationshipType'; pred = 'T001'; succ = 'T002'; type = 'StartToStart' }; target = '/relationship'; method = 'PUT' },
            @{ op = 'setEntrepreneur'; input = @{ side = 'p6'; op = 'setEntrepreneur'; task = 'T001'; value = 'ENT_P6_VAL' }; target = '/udfValue'; method = 'PUT'; isEnt = $true }
        )

        foreach ($case in $p6Ops) {
            $script:MockP6Calls.Clear()
            $res = Invoke-CsKitOperation -Operation $case.input -Manifest $script:TestManifest -Config $script:TestConfig -P6ProjectObjectId 100

            $res.status | Should -Be 'ok' -Because "Op $($case.op) should succeed"
            $res.op | Should -Be $case.op

            $matchedCall = $script:MockP6Calls | Where-Object { $_.Path -like "*$($case.target)*" -and $_.Method -eq $case.method }
            $matchedCall | Should -Not -BeNullOrEmpty -Because "Op $($case.op) should call $($case.method) $($case.target)"

            # Assert that non-setEntrepreneur ops NEVER touch /udfValue
            $udfCall = $script:MockP6Calls | Where-Object { $_.Path -like '*/udfValue*' }
            if ($case.isEnt) {
                $udfCall | Should -Not -BeNullOrEmpty
            } else {
                $udfCall | Should -BeNullOrEmpty -Because "Op $($case.op) should never touch /udfValue"
            }
        }
    }
}

Describe 'New-CsKitChangePlan with pure mix specs' {
    BeforeAll {
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-mix-" + [System.Guid]::NewGuid().ToString())
        $env:CSKIT_HOME = $tempDir
        $ctx = Initialize-CsKitRunContext -Project 'MIX_PROJ' -WorkDir $tempDir -Config @{ ProfileName = 'fake' } -Direction 'wrike-to-p6'
        for ($i = 1; $i -le 10; $i++) {
            $ctx.Manifest.keys["T{0:D4}" -f $i] = @{ wrikeId = "W$i"; p6ObjectId = 100 + $i }
            $ctx.Manifest.keys["F{0:D2}" -f $i] = @{ wrikeId = "WF$i"; p6ObjectId = 200 + $i }
        }
        Save-CsKitManifest -Manifest $ctx.Manifest -Path $ctx.ManifestPath
    }

    AfterAll {
        if (Test-Path -LiteralPath $tempDir) {
            Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'produces only moveTask / moveActivity with --mix "move=100"' {
        $outFile = Join-Path $tempDir 'move-plan.json'
        New-CsKitChangePlan -Project 'MIX_PROJ' -Count 6 -Side 'both' -MixSpec 'move=100' -OutFile $outFile -WorkDir $tempDir

        $plan = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $plan.changes.Count | Should -Be 6
        foreach ($chg in $plan.changes) {
            $chg.opType | Should -Be 'move'
            foreach ($o in $chg.operations) {
                $o.op | Should -BeIn @('moveTask', 'moveActivity')
            }
        }
    }

    It 'produces only createTask / createActivity with --mix "create=100"' {
        $outFile = Join-Path $tempDir 'create-plan.json'
        New-CsKitChangePlan -Project 'MIX_PROJ' -Count 6 -Side 'both' -MixSpec 'create=100' -OutFile $outFile -WorkDir $tempDir

        $plan = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $plan.changes.Count | Should -Be 6
        foreach ($chg in $plan.changes) {
            $chg.opType | Should -Be 'create'
            foreach ($o in $chg.operations) {
                $o.op | Should -BeIn @('createTask', 'createActivity')
            }
        }
    }

    It 'produces only addDependency / createRelationship with --mix "dependency=100"' {
        $outFile = Join-Path $tempDir 'dep-plan.json'
        New-CsKitChangePlan -Project 'MIX_PROJ' -Count 6 -Side 'both' -MixSpec 'dependency=100' -OutFile $outFile -WorkDir $tempDir

        $plan = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $plan.changes.Count | Should -Be 6
        foreach ($chg in $plan.changes) {
            $chg.opType | Should -Be 'dependency'
            foreach ($o in $chg.operations) {
                $o.op | Should -BeIn @('addDependency', 'createRelationship')
            }
        }
    }
}

Describe 'setLag and setRelationshipLag parity' {
    BeforeEach {
        $script:MockP6Calls.Clear()
    }

    It 'produces the identical request for setLag and setRelationshipLag' {
        $opRelLag = @{ side = 'p6'; op = 'setRelationshipLag'; pred = 'T001'; succ = 'T002'; lagHours = 16 }
        Invoke-CsKitOperation -Operation $opRelLag -Manifest $script:TestManifest -Config $script:TestConfig -P6ProjectObjectId 100
        $req1 = $script:MockP6Calls | Where-Object { $_.Method -eq 'PUT' -and $_.Path -eq '/relationship' } | Select-Object -Last 1

        $script:MockP6Calls.Clear()
        $opLag = @{ side = 'p6'; op = 'setLag'; pred = 'T001'; succ = 'T002'; lagHours = 16 }
        Invoke-CsKitOperation -Operation $opLag -Manifest $script:TestManifest -Config $script:TestConfig -P6ProjectObjectId 100
        $req2 = $script:MockP6Calls | Where-Object { $_.Method -eq 'PUT' -and $_.Path -eq '/relationship' } | Select-Object -Last 1

        $req1.Method | Should -Be $req2.Method
        $req1.Path | Should -Be $req2.Path
        $req1.Body.ObjectId | Should -Be $req2.Body.ObjectId
        $req1.Body.Lag | Should -Be $req2.Body.Lag
        $req1.Body.Lag | Should -Be 16
    }
}

Describe 'Undo-CsKitEntry for every reversible operation type' {
    BeforeEach {
        $script:MockWrikeCalls.Clear()
        $script:MockP6Calls.Clear()
    }

    It 'reverses every reversible Wrike operation type' {
        $wrikeUndoCases = @(
            @{
                op = 'renameTask'
                entry = @{ side = 'wrike'; op = 'renameTask'; ids = @{ task = 'W_TASK_1' }; before = @{ title = 'Old Title' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.title -eq 'Old Title' }
            },
            @{
                op = 'shiftTaskDates'
                entry = @{ side = 'wrike'; op = 'shiftTaskDates'; ids = @{ task = 'W_TASK_1' }; before = @{ type = 'Planned'; start = '2026-11-01'; due = '2026-11-05' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.ContainsKey('dates') }
            },
            @{
                op = 'setTaskDates'
                entry = @{ side = 'wrike'; op = 'setTaskDates'; ids = @{ task = 'W_TASK_1' }; before = @{ type = 'Planned'; start = '2026-11-01'; due = '2026-11-05' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.ContainsKey('dates') }
            },
            @{
                op = 'setStatus'
                entry = @{ side = 'wrike'; op = 'setStatus'; ids = @{ task = 'W_TASK_1' }; before = @{ customStatus = 'ST_OLD_STATUS' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.customStatus -eq 'ST_OLD_STATUS' }
            },
            @{
                op = 'setEntrepreneur'
                entry = @{ side = 'wrike'; op = 'setEntrepreneur'; ids = @{ task = 'W_TASK_1' }; before = @{ value = 'OLD_ENT' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.ContainsKey('customFields') }
            },
            @{
                op = 'createTask'
                entry = @{ side = 'wrike'; op = 'createTask'; ids = @{ task = 'W_TASK_CREATED' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'DELETE' -and $call.Path -eq '/tasks/W_TASK_CREATED' }
            },
            @{
                op = 'createFolder'
                entry = @{ side = 'wrike'; op = 'createFolder'; ids = @{ folder = 'W_FOLDER_CREATED' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'DELETE' -and $call.Path -eq '/folders/W_FOLDER_CREATED' }
            },
            @{
                op = 'moveTask'
                entry = @{ side = 'wrike'; op = 'moveTask'; ids = @{ task = 'W_TASK_1' }; before = @{ parentIds = @('W_FOLDER_1') } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.ContainsKey('addParents') }
            },
            @{
                op = 'renameFolder'
                entry = @{ side = 'wrike'; op = 'renameFolder'; ids = @{ folder = 'W_FOLDER_1' }; before = @{ title = 'Old Folder Name' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/folders/W_FOLDER_1' -and $call.Body.title -eq 'Old Folder Name' }
            },
            @{
                op = 'moveFolder'
                entry = @{ side = 'wrike'; op = 'moveFolder'; ids = @{ folder = 'W_FOLDER_1' }; before = @{ parentIds = @('ROOT_FOLDER') } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/folders/W_FOLDER_1' -and $call.Body.ContainsKey('addParents') }
            },
            @{
                op = 'addDependency'
                entry = @{ side = 'wrike'; op = 'addDependency'; ids = @{ dependency = 'DEP_101' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'DELETE' -and $call.Path -eq '/dependencies/DEP_101' }
            },
            @{
                op = 'deleteDependency'
                entry = @{ side = 'wrike'; op = 'deleteDependency'; ids = @{ pred = 'W_TASK_1'; succ = 'W_TASK_2' }; before = @{ relationType = 'FinishToStart' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'POST' -and $call.Path -eq '/tasks/W_TASK_2/dependencies' -and $call.Body.relationType -eq 'FinishToStart' }
            },
            @{
                op = 'changeDependencyType'
                entry = @{ side = 'wrike'; op = 'changeDependencyType'; ids = @{ pred = 'W_TASK_1'; succ = 'W_TASK_2' }; before = @{ relationType = 'FinishToFinish' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -like '/dependencies/*' -and $call.Body.relationType -eq 'FinishToFinish' }
            },
            @{
                op = 'makeSubtask'
                entry = @{ side = 'wrike'; op = 'makeSubtask'; ids = @{ task = 'W_TASK_2'; parent = 'W_TASK_1' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_2' -and $call.Body.ContainsKey('removeSuperTasks') }
            },
            @{
                op = 'addTaskParent'
                entry = @{ side = 'wrike'; op = 'addTaskParent'; ids = @{ task = 'W_TASK_1'; folder = 'W_FOLDER_2' } }
                check = { $call = $script:MockWrikeCalls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/tasks/W_TASK_1' -and $call.Body.ContainsKey('removeParents') }
            }
        )

        foreach ($case in $wrikeUndoCases) {
            $script:MockWrikeCalls.Clear()
            { Undo-CsKitEntry -Entry $case.entry -Config $script:TestConfig } | Should -Not -Throw -Because "Undo for $($case.op) should not throw"
            $valid = & $case.check
            $valid | Should -BeTrue -Because "Undo for $($case.op) should produce expected API call"
        }
    }

    It 'reverses every reversible P6 operation type' {
        $p6UndoCases = @(
            @{
                op = 'renameActivity'
                entry = @{ side = 'p6'; op = 'renameActivity'; ids = @{ activity = 1001 }; before = @{ Name = 'Old Act Name' } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/activity' -and $call.Body.Name -eq 'Old Act Name' }
            },
            @{
                op = 'shiftActivityDates'
                entry = @{ side = 'p6'; op = 'shiftActivityDates'; ids = @{ activity = 1001 }; before = @{ PlannedStartDate = '2026-11-01T08:00:00'; PlannedFinishDate = '2026-11-05T17:00:00' } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/activity' -and $call.Body.PlannedStartDate -eq '2026-11-01T08:00:00' }
            },
            @{
                op = 'setActivityStatus'
                entry = @{ side = 'p6'; op = 'setActivityStatus'; ids = @{ activity = 1001 }; before = @{ Status = 'Not Started'; ActualStartDate = $null; ActualFinishDate = $null } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/activity' -and $call.Body.Status -eq 'Not Started' }
            },
            @{
                op = 'setPercent'
                entry = @{ side = 'p6'; op = 'setPercent'; ids = @{ activity = 1001 }; before = @{ PhysicalPercentComplete = 0.5 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/activity' -and $call.Body.PhysicalPercentComplete -eq 0.5 }
            },
            @{
                op = 'setActivityType'
                entry = @{ side = 'p6'; op = 'setActivityType'; ids = @{ activity = 1001 }; before = @{ Type = 'Task Dependent' } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/activity' -and $call.Body.Type -eq 'Task Dependent' }
            },
            @{
                op = 'createActivity'
                entry = @{ side = 'p6'; op = 'createActivity'; ids = @{ activity = 1001 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'DELETE' -and $call.Path -eq '/activity?ObjectId=1001' }
            },
            @{
                op = 'moveActivity'
                entry = @{ side = 'p6'; op = 'moveActivity'; ids = @{ activity = 1001 }; before = @{ WBSObjectId = 2001 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/activity' -and $call.Body.WBSObjectId -eq 2001 }
            },
            @{
                op = 'renameWbs'
                entry = @{ side = 'p6'; op = 'renameWbs'; ids = @{ wbs = 2001 }; before = @{ Name = 'Old WBS Name' } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/wbs' -and $call.Body.Name -eq 'Old WBS Name' }
            },
            @{
                op = 'moveWbs'
                entry = @{ side = 'p6'; op = 'moveWbs'; ids = @{ wbs = 2001 }; before = @{ ParentObjectId = 2000 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/wbs' -and $call.Body.ParentObjectId -eq 2000 }
            },
            @{
                op = 'createWbs'
                entry = @{ side = 'p6'; op = 'createWbs'; ids = @{ wbs = 2001 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'DELETE' -and $call.Path -eq '/wbs?ObjectId=2001' }
            },
            @{
                op = 'setWbsCode'
                entry = @{ side = 'p6'; op = 'setWbsCode'; ids = @{ wbs = 2001 }; before = @{ Code = 'W01' } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/wbs' -and $call.Body.Code -eq 'W01' }
            },
            @{
                op = 'createRelationship'
                entry = @{ side = 'p6'; op = 'createRelationship'; ids = @{ relationship = 5001 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'DELETE' -and $call.Path -eq '/relationship?ObjectId=5001' }
            },
            @{
                op = 'deleteRelationship'
                entry = @{ side = 'p6'; op = 'deleteRelationship'; ids = @{ pred = 1001; succ = 1002 }; before = @{ Type = 'FinishToStart'; Lag = 8 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'POST' -and $call.Path -eq '/relationship' -and $call.Body.Type -eq 'FinishToStart' -and $call.Body.Lag -eq 8 }
            },
            @{
                op = 'setRelationshipLag'
                entry = @{ side = 'p6'; op = 'setRelationshipLag'; ids = @{ relationship = 5001 }; before = @{ Lag = 0 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/relationship' -and $call.Body.Lag -eq 0 }
            },
            @{
                op = 'setLag'
                entry = @{ side = 'p6'; op = 'setLag'; ids = @{ relationship = 5001 }; before = @{ Lag = 4 } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/relationship' -and $call.Body.Lag -eq 4 }
            },
            @{
                op = 'changeRelationshipType'
                entry = @{ side = 'p6'; op = 'changeRelationshipType'; ids = @{ pred = 1001; succ = 1002 }; before = @{ Type = 'FinishToFinish' } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/relationship' -and $call.Body.Type -eq 'FinishToFinish' }
            },
            @{
                op = 'setEntrepreneur'
                entry = @{ side = 'p6'; op = 'setEntrepreneur'; ids = @{ activity = 1001 }; before = @{ Text = 'OLD_ENT_TEXT'; existed = $true } }
                check = { $call = $script:MockP6Calls | Select-Object -Last 1; $call.Method -eq 'PUT' -and $call.Path -eq '/udfValue' -and $call.Body.Text -eq 'OLD_ENT_TEXT' }
            }
        )

        foreach ($case in $p6UndoCases) {
            $script:MockP6Calls.Clear()
            { Undo-CsKitEntry -Entry $case.entry -Config $script:TestConfig } | Should -Not -Throw -Because "Undo for $($case.op) should not throw"
            $valid = & $case.check
            $valid | Should -BeTrue -Because "Undo for $($case.op) should produce expected API call"
        }
    }
}

Describe 'Regression tests: Read-only $PID automatic variable safety' {
    BeforeAll {
        $script:PidTestDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-pid-" + [System.Guid]::NewGuid().ToString())
        $env:CSKIT_HOME = $script:PidTestDir

        Mock -ModuleName CsKit -CommandName Connect-P6Client -MockWith { }
        Mock -ModuleName CsKit -CommandName Initialize-WrikeClient -MockWith { }
        Mock -ModuleName CsKit -CommandName Get-P6ProjectLinks -MockWith {
            param($ProjectObjectId)
            return [pscustomobject]@{
                WrikeToAct = @{ 'W_TASK_1' = 1001 }
                ActToWrike = @{ 1001 = 'W_TASK_1' }
                WrikeToWbs = @{ 'W_FOLDER_1' = 2001 }
                WbsToWrike = @{ 2001 = 'W_FOLDER_1' }
                ProjectLink = 'ROOT_FOLDER'
                Activities = 1
                Wbs = 1
            }
        }
        Mock -ModuleName CsKit -CommandName Resolve-WrikeRootFolder -MockWith { return 'ROOT_FOLDER' }
        Mock -ModuleName CsKit -CommandName Get-WrikeFolderInfo -MockWith {
            param($FolderId)
            return [pscustomobject]@{ Id = $FolderId; Title = 'PID_SEED_PROJ'; ChildFolderCount = 0; TaskCount = 0 }
        }
        Mock -ModuleName CsKit -CommandName Get-WrikeItemTypeId -MockWith { return 'ITEM_TYPE_01' }

        # Setup manifest for Inspect check
        $ctx = Initialize-CsKitRunContext -Project 'PID_CHECK_PROJ' -WorkDir $script:PidTestDir -Config @{ ProfileName = 'fake' } -Direction 'wrike-to-p6'
        $ctx.Manifest.p6ProjectObjectId = 100
        $ctx.Manifest.keys['T001'] = @{ wrikeId = 'W_TASK_1'; p6ObjectId = 1001 }
        $ctx.Manifest.keys['T002'] = @{ wrikeId = $null; p6ObjectId = 1002 }
        Save-CsKitManifest -Manifest $ctx.Manifest -Path $ctx.ManifestPath
    }

    AfterAll {
        if (Test-Path -LiteralPath $script:PidTestDir) {
            Remove-Item -LiteralPath $script:PidTestDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'executes Invoke-CsKitCheck (Inspect.ps1) without automatic variable $PID conflict' {
        $beforePid = $PID
        $res = Invoke-CsKitCheck -Project 'PID_CHECK_PROJ' -Config $script:TestConfig -WorkDir $script:PidTestDir
        $res.status | Should -Be 'ok'
        $res.linked | Should -Be 1
        $PID | Should -Be $beforePid
    }

    It 'executes createFolder (Scenario.ps1) without automatic variable $PID conflict' {
        $beforePid = $PID
        $op = @{ side = 'wrike'; op = 'createFolder'; parent = 'F01'; title = 'Subfolder Under F01'; ref = 'F03' }
        $res = Invoke-CsKitOperation -Operation $op -Manifest $script:TestManifest -Config $script:TestConfig -P6ProjectObjectId 100
        $res.status | Should -Be 'ok'
        $res.ids.folder | Should -Not -BeNullOrEmpty
        $PID | Should -Be $beforePid
    }

    It 'executes Invoke-CsKitSeed dependency creation (Seed.ps1) without automatic variable $PID conflict' {
        $beforePid = $PID
        $res = Invoke-CsKitSeed -Project 'PID_SEED_PROJ' -Direction 'wrike-to-p6' -Config $script:TestConfig -WorkDir $script:PidTestDir -NoPrompt
        $res.status | Should -Be 'ok'
        $res.counts.dependencies | Should -BeGreaterThan 0
        $PID | Should -Be $beforePid
    }
}

Describe 'Seed Wrike task dates' {
    BeforeAll {
        $script:OriginalCskitHome = $env:CSKIT_HOME
        $script:SeedDatesDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-dates-" + [System.Guid]::NewGuid().ToString())
        $env:CSKIT_HOME = $script:SeedDatesDir

        Mock -ModuleName CsKit -CommandName Connect-P6Client -MockWith { }
        Mock -ModuleName CsKit -CommandName Initialize-WrikeClient -MockWith { }
        Mock -ModuleName CsKit -CommandName Resolve-WrikeRootFolder -MockWith { return 'ROOT_FOLDER' }
        Mock -ModuleName CsKit -CommandName Get-WrikeFolderInfo -MockWith {
            param($FolderId)
            return [pscustomobject]@{ Id = $FolderId; Title = 'SEED_DATES_PROJ'; ChildFolderCount = 0; TaskCount = 0 }
        }
        Mock -ModuleName CsKit -CommandName Get-WrikeItemTypeId -MockWith { return 'ITEM_TYPE_01' }
    }

    AfterAll {
        $env:CSKIT_HOME = $script:OriginalCskitHome
        if (Test-Path -LiteralPath $script:SeedDatesDir) {
            Remove-Item -LiteralPath $script:SeedDatesDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'sends start and due for a start + durationDays task (T036)' {
        $script:MockWrikeCalls.Clear()
        $dataset = Get-Content -Raw -LiteralPath (Join-Path (Split-Path $PSScriptRoot -Parent) 'datasets\standard.json') | ConvertFrom-Json
        $t36 = $dataset.tasks | Where-Object { $_.key -eq 'T036' }

        $res = Invoke-CsKitSeed -Project 'SEED_DATES_PROJ' -Direction 'wrike-to-p6' -Config $script:TestConfig -WorkDir $script:SeedDatesDir -NoPrompt
        $res.status | Should -Be 'ok'

        $call = $script:MockWrikeCalls | Where-Object { $_.Path -like '/folders/*/tasks' -and $_.Body.title -eq $t36.title } | Select-Object -Last 1
        $dates = $call.Body.dates | ConvertFrom-Json
        $dates.start | Should -Not -BeNullOrEmpty
        $dates.due | Should -Not -BeNullOrEmpty
        ([datetime]$dates.due - [datetime]$dates.start).Days | Should -Be $t36.dates.durationDays
    }
}
