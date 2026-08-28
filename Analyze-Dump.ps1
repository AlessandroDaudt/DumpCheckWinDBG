[CmdletBinding()]
param(
    [Parameter(Mandatory=$true, Position=0)][ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })][string]$DumpPath,
    [string]$OutputDirectory,
    [string]$SymbolCache = 'C:\Dbg\Symbols',
    [string]$PrivateSymbols,
    [string]$CdbPath,
    [ValidateRange(1,120)][int]$TimeoutMinutes = 20,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'DumpCheck.Common.ps1')

$dump = (Resolve-Path -LiteralPath $DumpPath).Path
if ([IO.Path]::GetExtension($dump) -notmatch '(?i)^\.(dmp|mdmp|hdmp)$') { throw "Unsupported dump format: $dump" }
$cdb = Resolve-DumpCheckCdb -CdbPath $CdbPath
if (-not $OutputDirectory) { $OutputDirectory = Join-Path (Split-Path -Parent $dump) 'DumpCheck-Reports' }
New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
New-Item -Path $SymbolCache -ItemType Directory -Force | Out-Null

$base = [IO.Path]::GetFileNameWithoutExtension($dump) + '-' + (Get-FileHash -LiteralPath $dump -Algorithm SHA256).Hash.Substring(0,12)
$rawLog = Join-Path $OutputDirectory ($base + '.windbg.txt')
$jsonPath = Join-Path $OutputDirectory ($base + '.json')
$markdownPath = Join-Path $OutputDirectory ($base + '.md')
if (-not $Force -and (Test-Path -LiteralPath $jsonPath)) {
    Write-Host "A report already exists: $jsonPath (use -Force to regenerate it)." -ForegroundColor Yellow
    return Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
}

$symbolPath = "srv*$SymbolCache*https://msdl.microsoft.com/download/symbols"
if ($PrivateSymbols) { $symbolPath = "$PrivateSymbols;$symbolPath" }
$commands = @(
    '.lines -e',
    '!sym quiet',
    '.reload',
    'version',
    'vertarget',
    '.lastevent',
    '!analyze -v',
    '.ecxr',
    'r',
    'kv',
    '~* kv',
    '!peb',
    '!teb',
    '!gle',
    '!address -summary',
    '.loadby sos coreclr',
    '!threads',
    '!clrstack',
    '!pe',
    '.loadby sos clr',
    '!threads',
    '!clrstack',
    '!pe',
    'lm t n',
    '.bugcheck',
    '!blackboxbsd',
    '!blackboxntfs',
    '!blackboxpnp',
    'q'
) -join '; '

Write-Host "Analyzing $dump" -ForegroundColor Cyan
$stdout = Join-Path $OutputDirectory ($base + '.stdout.tmp')
$stderr = Join-Path $OutputDirectory ($base + '.stderr.tmp')
try {
    $argumentLine = '-z "{0}" -y "{1}" -logo "{2}" -c "{3}"' -f $dump,$symbolPath,$rawLog,$commands
    $process = Start-Process -FilePath $cdb -ArgumentList $argumentLine -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    if (-not $process.WaitForExit($TimeoutMinutes * 60000)) {
        $process.Kill()
        throw "Analysis exceeded $TimeoutMinutes minutes. The partial log was preserved at $rawLog."
    }
    $combined = @()
    if (Test-Path -LiteralPath $rawLog) { $combined += Get-Content -LiteralPath $rawLog -Raw }
    if (Test-Path -LiteralPath $stdout) { $combined += Get-Content -LiteralPath $stdout -Raw }
    if (Test-Path -LiteralPath $stderr) { $combined += Get-Content -LiteralPath $stderr -Raw }
    $text = $combined -join "`r`n"
    if ([string]::IsNullOrWhiteSpace($text)) { throw "CDB finished without producing output (exit code $($process.ExitCode))." }

    $result = ConvertFrom-DumpCheckOutput -Text $text -DumpPath $dump
    $result | Add-Member -NotePropertyName Debugger -NotePropertyValue $cdb
    $result | Add-Member -NotePropertyName DebuggerExitCode -NotePropertyValue $process.ExitCode
    $result | Add-Member -NotePropertyName DumpSHA256 -NotePropertyValue (Get-FileHash -LiteralPath $dump -Algorithm SHA256).Hash
    $result | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
    Write-DumpCheckMarkdown -Result $result -Path $markdownPath -RawLogPath $rawLog
    Write-Host "Report: $markdownPath" -ForegroundColor Green
    return $result
} finally {
    Remove-Item -LiteralPath $stdout,$stderr -Force -ErrorAction SilentlyContinue
}
