Set-StrictMode -Version 2.0

function Test-DumpCheckAdministrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Resolve-DumpCheckProcDump {
    [CmdletBinding()]
    param([string]$ProcDumpPath)

    $candidates = @()
    if ($ProcDumpPath) { $candidates += $ProcDumpPath }
    $command = Get-Command procdump64.exe, procdump.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { $candidates += $command.Source }
    $candidates += @(
        'C:\Program Files\SysinternalsSuite\procdump64.exe',
        'C:\Program Files\SysinternalsSuite\procdump.exe',
        'C:\Program Files (x86)\SysinternalsSuite\procdump.exe'
    )

    $result = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
    if (-not $result) { return $null }
    return (Resolve-Path -LiteralPath $result).Path
}

function Resolve-DumpCheckSevenZip {
    $command = Get-Command 7z.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    $candidates = @()
    if ($command) { $candidates += $command.Source }
    $candidates += @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')
    $result = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_ -PathType Leaf) } | Select-Object -First 1
    if (-not $result) { return $null }
    return (Resolve-Path -LiteralPath $result).Path
}

function Test-DumpCheckWritableDirectory {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Path)

    $probe = $null
    try {
        New-Item -Path $Path -ItemType Directory -Force -ErrorAction Stop | Out-Null
        $probe = Join-Path $Path ('.dumpcheck-write-test-' + [guid]::NewGuid().ToString('N'))
        Set-Content -LiteralPath $probe -Value 'DumpCheck' -Encoding ASCII -ErrorAction Stop
        return $true
    } catch {
        return $false
    } finally {
        if ($probe) { Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue }
    }
}

function Get-DumpCheckPrerequisites {
    [CmdletBinding()]
    param([string]$Root = 'C:\Dbg')

    $items = New-Object System.Collections.Generic.List[object]
    function Add-Check {
        param([string]$Name,[string]$Status,[string]$Scope,[string]$Details,[string]$Path)
        $items.Add([pscustomobject]@{
            Name = $Name
            Status = $Status
            Scope = $Scope
            Details = $Details
            Path = $Path
        })
    }

    $platformIsWindows = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
    Add-Check 'Windows' ($(if ($platformIsWindows) { 'Pass' } else { 'Fail' })) 'All features' ($(if ($platformIsWindows) { 'Windows was detected.' } else { 'DumpCheck requires Windows.' })) $null

    $psVersion = $PSVersionTable.PSVersion.ToString()
    $psSupported = $PSVersionTable.PSVersion.Major -ge 5
    Add-Check 'PowerShell' ($(if ($psSupported) { 'Pass' } else { 'Fail' })) 'All features' ("PowerShell $psVersion") $PSHOME

    $isAdmin = Test-DumpCheckAdministrator
    Add-Check 'Administrator session' ($(if ($isAdmin) { 'Pass' } else { 'Warning' })) 'Install / WER' ($(if ($isAdmin) { 'The current session is elevated.' } else { 'Run as Administrator to install tools or change WER settings.' })) $null

    $winget = Get-Command winget.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    Add-Check 'winget' ($(if ($winget) { 'Pass' } else { 'Fail' })) 'Installation' ($(if ($winget) { 'Microsoft App Installer is available.' } else { 'Install or update App Installer from Microsoft Store.' })) $(if ($winget) { $winget.Source } else { $null })

    try {
        $cdb = Resolve-DumpCheckCdb
        Add-Check 'CDB debugger' 'Pass' 'Dump analysis' 'cdb.exe is available.' $cdb
    } catch {
        Add-Check 'CDB debugger' 'Fail' 'Dump analysis' $_.Exception.Message $null
    }

    $procdump = Resolve-DumpCheckProcDump
    if ($procdump) {
        $signature = Get-AuthenticodeSignature -LiteralPath $procdump
        $signed = $signature.Status -eq 'Valid' -and $signature.SignerCertificate -and $signature.SignerCertificate.Subject -match 'Microsoft'
        Add-Check 'ProcDump' ($(if ($signed) { 'Pass' } else { 'Fail' })) 'Live dump capture' ($(if ($signed) { 'A valid Microsoft Authenticode signature was found.' } else { "The Microsoft signature is invalid or missing: $($signature.Status)." })) $procdump
    } else {
        Add-Check 'ProcDump' 'Fail' 'Live dump capture' 'ProcDump was not found. Run the installer.' $null
    }

    $sevenZip = Resolve-DumpCheckSevenZip
    Add-Check '7-Zip' ($(if ($sevenZip) { 'Pass' } else { 'Fail' })) 'Installation' ($(if ($sevenZip) { '7-Zip is available for package extraction.' } else { 'Install 7-Zip to support the full installer.' })) $sevenZip

    $dotnet = Get-Command dotnet.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    Add-Check '.NET SDK' ($(if ($dotnet) { 'Pass' } else { 'Warning' })) '.NET diagnostics' ($(if ($dotnet) { 'dotnet.exe is available.' } else { 'Optional: install a .NET SDK to use dotnet diagnostic tools.' })) $(if ($dotnet) { $dotnet.Source } else { $null })

    foreach ($folder in @(
        [pscustomobject]@{ Name = 'Dump folder'; Path = (Join-Path $Root 'Dumps'); Scope = 'Capture' },
        [pscustomobject]@{ Name = 'Report folder'; Path = (Join-Path $Root 'Reports'); Scope = 'Analysis' },
        [pscustomobject]@{ Name = 'Symbol cache'; Path = (Join-Path $Root 'Symbols'); Scope = 'Analysis' }
    )) {
        $writable = Test-DumpCheckWritableDirectory -Path $folder.Path
        Add-Check $folder.Name ($(if ($writable) { 'Pass' } else { 'Fail' })) $folder.Scope ($(if ($writable) { 'The directory is available and writable.' } else { 'The directory could not be created or written.' })) $folder.Path
    }

    return $items.ToArray()
}

function Resolve-DumpCheckCdb {
    [CmdletBinding()]
    param([string]$CdbPath)

    $candidates = @()
    if ($CdbPath) { $candidates += $CdbPath }
    $command = Get-Command cdb.exe -ErrorAction SilentlyContinue
    if ($command) { $candidates += $command.Source }
    $candidates += @(
        'C:\Program Files (x86)\Windows Kits\10\Debuggers\x64\cdb.exe',
        'C:\Program Files (x86)\Windows Kits\10\Debuggers\x86\cdb.exe',
        'C:\Program Files (x86)\Windows Kits\10\Debuggers\arm64\cdb.exe'
    )

    $result = $candidates | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    if (-not $result) {
        throw 'cdb.exe was not found. Run .\Install-DumpCheck.ps1 as Administrator.'
    }
    return (Resolve-Path -LiteralPath $result).Path
}

function Get-DumpCheckField {
    param([string]$Text, [string[]]$Names)
    foreach ($name in $Names) {
        $match = [regex]::Match($Text, "(?im)^\s*" + [regex]::Escape($name) + "\s*:\s*(.+?)\s*$")
        if ($match.Success) { return $match.Groups[1].Value.Trim() }
    }
    return $null
}

function ConvertFrom-DumpCheckOutput {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Text, [Parameter(Mandatory=$true)][string]$DumpPath)

    $fields = [ordered]@{
        DumpPath        = $DumpPath
        AnalyzedAt      = (Get-Date).ToString('o')
        AnalysisStatus  = 'Completed'
        DumpKind        = 'Unknown'
        ProcessName     = Get-DumpCheckField $Text @('PROCESS_NAME')
        BugCheckCode    = Get-DumpCheckField $Text @('BUGCHECK_CODE')
        BugCheckName    = Get-DumpCheckField $Text @('BUGCHECK_STR')
        ExceptionCode   = Get-DumpCheckField $Text @('EXCEPTION_CODE')
        ExceptionText   = Get-DumpCheckField $Text @('ERROR_CODE')
        FailureBucketId = Get-DumpCheckField $Text @('FAILURE_BUCKET_ID','DEFAULT_BUCKET_ID')
        FailureHash     = Get-DumpCheckField $Text @('FAILURE_ID_HASH')
        ImageName       = Get-DumpCheckField $Text @('IMAGE_NAME')
        ModuleName      = Get-DumpCheckField $Text @('MODULE_NAME')
        SymbolName      = Get-DumpCheckField $Text @('SYMBOL_NAME')
        ProbablyCausedBy = $null
        Suspect         = $null
        Confidence      = 'Low'
        Notes           = @()
    }

    $caused = [regex]::Match($Text, '(?im)^Probably caused by\s*:\s*(.+?)\s*$')
    if ($caused.Success) { $fields.ProbablyCausedBy = $caused.Groups[1].Value.Trim() }

    if ($fields.BugCheckCode -or $fields.BugCheckName -or $Text -match '(?im)^BugCheck\s+[0-9a-f]+') {
        $fields.DumpKind = 'Kernel/BSOD'
    } elseif ($fields.ExceptionCode -or $fields.ProcessName -or $Text -match '(?im)ExceptionAddress:') {
        $fields.DumpKind = 'UserMode'
    }

    $fields.Suspect = @($fields.ProbablyCausedBy, $fields.ImageName, $fields.ModuleName, $fields.SymbolName) |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1

    if ($fields.ProbablyCausedBy -and $fields.FailureBucketId -and ($fields.ImageName -or $fields.ModuleName)) {
        $fields.Confidence = 'High'
    } elseif ($fields.Suspect -and ($fields.FailureBucketId -or $fields.ExceptionCode -or $fields.BugCheckCode)) {
        $fields.Confidence = 'Medium'
    }

    if (-not $fields.Suspect) { $fields.Notes += 'No suspicious module was identified automatically.' }
    if ($Text -match '(?i)(wrong symbols|symbols could not be loaded|mismatched pdb|unable to verify timestamp)') {
        $fields.Notes += 'There are indications of missing or mismatched symbols; the conclusion may be incomplete.'
        if ($fields.Confidence -eq 'High') { $fields.Confidence = 'Medium' }
    }
    if ($fields.Suspect -match '(?i)^(ntkrnlmp|ntoskrnl|kernelbase|kernel32|ntdll|wow64|clr|coreclr)(\.exe|\.dll)?') {
        $fields.Notes += 'The suspect is an infrastructure component; it is often where the failure surfaced, not necessarily the root cause.'
    }
    $fields.Notes += 'The indicated cause is a triage hypothesis and should be confirmed with the stack, exception context, private symbols, and system history.'
    return [pscustomobject]$fields
}

function Write-DumpCheckMarkdown {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Result, [Parameter(Mandatory=$true)][string]$Path, [string]$RawLogPath)

    function Show-Value($value) { if ([string]::IsNullOrWhiteSpace([string]$value)) { 'not identified' } else { [string]$value } }
    $notes = @($Result.Notes | ForEach-Object { '- ' + $_ }) -join "`r`n"
    $content = @"
# Dump analysis report

- Dump: $(Show-Value $Result.DumpPath)
- Analyzed at: $(Show-Value $Result.AnalyzedAt)
- Type: $(Show-Value $Result.DumpKind)
- Process: $(Show-Value $Result.ProcessName)
- Primary suspect: **$(Show-Value $Result.Suspect)**
- Triage confidence: **$(Show-Value $Result.Confidence)**

## Key evidence

- Bugcheck: $(Show-Value $Result.BugCheckName) / $(Show-Value $Result.BugCheckCode)
- Exception: $(Show-Value $Result.ExceptionCode) — $(Show-Value $Result.ExceptionText)
- Failure bucket: $(Show-Value $Result.FailureBucketId)
- Failure hash: $(Show-Value $Result.FailureHash)
- Image: $(Show-Value $Result.ImageName)
- Module: $(Show-Value $Result.ModuleName)
- Symbol: $(Show-Value $Result.SymbolName)
- Probably caused by: $(Show-Value $Result.ProbablyCausedBy)

## Notes

$notes

## Artifacts

- Full debugger output: $(Show-Value $RawLogPath)
- Structured data: $([IO.Path]::ChangeExtension($Path, '.json'))
"@
    Set-Content -LiteralPath $Path -Value $content -Encoding UTF8
}
