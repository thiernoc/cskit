#Requires -Version 7.2
BeforeAll {
    $script:cskitRoot = Split-Path $PSScriptRoot -Parent
    $script:manifestPath = Join-Path $script:cskitRoot 'CsKit.psd1'
}

Describe 'Static Code Quality and Linting' {
    It 'ensures no file under cskit/ has a PowerShell parser syntax error' {
        $files = Get-ChildItem -Path $script:cskitRoot -Recurse -Include *.ps1, *.psm1, *.psd1
        $errors = [System.Collections.Generic.List[string]]::new()
        foreach ($f in $files) {
            $tokens = $null
            $parseErrors = $null
            [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$parseErrors) | Out-Null
            if ($parseErrors -and $parseErrors.Count -gt 0) {
                foreach ($pe in $parseErrors) {
                    $rel = $f.FullName.Substring($script:cskitRoot.Length + 1).Replace('\', '/')
                    $errors.Add("$rel : Line $($pe.Extent.StartLineNumber) Col $($pe.Extent.StartColumnNumber) : $($pe.Message)")
                }
            }
        }
        $errors.Count | Should -Be 0 -Because "Found syntax errors:`n$($errors -join "`n")"
    }

    It 'ensures Invoke-ScriptAnalyzer reports 0 errors or parse errors' {
        $saErrors = @(Invoke-ScriptAnalyzer -Path $script:cskitRoot -Recurse -Severity Error,ParseError)
        $errorMsgs = $saErrors | ForEach-Object { "$($_.ScriptName):$($_.Line) [$($_.RuleName)] $($_.Message)" }
        $saErrors.Count | Should -Be 0 -Because "ScriptAnalyzer reported Errors:`n$($errorMsgs -join "`n")"
    }

    It 'imports CsKit.psd1 with -Force and verifies every exported command exists' {
        Remove-Module CsKit -ErrorAction SilentlyContinue
        $mod = Import-Module -Name $script:manifestPath -Force -PassThru
        $mod | Should -Not -BeNullOrEmpty

        $manifestData = Import-PowerShellDataFile -Path $script:manifestPath
        $expectedExports = @($manifestData.FunctionsToExport)
        $expectedExports.Count | Should -BeGreaterThan 0

        foreach ($cmd in $expectedExports) {
            $found = Get-Command -Name $cmd -Module CsKit -ErrorAction SilentlyContinue
            $found | Should -Not -BeNullOrEmpty -Because "Exported command '$cmd' defined in CsKit.psd1 must exist in the module"
        }
    }
}
