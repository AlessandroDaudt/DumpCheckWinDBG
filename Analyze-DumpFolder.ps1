[CmdletBinding()]
param(
    [Parameter(Mandatory=$true, Position=0)][ValidateScript({ Test-Path -LiteralPath $_ -PathType Container })][string]$Path,
    [string]$OutputDirectory,
    [string]$SymbolCache = 'C:\Dbg\Symbols',
    [string]$PrivateSymbols,
    [string]$CdbPath,
    [switch]$Recurse,
    [switch]$Force
)
$ErrorActionPreference = 'Stop'
$root = (Resolve-Path -LiteralPath $Path).Path
if (-not $OutputDirectory) { $OutputDirectory = Join-Path $root 'DumpCheck-Reports' }
$items = @(Get-ChildItem -LiteralPath $root -File -Recurse:$Recurse | Where-Object { $_.Extension -match '(?i)^\.(dmp|mdmp|hdmp)$' })
if ($items.Count -eq 0) { throw "No dump files were found in $root." }
$results = foreach ($item in $items) {
    try {
        & (Join-Path $PSScriptRoot 'Analyze-Dump.ps1') -DumpPath $item.FullName -OutputDirectory $OutputDirectory -SymbolCache $SymbolCache -PrivateSymbols $PrivateSymbols -CdbPath $CdbPath -Force:$Force
    } catch {
        [pscustomobject]@{ DumpPath=$item.FullName; AnalysisStatus='Failed'; Suspect=$null; Confidence='None'; Error=$_.Exception.Message }
    }
}
New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
$results | Export-Csv -LiteralPath (Join-Path $OutputDirectory 'index.csv') -NoTypeInformation -Encoding UTF8
$results | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $OutputDirectory 'index.json') -Encoding UTF8
$results | Format-Table DumpPath,AnalysisStatus,DumpKind,Suspect,Confidence -AutoSize
