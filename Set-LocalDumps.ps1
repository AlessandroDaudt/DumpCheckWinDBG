[CmdletBinding(SupportsShouldProcess=$true, ConfirmImpact='High')]
param(
    [Parameter(Mandatory=$true)][ValidatePattern('^(?:\*|[^\\/:*?"<>|]+\.exe)$')][string]$Executable,
    [ValidateSet('Mini','Full')][string]$DumpType = 'Full',
    [ValidateRange(1,100)][int]$DumpCount = 10,
    [string]$DumpFolder = 'C:\Dbg\Dumps',
    [switch]$Disable
)
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run this script as Administrator.' }
$base = 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps'
$key = if ($Executable -eq '*') { $base } else { Join-Path $base $Executable }
if ($Disable) {
    if (Test-Path -LiteralPath $key) {
        if ($PSCmdlet.ShouldProcess($key, 'Remover valores DumpFolder, DumpType e DumpCount')) {
            foreach ($name in @('DumpFolder','DumpType','DumpCount')) {
                Remove-ItemProperty -LiteralPath $key -Name $name -Force -ErrorAction SilentlyContinue
            }
        }
    }
    return
}
if ($Executable -eq '*') { Write-Warning 'Global capture was selected: any crashing application may generate large dumps.' }
if ($PSCmdlet.ShouldProcess($key, "Configurar WER LocalDumps para $Executable")) {
    New-Item -Path $key -Force | Out-Null
    New-Item -Path $DumpFolder -ItemType Directory -Force | Out-Null
    New-ItemProperty -Path $key -Name DumpFolder -PropertyType ExpandString -Value $DumpFolder -Force | Out-Null
    New-ItemProperty -Path $key -Name DumpType -PropertyType DWord -Value $(if ($DumpType -eq 'Full') { 2 } else { 1 }) -Force | Out-Null
    New-ItemProperty -Path $key -Name DumpCount -PropertyType DWord -Value $DumpCount -Force | Out-Null
    Write-Host "WER LocalDumps configured for $Executable in $DumpFolder" -ForegroundColor Green
}
