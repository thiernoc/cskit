#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'Protect-Secret and redaction' {
    It 'redacts explicitly registered secrets' {
        Register-CsKitSecret 'super_secret_token_123'
        $text = "Request sent with token=super_secret_token_123 in body"
        $safe = Protect-Secret $text
        $safe | Should -Not -Match 'super_secret_token_123'
        $safe | Should -Match '\*\*\*REDACTED\*\*\*'
    }

    It 'redacts Bearer tokens automatically' {
        $msg = "Authorization: Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.payload.signature"
        $safe = Protect-Secret $msg
        $safe | Should -Be 'Authorization: Bearer ***REDACTED***'
    }

    It 'redacts Basic auth tokens automatically' {
        $msg = "Headers: @{ Authorization = 'Basic dXNlcm5hbWU6cGFzc3dvcmQ=' }"
        $safe = Protect-Secret $msg
        $safe | Should -Be "Headers: @{ Authorization = 'Basic ***REDACTED***' }"
    }

    It 'redacts authToken in queries and headers' {
        $msg = "Connecting with authToken: my_secret_token_abc"
        $safe = Protect-Secret $msg
        $safe | Should -Be 'Connecting with authToken: ***REDACTED***'
    }

    It 'redacts sensitive query string parameters in URLs' {
        $url = "https://example.com/api?token=secret12345&user=john"
        $safe = Protect-Secret $url
        $safe | Should -Not -Match 'secret12345'
        $safe | Should -Match 'token=\*\*\*REDACTED\*\*\*'
        $safe | Should -Match 'user=john'
    }
}
