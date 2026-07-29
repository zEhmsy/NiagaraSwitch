[CmdletBinding()]
param(
    [string]$OutputPath = ''
)

$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSCommandPath
if ([string]::IsNullOrWhiteSpace($projectRoot)) {
    $projectRoot = Split-Path -Parent $MyInvocation.MyCommand.Definition
}

if ([string]::IsNullOrWhiteSpace($projectRoot)) {
    $projectRoot = (Get-Location).Path
}

if ([string]::IsNullOrWhiteSpace($OutputPath)) {
    $OutputPath = Join-Path $projectRoot 'dist\NiagaraSwitch.exe'
}

$sourcePath = Join-Path $projectRoot 'NiagaraSwitch.ps1'
$iconPath = Join-Path $projectRoot 'NiagaraSwitch.ico'

if (-not (Test-Path $sourcePath -PathType Leaf)) {
    throw "File sorgente non trovato: $sourcePath"
}

if (-not (Test-Path $iconPath -PathType Leaf)) {
    throw "Icona non trovata: $iconPath"
}

if ($null -eq (Get-Command Invoke-ps2exe -ErrorAction SilentlyContinue)) {
    Install-Module -Name ps2exe -Scope CurrentUser -Force -AllowClobber
}

Import-Module ps2exe -Force

$outputDirectory = Split-Path -Parent $OutputPath
if (-not (Test-Path $outputDirectory -PathType Container)) {
    [void](New-Item -Path $outputDirectory -ItemType Directory -Force)
}

if (Test-Path $OutputPath -PathType Leaf) {
    Remove-Item -LiteralPath $OutputPath -Force
}

Invoke-ps2exe -InputFile $sourcePath -OutputFile $OutputPath -x64 -STA -NoConsole -DPIAware -IconFile $iconPath -Title 'Niagara Switch' -Description 'Gestore dei daemon Niagara' -Product 'Niagara Switch' -Version '1.0.0'

Write-Host "Creato: $OutputPath"
