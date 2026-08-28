# DumpCheck for Windows

DumpCheck is a PowerShell toolkit for preparing a Windows dump-analysis workstation, capturing process dumps, and producing reproducible triage reports with CDB/WinDbg.

The repository remains PowerShell-first and supports Windows PowerShell 5.1. The optional WinForms GUI (`DumpCheck-GUI.ps1`) runs each workflow independently and displays live output in the application.

## Features

- Validate prerequisites for installation, live capture, and analysis.
- Download and install the supported toolchain from the GUI or the command line.
- Browse running processes and capture a full dump from a selected PID in real time.
- Automatically analyze a newly captured dump, or analyze an existing dump/folder.
- Configure or disable WER `LocalDumps` for a specific executable.
- Generate full debugger output, structured JSON, and readable Markdown reports.
- Use Microsoft symbol servers and optional private application symbols.
- Validate the Microsoft Authenticode signature of ProcDump before capture.
- Record extension source URLs, versions, architectures, hashes, and signature status.

## Requirements

- Windows 10/11 or Windows Server with Windows PowerShell 5.1 or PowerShell 7+.
- Administrator rights for installing tools, installing the Windows SDK, and changing WER settings.
- Internet access for `winget`, Microsoft symbols, and optional extension downloads.
- The installer uses `winget`, 7-Zip, and the official Windows SDK bootstrapper.

## Quick start

Open an elevated PowerShell window in the repository directory:

```powershell
Set-ExecutionPolicy -Scope Process Bypass
.\Install-DumpCheck.ps1
```

Launch the GUI:

```powershell
.\DumpCheck-GUI.ps1
```

The GUI starts by validating the environment. Use **Install / repair tools** to download and install missing prerequisites. If the GUI is not elevated, the installer or WER configuration is started in a separate elevated PowerShell window.

The default working directory is `C:\Dbg`:

- `C:\Dbg\Bin` — installed scripts;
- `C:\Dbg\Dumps` — captured dumps;
- `C:\Dbg\Reports` — analysis reports;
- `C:\Dbg\Symbols` — Microsoft symbol cache;
- `C:\Dbg\Logs` — installer and extension inventory logs.

## Command-line installation

The installer downloads and installs:

- modern WinDbg and the Sysinternals Suite through `winget`;
- CDB, KD, DumpChk, Application Verifier, and Windows Performance Toolkit through the official Windows SDK;
- Visual C++ runtimes, DebugDiag, PerfView, Dependencies, and 7-Zip when available in `winget`;
- official .NET diagnostic tools: `dotnet-sos`, `dotnet-dump`, `dotnet-gcdump`, `dotnet-trace`, `dotnet-counters`, and `dotnet-stack`;
- Microsoft MEX from `https://aka.ms/mex`, after validating its signature;
- NetExt and SwishDbgExt from the maintainers' GitHub releases by default.

Useful options:

```powershell
# Omit community extensions.
.\Install-DumpCheck.ps1 -SkipCommunityExtensions

# Skip the SDK if the Windows debugging tools are already installed.
.\Install-DumpCheck.ps1 -SkipSdk

# Skip the .NET global tools.
.\Install-DumpCheck.ps1 -SkipDotNetTools

# Configure global WER LocalDumps (use only when intentionally required).
.\Install-DumpCheck.ps1 -EnableGlobalLocalDumps
```

The installer does not enable global dumps by default. Full dumps may contain credentials, tokens, personal data, and other secrets present in process memory.

## Validate prerequisites

```powershell
.\Test-DumpCheckPrerequisites.ps1

# Machine-readable output for automation.
.\Test-DumpCheckPrerequisites.ps1 -AsJson
```

The check reports failures and warnings separately. CDB is required for analysis, ProcDump with a valid Microsoft signature is required for live capture, and 7-Zip/`winget` are required by the full installer. The .NET SDK is optional unless .NET diagnostic tools are needed.

## Capture a dump

Capture an existing process by PID:

```powershell
.\Capture-Dump.ps1 -ProcessId 1234 -Trigger Now
```

Wait for a process to start and capture its first unhandled exception:

```powershell
.\Capture-Dump.ps1 -ProcessName app.exe -Trigger Crash -Wait
```

Capture hangs or repeated high-CPU samples:

```powershell
.\Capture-Dump.ps1 -ProcessId 1234 -Trigger Hang
.\Capture-Dump.ps1 -ProcessId 1234 -Trigger Cpu -CpuThreshold 80 -Seconds 10 -Count 3
```

The wrapper refuses to run ProcDump unless its Authenticode signature is valid and the signer is Microsoft.

## Analyze a dump

```powershell
.\Analyze-Dump.ps1 -DumpPath C:\Dbg\Dumps\app.dmp -OutputDirectory C:\Dbg\Reports
```

Use private symbols when available:

```powershell
.\Analyze-Dump.ps1 `
  -DumpPath C:\Dbg\Dumps\app.dmp `
  -PrivateSymbols C:\Build\Symbols `
  -OutputDirectory C:\Dbg\Reports `
  -Force
```

Analyze every dump below a folder:

```powershell
.\Analyze-DumpFolder.ps1 -Path C:\Dbg\Dumps -OutputDirectory C:\Dbg\Reports -Recurse
```

For each dump, DumpCheck creates:

- `*.windbg.txt` — complete, auditable debugger output;
- `*.json` — structured fields, dump hash, suspect, and confidence;
- `*.md` — a readable triage report with evidence and caveats;
- `index.csv` and `index.json` for folder analysis.

The report is triage, not proof of root cause. `Probably caused by`, `IMAGE_NAME`, and the failure bucket can identify where corruption surfaced rather than what caused it. Confirm conclusions with symbols, stacks, exception context, binary versions, and system history.

## Configure WER LocalDumps

Configure only the executable under investigation:

```powershell
.\Set-LocalDumps.ps1 -Executable app.exe -DumpType Full -DumpCount 10
```

Disable the configuration again:

```powershell
.\Set-LocalDumps.ps1 -Executable app.exe -Disable
```

Using `-Executable '*'` configures every application and emits a warning. Treat `C:\Dbg\Dumps` and generated reports as sensitive data.

## Security and provenance

The installer downloads files only over HTTPS. Microsoft-provided executables are checked with Authenticode before use. Community extensions are DLLs loaded into the debugger process; they may not be Authenticode-signed. Their release URL, version, architecture, SHA-256, signature status, and signer are recorded in `C:\Dbg\Logs\extensions.csv` and `extensions.json`.

The legacy reference installer `Instalar-WinDbg-Completo-com-MEX.ps1` is retained for historical comparison. New workflows use the smaller, auditable scripts described above.

## Troubleshooting

- **CDB or ProcDump is missing:** run the installer as Administrator, then refresh the GUI prerequisites.
- **Symbols do not load:** verify access to `https://msdl.microsoft.com/download/symbols` and provide private symbols with `-PrivateSymbols` when required.
- **The dump is too small:** capture a full dump with `-ma`; minidumps may not contain the heap or pages needed for diagnosis.
- **The application is x86:** use a debugger and extension built for the same architecture as the dump/process.
- **The report is inconclusive:** inspect the `*.windbg.txt` file for symbol errors, then review the stack and exception context manually.

## Verified references

- [Install WinDbg](https://learn.microsoft.com/windows-hardware/drivers/debugger/)
- [Windows debugging symbols](https://learn.microsoft.com/windows-hardware/drivers/debugger/symbols)
- [`!analyze` command](https://learn.microsoft.com/windows-hardware/drivers/debuggercmds/-analyze)
- [ProcDump — Sysinternals](https://learn.microsoft.com/sysinternals/downloads/procdump)
- [WER LocalDumps](https://learn.microsoft.com/windows/win32/wer/wer-settings)
- [.NET diagnostics](https://learn.microsoft.com/dotnet/core/diagnostics/)
- [SOS debugging extension](https://learn.microsoft.com/dotnet/core/diagnostics/sos-debugging-extension)
- [NetExt](https://github.com/rodneyviana/netext)
- [SwishDbgExt](https://github.com/MagnetForensics/SwishDbgExt)
