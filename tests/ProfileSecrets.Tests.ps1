#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $testDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cskit-test-" + [System.Guid]::NewGuid().ToString())
    $env:CSKIT_HOME = $testDir
}

AfterAll {
    if (Test-Path -LiteralPath $testDir) {
        Remove-Item -LiteralPath $testDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Describe 'Profile management and DPAPI secrets' {
    It 'saves and reads non-secret profile JSON' {
        $pData = [ordered]@{
            name = 'unit-test'
            wrike = @{ api = 'https://mock.wrike.com/api/v4' }
            p6 = @{ api = 'https://mock.p6.com'; database = 'MockDB' }
            protected = $false
        }
        Save-CsKitProfile -Name 'unit-test' -ProfileData $pData
        $read = Get-CsKitProfile -Name 'unit-test'
        $read.name | Should -Be 'unit-test'
        $read.wrike.api | Should -Be 'https://mock.wrike.com/api/v4'
    }

    It 'lists saved profiles' {
        $list = Get-CsKitProfileList
        $names = @($list | ForEach-Object Name)
        $names | Should -Contain 'unit-test'
    }

    It 'copies profile' {
        Copy-CsKitProfile -Source 'unit-test' -Destination 'unit-test-copy'
        $copied = Get-CsKitProfile -Name 'unit-test-copy'
        $copied.p6.database | Should -Be 'MockDB'
    }

    It 'removes profile' {
        Remove-CsKitProfile -Name 'unit-test-copy'
        { Get-CsKitProfile -Name 'unit-test-copy' } | Should -Throw
    }

    if ([System.Runtime.InteropServices.RuntimeInformation]::IsOSPlatform([System.Runtime.InteropServices.OSPlatform]::Windows)) {
        It 'saves and loads DPAPI secrets round-trip on Windows' {
            $secrets = @{
                'wrike.token' = 'sec_wrike_token_12345'
                'p6.token'    = 'sec_p6_token_67890'
            }
            Save-CsKitSecret -ProfileName 'unit-test' -Secrets $secrets
            $loaded = Get-CsKitSecret -ProfileName 'unit-test'
            $loaded['wrike.token'] | Should -Be 'sec_wrike_token_12345'
            $loaded['p6.token'] | Should -Be 'sec_p6_token_67890'
        }
    } else {
        It 'refuses to store secrets via DPAPI on non-Windows' {
            { Save-CsKitSecret -ProfileName 'unit-test' -Secrets @{ 'token' = '123' } } | Should -Throw '*Windows only*'
        }
    }
}
