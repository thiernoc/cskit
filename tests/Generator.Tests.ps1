#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'Scale generator and acyclic dependencies' {
    It 'is completely deterministic given the same seed' {
        $ds1 = New-CsKitScaleDataset -Folders 8 -Depth 3 -Tasks 40 -Deps 20 -Seed 12345
        $ds2 = New-CsKitScaleDataset -Folders 8 -Depth 3 -Tasks 40 -Deps 20 -Seed 12345

        $json1 = $ds1 | ConvertTo-Json -Depth 10
        $json2 = $ds2 | ConvertTo-Json -Depth 10
        $json1 | Should -Be $json2
    }

    It 'creates a balanced folder tree with correct depth and spreads tasks' {
        $ds = New-CsKitScaleDataset -Folders 10 -Depth 3 -Tasks 50 -Deps 15 -Seed 99
        @($ds.folders).Count | Should -Be 10
        @($ds.tasks).Count | Should -Be 50

        # Verify that all tasks reference an existing folder
        $fKeys = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($f in $ds.folders) { [void]$fKeys.Add($f.key) }
        foreach ($t in $ds.tasks) {
            $fKeys.Contains($t.folder) | Should -BeTrue
        }
    }

    It 'adheres to mix proportions within +/-2%' {
        # Generate large dataset of 500 tasks to test proportions
        $ds = New-CsKitScaleDataset -Folders 10 -Depth 2 -Tasks 500 -Deps 100 -Seed 42 -MixSpec "milestones=5,inProgress=15,completed=10,weekendDates=4,longNames=2,specialChars=3,subtasks=4,multiParent=2"
        $tasks = @($ds.tasks)

        $milestones = ($tasks | Where-Object { $_.dates.type -eq 'Milestone' }).Count
        $inProgress = ($tasks | Where-Object { $_.status -eq 'inProgress' }).Count
        $completed = ($tasks | Where-Object { $_.status -eq 'completed' }).Count
        $weekends = ($tasks | Where-Object { $_.dates.workOnWeekends -eq $true }).Count
        $longNames = ($tasks | Where-Object { $_.title.Length -ge 100 }).Count
        $subtasks = ($tasks | Where-Object { $null -ne $_.superTask }).Count

        $milestonePct = ($milestones / 500.0) * 100
        $inProgPct = ($inProgress / 500.0) * 100
        $compPct = ($completed / 500.0) * 100
        $weekendPct = ($weekends / 500.0) * 100
        $longNamePct = ($longNames / 500.0) * 100
        $subtaskPct = ($subtasks / 500.0) * 100

        # Check within +/- 2%
        [math]::Abs($milestonePct - 5.0) | Should -BeLessOrEqual 2.0
        [math]::Abs($inProgPct - 15.0) | Should -BeLessOrEqual 2.0
        [math]::Abs($compPct - 10.0) | Should -BeLessOrEqual 2.0
        [math]::Abs($weekendPct - 4.0) | Should -BeLessOrEqual 2.0
        [math]::Abs($longNamePct - 2.0) | Should -BeLessOrEqual 2.0
        [math]::Abs($subtaskPct - 4.0) | Should -BeLessOrEqual 2.0
    }

    It 'ensures every task is placed in a leaf folder' {
        $ds = New-CsKitScaleDataset -Folders 15 -Depth 3 -Tasks 100 -Deps 30 -Seed 101
        $parentFolders = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($f in $ds.folders) {
            if ($f.parent) { [void]$parentFolders.Add($f.parent) }
        }
        foreach ($t in $ds.tasks) {
            $parentFolders.Contains($t.folder) | Should -BeFalse -Because "Task $($t.key) folder $($t.folder) is an internal node, not a leaf"
        }
    }

    It 'generates dependencies that are strictly acyclic' {
        $ds = New-CsKitScaleDataset -Folders 6 -Depth 2 -Tasks 30 -Deps 25 -Seed 77
        $deps = @($ds.dependencies)
        $deps.Count | Should -Be 25

        # Check for cycles using Kahn's topological sort
        $adj = @{}
        $inDegree = @{}
        foreach ($t in $ds.tasks) {
            $adj[$t.key] = [System.Collections.Generic.List[string]]::new()
            $inDegree[$t.key] = 0
        }
        foreach ($d in $deps) {
            $adj[$d.pred].Add($d.succ)
            $inDegree[$d.succ]++
        }

        $queue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($k in $inDegree.Keys) {
            if ($inDegree[$k] -eq 0) { $queue.Enqueue($k) }
        }

        $visited = 0
        while ($queue.Count -gt 0) {
            $u = $queue.Dequeue()
            $visited++
            foreach ($v in $adj[$u]) {
                $inDegree[$v]--
                if ($inDegree[$v] -eq 0) { $queue.Enqueue($v) }
            }
        }

        # If visited == total tasks, graph has NO CYCLES!
        $visited | Should -Be @($ds.tasks).Count
    }

    It 'keeps every dependency inside its cluster (default 50)' {
        $ds = New-CsKitScaleDataset -Folders 6 -Depth 2 -Tasks 300 -Deps 400 -Seed 7
        $idx = @{}
        $pos = 0
        foreach ($t in $ds.tasks) { $idx[$t.key] = $pos; $pos++ }
        @($ds.dependencies).Count | Should -Be 400
        foreach ($d in $ds.dependencies) {
            $p = $idx[$d.pred]
            $s = $idx[$d.succ]
            $p | Should -BeLessThan $s
            [math]::Floor($p / 50) | Should -Be ([math]::Floor($s / 50))
        }
    }

    It 'DepCluster 0 reproduces the legacy single chain' {
        $ds = New-CsKitScaleDataset -Folders 6 -Depth 2 -Tasks 300 -Deps 200 -Seed 7 -DepCluster 0
        $keys = @($ds.tasks | ForEach-Object key)
        for ($k = 0; $k -lt 200; $k++) {
            $ds.dependencies[$k].pred | Should -Be $keys[$k]
            $ds.dependencies[$k].succ | Should -Be $keys[$k + 1]
        }
    }
}
