#Requires -Version 7.0
$ErrorActionPreference = 'Stop'
Import-Module Pester -RequiredVersion 5.7.1 -ErrorAction SilentlyContinue
if (-not (Get-Module Pester)) {
    Import-Module Pester -MinimumVersion 5.0.0 -ErrorAction Stop
}

$config = New-PesterConfiguration
$config.Run.Path = Join-Path $PSScriptRoot 'WingetPatching.Config.Tests.ps1'
$config.Run.Exit = $true
$config.Output.Verbosity = 'Detailed'
Invoke-Pester -Configuration $config
