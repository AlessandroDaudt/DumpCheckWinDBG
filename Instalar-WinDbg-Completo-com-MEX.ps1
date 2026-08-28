# =====================================================================
# ESTAÇÃO COMPLETA DE TROUBLESHOOTING WINDOWS / WINDBG
# Compatível com Windows PowerShell 5.1 e PowerShell ISE
#
# Execute o PowerShell ISE COMO ADMINISTRADOR.
#
# Instala/configura:
#   - WinDbg moderno
#   - WinDbg clássico x64 e x86
#   - CDB, KD, NTSD, DumpChk, GFlags, UMDH
#   - Application Verifier
#   - Windows Performance Recorder / Analyzer
#   - Sysinternals Suite
#   - DebugDiag
#   - PerfView
#   - Dependencies
#   - dnSpyEx
#   - Ferramentas de diagnóstico .NET
#   - NetExt
#   - SwishDbgExt
#   - MEX oficial da Microsoft (aka.ms/mex)
#   - Fontes e exemplos comunitários do WinDbg
#   - Cache de símbolos Microsoft
#   - WER LocalDumps
#   - Menu de contexto para arquivos .DMP
#
# Diretório principal:
#   C:\Dbg
# =====================================================================

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

# ---------------------------------------------------------------------
# CONFIGURAÇÕES
# ---------------------------------------------------------------------

$Root = "C:\Dbg"

# Captura automaticamente full dumps de aplicativos que falharem.
$HabilitarWERLocalDumps = $true

# Registra o ProcDump como depurador pós-morte.
# Deixe false inicialmente porque isso muda o comportamento global
# de captura de crashes do Windows.
$RegistrarProcDumpComoPostMortem = $false

# Baixa repositórios com exemplos, scripts e códigos-fonte.
$BaixarFontesDaComunidade = $true

# PyKd depende de versões antigas do Python, geralmente até Python 3.9.
# Não é instalado automaticamente por segurança e compatibilidade.
$InstalarPyKdLegado = $false

# Instala a extensão MEX oficial da Microsoft.
$InstalarMEX = $true

# Atalho oficial mantido pela Microsoft para o pacote público do MEX.
$MexUrl = "https://aka.ms/mex"

# Windows SDK estável de junho de 2026 - 10.0.28000.2270
$WindowsSdkUrl = "https://go.microsoft.com/fwlink/?linkid=2370315"

# ---------------------------------------------------------------------
# PREPARAÇÃO
# ---------------------------------------------------------------------

[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

function Write-Step {
    param([string]$Message)

    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host $Message -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan
}

function Write-OK {
    param([string]$Message)
    Write-Host "[OK] $Message" -ForegroundColor Green
}

function Write-Info {
    param([string]$Message)
    Write-Host "[INFO] $Message" -ForegroundColor Gray
}

function Write-Falha {
    param([string]$Message)
    Write-Warning $Message
}

function Test-Administrator {
    $Identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $Principal = New-Object Security.Principal.WindowsPrincipal($Identity)

    return $Principal.IsInRole(
        [Security.Principal.WindowsBuiltInRole]::Administrator
    )
}

if (-not (Test-Administrator)) {
    throw @"
O PowerShell ISE não está sendo executado como Administrador.

Feche o ISE, clique com o botão direito em Windows PowerShell ISE
e escolha 'Executar como administrador'.
"@
}

$Paths = @{
    Downloads       = Join-Path $Root "Downloads"
    Symbols         = Join-Path $Root "Symbols"
    PrivateSymbols  = Join-Path $Root "Symbols\Private"
    Dumps           = Join-Path $Root "Dumps"
    Logs            = Join-Path $Root "Logs"
    Tools           = Join-Path $Root "Tools"
    Community       = Join-Path $Root "Community"
    CommunitySource = Join-Path $Root "Community\Sources"
    ExtX64          = Join-Path $Root "Extensions\x64"
    ExtX86          = Join-Path $Root "Extensions\x86"
    ExtArm64        = Join-Path $Root "Extensions\arm64"
    Legacy          = Join-Path $Root "Extensions\Legacy"
    Commands        = Join-Path $Root "Commands"
}

foreach ($Directory in $Paths.Values) {
    if (-not (Test-Path -LiteralPath $Directory)) {
        New-Item -Path $Directory -ItemType Directory -Force | Out-Null
    }
}

$TranscriptAtivo = $false
$TranscriptFile = Join-Path $Paths.Logs (
    "Install-WinDbg-{0:yyyyMMdd-HHmmss}.log" -f (Get-Date)
)

try {
    Start-Transcript -LiteralPath $TranscriptFile -Force | Out-Null
    $TranscriptAtivo = $true
}
catch {
    Write-Falha "O host ISE não iniciou o transcript. A instalação continuará."
}

# ---------------------------------------------------------------------
# FUNÇÕES DE DOWNLOAD E INSTALAÇÃO
# ---------------------------------------------------------------------

function Get-WingetPath {
    $Command = Get-Command "winget.exe" -ErrorAction SilentlyContinue

    if ($Command) {
        return $Command.Source
    }

    $PossiblePath = Join-Path `
        $env:LOCALAPPDATA `
        "Microsoft\WindowsApps\winget.exe"

    if (Test-Path -LiteralPath $PossiblePath) {
        return $PossiblePath
    }

    return $null
}

function Test-WingetPackage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Id
    )

    & $script:WingetPath show `
        --id $Id `
        --exact `
        --accept-source-agreements `
        --disable-interactivity 2>$null | Out-Null

    return ($LASTEXITCODE -eq 0)
}

function Install-WingetPackage {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Id,

        [string]$Name = $Id,

        [switch]$Obrigatorio
    )

    Write-Info "Verificando pacote: $Name"

    try {
        if (-not (Test-WingetPackage -Id $Id)) {
            throw "O pacote '$Id' não foi localizado no catálogo winget."
        }

        & $script:WingetPath install `
            --id $Id `
            --exact `
            --silent `
            --accept-package-agreements `
            --accept-source-agreements `
            --disable-interactivity

        if ($LASTEXITCODE -eq 0) {
            Write-OK "$Name instalado ou atualizado."
        }
        else {
            # Winget pode retornar código não zero quando já está instalado.
            Write-Falha "$Name retornou código $LASTEXITCODE. A instalação continuará."
        }
    }
    catch {
        if ($Obrigatorio) {
            throw
        }

        Write-Falha "Não foi possível instalar $Name. $($_.Exception.Message)"
    }
}

function Install-FirstAvailableWingetPackage {
    param(
        [string[]]$Ids,
        [string]$Name
    )

    foreach ($Id in $Ids) {
        if (Test-WingetPackage -Id $Id) {
            Install-WingetPackage -Id $Id -Name $Name
            return $Id
        }
    }

    Write-Falha "Nenhuma versão disponível de $Name foi encontrada."
    return $null
}

function Invoke-SafeDownload {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Uri,

        [Parameter(Mandatory = $true)]
        [string]$OutFile
    )

    $Parent = Split-Path -Parent $OutFile

    if (-not (Test-Path -LiteralPath $Parent)) {
        New-Item -Path $Parent -ItemType Directory -Force | Out-Null
    }

    Write-Info "Baixando: $Uri"

    Invoke-WebRequest `
        -Uri $Uri `
        -OutFile $OutFile `
        -UseBasicParsing `
        -Headers @{
            "User-Agent" = "WinDbg-Workstation-Installer"
        }

    Unblock-File -LiteralPath $OutFile -ErrorAction SilentlyContinue

    if (-not (Test-Path -LiteralPath $OutFile)) {
        throw "O download não criou o arquivo esperado: $OutFile"
    }
}

function Add-PathEntry {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Directory,

        [ValidateSet("Machine", "User")]
        [string]$Scope = "Machine"
    )

    if (-not (Test-Path -LiteralPath $Directory)) {
        return
    }

    $CurrentPath = [Environment]::GetEnvironmentVariable("Path", $Scope)
    $Entries = @(
        $CurrentPath -split ";" |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    )

    if ($Entries -notcontains $Directory) {
        $NewPath = (($Entries + $Directory) | Select-Object -Unique) -join ";"
        [Environment]::SetEnvironmentVariable("Path", $NewPath, $Scope)
        Write-OK "Adicionado ao PATH: $Directory"
    }

    if (($env:Path -split ";") -notcontains $Directory) {
        $env:Path = "$env:Path;$Directory"
    }
}

function Expand-DownloadedFile {
    param(
        [Parameter(Mandatory = $true)]
        [string]$File,

        [Parameter(Mandatory = $true)]
        [string]$Destination
    )

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    }

    if ($File -match "\.zip$") {
        Expand-Archive `
            -LiteralPath $File `
            -DestinationPath $Destination `
            -Force

        return
    }

    if ($File -match "\.7z$") {
        $SevenZip = Get-Command "7z.exe" -ErrorAction SilentlyContinue

        if (-not $SevenZip) {
            $SevenZipPath = "C:\Program Files\7-Zip\7z.exe"

            if (Test-Path -LiteralPath $SevenZipPath) {
                $SevenZip = Get-Item -LiteralPath $SevenZipPath
            }
        }

        if ($SevenZip) {
            & $SevenZip.Source x `
                "-o$Destination" `
                "-y" `
                $File | Out-Null

            if ($LASTEXITCODE -ne 0) {
                throw "7-Zip retornou código $LASTEXITCODE."
            }
        }
        else {
            Write-Falha "7-Zip não foi encontrado. Arquivo mantido sem extração: $File"
        }
    }
}

function Get-SevenZipExecutable {
    $Candidates = @()

    $Command = Get-Command "7z.exe" -ErrorAction SilentlyContinue

    if ($Command) {
        $Candidates += $Command.Source
    }

    $Candidates += @(
        "C:\Program Files\7-Zip\7z.exe"
        "C:\Program Files (x86)\7-Zip\7z.exe"
    )

    return $Candidates |
        Where-Object {
            $_ -and (Test-Path -LiteralPath $_)
        } |
        Select-Object -First 1
}

function Expand-WithSevenZip {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Archive,

        [Parameter(Mandatory = $true)]
        [string]$Destination
    )

    $SevenZip = Get-SevenZipExecutable

    if (-not $SevenZip) {
        throw "7-Zip não foi encontrado. O MEX não pode ser extraído."
    }

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    }

    $Arguments = "x -y -o`"$Destination`" `"$Archive`""

    $Process = Start-Process `
        -FilePath $SevenZip `
        -ArgumentList $Arguments `
        -PassThru `
        -Wait `
        -NoNewWindow

    if ($Process.ExitCode -ne 0) {
        throw "7-Zip retornou código $($Process.ExitCode) ao extrair $Archive"
    }
}

function Expand-NestedMexArchives {
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDirectory
    )

    $Processed = @{}

    # O pacote público do MEX pode conter outro ZIP internamente.
    # Quatro passagens são suficientes e impedem expansão recursiva infinita.
    for ($Pass = 1; $Pass -le 4; $Pass++) {
        $Archives = @(
            Get-ChildItem `
                -LiteralPath $RootDirectory `
                -Recurse `
                -File `
                -ErrorAction SilentlyContinue |
            Where-Object {
                $_.Extension -match "(?i)^\.(zip|7z|cab)$" -and
                -not $Processed.ContainsKey($_.FullName)
            }
        )

        if ($Archives.Count -eq 0) {
            break
        }

        foreach ($Archive in $Archives) {
            $Processed[$Archive.FullName] = $true
            $Destination = Join-Path `
                $Archive.Directory.FullName `
                ($Archive.BaseName + "-expanded")

            Expand-WithSevenZip `
                -Archive $Archive.FullName `
                -Destination $Destination
        }
    }
}

function Get-GitHubLatestRelease {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository
    )

    $Headers = @{
        "User-Agent" = "WinDbg-Workstation-Installer"
        "Accept"     = "application/vnd.github+json"
    }

    return Invoke-RestMethod `
        -Uri "https://api.github.com/repos/$Repository/releases/latest" `
        -Headers $Headers `
        -UseBasicParsing
}

function Install-GitHubRelease {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository,

        [Parameter(Mandatory = $true)]
        [string]$Destination,

        [string]$AssetRegex = "(?i)\.(zip|7z|dll|exe|msi)$"
    )

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -Path $Destination -ItemType Directory -Force | Out-Null
    }

    Write-Info "Consultando release oficial: $Repository"

    $Release = Get-GitHubLatestRelease -Repository $Repository

    Write-OK "$Repository - release $($Release.tag_name)"

    $Assets = @(
        $Release.assets |
        Where-Object { $_.name -match $AssetRegex }
    )

    if ($Assets.Count -eq 0) {
        throw "A release de $Repository não contém assets compatíveis."
    }

    foreach ($Asset in $Assets) {
        $Target = Join-Path $Destination $Asset.name

        Invoke-SafeDownload `
            -Uri $Asset.browser_download_url `
            -OutFile $Target

        if ($Target -match "\.(zip|7z)$") {
            $ExtractName = [IO.Path]::GetFileNameWithoutExtension($Asset.name)
            $ExtractDestination = Join-Path $Destination $ExtractName

            Expand-DownloadedFile `
                -File $Target `
                -Destination $ExtractDestination
        }
    }
}

function Download-GitHubRepository {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository,

        [Parameter(Mandatory = $true)]
        [string]$Destination,

        [string]$Branch = "master"
    )

    try {
        $RepositoryName = ($Repository -split "/")[-1]
        $ZipFile = Join-Path $Paths.Downloads "$RepositoryName-$Branch.zip"

        $Url = "https://github.com/$Repository/archive/refs/heads/$Branch.zip"

        Invoke-SafeDownload -Uri $Url -OutFile $ZipFile
        Expand-DownloadedFile -File $ZipFile -Destination $Destination

        Write-OK "Repositório baixado: $Repository"
    }
    catch {
        if ($Branch -eq "master") {
            Write-Info "Tentando branch main para $Repository"

            Download-GitHubRepository `
                -Repository $Repository `
                -Destination $Destination `
                -Branch "main"
        }
        else {
            Write-Falha "Não foi possível baixar $Repository. $($_.Exception.Message)"
        }
    }
}

# ---------------------------------------------------------------------
# DETECÇÃO DA ARQUITETURA DE DLLS PE
# ---------------------------------------------------------------------

function Get-PEArchitecture {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $Stream = $null
    $Reader = $null

    try {
        $Stream = [IO.File]::Open(
            $Path,
            [IO.FileMode]::Open,
            [IO.FileAccess]::Read,
            [IO.FileShare]::ReadWrite
        )

        $Reader = New-Object IO.BinaryReader($Stream)

        if ($Reader.ReadUInt16() -ne 0x5A4D) {
            return "Unknown"
        }

        $Stream.Position = 0x3C
        $PEOffset = $Reader.ReadInt32()

        $Stream.Position = $PEOffset

        if ($Reader.ReadUInt32() -ne 0x00004550) {
            return "Unknown"
        }

        $Machine = $Reader.ReadUInt16()

        switch ($Machine) {
            0x014C { return "x86" }
            0x8664 { return "x64" }
            0xAA64 { return "arm64" }
            default {
                return ("Unknown-0x{0:X4}" -f $Machine)
            }
        }
    }
    catch {
        return "Unknown"
    }
    finally {
        if ($Reader) {
            $Reader.Close()
        }

        if ($Stream) {
            $Stream.Close()
        }
    }
}

function Install-CommunityExtension {
    param(
        [Parameter(Mandatory = $true)]
        [string]$SearchRoot,

        [Parameter(Mandatory = $true)]
        [string]$MainDllRegex,

        [Parameter(Mandatory = $true)]
        [string]$PluginName
    )

    $InstalledPaths = @()

    $MainDlls = @(
        Get-ChildItem `
            -LiteralPath $SearchRoot `
            -Recurse `
            -File `
            -Filter "*.dll" `
            -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $MainDllRegex }
    )

    if ($MainDlls.Count -eq 0) {
        Write-Falha "DLL principal de $PluginName não foi encontrada."
        return $InstalledPaths
    }

    foreach ($Dll in $MainDlls) {
        $Architecture = Get-PEArchitecture -Path $Dll.FullName

        switch ($Architecture) {
            "x64" {
                $ArchitectureRoot = $Paths.ExtX64
            }

            "x86" {
                $ArchitectureRoot = $Paths.ExtX86
            }

            "arm64" {
                $ArchitectureRoot = $Paths.ExtArm64
            }

            default {
                Write-Falha "Arquitetura desconhecida: $($Dll.FullName)"
                continue
            }
        }

        $Destination = Join-Path $ArchitectureRoot $PluginName

        if (-not (Test-Path -LiteralPath $Destination)) {
            New-Item `
                -Path $Destination `
                -ItemType Directory `
                -Force | Out-Null
        }

        # Copia a pasta inteira para preservar DLLs dependentes.
        Get-ChildItem `
            -LiteralPath $Dll.Directory.FullName `
            -Force |
        ForEach-Object {
            Copy-Item `
                -LiteralPath $_.FullName `
                -Destination $Destination `
                -Recurse `
                -Force
        }

        Write-OK "$PluginName $Architecture instalado em $Destination"
        $InstalledPaths += $Destination
    }

    return @($InstalledPaths | Select-Object -Unique)
}

# ---------------------------------------------------------------------
# WINGET
# ---------------------------------------------------------------------

Write-Step "LOCALIZANDO WINDOWS PACKAGE MANAGER"

$script:WingetPath = Get-WingetPath

if (-not $script:WingetPath) {
    throw @"
O winget não foi localizado.

No Windows 11, instale ou atualize o aplicativo 'App Installer'
pela Microsoft Store e execute o script novamente.
"@
}

Write-OK "Winget localizado em: $script:WingetPath"

try {
    & $script:WingetPath source update | Out-Host
}
catch {
    Write-Falha "Não foi possível atualizar as fontes do winget."
}

# ---------------------------------------------------------------------
# PACOTES PRINCIPAIS
# ---------------------------------------------------------------------

Write-Step "INSTALANDO WINDBG E FERRAMENTAS PRINCIPAIS"

Install-WingetPackage `
    -Id "Microsoft.WinDbg" `
    -Name "WinDbg moderno" `
    -Obrigatorio

Install-WingetPackage `
    -Id "Microsoft.Sysinternals.Suite" `
    -Name "Sysinternals Suite"

Install-WingetPackage `
    -Id "7zip.7zip" `
    -Name "7-Zip"

Install-WingetPackage `
    -Id "Microsoft.VCRedist.2015+.x64" `
    -Name "Microsoft Visual C++ Runtime x64"

Install-WingetPackage `
    -Id "Microsoft.VCRedist.2015+.x86" `
    -Name "Microsoft Visual C++ Runtime x86"

Install-WingetPackage `
    -Id "Microsoft.DebugDiag" `
    -Name "Microsoft Debug Diagnostic Tool"

Install-WingetPackage `
    -Id "Microsoft.PerfView" `
    -Name "Microsoft PerfView"

Install-WingetPackage `
    -Id "lucasg.Dependencies" `
    -Name "Dependencies"

Install-WingetPackage `
    -Id "dnSpyEx.dnSpy" `
    -Name "dnSpyEx"

# ---------------------------------------------------------------------
# WINDOWS SDK: DEBUGGERS, APPLICATION VERIFIER E WPT
# ---------------------------------------------------------------------

Write-Step "INSTALANDO WINDOWS SDK E DEBUGGING TOOLS CLÁSSICO"

$SdkInstaller = Join-Path $Paths.Downloads "winsdksetup.exe"

Invoke-SafeDownload `
    -Uri $WindowsSdkUrl `
    -OutFile $SdkInstaller

$SdkSignature = Get-AuthenticodeSignature -LiteralPath $SdkInstaller

if (
    $SdkSignature.Status -ne "Valid" -or
    -not $SdkSignature.SignerCertificate -or
    $SdkSignature.SignerCertificate.Subject -notmatch "Microsoft"
) {
    throw @"
A assinatura do Windows SDK não foi validada como Microsoft.

Status: $($SdkSignature.Status)
Assinante: $($SdkSignature.SignerCertificate.Subject)

O instalador não será executado.
"@
}

Write-OK "Assinatura Microsoft do Windows SDK validada."

$SdkLog = Join-Path $Paths.Logs "WindowsSDK-install.log"

$SdkArguments = @(
    "/features"
    "OptionId.WindowsDesktopDebuggers"
    "OptionId.AvrfExternal"
    "OptionId.WindowsPerformanceToolkit"
    "/quiet"
    "/norestart"
    "/ceip"
    "off"
    "/log"
    "`"$SdkLog`""
) -join " "

$SdkProcess = Start-Process `
    -FilePath $SdkInstaller `
    -ArgumentList $SdkArguments `
    -PassThru `
    -Wait

if ($SdkProcess.ExitCode -notin @(0, 3010)) {
    Write-Falha @"
O instalador do SDK retornou $($SdkProcess.ExitCode).
Consulte o log: $SdkLog
"@
}

$ClassicDebuggerRoot = "C:\Program Files (x86)\Windows Kits\10\Debuggers"
$ClassicX64 = Join-Path $ClassicDebuggerRoot "x64"
$ClassicX86 = Join-Path $ClassicDebuggerRoot "x86"
$ClassicArm64 = Join-Path $ClassicDebuggerRoot "arm64"

$WptPath = "C:\Program Files (x86)\Windows Kits\10\Windows Performance Toolkit"

# Aguarda a conclusão de eventuais processos filhos do bootstrapper.
$Deadline = (Get-Date).AddMinutes(15)

while (
    -not (Test-Path -LiteralPath (Join-Path $ClassicX64 "windbg.exe")) -and
    (Get-Date) -lt $Deadline
) {
    Start-Sleep -Seconds 5
}

if (Test-Path -LiteralPath (Join-Path $ClassicX64 "windbg.exe")) {
    Write-OK "WinDbg clássico x64 instalado."
}
else {
    Write-Falha @"
O WinDbg clássico x64 ainda não foi localizado.

Verifique:
$SdkLog
"@
}

Add-PathEntry -Directory $ClassicX64
Add-PathEntry -Directory $ClassicX86
Add-PathEntry -Directory $ClassicArm64
Add-PathEntry -Directory $WptPath

# ---------------------------------------------------------------------
# .NET SDK E FERRAMENTAS DE DIAGNÓSTICO
# ---------------------------------------------------------------------

# ---------------------------------------------------------------------
# .NET SDK E FERRAMENTAS DE DIAGNÓSTICO - CORRIGIDO PARA POWERSHELL ISE
# ---------------------------------------------------------------------

Write-Step "INSTALANDO FERRAMENTAS DE DIAGNÓSTICO .NET"

function Invoke-NativeCommandSafe {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Executable,

        [Parameter(Mandatory = $true)]
        [string]$Arguments
    )

    # Executa por meio do cmd.exe e une stderr com stdout.
    # Isso evita que o Windows PowerShell ISE transforme mensagens
    # normais de programas nativos em NativeCommandError.
    $CommandLine = "`"$Executable`" $Arguments 2>&1"

    $Output = & $env:ComSpec /D /S /C $CommandLine
    $ExitCode = $LASTEXITCODE

    return [PSCustomObject]@{
        ExitCode = $ExitCode
        Output   = @($Output)
    }
}

function Get-DotNetExecutable {
    $Candidates = @(
        "C:\Program Files\dotnet\dotnet.exe"
        "C:\Program Files (x86)\dotnet\dotnet.exe"
    )

    $Command = Get-Command "dotnet.exe" -ErrorAction SilentlyContinue

    if ($Command) {
        $Candidates = @($Command.Source) + $Candidates
    }

    return $Candidates |
        Where-Object {
            $_ -and (Test-Path -LiteralPath $_)
        } |
        Select-Object -First 1
}

function Get-InstalledDotNetSdks {
    param(
        [Parameter(Mandatory = $true)]
        [string]$DotNetExecutable
    )

    $Result = Invoke-NativeCommandSafe `
        -Executable $DotNetExecutable `
        -Arguments "--list-sdks"

    if ($Result.ExitCode -ne 0) {
        return @()
    }

    return @(
        $Result.Output |
        Where-Object {
            $_ -match "^\d+\.\d+\.\d+"
        }
    )
}

$DotNetExecutable = Get-DotNetExecutable
$InstalledSdks = @()

if ($DotNetExecutable) {
    $InstalledSdks = Get-InstalledDotNetSdks `
        -DotNetExecutable $DotNetExecutable
}

if ($InstalledSdks.Count -eq 0) {
    Write-Info "Nenhum SDK .NET foi encontrado. Instalando o SDK..."

    $SdkInstalled = Install-FirstAvailableWingetPackage `
        -Name ".NET SDK" `
        -Ids @(
            "Microsoft.DotNet.SDK.10"
            "Microsoft.DotNet.SDK.9"
            "Microsoft.DotNet.SDK.8"
        )

    Add-PathEntry `
        -Directory "C:\Program Files\dotnet" `
        -Scope Machine

    Add-PathEntry `
        -Directory "C:\Program Files (x86)\dotnet" `
        -Scope Machine

    # Recarrega o PATH para a sessão atual do ISE.
    $MachinePath = [Environment]::GetEnvironmentVariable(
        "Path",
        "Machine"
    )

    $UserPath = [Environment]::GetEnvironmentVariable(
        "Path",
        "User"
    )

    $env:Path = "$MachinePath;$UserPath"

    Start-Sleep -Seconds 3

    $DotNetExecutable = Get-DotNetExecutable

    if ($DotNetExecutable) {
        $InstalledSdks = Get-InstalledDotNetSdks `
            -DotNetExecutable $DotNetExecutable
    }
}

if (-not $DotNetExecutable) {
    Write-Falha @"
O executável dotnet.exe não foi encontrado.

Execute manualmente:

winget install --id Microsoft.DotNet.SDK.10 --exact

Depois feche e abra novamente o PowerShell ISE.
"@
}
elseif ($InstalledSdks.Count -eq 0) {
    Write-Falha @"
dotnet.exe foi localizado, mas nenhum SDK foi reconhecido.

Executável encontrado:
$DotNetExecutable

Execute:

& "$DotNetExecutable" --info
& "$DotNetExecutable" --list-sdks
"@
}
else {
    Write-OK "SDKs .NET encontrados:"

    foreach ($Sdk in $InstalledSdks) {
        Write-Host "  $Sdk" -ForegroundColor Gray
    }

    $DotNetToolsDirectory = Join-Path `
        $env:USERPROFILE `
        ".dotnet\tools"

    if (-not (Test-Path -LiteralPath $DotNetToolsDirectory)) {
        New-Item `
            -Path $DotNetToolsDirectory `
            -ItemType Directory `
            -Force | Out-Null
    }

    Add-PathEntry `
        -Directory $DotNetToolsDirectory `
        -Scope User

    if (($env:Path -split ";") -notcontains $DotNetToolsDirectory) {
        $env:Path = "$env:Path;$DotNetToolsDirectory"
    }

    $DotNetTools = @(
        "dotnet-sos"
        "dotnet-dump"
        "dotnet-gcdump"
        "dotnet-trace"
        "dotnet-counters"
        "dotnet-stack"
    )

    foreach ($Tool in $DotNetTools) {
        Write-Info "Verificando $Tool"

        # Primeiro tenta atualizar.
        $UpdateResult = Invoke-NativeCommandSafe `
            -Executable $DotNetExecutable `
            -Arguments "tool update --global $Tool"

        if ($UpdateResult.ExitCode -eq 0) {
            $UpdateResult.Output | ForEach-Object {
                Write-Host $_ -ForegroundColor Gray
            }

            Write-OK "$Tool instalado ou atualizado."
            continue
        }

        # Se ainda não estiver instalado, faz a instalação.
        $InstallResult = Invoke-NativeCommandSafe `
            -Executable $DotNetExecutable `
            -Arguments "tool install --global $Tool"

        $InstallResult.Output | ForEach-Object {
            Write-Host $_ -ForegroundColor Gray
        }

        if ($InstallResult.ExitCode -eq 0) {
            Write-OK "$Tool instalado."
        }
        else {
            Write-Falha @"
Não foi possível instalar $Tool.

Código retornado: $($InstallResult.ExitCode)
"@
        }
    }

    Write-Step "VALIDANDO FERRAMENTAS .NET"

    $ListResult = Invoke-NativeCommandSafe `
        -Executable $DotNetExecutable `
        -Arguments "tool list --global"

    $ListResult.Output | ForEach-Object {
        Write-Host $_
    }

    # -----------------------------------------------------------------
    # INSTALAÇÃO DO SOS NO DIRETÓRIO DO DEBUGGER
    # -----------------------------------------------------------------

    $DotNetSosCandidates = @(
        (Join-Path $DotNetToolsDirectory "dotnet-sos.exe")
        (Join-Path $DotNetToolsDirectory "dotnet-sos")
    )

    $DotNetSosExecutable = $DotNetSosCandidates |
        Where-Object {
            Test-Path -LiteralPath $_
        } |
        Select-Object -First 1

    if ($DotNetSosExecutable) {
        Write-Info "Instalando SOS para x64"

        $SosX64Result = Invoke-NativeCommandSafe `
            -Executable $DotNetSosExecutable `
            -Arguments "install --architecture x64"

        $SosX64Result.Output | ForEach-Object {
            Write-Host $_ -ForegroundColor Gray
        }

        if ($SosX64Result.ExitCode -eq 0) {
            Write-OK "SOS x64 instalado."
        }
        else {
            Write-Falha "A implantação automática do SOS x64 falhou."
        }

        Write-Info "Instalando SOS para x86"

        $SosX86Result = Invoke-NativeCommandSafe `
            -Executable $DotNetSosExecutable `
            -Arguments "install --architecture x86"

        $SosX86Result.Output | ForEach-Object {
            Write-Host $_ -ForegroundColor Gray
        }

        if ($SosX86Result.ExitCode -eq 0) {
            Write-OK "SOS x86 instalado."
        }
        else {
            Write-Falha "A implantação automática do SOS x86 falhou."
        }
    }
    else {
        Write-Falha @"
dotnet-sos não foi localizado em:

$DotNetToolsDirectory

A instalação das outras ferramentas continuará normalmente.
"@
    }
}

# ---------------------------------------------------------------------
# EXTENSÕES COMUNITÁRIAS
# ---------------------------------------------------------------------

Write-Step "BAIXANDO EXTENSÕES COMUNITÁRIAS"

$ExtensionPaths = @(
    $Paths.ExtX64
    $Paths.ExtX86
    $Paths.ExtArm64
)

# NetExt
$NetExtDirectory = Join-Path $Paths.Community "NetExt"

try {
    Install-GitHubRelease `
        -Repository "rodneyviana/netext" `
        -Destination $NetExtDirectory `
        -AssetRegex "(?i)\.(zip|7z|dll)$"

    $ExtensionPaths += Install-CommunityExtension `
        -SearchRoot $NetExtDirectory `
        -MainDllRegex "(?i)^netext.*\.dll$" `
        -PluginName "NetExt"
}
catch {
    Write-Falha "NetExt não foi instalado. $($_.Exception.Message)"
}

# SwishDbgExt
$SwishDirectory = Join-Path $Paths.Community "SwishDbgExt"

try {
    Install-GitHubRelease `
        -Repository "MagnetForensics/SwishDbgExt" `
        -Destination $SwishDirectory `
        -AssetRegex "(?i)\.(zip|7z|dll)$"

    $ExtensionPaths += Install-CommunityExtension `
        -SearchRoot $SwishDirectory `
        -MainDllRegex "(?i)^SwishDbgExt.*\.dll$" `
        -PluginName "SwishDbgExt"
}
catch {
    Write-Falha "SwishDbgExt não foi instalado. $($_.Exception.Message)"
}

# MEX oficial da Microsoft
if ($InstalarMEX) {
    $MexDirectory = Join-Path $Paths.Community "MEX"
    $MexPackage = Join-Path $Paths.Downloads "Mex.exe"
    $MexExtracted = Join-Path $MexDirectory "Extracted"

    try {
        Write-Info "Baixando MEX oficial da Microsoft: $MexUrl"

        Invoke-SafeDownload `
            -Uri $MexUrl `
            -OutFile $MexPackage

        $MexSignature = Get-AuthenticodeSignature `
            -LiteralPath $MexPackage

        if (
            $MexSignature.Status -ne "Valid" -or
            -not $MexSignature.SignerCertificate -or
            $MexSignature.SignerCertificate.Subject -notmatch "Microsoft"
        ) {
            throw @"
A assinatura do pacote MEX não foi validada como Microsoft.

Status: $($MexSignature.Status)
Assinante: $($MexSignature.SignerCertificate.Subject)

O pacote não será extraído nem carregado.
"@
        }

        Write-OK "Assinatura Microsoft do pacote MEX validada."

        if (Test-Path -LiteralPath $MexExtracted) {
            Remove-Item `
                -LiteralPath $MexExtracted `
                -Recurse `
                -Force
        }

        New-Item `
            -Path $MexExtracted `
            -ItemType Directory `
            -Force | Out-Null

        # Mex.exe é um arquivo autoextraível. O 7-Zip extrai sem executar
        # código do instalador e permite encontrar os binários x64 e x86.
        Expand-WithSevenZip `
            -Archive $MexPackage `
            -Destination $MexExtracted

        Expand-NestedMexArchives `
            -RootDirectory $MexExtracted

        $MexDlls = @(
            Get-ChildItem `
                -LiteralPath $MexExtracted `
                -Recurse `
                -File `
                -Filter "mex.dll" `
                -ErrorAction SilentlyContinue
        )

        if ($MexDlls.Count -eq 0) {
            throw "mex.dll não foi encontrada depois da extração de $MexPackage"
        }

        $ExtensionPaths += Install-CommunityExtension `
            -SearchRoot $MexExtracted `
            -MainDllRegex "(?i)^mex\.dll$" `
            -PluginName "MEX"

        $InstalledMexDlls = @(
            Get-ChildItem `
                -LiteralPath (Join-Path $Root "Extensions") `
                -Recurse `
                -File `
                -Filter "mex.dll" `
                -ErrorAction SilentlyContinue |
            Where-Object {
                $_.FullName -match "(?i)\\MEX\\"
            }
        )

        foreach ($MexDll in $InstalledMexDlls) {
            $Version = $MexDll.VersionInfo.FileVersion
            $Architecture = Get-PEArchitecture -Path $MexDll.FullName

            Write-OK "MEX $Architecture instalado: $($MexDll.FullName)"

            if ($Version) {
                Write-Info "Versão MEX detectada: $Version"
            }
        }
    }
    catch {
        Write-Falha "MEX não foi instalado. $($_.Exception.Message)"
    }
}

# ---------------------------------------------------------------------
# FONTES, EXEMPLOS E SCRIPTS COMUNITÁRIOS
# ---------------------------------------------------------------------

if ($BaixarFontesDaComunidade) {
    Write-Step "BAIXANDO EXEMPLOS E SCRIPTS DE DEBUGGING"

    Download-GitHubRepository `
        -Repository "microsoft/WinDbg-Samples" `
        -Destination (Join-Path $Paths.CommunitySource "WinDbg-Samples") `
        -Branch "master"

    Download-GitHubRepository `
        -Repository "windbgscripts/pykd" `
        -Destination (Join-Path $Paths.CommunitySource "WinDbgScripts-PyKd") `
        -Branch "master"

    Download-GitHubRepository `
        -Repository "goldshtn/windbg-extensions" `
        -Destination (Join-Path $Paths.CommunitySource "Goldshtn-WinDbg-Extensions") `
        -Branch "master"
}

# ---------------------------------------------------------------------
# PYKD LEGADO OPCIONAL
# ---------------------------------------------------------------------

if ($InstalarPyKdLegado) {
    Write-Step "INSTALANDO PYKD LEGADO"

    Install-WingetPackage `
        -Id "Python.Python.3.9" `
        -Name "Python 3.9 para PyKd"

    $Python39Candidates = @(
        "$env:LOCALAPPDATA\Programs\Python\Python39\python.exe"
        "C:\Program Files\Python39\python.exe"
        "C:\Python39\python.exe"
    )

    $Python39 = $Python39Candidates |
        Where-Object { Test-Path -LiteralPath $_ } |
        Select-Object -First 1

    if ($Python39) {
        & $Python39 -m pip install --upgrade pip
        & $Python39 -m pip install --upgrade pykd

        if ($LASTEXITCODE -eq 0) {
            Write-OK "PyKd instalado no Python 3.9."
        }
        else {
            Write-Falha "A instalação do PyKd falhou."
        }
    }
    else {
        Write-Falha "Python 3.9 não foi localizado."
    }
}

# ---------------------------------------------------------------------
# SÍMBOLOS
# ---------------------------------------------------------------------

Write-Step "CONFIGURANDO SÍMBOLOS"

$SymbolPath = @(
    $Paths.PrivateSymbols
    "srv*$($Paths.Symbols)*https://msdl.microsoft.com/download/symbols"
) -join ";"

[Environment]::SetEnvironmentVariable(
    "_NT_SYMBOL_PATH",
    $SymbolPath,
    "Machine"
)

[Environment]::SetEnvironmentVariable(
    "_NT_ALT_SYMBOL_PATH",
    $Paths.PrivateSymbols,
    "Machine"
)

$env:_NT_SYMBOL_PATH = $SymbolPath
$env:_NT_ALT_SYMBOL_PATH = $Paths.PrivateSymbols

Write-OK "_NT_SYMBOL_PATH configurado:"
Write-Host $SymbolPath -ForegroundColor Gray

# ---------------------------------------------------------------------
# CAMINHO DAS EXTENSÕES
# ---------------------------------------------------------------------

$ExtensionPaths = @(
    $ExtensionPaths |
    Where-Object {
        $_ -and (Test-Path -LiteralPath $_)
    } |
    Select-Object -Unique
)

$ExtensionPathValue = $ExtensionPaths -join ";"

[Environment]::SetEnvironmentVariable(
    "_NT_DEBUGGER_EXTENSION_PATH",
    $ExtensionPathValue,
    "Machine"
)

$env:_NT_DEBUGGER_EXTENSION_PATH = $ExtensionPathValue

Write-OK "_NT_DEBUGGER_EXTENSION_PATH configurado."

# ---------------------------------------------------------------------
# WINDOWS ERROR REPORTING - LOCAL DUMPS
# ---------------------------------------------------------------------

if ($HabilitarWERLocalDumps) {
    Write-Step "CONFIGURANDO WER LOCALDUMPS"

    $LocalDumpsKey = "HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting\LocalDumps"

    if (-not (Test-Path -LiteralPath $LocalDumpsKey)) {
        New-Item -Path $LocalDumpsKey -Force | Out-Null
    }

    New-ItemProperty `
        -Path $LocalDumpsKey `
        -Name "DumpFolder" `
        -PropertyType ExpandString `
        -Value $Paths.Dumps `
        -Force | Out-Null

    # 2 = Full dump
    New-ItemProperty `
        -Path $LocalDumpsKey `
        -Name "DumpType" `
        -PropertyType DWord `
        -Value 2 `
        -Force | Out-Null

    New-ItemProperty `
        -Path $LocalDumpsKey `
        -Name "DumpCount" `
        -PropertyType DWord `
        -Value 20 `
        -Force | Out-Null

    Write-OK "WER LocalDumps configurado em $($Paths.Dumps)"
}

# ---------------------------------------------------------------------
# PROCDUMP PÓS-MORTE OPCIONAL
# ---------------------------------------------------------------------

if ($RegistrarProcDumpComoPostMortem) {
    Write-Step "REGISTRANDO PROCDUMP COMO DEPURADOR PÓS-MORTE"

    $ProcDump = Get-Command "procdump64.exe" -ErrorAction SilentlyContinue

    if (-not $ProcDump) {
        $ProcDump = Get-Command "procdump.exe" -ErrorAction SilentlyContinue
    }

    if ($ProcDump) {
        & $ProcDump.Source `
            -accepteula `
            -ma `
            -i $Paths.Dumps

        if ($LASTEXITCODE -eq 0) {
            Write-OK "ProcDump registrado como depurador pós-morte."
        }
        else {
            Write-Falha "ProcDump retornou código $LASTEXITCODE."
        }
    }
    else {
        Write-Falha "ProcDump não foi encontrado no PATH."
    }
}

# ---------------------------------------------------------------------
# MENU DE CONTEXTO PARA ARQUIVOS DMP
# ---------------------------------------------------------------------

Write-Step "CONFIGURANDO MENU DE CONTEXTO PARA DUMPS"

function Register-DumpContextMenu {
    param(
        [string]$Name,
        [string]$Description,
        [string]$DebuggerPath
    )

    if (-not (Test-Path -LiteralPath $DebuggerPath)) {
        return
    }

    $ShellKey = "Registry::HKEY_CLASSES_ROOT\SystemFileAssociations\.dmp\shell\$Name"
    $CommandKey = Join-Path $ShellKey "command"

    New-Item -Path $CommandKey -Force | Out-Null

    Set-ItemProperty `
        -Path $ShellKey `
        -Name "(default)" `
        -Value $Description

    Set-ItemProperty `
        -Path $CommandKey `
        -Name "(default)" `
        -Value "`"$DebuggerPath`" -z `"%1`""
}

Register-DumpContextMenu `
    -Name "WinDbgX64" `
    -Description "Abrir com WinDbg clássico x64" `
    -DebuggerPath (Join-Path $ClassicX64 "windbg.exe")

Register-DumpContextMenu `
    -Name "WinDbgX86" `
    -Description "Abrir com WinDbg clássico x86" `
    -DebuggerPath (Join-Path $ClassicX86 "windbg.exe")

Write-OK "Menu de contexto configurado."

# ---------------------------------------------------------------------
# ARQUIVOS DE COMANDOS
# ---------------------------------------------------------------------

Write-Step "CRIANDO GUIAS E COMANDOS"

$InitialCommandsFile = Join-Path $Paths.Commands "01-Analise-Inicial.txt"

$ExtPathCommands = foreach ($Path in $ExtensionPaths) {
    ".extpath+ $Path"
}

$InitialCommands = @"
; ==============================================================
; CAMINHO DE SÍMBOLOS
; ==============================================================

.sympath $SymbolPath
.reload /f

; ==============================================================
; CAMINHOS DAS EXTENSÕES
; ==============================================================

$($ExtPathCommands -join "`r`n")

; ==============================================================
; ANÁLISE INICIAL
; ==============================================================

!analyze -v
vertarget
version
.chain
lm
lmv
!sysinfo machineid
!sysinfo cpuinfo
!sysinfo smbios
!sysinfo wmi

; ==============================================================
; CRASH DE APLICATIVO / USER MODE
; ==============================================================

.ecxr
r
k
kv
kb
~* kv
!peb
!teb
!gle
!error
!handle 0 3
!address -summary
!heap -s
!heap -stat
!locks
!runaway

; ==============================================================
; KERNEL / BSOD
; ==============================================================

.bugcheck
!thread
!process 0 0
!process 0 7
!irpfind
!locks
!stacks 2
!vm
!memusage
!poolused 2
!blackboxbsd
!blackboxntfs
!blackboxpnp
!blackboxwinlogon

; ==============================================================
; .NET FRAMEWORK / .NET
; ==============================================================

.loadby sos clr
!sos.help
!threads
!clrstack
!dumpstack
!dumpheap -stat
!eeheap -gc
!syncblk
!finalizequeue
!gcroot

; Para .NET Core / .NET moderno:
.loadby sos coreclr
!sos.help

; ==============================================================
; NETEXT
; ==============================================================

; Localize a DLL instalada e carregue, por exemplo:
; .load C:\Dbg\Extensions\x64\NetExt\netext.dll
;
; Depois:
; !whelp
; !wver
; !windex
; !wheap

; ==============================================================
; SWISHDBGEXT
; ==============================================================

; Exemplo:
; .load C:\Dbg\Extensions\x64\SwishDbgExt\SwishDbgExt.dll
;
; Depois:
; !help

; ==============================================================
; MEX OFICIAL DA MICROSOFT
; ==============================================================

; Para dump/processo x64:
; .load C:\Dbg\Extensions\x64\MEX\mex.dll
;
; Para dump/processo x86, abra o WinDbg x86 e use:
; .load C:\Dbg\Extensions\x86\MEX\mex.dll
;
; Validar carregamento e exibir ajuda:
; .chain
; !mex.help
;
; Exemplos úteis:
; !mex.us
; !mex.dae
; !mex.mthreads
; !mex.clrstack2
; !mex.do2 ENDERECO
"@

Set-Content `
    -LiteralPath $InitialCommandsFile `
    -Value $InitialCommands `
    -Encoding UTF8

$ProcDumpGuide = @"
CAPTURA DE DUMPS COM PROCDUMP
=============================

Crash de uma aplicação específica:

procdump64.exe -accepteula -ma -e -t -w aplicativo.exe C:\Dbg\Dumps

Capturar dump de um PID:

procdump64.exe -accepteula -ma PID C:\Dbg\Dumps

Hang com uso elevado de CPU:

procdump64.exe -accepteula -ma -c 80 -s 10 -n 3 PID C:\Dbg\Dumps

Hang sem critério de CPU:

procdump64.exe -accepteula -ma PID C:\Dbg\Dumps

First chance exception:

procdump64.exe -accepteula -ma -e 1 -w aplicativo.exe C:\Dbg\Dumps

Aguardar a aplicação iniciar:

procdump64.exe -accepteula -ma -e -w aplicativo.exe C:\Dbg\Dumps
"@

Set-Content `
    -LiteralPath (Join-Path $Paths.Commands "02-ProcDump.txt") `
    -Value $ProcDumpGuide `
    -Encoding UTF8

$MexGuide = @"
MEX DEBUGGING EXTENSION
=======================

O MEX é uma extensão do WinDbg distribuída publicamente pela Microsoft.
Ele simplifica tarefas repetitivas, agrupa pilhas, ajuda a inspecionar
threads, exceções, objetos e heaps gerenciados, e adiciona recursos de
filtragem de texto à saída do depurador.

CARREGAR EM UM DUMP/PROCESSO X64

.load C:\Dbg\Extensions\x64\MEX\mex.dll
.chain
!mex.help

CARREGAR EM UM DUMP/PROCESSO X86

Abra o WinDbg x86 e execute:

.load C:\Dbg\Extensions\x86\MEX\mex.dll
.chain
!mex.help

AJUDA

!mex.help
!mex.help dae
!mex.help us
!mex.help mthreads
!mex.help clrstack2
!mex.help do2

COMANDOS ÚTEIS

!mex.us
    Agrupa threads por pilhas únicas, facilitando análise de hangs,
    deadlocks e alto uso de CPU.

!mex.dae
    Localiza e exibe exceções presentes na memória do dump.

!mex.mthreads
    Mostra uma visão consolidada das threads gerenciadas.

!mex.clrstack2
    Exibe uma pilha gerenciada enriquecida para a thread atual.

!mex.do2 ENDERECO
    Exibe um objeto gerenciado com formatação mais conveniente.

!mex.aspxpagesext
    Ajuda a inspecionar requisições/páginas ASP.NET em cenários compatíveis.

OBSERVAÇÕES

- Use a DLL da mesma arquitetura do processo/dump.
- O MEX complementa o SOS; ele não substitui o SOS.
- Alguns comandos antigos são voltados ao .NET Framework e ASP.NET clássico.
- Em .NET moderno, carregue também o SOS correspondente ao runtime.
- Para descobrir todos os comandos realmente disponíveis nesta versão,
  use !mex.help após carregar a DLL.
"@

Set-Content `
    -LiteralPath (Join-Path $Paths.Commands "03-MEX.txt") `
    -Value $MexGuide `
    -Encoding UTF8

$LegacyGuide = @"
EXTENSÕES LEGADAS NÃO INSTALADAS AUTOMATICAMENTE
=================================================

As extensões abaixo são conhecidas e tradicionais, mas muitas distribuições
públicas estão antigas, removidas, sem HTTPS, sem assinatura ou hospedadas
em mirrors de terceiros:

- PDE
- SOSEX
- PSSCOR4
- PSSCOR2
- versões antigas do PyKd
- extensões compiladas para versões antigas do DbgEng

Motivo:

Uma extensão WinDbg é uma DLL executada dentro do processo do depurador.
Instalar automaticamente uma DLL antiga ou obtida de mirror desconhecido
representa execução de código no contexto do usuário/administrador.

O script instalou automaticamente somente extensões obtidas de fontes
oficiais ou dos repositórios oficiais identificados:

- MEX: https://aka.ms/mex, com validação da assinatura Microsoft
- rodneyviana/netext
- MagnetForensics/SwishDbgExt
- microsoft/WinDbg-Samples

SOS não precisa ser obtido de mirrors: ele acompanha o runtime/debugger
e também foi instalado por meio do dotnet-sos.
"@

Set-Content `
    -LiteralPath (Join-Path $Paths.Legacy "LEIA-ME-EXTENSOES-LEGADAS.txt") `
    -Value $LegacyGuide `
    -Encoding UTF8

# ---------------------------------------------------------------------
# INVENTÁRIO, HASHES E ASSINATURAS
# ---------------------------------------------------------------------

Write-Step "GERANDO INVENTÁRIO E HASHES"

$Files = @(
    Get-ChildItem `
        -LiteralPath $Root `
        -Recurse `
        -File `
        -ErrorAction SilentlyContinue |
    Where-Object {
        $_.Extension -match "(?i)\.(exe|dll|sys|msi|zip|7z)$"
    }
)

$HashReport = foreach ($File in $Files) {
    try {
        $Hash = Get-FileHash `
            -LiteralPath $File.FullName `
            -Algorithm SHA256

        [PSCustomObject]@{
            File         = $File.FullName
            SizeBytes    = $File.Length
            Architecture = if ($File.Extension -match "(?i)\.(exe|dll|sys)$") {
                Get-PEArchitecture -Path $File.FullName
            }
            else {
                ""
            }
            SHA256       = $Hash.Hash
        }
    }
    catch {
        [PSCustomObject]@{
            File         = $File.FullName
            SizeBytes    = $File.Length
            Architecture = ""
            SHA256       = "ERROR: $($_.Exception.Message)"
        }
    }
}

$HashReport |
    Export-Csv `
        -LiteralPath (Join-Path $Paths.Logs "SHA256.csv") `
        -NoTypeInformation `
        -Encoding UTF8

$SignatureReport = foreach (
    $File in $Files |
    Where-Object {
        $_.Extension -match "(?i)\.(exe|dll|sys|msi)$"
    }
) {
    try {
        $Signature = Get-AuthenticodeSignature `
            -LiteralPath $File.FullName

        [PSCustomObject]@{
            File          = $File.FullName
            Architecture  = Get-PEArchitecture -Path $File.FullName
            Status        = $Signature.Status
            StatusMessage = $Signature.StatusMessage
            Signer        = if ($Signature.SignerCertificate) {
                $Signature.SignerCertificate.Subject
            }
            else {
                ""
            }
        }
    }
    catch {
        [PSCustomObject]@{
            File          = $File.FullName
            Architecture  = ""
            Status        = "Error"
            StatusMessage = $_.Exception.Message
            Signer        = ""
        }
    }
}

$SignatureReport |
    Export-Csv `
        -LiteralPath (Join-Path $Paths.Logs "Authenticode.csv") `
        -NoTypeInformation `
        -Encoding UTF8

# ---------------------------------------------------------------------
# VALIDAÇÃO
# ---------------------------------------------------------------------

Write-Step "VALIDAÇÃO FINAL"

$Validation = @(
    [PSCustomObject]@{
        Item = "WinDbg clássico x64"
        Path = Join-Path $ClassicX64 "windbg.exe"
    }

    [PSCustomObject]@{
        Item = "WinDbg clássico x86"
        Path = Join-Path $ClassicX86 "windbg.exe"
    }

    [PSCustomObject]@{
        Item = "CDB x64"
        Path = Join-Path $ClassicX64 "cdb.exe"
    }

    [PSCustomObject]@{
        Item = "KD x64"
        Path = Join-Path $ClassicX64 "kd.exe"
    }

    [PSCustomObject]@{
        Item = "DumpChk x64"
        Path = Join-Path $ClassicX64 "dumpchk.exe"
    }

    [PSCustomObject]@{
        Item = "GFlags x64"
        Path = Join-Path $ClassicX64 "gflags.exe"
    }

    [PSCustomObject]@{
        Item = "UMDH x64"
        Path = Join-Path $ClassicX64 "umdh.exe"
    }

    [PSCustomObject]@{
        Item = "Application Verifier"
        Path = "C:\Windows\System32\appverif.exe"
    }

    [PSCustomObject]@{
        Item = "Windows Performance Analyzer"
        Path = Join-Path $WptPath "wpa.exe"
    }

    [PSCustomObject]@{
        Item = "Windows Performance Recorder"
        Path = Join-Path $WptPath "wpr.exe"
    }

    [PSCustomObject]@{
        Item = "NetExt"
        Path = Join-Path $Paths.ExtX64 "NetExt"
    }

    [PSCustomObject]@{
        Item = "SwishDbgExt"
        Path = Join-Path $Paths.ExtX64 "SwishDbgExt"
    }

    [PSCustomObject]@{
        Item = "MEX x64"
        Path = Join-Path $Paths.ExtX64 "MEX\mex.dll"
    }

    [PSCustomObject]@{
        Item = "MEX x86"
        Path = Join-Path $Paths.ExtX86 "MEX\mex.dll"
    }
) |
Select-Object `
    Item,
    Path,
    @{
        Name = "Instalado"
        Expression = {
            Test-Path -LiteralPath $_.Path
        }
    }

$Validation | Format-Table -AutoSize

$Validation |
    Export-Csv `
        -LiteralPath (Join-Path $Paths.Logs "Validation.csv") `
        -NoTypeInformation `
        -Encoding UTF8

# ---------------------------------------------------------------------
# README FINAL
# ---------------------------------------------------------------------

$Readme = @"
ESTAÇÃO DE TROUBLESHOOTING WINDOWS
==================================

Diretório principal:
$Root

Dumps:
$($Paths.Dumps)

Cache de símbolos:
$($Paths.Symbols)

Símbolos privados:
$($Paths.PrivateSymbols)

Extensões x64:
$($Paths.ExtX64)

Extensões x86:
$($Paths.ExtX86)

Extensões ARM64:
$($Paths.ExtArm64)

Comandos iniciais:
$InitialCommandsFile

Guia do MEX:
$($Paths.Commands)\03-MEX.txt

Relatório SHA-256:
$($Paths.Logs)\SHA256.csv

Relatório Authenticode:
$($Paths.Logs)\Authenticode.csv

Validação:
$($Paths.Logs)\Validation.csv

PRIMEIRA ANÁLISE
================

1. Abra um arquivo DMP no WinDbg.

2. Execute:

.sympath $SymbolPath
.reload /f
!analyze -v

3. Para um crash de aplicativo:

.ecxr
r
kv
~* kv
!peb
!teb
!handle 0 3
!heap -s
!address -summary

4. Para um BSOD:

!analyze -v
.bugcheck
!thread
!process 0 7
!locks
!irpfind
!blackboxbsd
!blackboxntfs
!blackboxpnp

5. Para .NET Framework:

.loadby sos clr
!threads
!clrstack
!dumpheap -stat
!syncblk
!finalizequeue

6. Para .NET moderno:

.loadby sos coreclr
!threads
!clrstack
!dumpheap -stat

7. Para carregar o MEX em um dump/processo x64:

.load C:\Dbg\Extensions\x64\MEX\mex.dll
.chain
!mex.help

Comandos MEX úteis:

!mex.us
!mex.dae
!mex.mthreads
!mex.clrstack2

Após a instalação, feche e abra novamente o ISE, PowerShell e WinDbg
para garantir que todas as variáveis e entradas de PATH sejam recarregadas.
"@

Set-Content `
    -LiteralPath (Join-Path $Root "README.txt") `
    -Value $Readme `
    -Encoding UTF8

Write-Step "INSTALAÇÃO CONCLUÍDA"

Write-Host ""
Write-Host "Diretório principal: $Root" -ForegroundColor Green
Write-Host "Dumps: $($Paths.Dumps)" -ForegroundColor Green
Write-Host "Símbolos: $($Paths.Symbols)" -ForegroundColor Green
Write-Host "Comandos: $InitialCommandsFile" -ForegroundColor Green
Write-Host "README: $Root\README.txt" -ForegroundColor Green
Write-Host ""
Write-Host "Feche e abra novamente o ISE e o WinDbg." -ForegroundColor Yellow
Write-Host ""

if ($TranscriptAtivo) {
    try {
        Stop-Transcript | Out-Null
    }
    catch {
    }
}