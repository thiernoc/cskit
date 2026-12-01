#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
    $script:fixturePath = Join-Path $PSScriptRoot 'fixtures/fake-env'
    $script:flatFixturePath = Join-Path $PSScriptRoot 'fixtures/fake-env-flat'
}

Describe '.env and credential file parsing' {
    It 'tolerates spaces around =, quotes, and inline comments' {
        $lines = @(
            '# Header comment',
            'KEY1 = value1',
            'KEY2= "value2 with spaces"',
            "KEY3  =  'value3 with single quotes' # inline comment",
            'KEY4=value4 # another comment'
        )
        $result = ConvertFrom-CsKitEnvContent -Lines $lines
        $result['KEY1'] | Should -Be 'value1'
        $result['KEY2'] | Should -Be 'value2 with spaces'
        $result['KEY3'] | Should -Be 'value3 with single quotes'
        $result['KEY4'] | Should -Be 'value4'
    }

    It 'requires --section when multiple sections are present' {
        { Import-EnvFile -Path $script:fixturePath } | Should -Throw '*multiple sections*'
    }

    It 'extracts only the requested section when --section is specified' {
        $devEnv = Import-EnvFile -Path $script:fixturePath -Section 'Dev'
        $devEnv['WRIKE_TOKEN'] | Should -Be 'fake_wrike_token_123456'
        $devEnv['PRIMAVERA_BD'] | Should -Be 'MockDatabase'
        $devEnv.ContainsKey('PRIMAVERA_EPS_ID') | Should -BeTrue

        $stageEnv = Import-EnvFile -Path $script:fixturePath -Section 'Stage'
        $stageEnv['WRIKE_TOKEN'] | Should -Be 'fake_stage_token_789'
        $stageEnv['PRIMAVERA_BD'] | Should -Be 'MockStageDB'
        $stageEnv.ContainsKey('PRIMAVERA_EPS_ID') | Should -BeFalse
    }

    It 'throws when specified section is not found' {
        { Import-EnvFile -Path $script:fixturePath -Section 'NonExistent' } | Should -Throw '*not found*'
    }

    It 'parses flat env file without section delimiter when section is omitted' {
        $envMap = Import-EnvFile -Path $script:flatFixturePath
        $envMap['WRIKE_TOKEN'] | Should -Be 'fake_wrike_token_123456'
        $envMap['PRIMAVERA_BD'] | Should -Be 'MockDatabase'
        $envMap['PRIMAVERA_EPS_ID'] | Should -Be 'EPS_MOCK_01'
        $envMap.ContainsKey('PRIMAVERA_EPS_TO_SYNC') | Should -BeTrue
    }

    It 'parses flat env file without section delimiter even if section name is provided' {
        $envMap = Import-EnvFile -Path $script:flatFixturePath -Section 'Dev'
        $envMap['WRIKE_TOKEN'] | Should -Be 'fake_wrike_token_123456'
        $envMap['PRIMAVERA_BD'] | Should -Be 'MockDatabase'
        $envMap['PRIMAVERA_EPS_ID'] | Should -Be 'EPS_MOCK_01'
    }

    It 'parses single-section env file with section delimiter when section is omitted' {
        $lines = @(
            '# Single section fixture',
            '[Dev]',
            'WRIKE_API = https://mock.wrike.com/api/v4',
            'WRIKE_TOKEN = "fake_token_abc"'
        )
        $result = ConvertFrom-CsKitEnvContent -Lines $lines
        $result['WRIKE_API'] | Should -Be 'https://mock.wrike.com/api/v4'
        $result['WRIKE_TOKEN'] | Should -Be 'fake_token_abc'
    }
}
