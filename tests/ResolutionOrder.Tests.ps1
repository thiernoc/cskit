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
