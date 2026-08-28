[CmdletBinding()]
param(
    [string]$Root = 'C:\Dbg'
)

$ErrorActionPreference = 'Stop'

if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) {
    throw 'DumpCheck-GUI.ps1 requires Windows.'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

. (Join-Path $PSScriptRoot 'DumpCheck.Common.ps1')

$script:Ui = [ordered]@{
    Form = $null
    LogBox = $null
    StatusLabel = $null
    PrerequisiteGrid = $null
    ProcessList = $null
    SelectedPidLabel = $null
    CaptureOutput = $null
    AutoAnalyze = $null
    DumpPath = $null
    AnalysisOutput = $null
    PrivateSymbols = $null
    AnalysisSummary = $null
    ActionControls = New-Object System.Collections.Generic.List[object]
    Busy = $false
    ActiveJob = $null
    ActiveJobCallback = $null
    PollTimer = $null
    CaptureStartedAt = $null
    PowerShell = $null
    Root = $Root
    CapturePid = $null
}

$script:Ui.PowerShell = if ($PSVersionTable.PSEdition -eq 'Core') {
    Join-Path $PSHOME 'pwsh.exe'
} else {
    Join-Path $PSHOME 'powershell.exe'
}
if (-not (Test-Path -LiteralPath $script:Ui.PowerShell -PathType Leaf)) {
    $script:Ui.PowerShell = (Get-Command powershell.exe -ErrorAction Stop).Source
}

function New-UiFont {
    New-Object System.Drawing.Font('Segoe UI', 9)
}

function ConvertTo-QuotedProcessArgument {
    param([AllowEmptyString()][string]$Value)

    if ($null -eq $Value) { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $escaped = $Value -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Write-UiLog {
    param([AllowEmptyString()][string]$Message)

    if ($null -eq $script:Ui.Form -or $script:Ui.Form.IsDisposed) { return }
    if ($script:Ui.Form.InvokeRequired) {
        $copy = [string]$Message
        $action = [Action]({ Write-UiLog -Message $copy }).GetNewClosure()
        try { [void]$script:Ui.Form.BeginInvoke($action) } catch {}
        return
    }

    if ([string]::IsNullOrWhiteSpace($Message)) { return }
    $script:Ui.LogBox.AppendText(('[{0:HH:mm:ss}] {1}{2}' -f (Get-Date), $Message, [Environment]::NewLine))
    $script:Ui.LogBox.SelectionStart = $script:Ui.LogBox.TextLength
    $script:Ui.LogBox.ScrollToCaret()
}

function Set-UiStatus {
    param([string]$Message)
    if ($script:Ui.Form.InvokeRequired) {
        $copy = $Message
        $action = [Action]({ Set-UiStatus -Message $copy }).GetNewClosure()
        try { [void]$script:Ui.Form.BeginInvoke($action) } catch {}
        return
    }
    $script:Ui.StatusLabel.Text = $Message
}

function Set-UiBusy {
    param([bool]$Busy)
    $script:Ui.Busy = $Busy
    foreach ($control in $script:Ui.ActionControls) {
        $control.Enabled = -not $Busy
    }
    $script:Ui.Form.UseWaitCursor = $Busy
    if (-not $Busy) { $script:Ui.ActiveJob = $null }
}

function Show-UiError {
    param([string]$Message)
    [void][System.Windows.Forms.MessageBox]::Show($script:Ui.Form, $Message, 'DumpCheck', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Error)
    Write-UiLog "ERROR: $Message"
}

function Invoke-GuiScriptAsync {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][string]$ScriptPath,
        [hashtable]$Arguments = @{},
        [scriptblock]$OnCompleted
    )

    if ($script:Ui.Busy) {
        Write-UiLog 'Another operation is already running.'
        return
    }

    try {
        Set-UiBusy -Busy $true
        Set-UiStatus ("Running {0}..." -f (Split-Path -Leaf $ScriptPath))
        $argumentSummary = ($Arguments.GetEnumerator() | Sort-Object Name | ForEach-Object { '-{0} {1}' -f $_.Name, $_.Value }) -join ' '
        Write-UiLog ("Running {0} {1}" -f (Split-Path -Leaf $ScriptPath), $argumentSummary)
        $jobScript = {
            param([string]$Path, [string]$SerializedArguments)
            $ErrorActionPreference = 'Stop'
            Set-Location -LiteralPath (Split-Path -Parent $Path)
            try {
                $ScriptArguments = @{}
                if (-not [string]::IsNullOrWhiteSpace($SerializedArguments)) {
                    $serializedObject = ConvertFrom-Json -InputObject $SerializedArguments
                    foreach ($property in $serializedObject.PSObject.Properties) {
                        $ScriptArguments[$property.Name] = $property.Value
                    }
                }
                & $Path @ScriptArguments 2>&1
                $exitCode = 0
                if ($null -ne $global:LASTEXITCODE) { $exitCode = [int]$global:LASTEXITCODE }
                [pscustomobject]@{ DumpCheckCompletion = $true; ExitCode = $exitCode }
            } catch {
                Write-Output (($_ | Out-String).TrimEnd())
                [pscustomobject]@{ DumpCheckCompletion = $true; ExitCode = 1 }
            }
        }
        $script:Ui.ActiveJobCallback = $OnCompleted
        $serializedArguments = ConvertTo-Json -InputObject $Arguments -Compress
        $script:Ui.ActiveJob = Start-Job -ScriptBlock $jobScript -ArgumentList @($ScriptPath, $serializedArguments)
        $script:Ui.PollTimer.Start()
        return $script:Ui.ActiveJob
    } catch {
        Set-UiBusy -Busy $false
        throw
    }
}

function Update-ActiveGuiJob {
    if (-not $script:Ui.ActiveJob) { return }
    $job = $script:Ui.ActiveJob
    $items = @(Receive-Job -Job $job -ErrorAction SilentlyContinue)
    $completion = $null
    $capturedOutput = New-Object System.Collections.Generic.List[string]
    $capturedErrors = New-Object System.Collections.Generic.List[string]
    foreach ($item in $items) {
        if ($item.PSObject.Properties['DumpCheckCompletion']) {
            $completion = $item
            continue
        }
        $line = [string]$item
        [void]$capturedOutput.Add($line)
        Write-UiLog $line
    }
    if ($job.State -in @('Running','NotStarted')) { return }
    $script:Ui.PollTimer.Stop()
    if (-not $completion) {
        $completion = [pscustomobject]@{ ExitCode = if ($job.State -eq 'Completed') { 0 } else { 1 } }
    }
    $exitCode = [int]$completion.ExitCode
    $callback = $script:Ui.ActiveJobCallback
    $script:Ui.ActiveJob = $null
    $script:Ui.ActiveJobCallback = $null
    Set-UiBusy -Busy $false
    Set-UiStatus ("Operation finished with exit code {0}." -f $exitCode)
    try { Remove-Job -Job $job -Force -ErrorAction SilentlyContinue } catch {}
    if ($callback) { & $callback $exitCode $capturedOutput.ToArray() $capturedErrors.ToArray() }
}

function Start-ElevatedGuiScript {
    param([Parameter(Mandatory=$true)][string]$ScriptPath,[object]$Arguments = @())

    $argumentParts = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (ConvertTo-QuotedProcessArgument $ScriptPath))
    if ($Arguments -is [hashtable]) {
        foreach ($entry in ($Arguments.GetEnumerator() | Sort-Object Name)) {
            if ($entry.Value -is [bool]) {
                if ($entry.Value) { $argumentParts += ('-' + $entry.Key) }
                else { $argumentParts += ('-' + $entry.Key + ':$false') }
            } elseif ($null -ne $entry.Value) {
                $argumentParts += ConvertTo-QuotedProcessArgument ('-' + $entry.Key)
                $argumentParts += ConvertTo-QuotedProcessArgument ([string]$entry.Value)
            }
        }
    } else {
        foreach ($argument in $Arguments) {
            if ($null -ne $argument) { $argumentParts += ConvertTo-QuotedProcessArgument ([string]$argument) }
        }
    }
    try {
        Start-Process -FilePath $script:Ui.PowerShell -Verb RunAs -ArgumentList ($argumentParts -join ' ') -WorkingDirectory $PSScriptRoot | Out-Null
        Write-UiLog ("Started elevated {0}." -f (Split-Path -Leaf $ScriptPath))
        Set-UiStatus 'An elevated PowerShell window is running.'
    } catch {
        Show-UiError $_.Exception.Message
    }
}

function Update-PrerequisiteGrid {
    param([object[]]$Checks)

    $grid = $script:Ui.PrerequisiteGrid
    $grid.Rows.Clear()
    foreach ($check in $Checks) {
        $rowIndex = $grid.Rows.Add()
        $row = $grid.Rows[$rowIndex]
        $row.Cells['Name'].Value = $check.Name
        $row.Cells['Status'].Value = $check.Status
        $row.Cells['Scope'].Value = $check.Scope
        $row.Cells['Details'].Value = $check.Details
        $row.Cells['Path'].Value = $check.Path
        switch ($check.Status) {
            'Pass' { $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::DarkGreen }
            'Warning' { $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::DarkOrange }
            'Fail' { $row.DefaultCellStyle.ForeColor = [System.Drawing.Color]::DarkRed }
        }
    }
    $failCount = @($Checks | Where-Object Status -eq 'Fail').Count
    $warningCount = @($Checks | Where-Object Status -eq 'Warning').Count
    Set-UiStatus ("Prerequisites refreshed: {0} failure(s), {1} warning(s)." -f $failCount, $warningCount)
}

function Refresh-Prerequisites {
    try {
        $scriptPath = Join-Path $PSScriptRoot 'Test-DumpCheckPrerequisites.ps1'
        Invoke-GuiScriptAsync -ScriptPath $scriptPath -Arguments @{ Root = $script:Ui.Root; AsJson = $true } -OnCompleted {
            param($exitCode, $stdout, $stderr)
            $json = $stdout -join [Environment]::NewLine
            try {
                $checks = @(ConvertFrom-Json -InputObject $json)
                Update-PrerequisiteGrid -Checks $checks
            } catch {
                Show-UiError ("Could not parse prerequisite results. $($_.Exception.Message)")
            }
        } | Out-Null
    } catch {
        Show-UiError $_.Exception.Message
    }
}

function Refresh-ProcessList {
    $list = $script:Ui.ProcessList
    $list.BeginUpdate()
    try {
        $list.Items.Clear()
        $processes = @(Get-Process | Sort-Object ProcessName, Id)
        foreach ($process in $processes) {
            $name = if ([string]::IsNullOrWhiteSpace($process.ProcessName)) { '<unknown>' } else { $process.ProcessName + '.exe' }
            $title = ''
            try { $title = $process.MainWindowTitle } catch {}
            $item = New-Object System.Windows.Forms.ListViewItem($name)
            [void]$item.SubItems.Add([string]$process.Id)
            [void]$item.SubItems.Add($title)
            $item.Tag = $process.Id
            [void]$list.Items.Add($item)
        }
        Set-UiStatus ("Loaded {0} running processes." -f $processes.Count)
        Write-UiLog ("Loaded {0} running processes." -f $processes.Count)
    } catch {
        Show-UiError $_.Exception.Message
    } finally {
        $list.EndUpdate()
    }
}

function Get-RecentDump {
    param([string]$Directory,[datetime]$StartedAt)
    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) { return $null }
    return Get-ChildItem -LiteralPath $Directory -File | Where-Object {
        $_.Extension -match '(?i)^\.(dmp|mdmp|hdmp)$' -and $_.LastWriteTime -ge $StartedAt.AddSeconds(-2)
    } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
}

function Show-AnalysisResult {
    param([string]$DumpPath,[string]$OutputDirectory)

    $candidate = $null
    if (Test-Path -LiteralPath $OutputDirectory -PathType Container) {
        foreach ($jsonFile in (Get-ChildItem -LiteralPath $OutputDirectory -Filter '*.json' -File | Sort-Object LastWriteTime -Descending)) {
            try { $result = Get-Content -LiteralPath $jsonFile.FullName -Raw | ConvertFrom-Json } catch { continue }
            if ($result.DumpPath -eq $DumpPath) {
                $candidate = [pscustomobject]@{ File = $jsonFile; Result = $result }
                break
            }
        }
    }
    if (-not $candidate) {
        Write-UiLog 'Analysis completed, but no matching JSON result was found.'
        return
    }

    $result = $candidate.Result
    $markdown = [IO.Path]::ChangeExtension($candidate.File.FullName, '.md')
    $summary = @(
        'Analysis completed',
        "Dump: $($result.DumpPath)",
        "Type: $($result.DumpKind)",
        "Process: $($result.ProcessName)",
        "Primary suspect: $($result.Suspect)",
        "Triage confidence: $($result.Confidence)",
        "Exception: $($result.ExceptionCode)",
        "Failure bucket: $($result.FailureBucketId)",
        "JSON result: $($candidate.File.FullName)",
        "Markdown report: $markdown"
    ) -join [Environment]::NewLine
    $script:Ui.AnalysisSummary.Text = $summary
    Write-UiLog $summary
}

function Start-DumpAnalysis {
    param([string]$DumpPath)

    if (-not $DumpPath -or -not (Test-Path -LiteralPath $DumpPath -PathType Leaf)) {
        Show-UiError 'Select an existing dump file first.'
        return
    }
    $outputDirectory = $script:Ui.AnalysisOutput.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($outputDirectory)) {
        Show-UiError 'Enter an analysis output directory.'
        return
    }
    $arguments = @{ DumpPath = (Resolve-Path -LiteralPath $DumpPath).Path; OutputDirectory = $outputDirectory; SymbolCache = (Join-Path $script:Ui.Root 'Symbols'); Force = $true }
    if (-not [string]::IsNullOrWhiteSpace($script:Ui.PrivateSymbols.Text)) {
        $arguments.PrivateSymbols = $script:Ui.PrivateSymbols.Text.Trim()
    }
    $script:Ui.DumpPath.Text = (Resolve-Path -LiteralPath $DumpPath).Path
    try {
        Invoke-GuiScriptAsync -ScriptPath (Join-Path $PSScriptRoot 'Analyze-Dump.ps1') -Arguments $arguments -OnCompleted {
            param($exitCode, $stdout, $stderr)
            if ($exitCode -eq 0) {
                Show-AnalysisResult -DumpPath $script:Ui.DumpPath.Text -OutputDirectory $script:Ui.AnalysisOutput.Text.Trim()
            } else {
                Write-UiLog 'Dump analysis failed. Review the activity log and the debugger output.'
            }
        } | Out-Null
    } catch {
        Show-UiError $_.Exception.Message
    }
}

function New-LabeledTextBox {
    param([System.Windows.Forms.Control]$Parent,[string]$LabelText,[string]$Value,[int]$Top,[int]$Width = 400)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = $LabelText
    $label.AutoSize = $true
    $label.Location = New-Object System.Drawing.Point(12, $Top)
    $Parent.Controls.Add($label)
    $box = New-Object System.Windows.Forms.TextBox
    $box.Text = $Value
    $box.Location = New-Object System.Drawing.Point(12, ($Top + 22))
    $box.Width = $Width
    $box.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $Parent.Controls.Add($box)
    return $box
}

$form = New-Object System.Windows.Forms.Form
$form.Text = 'DumpCheck for Windows'
$form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
$form.Size = New-Object System.Drawing.Size(1200, 820)
$form.MinimumSize = New-Object System.Drawing.Size(980, 680)
$form.Font = New-UiFont
$script:Ui.Form = $form

$header = New-Object System.Windows.Forms.Panel
$header.Dock = [System.Windows.Forms.DockStyle]::Top
$header.Height = 52
$header.Padding = New-Object System.Windows.Forms.Padding(12, 8, 12, 8)
$title = New-Object System.Windows.Forms.Label
$title.Text = 'DumpCheck | Windows dump capture and triage'
$title.Font = New-Object System.Drawing.Font('Segoe UI Semibold', 12)
$title.AutoSize = $true
$title.Location = New-Object System.Drawing.Point(12, 14)
$header.Controls.Add($title)
$refreshButton = New-Object System.Windows.Forms.Button
$refreshButton.Text = 'Refresh prerequisites'
$refreshButton.Width = 150
$refreshButton.Height = 30
$refreshButton.Location = New-Object System.Drawing.Point(730, 9)
$refreshButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$header.Controls.Add($refreshButton)
$installButton = New-Object System.Windows.Forms.Button
$installButton.Text = 'Install / repair tools'
$installButton.Width = 150
$installButton.Height = 30
$installButton.Location = New-Object System.Drawing.Point(890, 9)
$installButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$header.Controls.Add($installButton)
$script:Ui.ActionControls.Add($refreshButton)
$script:Ui.ActionControls.Add($installButton)

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Dock = [System.Windows.Forms.DockStyle]::Fill

$prereqTab = New-Object System.Windows.Forms.TabPage
$prereqTab.Text = 'Prerequisites'
$prereqIntro = New-Object System.Windows.Forms.Label
$prereqIntro.Text = 'Validate the tools required for installation, live capture, and dump analysis. Warnings identify optional or elevated-only capabilities.'
$prereqIntro.AutoSize = $true
$prereqIntro.Location = New-Object System.Drawing.Point(12, 12)
$prereqTab.Controls.Add($prereqIntro)
$prereqGrid = New-Object System.Windows.Forms.DataGridView
$prereqGrid.Name = 'PrerequisitesGrid'
$prereqGrid.Location = New-Object System.Drawing.Point(12, 42)
$prereqGrid.Size = New-Object System.Drawing.Size(1140, 580)
$prereqGrid.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$prereqGrid.ReadOnly = $true
$prereqGrid.AllowUserToAddRows = $false
$prereqGrid.AllowUserToDeleteRows = $false
$prereqGrid.RowHeadersVisible = $false
$prereqGrid.SelectionMode = [System.Windows.Forms.DataGridViewSelectionMode]::FullRowSelect
$prereqGrid.AutoSizeRowsMode = [System.Windows.Forms.DataGridViewAutoSizeRowsMode]::AllCells
$prereqGrid.BackgroundColor = [System.Drawing.SystemColors]::Window
foreach ($column in @(
    [pscustomobject]@{ Name = 'Name'; Header = 'Check'; Width = 145 },
    [pscustomobject]@{ Name = 'Status'; Header = 'Status'; Width = 80 },
    [pscustomobject]@{ Name = 'Scope'; Header = 'Used by'; Width = 150 },
    [pscustomobject]@{ Name = 'Details'; Header = 'Details'; Width = 470 },
    [pscustomobject]@{ Name = 'Path'; Header = 'Path'; Width = 280 }
)) {
    $gridColumn = New-Object System.Windows.Forms.DataGridViewTextBoxColumn
    $gridColumn.Name = $column.Name
    $gridColumn.HeaderText = $column.Header
    $gridColumn.Width = $column.Width
    [void]$prereqGrid.Columns.Add($gridColumn)
}
$prereqTab.Controls.Add($prereqGrid)
$script:Ui.PrerequisiteGrid = $prereqGrid

$captureTab = New-Object System.Windows.Forms.TabPage
$captureTab.Text = 'Live capture'
$captureSplit = New-Object System.Windows.Forms.SplitContainer
$captureSplit.Dock = [System.Windows.Forms.DockStyle]::Fill
$captureSplit.Orientation = [System.Windows.Forms.Orientation]::Vertical
$captureSplit.SplitterDistance = 650
$captureSplit.Panel1MinSize = 420
$captureTab.Controls.Add($captureSplit)
$processToolbar = New-Object System.Windows.Forms.FlowLayoutPanel
$processToolbar.Dock = [System.Windows.Forms.DockStyle]::Top
$processToolbar.Height = 38
$processToolbar.Padding = New-Object System.Windows.Forms.Padding(8, 6, 8, 4)
$processRefreshButton = New-Object System.Windows.Forms.Button
$processRefreshButton.Text = 'Refresh processes'
$processRefreshButton.Width = 125
$processToolbar.Controls.Add($processRefreshButton)
$processHint = New-Object System.Windows.Forms.Label
$processHint.Text = 'Select a running process, then capture a full dump.'
$processHint.AutoSize = $true
$processHint.Padding = New-Object System.Windows.Forms.Padding(8, 7, 0, 0)
$processToolbar.Controls.Add($processHint)
$captureSplit.Panel1.Controls.Add($processToolbar)
$processList = New-Object System.Windows.Forms.ListView
$processList.View = [System.Windows.Forms.View]::Details
$processList.FullRowSelect = $true
$processList.HideSelection = $false
$processList.GridLines = $true
$processList.Dock = [System.Windows.Forms.DockStyle]::Fill
[void]$processList.Columns.Add('Process', 210)
[void]$processList.Columns.Add('PID', 80)
[void]$processList.Columns.Add('Window title', 320)
$captureSplit.Panel1.Controls.Add($processList)
$script:Ui.ProcessList = $processList

$capturePanel = New-Object System.Windows.Forms.Panel
$capturePanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$captureSplit.Panel2.Controls.Add($capturePanel)
$captureSelected = New-Object System.Windows.Forms.Label
$captureSelected.Text = 'Selected PID: none'
$captureSelected.AutoSize = $true
$captureSelected.Location = New-Object System.Drawing.Point(12, 14)
$capturePanel.Controls.Add($captureSelected)
$script:Ui.SelectedPidLabel = $captureSelected
$captureOutput = New-LabeledTextBox -Parent $capturePanel -LabelText 'Dump output directory' -Value (Join-Path $Root 'Dumps') -Top 42 -Width 440
$script:Ui.CaptureOutput = $captureOutput
$autoAnalyze = New-Object System.Windows.Forms.CheckBox
$autoAnalyze.Text = 'Analyze the captured dump automatically'
$autoAnalyze.AutoSize = $true
$autoAnalyze.Checked = $true
$autoAnalyze.Location = New-Object System.Drawing.Point(12, 112)
$capturePanel.Controls.Add($autoAnalyze)
$script:Ui.AutoAnalyze = $autoAnalyze
$captureButton = New-Object System.Windows.Forms.Button
$captureButton.Text = 'Capture selected process now'
$captureButton.Width = 210
$captureButton.Height = 34
$captureButton.Location = New-Object System.Drawing.Point(12, 145)
$capturePanel.Controls.Add($captureButton)
$script:Ui.ActionControls.Add($processRefreshButton)
$script:Ui.ActionControls.Add($captureButton)

$werGroup = New-Object System.Windows.Forms.GroupBox
$werGroup.Text = 'WER LocalDumps configuration'
$werGroup.Location = New-Object System.Drawing.Point(8, 198)
$werGroup.Size = New-Object System.Drawing.Size(458, 215)
$werGroup.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$capturePanel.Controls.Add($werGroup)
$werExecutable = New-LabeledTextBox -Parent $werGroup -LabelText 'Executable name (for example, app.exe)' -Value '' -Top 20 -Width 425
$werTypeLabel = New-Object System.Windows.Forms.Label
$werTypeLabel.Text = 'Dump type'
$werTypeLabel.AutoSize = $true
$werTypeLabel.Location = New-Object System.Drawing.Point(12, 74)
$werGroup.Controls.Add($werTypeLabel)
$werType = New-Object System.Windows.Forms.ComboBox
$werType.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
[void]$werType.Items.Add('Full')
[void]$werType.Items.Add('Mini')
$werType.SelectedIndex = 0
$werType.Location = New-Object System.Drawing.Point(12, 94)
$werType.Width = 100
$werGroup.Controls.Add($werType)
$werCount = New-LabeledTextBox -Parent $werGroup -LabelText 'Dump count' -Value '10' -Top 74 -Width 110
$werCount.Location = New-Object System.Drawing.Point(135, 96)
$werCountLabel = $werGroup.Controls | Where-Object { $_ -is [System.Windows.Forms.Label] -and $_.Text -eq 'Dump count' } | Select-Object -First 1
if ($werCountLabel) { $werCountLabel.Location = New-Object System.Drawing.Point(135, 74) }
$werConfigureButton = New-Object System.Windows.Forms.Button
$werConfigureButton.Text = 'Configure LocalDumps'
$werConfigureButton.Width = 180
$werConfigureButton.Location = New-Object System.Drawing.Point(12, 155)
$werGroup.Controls.Add($werConfigureButton)
$werDisableButton = New-Object System.Windows.Forms.Button
$werDisableButton.Text = 'Disable for executable'
$werDisableButton.Width = 180
$werDisableButton.Location = New-Object System.Drawing.Point(205, 155)
$werGroup.Controls.Add($werDisableButton)
$script:Ui.ActionControls.Add($werConfigureButton)
$script:Ui.ActionControls.Add($werDisableButton)

$analyzeTab = New-Object System.Windows.Forms.TabPage
$analyzeTab.Text = 'Analyze dump'
$analyzePanel = New-Object System.Windows.Forms.Panel
$analyzePanel.Dock = [System.Windows.Forms.DockStyle]::Fill
$analyzeTab.Controls.Add($analyzePanel)
$dumpPathBox = New-LabeledTextBox -Parent $analyzePanel -LabelText 'Dump file' -Value '' -Top 12 -Width 820
$dumpPathBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$script:Ui.DumpPath = $dumpPathBox
$browseDumpButton = New-Object System.Windows.Forms.Button
$browseDumpButton.Text = 'Browse...'
$browseDumpButton.Width = 100
$browseDumpButton.Location = New-Object System.Drawing.Point(850, 34)
$browseDumpButton.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
$analyzePanel.Controls.Add($browseDumpButton)
$analysisOutputBox = New-LabeledTextBox -Parent $analyzePanel -LabelText 'Analysis output directory' -Value (Join-Path $Root 'Reports') -Top 74 -Width 938
$script:Ui.AnalysisOutput = $analysisOutputBox
$privateSymbolsBox = New-LabeledTextBox -Parent $analyzePanel -LabelText 'Private symbols (optional)' -Value '' -Top 136 -Width 938
$script:Ui.PrivateSymbols = $privateSymbolsBox
$analyzeButton = New-Object System.Windows.Forms.Button
$analyzeButton.Text = 'Analyze selected dump'
$analyzeButton.Width = 175
$analyzeButton.Height = 34
$analyzeButton.Location = New-Object System.Drawing.Point(12, 204)
$analyzePanel.Controls.Add($analyzeButton)
$analyzeFolderButton = New-Object System.Windows.Forms.Button
$analyzeFolderButton.Text = 'Analyze a folder'
$analyzeFolderButton.Width = 150
$analyzeFolderButton.Height = 34
$analyzeFolderButton.Location = New-Object System.Drawing.Point(200, 204)
$analyzePanel.Controls.Add($analyzeFolderButton)
$script:Ui.ActionControls.Add($browseDumpButton)
$script:Ui.ActionControls.Add($analyzeButton)
$script:Ui.ActionControls.Add($analyzeFolderButton)
$summaryGroup = New-Object System.Windows.Forms.GroupBox
$summaryGroup.Text = 'Latest analysis result'
$summaryGroup.Location = New-Object System.Drawing.Point(12, 255)
$summaryGroup.Size = New-Object System.Drawing.Size(1120, 335)
$summaryGroup.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Bottom -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
$analyzePanel.Controls.Add($summaryGroup)
$summaryBox = New-Object System.Windows.Forms.RichTextBox
$summaryBox.ReadOnly = $true
$summaryBox.BackColor = [System.Drawing.SystemColors]::Window
$summaryBox.Dock = [System.Windows.Forms.DockStyle]::Fill
$summaryBox.BorderStyle = [System.Windows.Forms.BorderStyle]::None
$summaryGroup.Controls.Add($summaryBox)
$script:Ui.AnalysisSummary = $summaryBox

[void]$tabs.TabPages.Add($prereqTab)
[void]$tabs.TabPages.Add($captureTab)
[void]$tabs.TabPages.Add($analyzeTab)

$logGroup = New-Object System.Windows.Forms.GroupBox
$logGroup.Text = 'Activity log'
$logGroup.Dock = [System.Windows.Forms.DockStyle]::Bottom
$logGroup.Height = 155
$logBox = New-Object System.Windows.Forms.RichTextBox
$logBox.ReadOnly = $true
$logBox.Dock = [System.Windows.Forms.DockStyle]::Fill
$logBox.BackColor = [System.Drawing.SystemColors]::Window
$logGroup.Controls.Add($logBox)
$script:Ui.LogBox = $logBox
$statusLabel = New-Object System.Windows.Forms.Label
$statusLabel.Text = 'Ready.'
$statusLabel.Dock = [System.Windows.Forms.DockStyle]::Bottom
$statusLabel.Height = 24
$statusLabel.Padding = New-Object System.Windows.Forms.Padding(12, 4, 0, 0)
$script:Ui.StatusLabel = $statusLabel
$pollTimer = New-Object System.Windows.Forms.Timer
$pollTimer.Interval = 200
$pollTimer.Add_Tick({ Update-ActiveGuiJob })
$script:Ui.PollTimer = $pollTimer

$form.Controls.Add($tabs)
$form.Controls.Add($logGroup)
$form.Controls.Add($statusLabel)
$form.Controls.Add($header)

$refreshButton.Add_Click({ Refresh-Prerequisites })
$processRefreshButton.Add_Click({ Refresh-ProcessList })
$installButton.Add_Click({
    $installer = Join-Path $PSScriptRoot 'Install-DumpCheck.ps1'
    if (Test-DumpCheckAdministrator) {
        try {
            Invoke-GuiScriptAsync -ScriptPath $installer -Arguments @{ Root = $script:Ui.Root } -OnCompleted {
                param($exitCode, $stdout, $stderr)
                Write-UiLog ("Installer finished with exit code {0}. Refresh prerequisites to verify the installation." -f $exitCode)
            } | Out-Null
        } catch { Show-UiError $_.Exception.Message }
    } else {
        Start-ElevatedGuiScript -ScriptPath $installer -Arguments @('-Root', $script:Ui.Root)
    }
})
$processList.Add_SelectedIndexChanged({
    if ($processList.SelectedItems.Count -eq 0) {
        $script:Ui.CapturePid = $null
        $script:Ui.SelectedPidLabel.Text = 'Selected PID: none'
        return
    }
    $selected = $processList.SelectedItems[0]
    $script:Ui.CapturePid = [int]$selected.Tag
    $script:Ui.SelectedPidLabel.Text = "Selected PID: $($selected.Tag) ($($selected.SubItems[0].Text))"
})
$captureButton.Add_Click({
    if (-not $script:Ui.CapturePid) { Show-UiError 'Select a running process first.'; return }
    $outputDirectory = $script:Ui.CaptureOutput.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($outputDirectory)) { Show-UiError 'Enter a dump output directory.'; return }
    $script:Ui.CaptureStartedAt = Get-Date
    $autoAnalyzeCapture = $script:Ui.AutoAnalyze.Checked
    try {
        Invoke-GuiScriptAsync -ScriptPath (Join-Path $PSScriptRoot 'Capture-Dump.ps1') -Arguments @{ ProcessId = $script:Ui.CapturePid; Trigger = 'Now'; OutputDirectory = $outputDirectory } -OnCompleted {
            param($exitCode, $stdout, $stderr)
            if ($exitCode -ne 0) { Write-UiLog 'Live capture failed.'; return }
            $dump = Get-RecentDump -Directory $script:Ui.CaptureOutput.Text.Trim() -StartedAt $script:Ui.CaptureStartedAt
            if (-not $dump) { Write-UiLog 'Capture completed, but no new dump file was found.'; return }
            $script:Ui.DumpPath.Text = $dump.FullName
            Write-UiLog "Captured dump: $($dump.FullName)"
            if ($autoAnalyzeCapture) { Start-DumpAnalysis -DumpPath $dump.FullName }
        } | Out-Null
    } catch { Show-UiError $_.Exception.Message }
})
$browseDumpButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.OpenFileDialog
    $dialog.Filter = 'Dump files (*.dmp;*.mdmp;*.hdmp)|*.dmp;*.mdmp;*.hdmp|All files (*.*)|*.*'
    $dialog.Multiselect = $false
    if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:Ui.DumpPath.Text = $dialog.FileName
    }
})
$analyzeButton.Add_Click({ Start-DumpAnalysis -DumpPath $script:Ui.DumpPath.Text.Trim() })
$analyzeFolderButton.Add_Click({
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = 'Select a folder containing dump files.'
    if ($dialog.ShowDialog($form) -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $arguments = @{ Path = $dialog.SelectedPath; OutputDirectory = $script:Ui.AnalysisOutput.Text.Trim(); SymbolCache = (Join-Path $script:Ui.Root 'Symbols'); Recurse = $true; Force = $true }
    try {
        Invoke-GuiScriptAsync -ScriptPath (Join-Path $PSScriptRoot 'Analyze-DumpFolder.ps1') -Arguments $arguments -OnCompleted {
            param($exitCode, $stdout, $stderr)
            Write-UiLog ("Folder analysis finished with exit code {0}. The index files are in {1}." -f $exitCode, $script:Ui.AnalysisOutput.Text.Trim())
        } | Out-Null
    } catch { Show-UiError $_.Exception.Message }
})
$werConfigureButton.Add_Click({
    $executable = $werExecutable.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($executable)) { Show-UiError 'Enter an executable name before configuring LocalDumps.'; return }
    $count = 0
    if (-not [int]::TryParse($werCount.Text.Trim(), [ref]$count) -or $count -lt 1 -or $count -gt 100) { Show-UiError 'Dump count must be an integer from 1 to 100.'; return }
    $arguments = @{ Executable = $executable; DumpType = [string]$werType.SelectedItem; DumpCount = $count; DumpFolder = $script:Ui.CaptureOutput.Text.Trim(); Confirm = $false }
    if (Test-DumpCheckAdministrator) {
        try { Invoke-GuiScriptAsync -ScriptPath (Join-Path $PSScriptRoot 'Set-LocalDumps.ps1') -Arguments $arguments | Out-Null } catch { Show-UiError $_.Exception.Message }
    } else {
        Start-ElevatedGuiScript -ScriptPath (Join-Path $PSScriptRoot 'Set-LocalDumps.ps1') -Arguments $arguments
    }
})
$werDisableButton.Add_Click({
    $executable = $werExecutable.Text.Trim()
    if ([string]::IsNullOrWhiteSpace($executable)) { Show-UiError 'Enter an executable name before disabling LocalDumps.'; return }
    $arguments = @{ Executable = $executable; Disable = $true; Confirm = $false }
    if (Test-DumpCheckAdministrator) {
        try { Invoke-GuiScriptAsync -ScriptPath (Join-Path $PSScriptRoot 'Set-LocalDumps.ps1') -Arguments $arguments | Out-Null } catch { Show-UiError $_.Exception.Message }
    } else {
        Start-ElevatedGuiScript -ScriptPath (Join-Path $PSScriptRoot 'Set-LocalDumps.ps1') -Arguments $arguments
    }
})
$form.Add_Shown({
    Write-UiLog 'DumpCheck GUI started.'
    Write-UiLog "Root directory: $($script:Ui.Root)"
    Refresh-Prerequisites
    Refresh-ProcessList
})
$form.Add_FormClosing({
    if ($script:Ui.ActiveJob) {
        try { Stop-Job -Job $script:Ui.ActiveJob -Force -ErrorAction SilentlyContinue } catch {}
        try { Remove-Job -Job $script:Ui.ActiveJob -Force -ErrorAction SilentlyContinue } catch {}
    }
    if ($script:Ui.PollTimer) { $script:Ui.PollTimer.Stop(); $script:Ui.PollTimer.Dispose() }
})

[void]$form.ShowDialog()
