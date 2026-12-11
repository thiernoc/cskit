# Module manifest for CsKit
@{
    RootModule = 'CsKit.psm1'
    ModuleVersion = '0.1.0'
    CompatiblePSEditions = @('Core')
    PowerShellVersion = '7.2'
    GUID = 'c5a4d3b2-e1f0-4987-a654-3210fedcba98'
    Author = 'CalendarSync Engineering'
    CompanyName = 'Internal'
    Copyright = '(c) 2026. All rights reserved.'
    Description = 'Standalone CLI to seed, change, inspect and clean Wrike <-> Primavera P6 test projects for CalendarSync.'
    FunctionsToExport = @(
        'Add-CsKitPerfLog',
        'Add-CsKitResultRow',
        'Assert-DeleteAllowed',
        'Assert-WriteAllowed',
        'Connect-P6Client',
        'ConvertTo-CsKitBatchOperation',
        'ConvertFrom-CsKitEnvContent',
        'ConvertFrom-CsKitMixSpec',
        'ConvertTo-CsKitProfileSettings',
        'ConvertTo-P6Date',
        'ConvertTo-P6RelationType',
        'ConvertTo-WrikeRelationType',
        'Copy-CsKitProfile',
        'Export-CsKitDatasetFile',
        'Export-CsKitProfile',
        'Find-CsKitDataset',
        'Find-CsKitScenarioPack',
        'Find-P6Project',
        'Find-P6ProjectByWrikeRoot',
        'Find-WrikeDependency',
        'Get-CsKitDependencyGroups',
        'Get-CsKitUnionRoot',
        'Format-CsKitJson',
        'Get-CsKitExitCode',
        'Get-CsKitHome',
        'Get-CsKitProfile',
        'Get-CsKitProfileList',
        'Get-CsKitProfilePath',
        'Get-CsKitProtectedRules',
        'Get-CsKitScenarioCatalog',
        'Get-CsKitSecret',
        'Get-LatestManifest',
        'Get-NewObjectId',
        'Get-P6Entities',
        'Get-P6ProjectByObjectId',
        'Get-P6ProjectLinks',
        'Get-WrikeFolderInfo',
        'Get-WrikeItemTypeId',
        'Get-WrikeTasksInFolder',
        'Import-CsKitProfile',
        'Import-EnvFile',
        'Initialize-CsKitRunContext',
        'Initialize-WrikeClient',
        'Invoke-CsKit',
        'Invoke-CsKitCheck',
        'Invoke-CsKitCleanup',
        'Invoke-CsKitDoctor',
        'Invoke-CsKitInventory',
        'Invoke-CsKitOperation',
        'Invoke-CsKitReport',
        'Invoke-CsKitRest',
        'Invoke-CsKitScenario',
        'Invoke-CsKitSeed',
        'Invoke-CsKitUndo',
        'Invoke-CsKitVerifyChanges',
        'Invoke-CsKitWrikeJob',
        'Invoke-CsKitWrikeBatchCreate',
        'Invoke-CsKitWrikeCreate',
        'Invoke-CsKitWrikeParallel',
        'Invoke-P6Api',
        'Invoke-WrikeApi',
        'J',
        'New-CsKitChangePlan',
        'New-CsKitScaleDataset',
        'New-CsKitRateGate',
        'New-WrikeTaskItem',
        'Protect-Secret',
        'QP6',
        'Register-CsKitSecret',
        'Remove-CsKitProfile',
        'Remove-P6Batch',
        'Resolve-CsKitConfig',
        'Resolve-CsKitP6ProjectOid',
        'Resolve-CsKitProjectName',
        'Resolve-WrikeRootFolder',
        'Save-CsKitManifest',
        'Save-CsKitProfile',
        'Save-CsKitSecret',
        'Set-CsKitExitCode',
        'Set-CsKitOutputMode',
        'Set-WrikeTaskFields',
        'Submit-WrikeBatch',
        'Test-CsKitJson',
        'Test-IsProtectedTarget',
        'Test-IsWindows',
        'Undo-CsKitEntry',
        'Wait-CsKitRateSlot',
        'Wait-WrikeAsyncJob',
        'Write-CsKitErr',
        'Write-CsKitInfo',
        'Write-CsKitLog',
        'Write-CsKitVerboseMessage',
        'Write-CsKitWarn'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @('cskit')
    PrivateData = @{
        PSData = @{
            Tags = @('Wrike', 'Primavera', 'P6', 'CalendarSync', 'Testing', 'Seed', 'CLI')
        }
    }
}
