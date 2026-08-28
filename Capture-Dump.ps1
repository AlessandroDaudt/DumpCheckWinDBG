[CmdletBinding(DefaultParameterSetName='Pid')]
param(
    [Parameter(Mandatory=$true, ParameterSetName='Pid')][ValidateRange(1,2147483647)][int]$ProcessId,
    [Parameter(Mandatory=$true, ParameterSetName='Name')][ValidatePattern('^[^\\/:*?"<>|]+(?:\.exe)?$')][string]$ProcessName,
    [ValidateSet('Now','Crash','FirstChance','Hang','Cpu')][string]$Trigger = 'Crash',
    [ValidateRange(1,100)][int]$CpuThreshold = 80,
    [ValidateRange(1,3600)][int]$Seconds = 10,
    [ValidateRange(1,100)][int]$Count = 1,
    [string]$OutputDirectory = 'C:\Dbg\Dumps',
    [string]$ProcDumpPath,
    [switch]$Wait
)
$ErrorActionPreference = 'Stop'
if (-not $ProcDumpPath) {
    $cmd = Get-Command procdump64.exe,procdump.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) { $ProcDumpPath = $cmd.Source }
}
if (-not $ProcDumpPath) {
    $candidates = @('C:\Program Files\SysinternalsSuite\procdump64.exe','C:\Program Files\SysinternalsSuite\procdump.exe')
    $ProcDumpPath = $candidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
if (-not $ProcDumpPath -or -not (Test-Path -LiteralPath $ProcDumpPath)) { throw 'ProcDump was not found. Run .\Install-DumpCheck.ps1.' }
$signature = Get-AuthenticodeSignature -LiteralPath $ProcDumpPath
if ($signature.Status -ne 'Valid' -or -not $signature.SignerCertificate -or $signature.SignerCertificate.Subject -notmatch 'Microsoft') {
    throw "The Microsoft Authenticode signature for ProcDump could not be validated: $($signature.Status)."
}
New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
$target = if ($PSCmdlet.ParameterSetName -eq 'Pid') { [string]$ProcessId } else { $ProcessName }
$arguments = @('-accepteula','-ma')
switch ($Trigger) {
    'Crash'       { $arguments += '-e' }
    'FirstChance' { $arguments += '-e'; $arguments += 1 }
    'Hang'        { $arguments += '-h' }
    'Cpu'         { $arguments += @('-c',$CpuThreshold,'-s',$Seconds,'-n',$Count) }
}
if ($Wait -and $PSCmdlet.ParameterSetName -eq 'Name') { $arguments += '-w' }
$arguments += @($target,$OutputDirectory)
Write-Host "Starting Microsoft-signed ProcDump. Destination: $OutputDirectory" -ForegroundColor Cyan
& $ProcDumpPath @arguments
if ($LASTEXITCODE -ne 0) { throw "ProcDump exited with code $LASTEXITCODE." }
