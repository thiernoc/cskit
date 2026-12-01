#Requires -Version 7.2
BeforeAll {
    $modulePath = Join-Path (Split-Path $PSScriptRoot -Parent) 'CsKit.psd1'
    Import-Module $modulePath -Force
}

Describe 'API Operations with Mocks (no network)' {
    It 'ensures P6 DELETE sends ?ObjectId= in URL for single deletions' {
        Mock -ModuleName CsKit -CommandName Invoke-RestMethod -MockWith {
            param($Uri, $Method)
            $Uri | Should -Match '\?ObjectId=12345'
            $Method | Should -Be 'DELETE'
            return @{}
        }

        # Initialize mock P6 client
        $script:P6Api = 'https://mock.p6.com/test/p6ws/restapi'
        $script:P6Session = [Microsoft.PowerShell.Commands.WebRequestSession]::new()

        Invoke-P6Api DELETE "/activity?ObjectId=12345" $null
    }

    It 'follows Wrike nextPageToken until complete' {
        Mock -ModuleName CsKit -CommandName Invoke-RestMethod -MockWith {
            param($Uri)
            $script:MockCallCount++
            if ($Uri -notmatch 'nextPageToken') {
                return [PSCustomObject]@{
                    data = @(@{ id = 'TASK_1'; title = 'Task 1' }, @{ id = 'TASK_2'; title = 'Task 2' })
                    nextPageToken = 'TOKEN_PAGE_2'
                }
            } else {
                return [PSCustomObject]@{
                    data = @(@{ id = 'TASK_3'; title = 'Task 3' })
                    nextPageToken = $null
                }
            }
        }

        $script:MockCallCount = 0
        Initialize-WrikeClient -ApiBase 'https://mock.wrike.com/api/v4' -Token 'mock_wrike_token_123'
        $tasks = Get-WrikeTasksInFolder -FolderId 'MOCK_FOLDER_1'

        $tasks.Count | Should -Be 3
        $script:MockCallCount | Should -Be 2
    }

    It 'retries on HTTP 429 rate limiting with Retry-After backoff' {
        $script:HttpAttempts = 0
        Mock -ModuleName CsKit -CommandName Start-Sleep -MockWith { }
        Mock -ModuleName CsKit -CommandName Invoke-RestMethod -MockWith {
            $script:HttpAttempts++
            if ($script:HttpAttempts -eq 1) {
                $ex = [System.InvalidOperationException]::new("Too Many Requests")
                $respObj = [PSCustomObject]@{
                    StatusCode = 429
                    Headers = [PSCustomObject]@{
                        RetryAfter = [PSCustomObject]@{
                            Delta = [System.TimeSpan]::FromSeconds(1)
                        }
                    }
                }
                $ex | Add-Member -MemberType NoteProperty -Name 'Response' -Value $respObj -Force
                throw $ex
            }
            return [PSCustomObject]@{ data = @(@{ id = 'OK' }) }
        }

        $res = Invoke-CsKitRest -Method GET -Uri 'https://mock.wrike.com/api/v4/tasks' -MaxRetries 3
        $res.data[0].id | Should -Be 'OK'
        $script:HttpAttempts | Should -Be 2
    }
}
