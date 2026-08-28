[CmdletBinding()]
param(
    [string]$Root = 'C:\Dbg',
    [switch]$SkipCommunityExtensions,
    [switch]$SkipDotNetTools,
    [switch]$SkipSdk,
    [switch]$EnableGlobalLocalDumps
)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Step([string]$Text) { Write-Host "`n== $Text ==" -ForegroundColor Cyan }
function Test-Admin {
    $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
    $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}
function Assert-MicrosoftSignature([string]$Path) {
    $sig = Get-AuthenticodeSignature -LiteralPath $Path
    if ($sig.Status -ne 'Valid' -or -not $sig.SignerCertificate -or $sig.SignerCertificate.Subject -notmatch 'Microsoft') {
        throw "Invalid Microsoft signature for $Path. Status: $($sig.Status); signer: $($sig.SignerCertificate.Subject)"
    }
}
function Install-Winget([string]$Id, [switch]$Required) {
    Write-Host "winget: $Id"
    & $script:Winget install --id $Id --exact --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0) {
        & $script:Winget list --id $Id --exact --accept-source-agreements --disable-interactivity 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0 -and $Required) { throw "Failed to install required package $Id." }
        if ($LASTEXITCODE -ne 0) { Write-Warning "Could not install $Id." }
    }
}
function Get-GitHubRelease([string]$Repository) {
    Invoke-RestMethod -Uri "https://api.github.com/repos/$Repository/releases/latest" -Headers @{'User-Agent'='DumpCheck';Accept='application/vnd.github+json'} -UseBasicParsing
}
function Save-WebFile([string]$Uri,[string]$Path) {
    if ($Uri -notmatch '^https://') { throw "Non-HTTPS download rejected: $Uri" }
    Invoke-WebRequest -Uri $Uri -OutFile $Path -UseBasicParsing -Headers @{'User-Agent'='DumpCheck'}
    if (-not (Test-Path -LiteralPath $Path) -or (Get-Item -LiteralPath $Path).Length -eq 0) { throw "Downloaded file is empty: $Uri" }
    Unblock-File -LiteralPath $Path -ErrorAction SilentlyContinue
}
function Get-PeMachine([string]$Path) {
    $stream=$null; $reader=$null
    try {
        $stream=[IO.File]::OpenRead($Path); $reader=New-Object IO.BinaryReader($stream)
        if ($reader.ReadUInt16() -ne 0x5A4D) { return 'unknown' }
        $stream.Position=0x3C; $offset=$reader.ReadInt32(); $stream.Position=$offset
        if ($reader.ReadUInt32() -ne 0x00004550) { return 'unknown' }
        switch ($reader.ReadUInt16()) { 0x014c {'x86'}; 0x8664 {'x64'}; 0xaa64 {'arm64'}; default {'unknown'} }
    } finally { if($reader){$reader.Close()}; if($stream){$stream.Close()} }
}
function Copy-ExtensionDlls([string]$SearchRoot,[string]$Name,[string]$Pattern,[string]$Source,[string]$Version) {
    $dlls = @(Get-ChildItem -LiteralPath $SearchRoot -Recurse -File -Filter '*.dll' | Where-Object { $_.Name -match $Pattern })
    if ($dlls.Count -eq 0) { throw "No DLL for $Name was found." }
    foreach ($dll in $dlls) {
        $arch=Get-PeMachine $dll.FullName; if ($arch -eq 'unknown') { continue }
        $dest=Join-Path $script:Paths.Extensions "$arch\$Name"; New-Item -Path $dest -ItemType Directory -Force | Out-Null
        Get-ChildItem -LiteralPath $dll.DirectoryName -File | Copy-Item -Destination $dest -Force
        $sig=Get-AuthenticodeSignature -LiteralPath $dll.FullName
        $script:Inventory += [pscustomobject]@{Name=$Name;Version=$Version;Architecture=$arch;Source=$Source;File=(Join-Path $dest $dll.Name);SHA256=(Get-FileHash $dll.FullName -Algorithm SHA256).Hash;Signature=$sig.Status;Signer=$(if($sig.SignerCertificate){$sig.SignerCertificate.Subject}else{''})}
    }
}
function Install-GitHubExtension([string]$Repository,[string]$Name,[string]$Pattern) {
    $release=Get-GitHubRelease $Repository
    $work=Join-Path $script:Paths.Downloads ($Name+'-'+$release.tag_name); New-Item $work -ItemType Directory -Force | Out-Null
    $assets=@($release.assets | Where-Object { $_.name -match '(?i)\.(zip|7z|dll)$' })
    if ($assets.Count -eq 0) { throw "Release $($release.tag_name) from $Repository does not contain a ZIP, 7Z, or DLL asset." }
    foreach($asset in $assets) {
        $file=Join-Path $work $asset.name; Save-WebFile $asset.browser_download_url $file
        if($file -match '(?i)\.zip$') { $dest=Join-Path $work ([IO.Path]::GetFileNameWithoutExtension($file)); Expand-Archive -LiteralPath $file -DestinationPath $dest -Force }
        if($file -match '(?i)\.7z$') { $dest=Join-Path $work ([IO.Path]::GetFileNameWithoutExtension($file)); & $script:SevenZip x -y "-o$dest" $file | Out-Null; if($LASTEXITCODE -ne 0){throw "Failed to extract $file"} }
    }
    Copy-ExtensionDlls $work $Name $Pattern "https://github.com/$Repository/releases/tag/$($release.tag_name)" $release.tag_name
}

if (-not (Test-Admin)) { throw 'Run Install-DumpCheck.ps1 in an elevated PowerShell session.' }
$script:Winget=(Get-Command winget.exe -ErrorAction SilentlyContinue).Source
if (-not $script:Winget) { throw 'winget was not found. Install or update Microsoft App Installer from the Microsoft Store.' }
$script:Paths=@{Downloads=(Join-Path $Root 'Downloads');Symbols=(Join-Path $Root 'Symbols');PrivateSymbols=(Join-Path $Root 'Symbols\Private');Dumps=(Join-Path $Root 'Dumps');Reports=(Join-Path $Root 'Reports');Extensions=(Join-Path $Root 'Extensions');Logs=(Join-Path $Root 'Logs');Bin=(Join-Path $Root 'Bin')}
$script:Paths.Values | ForEach-Object { New-Item -Path $_ -ItemType Directory -Force | Out-Null }
$script:Inventory=@()
$transcript=Join-Path $script:Paths.Logs ("install-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date)); Start-Transcript -LiteralPath $transcript -Force | Out-Null
try {
    Write-Step 'Pacotes oficiais'
    Install-Winget 'Microsoft.WinDbg' -Required
    Install-Winget 'Microsoft.Sysinternals.Suite' -Required
    Install-Winget '7zip.7zip' -Required
    Install-Winget 'Microsoft.VCRedist.2015+.x64'
    Install-Winget 'Microsoft.VCRedist.2015+.x86'
    Install-Winget 'Microsoft.DebugDiag'
    Install-Winget 'Microsoft.PerfView'
    Install-Winget 'lucasg.Dependencies'

    if (-not $SkipSdk) {
        Write-Step 'Debugging Tools for Windows (Windows SDK)'
        $sdk=Join-Path $script:Paths.Downloads 'winsdksetup.exe'
        Save-WebFile 'https://go.microsoft.com/fwlink/?linkid=2370315' $sdk
        Assert-MicrosoftSignature $sdk
        $sdkLog=Join-Path $script:Paths.Logs 'windows-sdk.log'
        $p=Start-Process $sdk -ArgumentList "/features OptionId.WindowsDesktopDebuggers OptionId.AvrfExternal OptionId.WindowsPerformanceToolkit /quiet /norestart /ceip off /log `"$sdkLog`"" -Wait -PassThru
        if($p.ExitCode -notin @(0,3010)){throw "Windows SDK returned $($p.ExitCode). Review $sdkLog"}
    }

    if (-not $SkipDotNetTools) {
        Write-Step 'Ferramentas oficiais .NET'
        $dotnet=(Get-Command dotnet.exe -ErrorAction SilentlyContinue).Source
        if(-not $dotnet){ foreach($id in @('Microsoft.DotNet.SDK.10','Microsoft.DotNet.SDK.9','Microsoft.DotNet.SDK.8')){ & $script:Winget show --id $id --exact --accept-source-agreements --disable-interactivity 2>$null|Out-Null; if($LASTEXITCODE -eq 0){Install-Winget $id;break} }; $dotnet='C:\Program Files\dotnet\dotnet.exe' }
        if(Test-Path -LiteralPath $dotnet){
            foreach($tool in @('dotnet-sos','dotnet-dump','dotnet-gcdump','dotnet-trace','dotnet-counters','dotnet-stack')){
                $nugetConfig=Join-Path $PSScriptRoot 'NuGet.DumpCheck.config'
                & $dotnet tool update --global $tool --configfile $nugetConfig
                if($LASTEXITCODE -ne 0){ & $dotnet tool install --global $tool --configfile $nugetConfig }
                if($LASTEXITCODE -ne 0){Write-Warning "Failed to install $tool"}
            }
        } else { Write-Warning '.NET SDK was not found; .NET tools were not installed.' }
    }

    Write-Step 'Official MEX extension'
    $mex=Join-Path $script:Paths.Downloads 'mex.exe'; Save-WebFile 'https://aka.ms/mex' $mex; Assert-MicrosoftSignature $mex
    $script:SevenZip=@('C:\Program Files\7-Zip\7z.exe','C:\Program Files (x86)\7-Zip\7z.exe')|Where-Object{Test-Path $_}|Select-Object -First 1
    if(-not $script:SevenZip){throw '7z.exe was not found to extract MEX without executing the package.'}
    $mexWork=Join-Path $script:Paths.Downloads 'MEX-extracted'; New-Item $mexWork -ItemType Directory -Force|Out-Null
    & $script:SevenZip x -y "-o$mexWork" $mex | Out-Null; if($LASTEXITCODE -ne 0){throw 'Failed to extract MEX.'}
    $expanded=@{}
    for($pass=1;$pass -le 4;$pass++){
        $archives=@(Get-ChildItem $mexWork -Recurse -File | Where-Object{$_.Extension -match '(?i)^\.(zip|7z|cab)$' -and -not $expanded.ContainsKey($_.FullName)})
        if($archives.Count -eq 0){break}
        foreach($archive in $archives){$expanded[$archive.FullName]=$true; $d=Join-Path $archive.DirectoryName ($archive.BaseName+'-expanded'); & $script:SevenZip x -y "-o$d" $archive.FullName|Out-Null; if($LASTEXITCODE -ne 0){throw "Failed to extract $($archive.FullName)"}}
    }
    Copy-ExtensionDlls $mexWork 'MEX' '(?i)^mex\.dll$' 'https://aka.ms/mex' 'latest-signed'

    if (-not $SkipCommunityExtensions) {
        Write-Step 'Audited community extensions'
        try { Install-GitHubExtension 'rodneyviana/netext' 'NetExt' '(?i)^netext.*\.dll$' } catch { Write-Warning $_.Exception.Message }
        try { Install-GitHubExtension 'MagnetForensics/SwishDbgExt' 'SwishDbgExt' '(?i)^SwishDbgExt.*\.dll$' } catch { Write-Warning $_.Exception.Message }
    }

    Write-Step 'Configuration and scripts'
    $symbolPath="$($script:Paths.PrivateSymbols);srv*$($script:Paths.Symbols)*https://msdl.microsoft.com/download/symbols"
    [Environment]::SetEnvironmentVariable('_NT_SYMBOL_PATH',$symbolPath,'Machine'); $env:_NT_SYMBOL_PATH=$symbolPath
    $extensionPath=(@('x64','x86','arm64') | ForEach-Object { Join-Path $script:Paths.Extensions $_ }) -join ';'
    [Environment]::SetEnvironmentVariable('_NT_DEBUGGER_EXTENSION_PATH',$extensionPath,'Machine'); $env:_NT_DEBUGGER_EXTENSION_PATH=$extensionPath
    Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File | Where-Object { $_.DirectoryName -ne $script:Paths.Bin } | Copy-Item -Destination $script:Paths.Bin -Force
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'NuGet.DumpCheck.config') -Destination $script:Paths.Bin -Force
    $script:Inventory | Export-Csv -LiteralPath (Join-Path $script:Paths.Logs 'extensions.csv') -NoTypeInformation -Encoding UTF8
    $script:Inventory | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $script:Paths.Logs 'extensions.json') -Encoding UTF8
    if($EnableGlobalLocalDumps){ & (Join-Path $PSScriptRoot 'Set-LocalDumps.ps1') -Executable '*' -DumpFolder $script:Paths.Dumps -Confirm:$false }
    Write-Host "Installation completed. Scripts: $($script:Paths.Bin)" -ForegroundColor Green
} finally { try { Stop-Transcript | Out-Null } catch {} }
