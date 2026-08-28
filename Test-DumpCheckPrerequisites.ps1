[CmdletBinding()]
param(
    [string]$Root = 'C:\Dbg',
    [switch]$AsJson
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DumpCheck.Common.ps1')

$checks = @(Get-DumpCheckPrerequisites -Root $Root)
if ($AsJson) {
    $checks | ConvertTo-Json -Depth 5
    return
}

$checks | Format-Table Name, Status, Scope, Details, Path -AutoSize
if (-not $AsJson -and @($checks | Where-Object Status -eq 'Fail').Count -gt 0) {
    exit 1
}
