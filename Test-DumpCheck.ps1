[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
$scripts=Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File
foreach($script in $scripts){
    $tokens=$null;$errors=$null
    [void][Management.Automation.Language.Parser]::ParseFile($script.FullName,[ref]$tokens,[ref]$errors)
    if($errors.Count){throw "Syntax error in $($script.Name): $($errors[0].Message)"}
}
. (Join-Path $PSScriptRoot 'DumpCheck.Common.ps1')
$sample=@'
PROCESS_NAME: sample.exe
EXCEPTION_CODE: (NTSTATUS) 0xc0000005
FAILURE_BUCKET_ID: AV_sample!Failure
IMAGE_NAME: sample.exe
MODULE_NAME: sample
SYMBOL_NAME: sample!Failure+0x10
Probably caused by : sample.exe ( sample!Failure+0x10 )
'@
$result=ConvertFrom-DumpCheckOutput -Text $sample -DumpPath 'C:\Dumps\sample.dmp'
if($result.DumpKind -ne 'UserMode'){throw 'Dump classification failed.'}
if($result.Suspect -notmatch 'sample'){throw 'Suspect extraction failed.'}
if($result.Confidence -eq 'Low'){throw 'Confidence calculation failed.'}
$temporary=[IO.Path]::GetTempFileName()
try{
    Write-DumpCheckMarkdown -Result $result -Path $temporary -RawLogPath 'exemplo.windbg.txt'
    $report=Get-Content -LiteralPath $temporary -Raw
    if($report -notmatch 'sample.exe'){throw 'Report generation failed.'}
}finally{Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue}
try {
    $cdb=Resolve-DumpCheckCdb
    Write-Host "Tests completed. CDB: $cdb" -ForegroundColor Green
} catch {
    Write-Warning "Parser and report tests completed. External CDB check was skipped: $($_.Exception.Message)"
}
