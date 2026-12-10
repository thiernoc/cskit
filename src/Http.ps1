# HTTP helper with retry, rate limiting, secret masking and backoff
#Requires -Version 7.2

function Invoke-CsKitRest {
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers,
        [Microsoft.PowerShell.Commands.WebRequestSession]$WebSession,
        $Body,
        [string]$ContentType,
        [int]$DelayMs = 0,
        [int]$MaxRetries = 5,
        [string]$Service = 'API'
    )
    $cleanUri = Protect-Secret $Uri
    Write-CsKitVerboseMessage "$Service $Method $cleanUri"

    for ($attempt = 1; $attempt -le $MaxRetries; $attempt++) {
        try {
            $params = @{
                Method = $Method
                Uri = $Uri
            }
            if ($Headers) { $params['Headers'] = $Headers }
            if ($WebSession) { $params['WebSession'] = $WebSession }
            if ($null -ne $Body) {
                $params['Body'] = $Body
                if ($ContentType) { $params['ContentType'] = $ContentType }
            }

            $callSw = [System.Diagnostics.Stopwatch]::StartNew()
            $response = Invoke-RestMethod @params
            if ($Method -ne 'GET' -and $DelayMs -gt 0) {
                $remainMs = $DelayMs - [int]$callSw.ElapsedMilliseconds
                if ($remainMs -gt 0) { Start-Sleep -Milliseconds $remainMs }
            }
            return $response
        } catch {
            $resp = $_.Exception.Response
            $code = if ($resp) { [int]$resp.StatusCode } else { 0 }
            $errMsg = Protect-Secret $_.Exception.Message
            if ($_.ErrorDetails -and $_.ErrorDetails.Message) {
                $errMsg += " : " + (Protect-Secret $_.ErrorDetails.Message)
            }

            # Check for 429 Rate Limit, 5xx Server Error or network timeout (code 0)
            if ($code -eq 429 -or $code -ge 500 -or $code -eq 0) {
                $waitSec = [math]::Min(60, [math]::Pow(2, $attempt))
                try {
                    if ($resp -and $resp.Headers -and $resp.Headers.RetryAfter -and $resp.Headers.RetryAfter.Delta) {
                        $waitSec = [math]::Ceiling($resp.Headers.RetryAfter.Delta.TotalSeconds)
                    }
                } catch {}
                Write-CsKitWarn "$Service HTTP $code on $Method $cleanUri - retry $attempt/$MaxRetries in $waitSec s ($errMsg)"
                Start-Sleep -Seconds $waitSec
                continue
            }

            # Client error or unrecoverable error
            $ex = [System.Exception]::new("$Service HTTP $code on $Method $cleanUri : $errMsg")
            $ex.Data['StatusCode'] = $code
            throw $ex
        }
    }
    throw "${Service}: too many retries on $Method $cleanUri"
}
