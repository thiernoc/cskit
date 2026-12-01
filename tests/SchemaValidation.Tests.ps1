#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'Schema validation and pack loader' {
    It 'validates shipped datasets/standard.json' {
        $dsInfo = Find-CsKitDataset -DatasetId 'standard'
        $dsInfo.Source | Should -Be 'shipped'
        { Test-CsKitJson -Object $dsInfo.Data -Kind 'dataset' -FilePath $dsInfo.Path } | Should -Not -Throw
        @($dsInfo.Data.folders).Count | Should -BeGreaterThan 0
        @($dsInfo.Data.tasks).Count | Should -BeGreaterThan 0
    }

    It 'validates shipped scenarios/standard.json' {
        $scInfo = Find-CsKitScenarioPack -PackId 'standard'
        $scInfo.Source | Should -Be 'shipped'
        { Test-CsKitJson -Object $scInfo.Data -Kind 'scenario' -FilePath $scInfo.Path } | Should -Not -Throw
        @($scInfo.Data.scenarios).Count | Should -Be 55
    }

    It 'allows user dataset in CSKIT_HOME to override shipped dataset' {
        $tempHome = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-home-" + [System.Guid]::NewGuid().ToString())
        $env:CSKIT_HOME = $tempHome
        try {
            $userDsDir = Join-Path $tempHome 'datasets'
            New-Item -ItemType Directory -Path $userDsDir -Force | Out-Null
            $customDs = [ordered]@{
                meta = @{ name = 'custom'; version = '1.0.0'; baseDate = '2026-11-30' }
                folders = @(@{ key = 'F01'; parent = $null; title = 'Custom Root' })
                tasks = @(@{ key = 'T001'; folder = 'F01'; title = 'Custom Task' })
            }
            Set-Content -LiteralPath (Join-Path $userDsDir 'standard.json') -Value ($customDs | ConvertTo-Json -Depth 5) -Encoding UTF8

            $resolved = Find-CsKitDataset -DatasetId 'standard'
            $resolved.Source | Should -Be 'user'
            $resolved.Data.folders[0].title | Should -Be 'Custom Root'
        } finally {
            if (Test-Path -LiteralPath $tempHome) {
                Remove-Item -LiteralPath $tempHome -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
