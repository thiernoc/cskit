#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'Safety Gates and Confirmation Rules' {
    It 'flags target as protected when profile.protected is true' {
        $cfg = @{ protected = $true }
        $res = Test-IsProtectedTarget -Config $cfg -Project 'TEST'
        $res.IsProtected | Should -BeTrue
    }

    It 'flags target as protected when P6 API path has no environment segment' {
        # /tenant/p6ws/restapi -> no env segment
        $cfg = @{
            protected = $false
            p6 = @{ api = 'https://p6.example.com/tenant/p6ws/restapi' }
        }
        $res = Test-IsProtectedTarget -Config $cfg -Project 'TEST'
        $res.IsProtected | Should -BeTrue
    }

    It 'allows non-protected target with proper environment segment' {
        # /tenant/test/p6ws/restapi -> has env segment 'test'
        $cfg = @{
            protected = $false
            p6 = @{ api = 'https://p6.example.com/tenant/test/p6ws/restapi'; database = 'TestDB' }
            wrike = @{ api = 'https://mock.wrike.com/api/v4' }
        }
        $res = Test-IsProtectedTarget -Config $cfg -Project 'TEST'
        $res.IsProtected | Should -BeFalse
    }

    It 'refuses writes on protected target with --no-prompt (exit 2)' {
        $cfg = @{ protected = $true }
        { Assert-WriteAllowed -Config $cfg -Project 'TEST' -NoPrompt } | Should -Throw '*Refused by safety*'
        (Get-CsKitExitCode) | Should -Be 2
    }

    It 'refuses deletions if --allow-deletes is not set (exit 2)' {
        { Assert-DeleteAllowed -OperationDescription 'test delete' } | Should -Throw '*Refused by safety*'
        (Get-CsKitExitCode) | Should -Be 2
    }

    It 'requires confirmation for deletions with --no-prompt if --yes is not set (exit 3)' {
        { Assert-DeleteAllowed -OperationDescription 'test delete' -AllowDeletes -NoPrompt } | Should -Throw '*Confirmation required*'
        (Get-CsKitExitCode) | Should -Be 3
    }

    It 'allows deletion when both --allow-deletes and --yes are provided' {
        { Assert-DeleteAllowed -OperationDescription 'test delete' -AllowDeletes -Yes -NoPrompt } | Should -Not -Throw
    }
}
