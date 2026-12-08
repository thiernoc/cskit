#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $script:fixtureEnv = Join-Path $PSScriptRoot 'fixtures/fake-env'
}

Describe 'Configuration and credentials resolution order' {
    BeforeEach {
        # Clear any environment variables that might interfere
        [Environment]::SetEnvironmentVariable('WRIKE_API', $null)
        [Environment]::SetEnvironmentVariable('WRIKE_TOKEN', $null)
    }

    It 'resolves credentials from a flat env file without section delimiter' {
        $flatEnv = Join-Path $PSScriptRoot 'fixtures/fake-env-flat'
        $cfg = Resolve-CsKitConfig -CredentialsFile $flatEnv -NoPrompt
        $cfg.wrike.api | Should -Be 'https://mock.wrike.com/api/v4'
        $cfg.p6.database | Should -Be 'MockDatabase'
    }

    It 'prefers credentials file values over environment variables' {
        [Environment]::SetEnvironmentVariable('WRIKE_API', 'https://env.wrike.com')
        $cfg = Resolve-CsKitConfig -CredentialsFile $script:fixtureEnv -Section 'Dev' -NoPrompt
        $cfg.wrike.api | Should -Be 'https://mock.wrike.com/api/v4'
    }

    It 'falls back to environment variables when not in profile or credentials file' {
        [Environment]::SetEnvironmentVariable('WRIKE_API', 'https://fallback.wrike.com')
        $cfg = Resolve-CsKitConfig -NoPrompt
        $cfg.wrike.api | Should -Be 'https://fallback.wrike.com'
    }

    It 'maps WRIKE_TOKEN_DEV and PRIMAVERA_TOKEN_DEV as fallbacks' {
        $envMap = @{
            'WRIKE_TOKEN_DEV' = 'token_dev_123'
            'PRIMAVERA_TOKEN_DEV' = 'p6_dev_456'
        }
        $mapped = ConvertTo-CsKitProfileSettings -EnvMap $envMap
        $mapped.Secrets['wrike.token'] | Should -Be 'token_dev_123'
        $mapped.Secrets['p6.token'] | Should -Be 'p6_dev_456'
    }
}

Describe 'Profile lookup for --profile' {
    BeforeAll {
        $script:savedCskitHome = $env:CSKIT_HOME
        $env:CSKIT_HOME = Join-Path $TestDrive 'home'
        New-Item -ItemType Directory -Path (Join-Path $env:CSKIT_HOME 'profiles') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $env:CSKIT_HOME 'profiles/shadowed.json') -Value '{ "p6": { "database": "ShadowedDB" } }' -Encoding UTF8
    }

    AfterAll {
        $env:CSKIT_HOME = $script:savedCskitHome
    }

    It 'throws when the named profile does not exist' {
        { Resolve-CsKitConfig -ProfileName 'no-such-profile' -NoPrompt } | Should -Throw
    }

    It 'loads the profile when a directory with the same name exists in the current location' {
        $cwd = Join-Path $TestDrive 'cwd'
        New-Item -ItemType Directory -Path (Join-Path $cwd 'shadowed') -Force | Out-Null
        Push-Location -LiteralPath $cwd
        try {
            $cfg = Resolve-CsKitConfig -ProfileName 'shadowed' -NoPrompt
        } finally {
            Pop-Location
        }
        $cfg.p6.database | Should -Be 'ShadowedDB'
    }
}
