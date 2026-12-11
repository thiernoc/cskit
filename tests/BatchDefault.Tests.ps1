#Requires -Version 7.2
BeforeAll { Import-Module (Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1') -Force }
Describe 'Resolve-CsKitBatchSize' {
    It 'defaults to 100 with no config' { Resolve-CsKitBatchSize | Should -Be 100 }
    It 'uses the profile value when -Batch is not given' { Resolve-CsKitBatchSize -Config @{ limits = @{ wrikeBatchSize = 40 } } | Should -Be 40 }
    It 'keeps 0 from the profile (batch disabled)' { Resolve-CsKitBatchSize -Config @{ limits = @{ wrikeBatchSize = 0 } } | Should -Be 0 }
    It 'explicit -Batch overrides the profile' { Resolve-CsKitBatchSize -Batch 0 -Config @{ limits = @{ wrikeBatchSize = 100 } } | Should -Be 0 }
    It 'clamps to 100' { Resolve-CsKitBatchSize -Batch 500 | Should -Be 100 }
}