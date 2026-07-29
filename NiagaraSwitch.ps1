Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

[System.Windows.Forms.Application]::EnableVisualStyles()

$script:IsCompiled = $MyInvocation.MyCommand.CommandType -ne 'ExternalScript'
$script:EntryPath = if ($script:IsCompiled) { [Environment]::GetCommandLineArgs()[0] } else { $MyInvocation.MyCommand.Definition }
$script:ApplicationDirectory = Split-Path -Parent $script:EntryPath
if ([string]::IsNullOrWhiteSpace($script:ApplicationDirectory)) {
    $script:ApplicationDirectory = (Get-Location).Path
}

$script:ScriptPath = $script:EntryPath
$appDataRoot = [Environment]::GetFolderPath([Environment+SpecialFolder]::ApplicationData)
if ([string]::IsNullOrWhiteSpace($appDataRoot)) {
    $appDataRoot = $script:ApplicationDirectory
}

$script:ConfigDirectory = Join-Path $appDataRoot 'Niagara Switch'
$script:ConfigPath = Join-Path $script:ConfigDirectory 'niagara-installations.json'
$script:LegacyConfigPath = Join-Path $script:ApplicationDirectory 'niagara-installations.json'
$script:Installations = New-Object 'System.Collections.Generic.List[Object]'
$script:HostIdCache = @{}
$script:SuggestedInstallPath = 'C:\Program Files\Niagara\5.0.0.12\bin'
$script:WaitSeconds = 10
$script:IsBusy = $false

function New-Color {
    param([string]$Hex)
    return [System.Drawing.ColorTranslator]::FromHtml($Hex)
}

$script:Colors = @{
    Surface = New-Color '#f4f1e8'
    Panel   = New-Color '#fffcf4'
    Text    = New-Color '#202220'
    Muted   = New-Color '#777269'
    Border  = New-Color '#d8d1c3'
    Accent  = New-Color '#276a6f'
    Accent2 = New-Color '#e6b85c'
    Danger  = New-Color '#a4483f'
}

function Normalize-InstallPath {
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }

    $normalized = $Path.Trim().Trim('"') -replace '[\\/]+$', ''
    if ($normalized -match '(?i)[\\/]bin$') {
        $normalized = Split-Path -Parent $normalized
    }

    return $normalized
}

function Get-BinPath {
    param([string]$InstallPath)

    $root = Normalize-InstallPath $InstallPath
    if ([string]::IsNullOrWhiteSpace($root)) {
        return ''
    }

    return Join-Path $root 'bin'
}

function Get-InstallKey {
    param([string]$Path)

    return (Normalize-InstallPath $Path).ToUpperInvariant()
}

function New-Install {
    param(
        [string]$Name,
        [string]$Path
    )

    $cleanPath = Normalize-InstallPath $Path
    if ([string]::IsNullOrWhiteSpace($Name)) {
        $Name = Get-InstallNameFromPath $cleanPath
    }

    return [pscustomobject]@{
        name = $Name.Trim()
        path = $cleanPath
    }
}

function Get-InstallNameFromPath {
    param([string]$Path)

    $leaf = Split-Path -Leaf (Normalize-InstallPath $Path)
    if ([string]::IsNullOrWhiteSpace($leaf)) {
        return 'Nuova installazione'
    }

    if ($leaf -match '^Niagara-(.+)$') {
        return "Niagara $($Matches[1])"
    }

    if ($leaf -match '^OptimizerSupervisor-(.+)$') {
        return "OptimizerSupervisor $($Matches[1])"
    }

    return $leaf
}

function Get-DefaultConfig {
    return [pscustomobject]@{
        waitSeconds   = 10
        installations = @(
            [pscustomobject]@{ name = 'Niagara 4.15.2.38'; path = 'C:\Niagara\Niagara-4.15.2.38' },
            [pscustomobject]@{ name = 'Niagara 4.14.0.162'; path = 'C:\Niagara\Niagara-4.14.0.162' },
            [pscustomobject]@{ name = 'OptimizerSupervisor N4.15.1.16'; path = 'C:\Honeywell\OptimizerSupervisor-N4.15.1.16' },
            [pscustomobject]@{ name = 'OptimizerSupervisor N4.14.0.162'; path = 'C:\Honeywell\OptimizerSupervisor-N4.14.0.162' },
            [pscustomobject]@{ name = 'OptimizerSupervisor N4.13.3.48'; path = 'C:\Honeywell\OptimizerSupervisor-N4.13.3.48' }
        )
    }
}

function Save-Config {
    if (-not (Test-Path $script:ConfigDirectory -PathType Container)) {
        [void](New-Item -Path $script:ConfigDirectory -ItemType Directory -Force)
    }

    $data = [ordered]@{
        waitSeconds   = $script:WaitSeconds
        installations = @(
            $script:Installations | ForEach-Object {
                [ordered]@{
                    name = $_.name
                    path = $_.path
                }
            }
        )
    }

    $json = $data | ConvertTo-Json -Depth 5
    $utf8NoBom = New-Object System.Text.UTF8Encoding -ArgumentList $false
    [System.IO.File]::WriteAllText($script:ConfigPath, $json, $utf8NoBom)
}

function Load-Config {
    $config = $null
    $configFile = ''

    if (Test-Path $script:ConfigPath -PathType Leaf) {
        $configFile = $script:ConfigPath
    }
    elseif (Test-Path $script:LegacyConfigPath -PathType Leaf) {
        $configFile = $script:LegacyConfigPath
    }

    if (-not [string]::IsNullOrWhiteSpace($configFile)) {
        try {
            $raw = Get-Content -Path $configFile -Raw -Encoding UTF8
            if (-not [string]::IsNullOrWhiteSpace($raw)) {
                $config = $raw | ConvertFrom-Json
            }
        }
        catch {
            [System.Windows.Forms.MessageBox]::Show(
                "Il file di configurazione non e leggibile. Uso la lista predefinita.`n`n$($_.Exception.Message)",
                'Niagara Switch',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
        }
    }

    if ($null -eq $config) {
        $config = Get-DefaultConfig
    }

    $script:WaitSeconds = 10
    if ($config.PSObject.Properties.Name -contains 'waitSeconds') {
        $script:WaitSeconds = [Math]::Max(0, [int]$config.waitSeconds)
    }

    $script:Installations.Clear()
    $entries = @()
    if ($config.PSObject.Properties.Name -contains 'installations') {
        $entries = @($config.installations)
    }

    foreach ($entry in $entries) {
        if ($null -eq $entry) {
            continue
        }

        $entryName = ''
        $entryPath = ''

        if ($entry.PSObject.Properties.Name -contains 'name') {
            $entryName = $entry.name
        }

        if ($entry.PSObject.Properties.Name -contains 'path') {
            $entryPath = $entry.path
        }

        if (-not [string]::IsNullOrWhiteSpace($entryPath)) {
            [void]$script:Installations.Add((New-Install -Name $entryName -Path $entryPath))
        }
    }

    Save-Config
}

function Test-IsAdmin {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Test-PlatExists {
    param([string]$BinPath)

    if (-not (Test-Path $BinPath -PathType Container)) {
        return $false
    }

    $plat = Get-ChildItem -Path $BinPath -Filter 'plat*' -File -ErrorAction SilentlyContinue | Select-Object -First 1
    return $null -ne $plat
}

function Get-NrePath {
    param([string]$InstallPath)

    $bin = Get-BinPath $InstallPath
    if ([string]::IsNullOrWhiteSpace($bin)) {
        return ''
    }

    foreach ($candidate in @(
        (Join-Path $bin 'nre.exe'),
        (Join-Path $bin 'nre')
    )) {
        if (Test-Path $candidate -PathType Leaf) {
            return $candidate
        }
    }

    return ''
}

function Test-NreExists {
    param($Install)

    if ($null -eq $Install) {
        return $false
    }

    return -not [string]::IsNullOrWhiteSpace((Get-NrePath $Install.path))
}

function Get-InstallState {
    param($Install)

    $bin = Get-BinPath $Install.path
    if (-not (Test-Path $Install.path -PathType Container)) {
        return 'Percorso assente'
    }

    if (-not (Test-Path $bin -PathType Container)) {
        return 'Manca bin'
    }

    if (-not (Test-PlatExists $bin)) {
        return 'Manca plat'
    }

    if (-not (Test-Path (Join-Path $bin 'wb_w.exe') -PathType Leaf)) {
        return 'Manca Workbench'
    }

    return 'Pronto'
}

function Test-InstallReady {
    param($Install)

    return (Get-InstallState $Install) -eq 'Pronto'
}

function Add-OrUpdateInstall {
    param(
        [string]$Name,
        [string]$Path
    )

    $candidate = New-Install -Name $Name -Path $Path
    $candidateKey = Get-InstallKey $candidate.path

    foreach ($install in $script:Installations) {
        if ([string]::Equals((Get-InstallKey $install.path), $candidateKey, [System.StringComparison]::OrdinalIgnoreCase)) {
            $install.name = $candidate.name
            $install.path = $candidate.path
            return $false
        }
    }

    [void]$script:Installations.Add($candidate)
    return $true
}

function Get-CandidateFolders {
    param(
        [string]$Root,
        [int]$Depth = 2
    )

    $found = New-Object 'System.Collections.Generic.List[String]'
    if (-not (Test-Path $Root -PathType Container)) {
        return $found
    }

    $queue = New-Object System.Collections.Queue
    $rootItem = Get-Item -Path $Root
    $queue.Enqueue([pscustomobject]@{ path = $rootItem.FullName; depth = 0 })

    while ($queue.Count -gt 0) {
        $current = $queue.Dequeue()
        $candidate = New-Install -Name '' -Path $current.path

        if (Test-InstallReady $candidate) {
            [void]$found.Add($candidate.path)
        }

        if ($current.depth -lt $Depth) {
            Get-ChildItem -Path $current.path -Directory -ErrorAction SilentlyContinue | ForEach-Object {
                $queue.Enqueue([pscustomobject]@{ path = $_.FullName; depth = ($current.depth + 1) })
            }
        }
    }

    return $found
}

function Shorten-Text {
    param(
        [string]$Text,
        [int]$Max = 900
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Length -le $Max) {
        return $Text
    }

    return $Text.Substring(0, $Max) + '...'
}

function Get-CachedHostId {
    param($Install)

    if ($null -eq $Install) {
        return $null
    }

    if ($null -eq $script:HostIdCache) {
        $script:HostIdCache = @{}
    }

    $key = Get-InstallKey $Install.path
    if ($script:HostIdCache.ContainsKey($key)) {
        return $script:HostIdCache[$key]
    }

    return $null
}

function Set-CachedHostId {
    param(
        [string]$Key,
        $Result
    )

    if ([string]::IsNullOrWhiteSpace($Key) -or $null -eq $Result) {
        return
    }

    if ($null -eq $script:HostIdCache) {
        $script:HostIdCache = @{}
    }

    $script:HostIdCache[$Key] = $Result
}

function New-TemporaryOutputFiles {
    $basePath = Join-Path ([System.IO.Path]::GetTempPath()) ("NiagaraSwitch-" + [System.Guid]::NewGuid().ToString('N'))
    return [pscustomobject]@{
        stdout = "$basePath.out"
        stderr = "$basePath.err"
    }
}

function Get-ProcessOutputText {
    param($Files)

    $parts = New-Object 'System.Collections.Generic.List[String]'
    foreach ($path in @($Files.stdout, $Files.stderr)) {
        if (Test-Path $path -PathType Leaf) {
            try {
                [void]$parts.Add((Get-Content -Path $path -Raw -ErrorAction Stop))
            }
            catch {}

            Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
        }
    }

    return (($parts -join [Environment]::NewLine).Trim())
}

function Get-HostIdResultFromOutput {
    param(
        [string]$Output,
        [int]$ExitCode
    )

    $pattern = '(?im)\b(?:WIN(?:N\d*)?|LNX|Qnx|Linux|ATLAS|JACE|Edge)-[A-Za-z0-9]+(?:-[A-Za-z0-9]+){2,}\b'
    $match = [regex]::Match($Output, $pattern)

    if ($match.Success) {
        return [pscustomobject]@{
            success = $true
            hostId  = $match.Value
            message = ''
        }
    }

    $detail = Shorten-Text $Output 700
    if ([string]::IsNullOrWhiteSpace($detail)) {
        $detail = "nre.exe ha restituito exit code $ExitCode senza un Host ID."
    }

    return [pscustomobject]@{
        success = $false
        hostId  = ''
        message = "Non riesco a riconoscere l'Host ID nell'output di nre -hostid.`n`n$detail"
    }
}

function New-UiFont {
    param(
        [float]$Size,
        [System.Drawing.FontStyle]$Style = [System.Drawing.FontStyle]::Regular
    )

    return New-Object System.Drawing.Font('Segoe UI', $Size, $Style)
}

function New-Button {
    param(
        [string]$Text,
        [int]$Width = 112,
        [switch]$Primary,
        [switch]$Danger
    )

    $button = New-Object System.Windows.Forms.Button
    $button.Text = $Text
    $button.Width = $Width
    $button.Height = 34
    $button.Margin = New-Object System.Windows.Forms.Padding(0, 0, 8, 0)
    $button.FlatStyle = [System.Windows.Forms.FlatStyle]::Flat
    $button.FlatAppearance.BorderSize = 1
    $button.Font = New-UiFont 9 ([System.Drawing.FontStyle]::Regular)
    $button.Cursor = [System.Windows.Forms.Cursors]::Hand

    if ($Primary) {
        $button.BackColor = $script:Colors.Accent
        $button.ForeColor = $script:Colors.Panel
        $button.FlatAppearance.BorderColor = $script:Colors.Accent
    }
    elseif ($Danger) {
        $button.BackColor = $script:Colors.Panel
        $button.ForeColor = $script:Colors.Danger
        $button.FlatAppearance.BorderColor = $script:Colors.Border
    }
    else {
        $button.BackColor = $script:Colors.Panel
        $button.ForeColor = $script:Colors.Text
        $button.FlatAppearance.BorderColor = $script:Colors.Border
    }

    return $button
}

function Show-InstallDialog {
    param(
        [string]$Title,
        [string]$InitialName,
        [string]$InitialPath
    )

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = $Title
    $dialog.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterParent
    $dialog.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::FixedDialog
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.ClientSize = New-Object System.Drawing.Size(560, 178)
    $dialog.BackColor = $script:Colors.Surface
    $dialog.Font = New-UiFont 9

    $nameLabel = New-Object System.Windows.Forms.Label
    $nameLabel.Text = 'Nome'
    $nameLabel.Location = New-Object System.Drawing.Point(18, 20)
    $nameLabel.Size = New-Object System.Drawing.Size(90, 22)

    $nameBox = New-Object System.Windows.Forms.TextBox
    $nameBox.Text = $InitialName
    $nameBox.Location = New-Object System.Drawing.Point(118, 18)
    $nameBox.Size = New-Object System.Drawing.Size(420, 24)

    $pathLabel = New-Object System.Windows.Forms.Label
    $pathLabel.Text = 'Percorso'
    $pathLabel.Location = New-Object System.Drawing.Point(18, 62)
    $pathLabel.Size = New-Object System.Drawing.Size(90, 22)

    $pathBox = New-Object System.Windows.Forms.TextBox
    $pathBox.Text = (Normalize-InstallPath $InitialPath)
    $pathBox.Location = New-Object System.Drawing.Point(118, 60)
    $pathBox.Size = New-Object System.Drawing.Size(326, 24)

    $browseButton = New-Button -Text 'Sfoglia' -Width 94
    $browseButton.Location = New-Object System.Drawing.Point(450, 58)

    $okButton = New-Button -Text 'Salva' -Width 92 -Primary
    $okButton.Location = New-Object System.Drawing.Point(352, 124)

    $cancelButton = New-Button -Text 'Annulla' -Width 92
    $cancelButton.Location = New-Object System.Drawing.Point(452, 124)

    $browseButton.Add_Click({
        $picker = New-Object System.Windows.Forms.FolderBrowserDialog
        $picker.Description = 'Seleziona la cartella di installazione'
        $picker.ShowNewFolderButton = $false

        $currentPath = Normalize-InstallPath $pathBox.Text
        if (-not [string]::IsNullOrWhiteSpace($currentPath) -and (Test-Path $currentPath -PathType Container)) {
            $picker.SelectedPath = $currentPath
        }

        if ($picker.ShowDialog($dialog) -eq [System.Windows.Forms.DialogResult]::OK) {
            $pathBox.Text = Normalize-InstallPath $picker.SelectedPath
            if ([string]::IsNullOrWhiteSpace($nameBox.Text)) {
                $nameBox.Text = Get-InstallNameFromPath $pathBox.Text
            }
        }

        $picker.Dispose()
    })

    $okButton.Add_Click({
        $name = $nameBox.Text.Trim()
        $path = Normalize-InstallPath $pathBox.Text

        if ([string]::IsNullOrWhiteSpace($path)) {
            [System.Windows.Forms.MessageBox]::Show(
                'Inserisci un percorso.',
                'Niagara Switch',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
            return
        }

        if ([string]::IsNullOrWhiteSpace($name)) {
            $name = Get-InstallNameFromPath $path
        }

        $dialog.Tag = [pscustomobject]@{ name = $name; path = $path }
        $dialog.DialogResult = [System.Windows.Forms.DialogResult]::OK
        $dialog.Close()
    })

    $cancelButton.Add_Click({
        $dialog.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
        $dialog.Close()
    })

    $dialog.AcceptButton = $okButton
    $dialog.CancelButton = $cancelButton
    $dialog.Controls.AddRange(@($nameLabel, $nameBox, $pathLabel, $pathBox, $browseButton, $okButton, $cancelButton))

    $result = $dialog.ShowDialog($script:Form)
    $entry = $dialog.Tag
    $dialog.Dispose()

    if ($result -eq [System.Windows.Forms.DialogResult]::OK) {
        return $entry
    }

    return $null
}

function Restart-AsAdmin {
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        if ($script:IsCompiled) {
            $info.FileName = $script:EntryPath
            $info.Arguments = ''
        }
        else {
            $info.FileName = 'powershell.exe'
            $info.Arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$script:ScriptPath`""
        }
        $info.Verb = 'runas'
        $info.UseShellExecute = $true
        [System.Diagnostics.Process]::Start($info) | Out-Null
        $script:Form.Close()
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "Non riesco a riaprire come amministratore.`n`n$($_.Exception.Message)",
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
    }
}

function Resize-ListColumns {
    if ($script:List.Columns.Count -lt 3) {
        return
    }

    $width = [Math]::Max(520, $script:List.ClientSize.Width - 8)
    $script:List.Columns[0].Width = [Math]::Max(180, [int]($width * 0.34))
    $script:List.Columns[1].Width = 120
    $script:List.Columns[2].Width = [Math]::Max(220, $width - $script:List.Columns[0].Width - $script:List.Columns[1].Width)
}

function Get-SelectedInstall {
    if ($script:List.SelectedItems.Count -eq 0) {
        return $null
    }

    return $script:List.SelectedItems[0].Tag
}

function Update-Details {
    $install = Get-SelectedInstall
    $ready = $false

    if ($null -eq $install) {
        $script:SelectedName.Text = 'Nessuna installazione'
        $script:SelectedPath.Text = ''
        $script:SelectedState.Text = ''
        $script:HostIdValue.Text = ''
    }
    else {
        $state = Get-InstallState $install
        $ready = $state -eq 'Pronto'
        $script:SelectedName.Text = $install.name
        $script:SelectedPath.Text = $install.path
        $script:SelectedState.Text = $state
        $script:SelectedState.ForeColor = if ($ready) { $script:Colors.Accent } else { $script:Colors.Danger }

        $hostId = Get-CachedHostId $install
        if ($null -ne $hostId -and $hostId.success) {
            $script:HostIdValue.Text = $hostId.hostId
            $script:HostIdValue.ForeColor = $script:Colors.Text
        }
        elseif (-not (Test-NreExists $install)) {
            $script:HostIdValue.Text = 'nre non disponibile'
            $script:HostIdValue.ForeColor = $script:Colors.Danger
        }
        elseif ($null -ne $hostId) {
            $script:HostIdValue.Text = 'Lettura non riuscita'
            $script:HostIdValue.ForeColor = $script:Colors.Danger
        }
        else {
            $script:HostIdValue.Text = 'Non letto'
            $script:HostIdValue.ForeColor = $script:Colors.Muted
        }
    }

    $hasSelection = $null -ne $install
    $script:StartButton.Enabled = $hasSelection -and $ready -and -not $script:IsBusy
    $script:OpenButton.Enabled = $hasSelection -and -not $script:IsBusy
    $script:HostIdButton.Enabled = $hasSelection -and (Test-NreExists $install) -and -not $script:IsBusy
    $script:EditButton.Enabled = $hasSelection -and -not $script:IsBusy
    $script:RemoveButton.Enabled = $hasSelection -and -not $script:IsBusy
}

function Refresh-List {
    $selectedKey = ''
    $selected = Get-SelectedInstall
    if ($null -ne $selected) {
        $selectedKey = Get-InstallKey $selected.path
    }

    $script:List.BeginUpdate()
    $script:List.Items.Clear()

    foreach ($install in $script:Installations) {
        $state = Get-InstallState $install
        $item = New-Object System.Windows.Forms.ListViewItem($install.name)
        [void]$item.SubItems.Add($state)
        [void]$item.SubItems.Add($install.path)
        $item.Tag = $install

        if ($state -eq 'Pronto') {
            $item.ForeColor = $script:Colors.Text
        }
        else {
            $item.ForeColor = $script:Colors.Muted
        }

        [void]$script:List.Items.Add($item)

        if (-not [string]::IsNullOrWhiteSpace($selectedKey) -and [string]::Equals((Get-InstallKey $install.path), $selectedKey, [System.StringComparison]::OrdinalIgnoreCase)) {
            $item.Selected = $true
        }
    }

    $script:List.EndUpdate()
    Resize-ListColumns

    if ($script:List.Items.Count -gt 0 -and $script:List.SelectedItems.Count -eq 0) {
        $script:List.Items[0].Selected = $true
    }

    Update-Details
}

function Set-Busy {
    param(
        [bool]$Busy,
        [string]$Message
    )

    $script:IsBusy = $Busy
    $script:StatusLabel.Text = $Message
    $script:Progress.Visible = $Busy
    $script:Progress.MarqueeAnimationSpeed = if ($Busy) { 24 } else { 0 }

    $script:AddButton.Enabled = -not $Busy
    $script:ScanButton.Enabled = -not $Busy
    $script:ConfigButton.Enabled = -not $Busy
    $script:AdminButton.Enabled = -not $Busy -and -not (Test-IsAdmin)
    $script:WaitBox.Enabled = -not $Busy

    Update-Details
}

function Start-Workbench {
    param($Data)

    try {
        $workbench = Join-Path $Data.binPath 'wb_w.exe'
        Start-Process -FilePath $workbench -WorkingDirectory $Data.binPath -WindowStyle Minimized | Out-Null
        Set-Busy -Busy $false -Message "Workbench avviato: $($Data.name)"
    }
    catch {
        Set-Busy -Busy $false -Message 'Avvio non completato.'
        [System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
    }
}

function Start-WorkbenchAfterDelay {
    param($Data)

    if ($Data.waitSeconds -le 0) {
        Start-Workbench -Data $Data
        return
    }

    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = [Math]::Max(1, [int]$Data.waitSeconds) * 1000
    $handler = {
        param($sender, $eventArgs)

        $timer.Stop()
        $timer.Dispose()
        Start-Workbench -Data $Data
    }.GetNewClosure()
    $timer.add_Tick($handler)
    $timer.Start()
}

function Test-DaemonInstallSucceeded {
    param(
        [int]$ExitCode,
        [string]$Output
    )

    if ($ExitCode -eq 0) {
        return $true
    }

    if ([string]::IsNullOrWhiteSpace($Output)) {
        return $false
    }

    $serviceInstalled = $Output -match '(?im)\bNiagara\s+service\s+successfully\s+installed\b'
    $startupInitiated = $Output -match '(?im)\bNiagara\s+service\s+startup\s+initiated\b'
    return $serviceInstalled -and $startupInitiated
}

function Start-DaemonInstall {
    param($Data)

    $files = New-TemporaryOutputFiles
    try {
        $process = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/d', '/c', 'plat installdaemon') -WorkingDirectory $Data.binPath -PassThru -WindowStyle Hidden -RedirectStandardOutput $files.stdout -RedirectStandardError $files.stderr
    }
    catch {
        [void](Get-ProcessOutputText $files)
        Set-Busy -Busy $false -Message 'Avvio non completato.'
        [System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error
        ) | Out-Null
        return
    }

    $startedAt = [DateTime]::UtcNow
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 100
    $handler = {
        param($sender, $eventArgs)

        $timedOut = -not $process.HasExited -and ([DateTime]::UtcNow - $startedAt).TotalSeconds -ge 120
        if (-not $process.HasExited -and -not $timedOut) {
            return
        }

        if ($timedOut) {
            try {
                $process.Kill()
                [void]$process.WaitForExit(2000)
            }
            catch {}
        }

        $timer.Stop()
        $timer.Dispose()
        try {
            $exitCode = if ($process.HasExited) { $process.ExitCode } else { -1 }
            $output = Get-ProcessOutputText $files
        }
        finally {
            $process.Dispose()
        }

        if ($timedOut) {
            Set-Busy -Busy $false -Message 'Avvio non completato.'
            [System.Windows.Forms.MessageBox]::Show(
                'plat installdaemon non ha risposto entro 120 secondi.',
                'Niagara Switch',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
            return
        }

        if (-not (Test-DaemonInstallSucceeded -ExitCode $exitCode -Output $output)) {
            if ([string]::IsNullOrWhiteSpace($output)) {
                $output = "Exit code $exitCode"
            }

            Set-Busy -Busy $false -Message 'Avvio non completato.'
            [System.Windows.Forms.MessageBox]::Show(
                "plat installdaemon non riuscito.`n`n$(Shorten-Text $output)",
                'Niagara Switch',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Error
            ) | Out-Null
            return
        }

        Start-WorkbenchAfterDelay -Data $Data
    }.GetNewClosure()
    $timer.add_Tick($handler)
    $timer.Start()
}

function Start-SelectedInstall {
    $install = Get-SelectedInstall
    if ($null -eq $install) {
        return
    }

    if (-not (Test-InstallReady $install)) {
        [System.Windows.Forms.MessageBox]::Show(
            "Installazione non pronta: $(Get-InstallState $install)",
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        return
    }

    if (-not (Test-IsAdmin)) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            'Per cambiare il daemon Niagara sono necessari i privilegi di amministratore. Vuoi riaprire Niagara Switch come amministratore?',
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
            Restart-AsAdmin
        }

        return
    }

    $data = [pscustomobject]@{
        name        = $install.name
        binPath     = Get-BinPath $install.path
        waitSeconds = $script:WaitSeconds
    }

    Set-Busy -Busy $true -Message "Avvio $($install.name)..."
    Start-DaemonInstall -Data $data
}

function Read-SelectedHostId {
    $install = Get-SelectedInstall
    if ($null -eq $install -or -not (Test-NreExists $install)) {
        return
    }

    $data = [pscustomobject]@{
        key     = Get-InstallKey $install.path
        name    = $install.name
        nrePath = Get-NrePath $install.path
        binPath = Get-BinPath $install.path
    }
    $files = New-TemporaryOutputFiles

    Set-Busy -Busy $true -Message "Lettura Host ID: $($install.name)..."
    try {
        $process = Start-Process -FilePath $data.nrePath -ArgumentList '-hostid' -WorkingDirectory $data.binPath -PassThru -WindowStyle Hidden -RedirectStandardOutput $files.stdout -RedirectStandardError $files.stderr
    }
    catch {
        [void](Get-ProcessOutputText $files)
        Set-Busy -Busy $false -Message 'Host ID non disponibile.'
        [System.Windows.Forms.MessageBox]::Show(
            $_.Exception.Message,
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
        return
    }

    $startedAt = [DateTime]::UtcNow
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 100
    $handler = {
        param($sender, $eventArgs)

        $timedOut = -not $process.HasExited -and ([DateTime]::UtcNow - $startedAt).TotalSeconds -ge 15
        if (-not $process.HasExited -and -not $timedOut) {
            return
        }

        if ($timedOut) {
            try {
                $process.Kill()
                [void]$process.WaitForExit(2000)
            }
            catch {}
        }

        $timer.Stop()
        $timer.Dispose()
        try {
            $exitCode = if ($process.HasExited) { $process.ExitCode } else { -1 }
            $output = Get-ProcessOutputText $files
        }
        finally {
            $process.Dispose()
        }

        if ($timedOut) {
            $result = [pscustomobject]@{
                success = $false
                hostId  = ''
                message = "Tempo scaduto durante la lettura dell'Host ID (15 secondi)."
            }
        }
        else {
            $result = Get-HostIdResultFromOutput -Output $output -ExitCode $exitCode
        }

        Set-CachedHostId -Key $data.key -Result $result
        Set-Busy -Busy $false -Message $(if ($result.success) { "Host ID letto: $($result.hostId)" } else { 'Host ID non disponibile.' })

        if (-not $result.success) {
            [System.Windows.Forms.MessageBox]::Show(
                $result.message,
                'Niagara Switch',
                [System.Windows.Forms.MessageBoxButtons]::OK,
                [System.Windows.Forms.MessageBoxIcon]::Warning
            ) | Out-Null
        }
    }.GetNewClosure()
    $timer.add_Tick($handler)
    $timer.Start()
}

function Scan-Installations {
    Set-Busy -Busy $true -Message 'Scansione installazioni...'
    [System.Windows.Forms.Application]::DoEvents()

    try {
        $roots = New-Object 'System.Collections.Generic.List[String]'
        [void]$roots.Add('C:\Niagara')
        [void]$roots.Add('C:\Honeywell')

        foreach ($install in $script:Installations) {
            $parent = Split-Path -Parent (Normalize-InstallPath $install.path)
            if (-not [string]::IsNullOrWhiteSpace($parent)) {
                [void]$roots.Add($parent)
            }
        }

        $uniqueRoots = $roots | Sort-Object -Unique
        $candidates = New-Object 'System.Collections.Generic.List[String]'

        foreach ($root in $uniqueRoots) {
            foreach ($candidate in (Get-CandidateFolders -Root $root -Depth 2)) {
                [void]$candidates.Add($candidate)
            }
        }

        $added = 0
        foreach ($candidate in ($candidates | Sort-Object -Unique)) {
            $name = Get-InstallNameFromPath $candidate
            if (Add-OrUpdateInstall -Name $name -Path $candidate) {
                $added++
            }
        }

        Save-Config
        Refresh-List

        if ($added -eq 1) {
            $script:StatusLabel.Text = 'Aggiunta 1 nuova installazione.'
        }
        elseif ($added -gt 1) {
            $script:StatusLabel.Text = "Aggiunte $added nuove installazioni."
        }
        else {
            $script:StatusLabel.Text = 'Nessuna nuova installazione trovata.'
        }
    }
    catch {
        [System.Windows.Forms.MessageBox]::Show(
            "Scansione non completata.`n`n$($_.Exception.Message)",
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Warning
        ) | Out-Null
    }
    finally {
        Set-Busy -Busy $false -Message $script:StatusLabel.Text
    }
}

try {
    Load-Config

    $script:Form = New-Object System.Windows.Forms.Form
    $script:Form.Text = 'Niagara Switch'
    $script:Form.StartPosition = [System.Windows.Forms.FormStartPosition]::CenterScreen
    $script:Form.MinimumSize = New-Object System.Drawing.Size(920, 610)
    $script:Form.Size = New-Object System.Drawing.Size(1040, 640)
    $script:Form.BackColor = $script:Colors.Surface
    $script:Form.Font = New-UiFont 9

    $root = New-Object System.Windows.Forms.TableLayoutPanel
    $root.Dock = [System.Windows.Forms.DockStyle]::Fill
    $root.ColumnCount = 1
    $root.RowCount = 4
    $root.Padding = New-Object System.Windows.Forms.Padding(22, 18, 22, 18)
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 76)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 44)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$root.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Absolute, 34)))

    $header = New-Object System.Windows.Forms.Panel
    $header.Dock = [System.Windows.Forms.DockStyle]::Fill

    $title = New-Object System.Windows.Forms.Label
    $title.Text = 'Niagara Switch'
    $title.AutoSize = $true
    $title.Font = New-UiFont 24 ([System.Drawing.FontStyle]::Bold)
    $title.ForeColor = $script:Colors.Text
    $title.Location = New-Object System.Drawing.Point(0, 2)

    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = 'Daemon manager'
    $subtitle.AutoSize = $true
    $subtitle.Font = New-UiFont 9
    $subtitle.ForeColor = $script:Colors.Muted
    $subtitle.Location = New-Object System.Drawing.Point(4, 48)

    $adminText = if (Test-IsAdmin) { 'Admin' } else { 'Standard' }
    $script:AdminBadge = New-Object System.Windows.Forms.Label
    $script:AdminBadge.Text = $adminText
    $script:AdminBadge.AutoSize = $false
    $script:AdminBadge.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $script:AdminBadge.Size = New-Object System.Drawing.Size(92, 28)
    $script:AdminBadge.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Right
    $script:AdminBadge.Location = New-Object System.Drawing.Point(880, 8)
    $script:AdminBadge.BackColor = if (Test-IsAdmin) { $script:Colors.Accent } else { $script:Colors.Panel }
    $script:AdminBadge.ForeColor = if (Test-IsAdmin) { $script:Colors.Panel } else { $script:Colors.Muted }
    $script:AdminBadge.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle

    $header.Controls.AddRange(@($title, $subtitle, $script:AdminBadge))

    $main = New-Object System.Windows.Forms.TableLayoutPanel
    $main.Dock = [System.Windows.Forms.DockStyle]::Fill
    $main.ColumnCount = 2
    $main.RowCount = 1
    [void]$main.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 66)))
    [void]$main.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 34)))

    $left = New-Object System.Windows.Forms.TableLayoutPanel
    $left.Dock = [System.Windows.Forms.DockStyle]::Fill
    $left.RowCount = 1
    $left.ColumnCount = 1
    $left.Margin = New-Object System.Windows.Forms.Padding(0, 0, 18, 0)
    [void]$left.RowStyles.Add((New-Object System.Windows.Forms.RowStyle([System.Windows.Forms.SizeType]::Percent, 100)))

    $toolbar = New-Object System.Windows.Forms.FlowLayoutPanel
    $toolbar.Dock = [System.Windows.Forms.DockStyle]::Fill
    $toolbar.FlowDirection = [System.Windows.Forms.FlowDirection]::LeftToRight
    $toolbar.WrapContents = $false

    $script:StartButton = New-Button -Text 'Avvia' -Width 88 -Primary
    $script:OpenButton = New-Button -Text 'Cartella' -Width 92
    $script:HostIdButton = New-Button -Text 'Host ID' -Width 86
    $script:AddButton = New-Button -Text 'Aggiungi' -Width 88
    $script:EditButton = New-Button -Text 'Modifica' -Width 88
    $script:RemoveButton = New-Button -Text 'Rimuovi' -Width 84 -Danger
    $script:ScanButton = New-Button -Text 'Scansiona' -Width 96
    $script:ConfigButton = New-Button -Text 'JSON' -Width 60
    $script:AdminButton = New-Button -Text 'Admin' -Width 68

    $toolbar.Controls.AddRange(@(
        $script:StartButton,
        $script:OpenButton,
        $script:HostIdButton,
        $script:AddButton,
        $script:EditButton,
        $script:RemoveButton,
        $script:ScanButton,
        $script:ConfigButton,
        $script:AdminButton
    ))

    $script:List = New-Object System.Windows.Forms.ListView
    $script:List.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:List.View = [System.Windows.Forms.View]::Details
    $script:List.FullRowSelect = $true
    $script:List.MultiSelect = $false
    $script:List.HideSelection = $false
    $script:List.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $script:List.BackColor = $script:Colors.Panel
    $script:List.ForeColor = $script:Colors.Text
    $script:List.Font = New-UiFont 9
    [void]$script:List.Columns.Add('Installazione', 240)
    [void]$script:List.Columns.Add('Stato', 120)
    [void]$script:List.Columns.Add('Percorso', 420)

    $left.Controls.Add($script:List, 0, 0)

    $right = New-Object System.Windows.Forms.Panel
    $right.Dock = [System.Windows.Forms.DockStyle]::Fill
    $right.BackColor = $script:Colors.Panel
    $right.Padding = New-Object System.Windows.Forms.Padding(18)
    $right.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle

    $detailTitle = New-Object System.Windows.Forms.Label
    $detailTitle.Text = 'Selezione'
    $detailTitle.Font = New-UiFont 9 ([System.Drawing.FontStyle]::Bold)
    $detailTitle.ForeColor = $script:Colors.Muted
    $detailTitle.Location = New-Object System.Drawing.Point(18, 18)
    $detailTitle.Size = New-Object System.Drawing.Size(280, 22)
    $detailTitle.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

    $script:SelectedName = New-Object System.Windows.Forms.Label
    $script:SelectedName.Font = New-UiFont 16 ([System.Drawing.FontStyle]::Bold)
    $script:SelectedName.ForeColor = $script:Colors.Text
    $script:SelectedName.Location = New-Object System.Drawing.Point(18, 48)
    $script:SelectedName.Size = New-Object System.Drawing.Size(300, 58)
    $script:SelectedName.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $script:SelectedName.AutoEllipsis = $true

    $script:SelectedState = New-Object System.Windows.Forms.Label
    $script:SelectedState.Font = New-UiFont 10 ([System.Drawing.FontStyle]::Bold)
    $script:SelectedState.ForeColor = $script:Colors.Accent
    $script:SelectedState.Location = New-Object System.Drawing.Point(18, 112)
    $script:SelectedState.Size = New-Object System.Drawing.Size(300, 26)
    $script:SelectedState.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

    $pathCaption = New-Object System.Windows.Forms.Label
    $pathCaption.Text = 'Percorso'
    $pathCaption.Font = New-UiFont 9 ([System.Drawing.FontStyle]::Bold)
    $pathCaption.ForeColor = $script:Colors.Muted
    $pathCaption.Location = New-Object System.Drawing.Point(18, 154)
    $pathCaption.Size = New-Object System.Drawing.Size(300, 22)
    $pathCaption.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

    $script:SelectedPath = New-Object System.Windows.Forms.Label
    $script:SelectedPath.Font = New-UiFont 9
    $script:SelectedPath.ForeColor = $script:Colors.Text
    $script:SelectedPath.Location = New-Object System.Drawing.Point(18, 180)
    $script:SelectedPath.Size = New-Object System.Drawing.Size(300, 62)
    $script:SelectedPath.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $script:SelectedPath.AutoEllipsis = $true

    $waitCaption = New-Object System.Windows.Forms.Label
    $waitCaption.Text = 'Attesa Workbench'
    $waitCaption.Font = New-UiFont 9 ([System.Drawing.FontStyle]::Bold)
    $waitCaption.ForeColor = $script:Colors.Muted
    $waitCaption.Location = New-Object System.Drawing.Point(18, 262)
    $waitCaption.Size = New-Object System.Drawing.Size(170, 24)

    $script:WaitBox = New-Object System.Windows.Forms.NumericUpDown
    $script:WaitBox.Minimum = 0
    $script:WaitBox.Maximum = 120
    $script:WaitBox.Value = [Math]::Min(120, [Math]::Max(0, $script:WaitSeconds))
    $script:WaitBox.Location = New-Object System.Drawing.Point(198, 260)
    $script:WaitBox.Size = New-Object System.Drawing.Size(70, 24)

    $secondsLabel = New-Object System.Windows.Forms.Label
    $secondsLabel.Text = 'sec'
    $secondsLabel.ForeColor = $script:Colors.Muted
    $secondsLabel.Location = New-Object System.Drawing.Point(274, 264)
    $secondsLabel.Size = New-Object System.Drawing.Size(38, 22)

    $hostIdCaption = New-Object System.Windows.Forms.Label
    $hostIdCaption.Text = 'Host ID Niagara'
    $hostIdCaption.Font = New-UiFont 9 ([System.Drawing.FontStyle]::Bold)
    $hostIdCaption.ForeColor = $script:Colors.Muted
    $hostIdCaption.Location = New-Object System.Drawing.Point(18, 308)
    $hostIdCaption.Size = New-Object System.Drawing.Size(300, 22)
    $hostIdCaption.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right

    $script:HostIdValue = New-Object System.Windows.Forms.TextBox
    $script:HostIdValue.ReadOnly = $true
    $script:HostIdValue.BorderStyle = [System.Windows.Forms.BorderStyle]::FixedSingle
    $script:HostIdValue.BackColor = $script:Colors.Surface
    $script:HostIdValue.ForeColor = $script:Colors.Muted
    $script:HostIdValue.Font = New-UiFont 9
    $script:HostIdValue.Location = New-Object System.Drawing.Point(18, 334)
    $script:HostIdValue.Size = New-Object System.Drawing.Size(300, 24)
    $script:HostIdValue.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $script:HostIdValue.Add_GotFocus({ $script:HostIdValue.SelectAll() })

    $right.Controls.AddRange(@(
        $detailTitle,
        $script:SelectedName,
        $script:SelectedState,
        $pathCaption,
        $script:SelectedPath,
        $waitCaption,
        $script:WaitBox,
        $secondsLabel,
        $hostIdCaption,
        $script:HostIdValue
    ))

    $main.Controls.Add($left, 0, 0)
    $main.Controls.Add($right, 1, 0)

    $footer = New-Object System.Windows.Forms.TableLayoutPanel
    $footer.Dock = [System.Windows.Forms.DockStyle]::Fill
    $footer.ColumnCount = 2
    $footer.RowCount = 1
    [void]$footer.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Percent, 100)))
    [void]$footer.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle([System.Windows.Forms.SizeType]::Absolute, 160)))

    $script:StatusLabel = New-Object System.Windows.Forms.Label
    $script:StatusLabel.Text = 'Pronto.'
    $script:StatusLabel.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:StatusLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
    $script:StatusLabel.ForeColor = $script:Colors.Muted

    $script:Progress = New-Object System.Windows.Forms.ProgressBar
    $script:Progress.Dock = [System.Windows.Forms.DockStyle]::Fill
    $script:Progress.Style = [System.Windows.Forms.ProgressBarStyle]::Marquee
    $script:Progress.Visible = $false
    $script:Progress.MarqueeAnimationSpeed = 0

    $footer.Controls.Add($script:StatusLabel, 0, 0)
    $footer.Controls.Add($script:Progress, 1, 0)

    $root.Controls.Add($header, 0, 0)
    $root.Controls.Add($toolbar, 0, 1)
    $root.Controls.Add($main, 0, 2)
    $root.Controls.Add($footer, 0, 3)
    $script:Form.Controls.Add($root)

    $script:Form.Add_Resize({
        $script:AdminBadge.Left = [Math]::Max(0, $header.ClientSize.Width - $script:AdminBadge.Width - 4)
        Resize-ListColumns
    })

    $script:List.Add_SelectedIndexChanged({ Update-Details })
    $script:List.Add_DoubleClick({ Start-SelectedInstall })
    $script:List.Add_Resize({ Resize-ListColumns })

    $script:StartButton.Add_Click({ Start-SelectedInstall })

    $script:HostIdButton.Add_Click({ Read-SelectedHostId })

    $script:OpenButton.Add_Click({
        $install = Get-SelectedInstall
        if ($null -ne $install) {
            Start-Process -FilePath 'explorer.exe' -ArgumentList @("`"$($install.path)`"")
        }
    })

    $script:AddButton.Add_Click({
        $entry = Show-InstallDialog -Title 'Aggiungi installazione' -InitialName '' -InitialPath $script:SuggestedInstallPath
        if ($null -ne $entry) {
            [void](Add-OrUpdateInstall -Name $entry.name -Path $entry.path)
            Save-Config
            Refresh-List
            $script:StatusLabel.Text = "Salvata: $($entry.name)"
        }
    })

    $script:EditButton.Add_Click({
        $install = Get-SelectedInstall
        if ($null -eq $install) {
            return
        }

        $entry = Show-InstallDialog -Title 'Modifica installazione' -InitialName $install.name -InitialPath $install.path
        if ($null -ne $entry) {
            $install.name = $entry.name
            $install.path = Normalize-InstallPath $entry.path
            Save-Config
            Refresh-List
            $script:StatusLabel.Text = "Aggiornata: $($entry.name)"
        }
    })

    $script:RemoveButton.Add_Click({
        $install = Get-SelectedInstall
        if ($null -eq $install) {
            return
        }

        $answer = [System.Windows.Forms.MessageBox]::Show(
            "Rimuovere $($install.name) dalla lista?",
            'Niagara Switch',
            [System.Windows.Forms.MessageBoxButtons]::YesNo,
            [System.Windows.Forms.MessageBoxIcon]::Question
        )

        if ($answer -eq [System.Windows.Forms.DialogResult]::Yes) {
            [void]$script:Installations.Remove($install)
            Save-Config
            Refresh-List
            $script:StatusLabel.Text = 'Installazione rimossa.'
        }
    })

    $script:ScanButton.Add_Click({ Scan-Installations })

    $script:ConfigButton.Add_Click({
        if (-not (Test-Path $script:ConfigPath -PathType Leaf)) {
            Save-Config
        }

        Start-Process -FilePath 'notepad.exe' -ArgumentList @("`"$script:ConfigPath`"")
    })

    $script:AdminButton.Add_Click({ Restart-AsAdmin })

    $script:WaitBox.Add_ValueChanged({
        $script:WaitSeconds = [int]$script:WaitBox.Value
        Save-Config
        $script:StatusLabel.Text = "Attesa Workbench: $script:WaitSeconds sec"
    })

    Refresh-List
    Set-Busy -Busy $false -Message 'Pronto.'

    [System.Windows.Forms.Application]::Run($script:Form)
}
catch {
    [System.Windows.Forms.MessageBox]::Show(
        "Niagara Switch non puo partire.`n`n$($_.Exception.Message)",
        'Niagara Switch',
        [System.Windows.Forms.MessageBoxButtons]::OK,
        [System.Windows.Forms.MessageBoxIcon]::Error
    ) | Out-Null
}
