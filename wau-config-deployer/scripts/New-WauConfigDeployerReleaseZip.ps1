#Requires -Version 5.1
<#
.SYNOPSIS
  Build a release zip of the wau-config-deployer package folder and print its SHA256.
.DESCRIPTION
  Packs the package root (parent of scripts\) into OutDir\wau-config-deployer.zip.
  Use the printed SHA256 as Bootstrap -ExpectedSha256 when publishing a GitHub release asset.
.EXAMPLE
  pwsh -NoProfile -File .\scripts\New-WauConfigDeployerReleaseZip.ps1
#>
[CmdletBinding()]
param(
    [string]$PackageRoot = '',
    [string]$OutDir = ''
)

$ErrorActionPreference = 'Stop'

if ([string]::IsNullOrWhiteSpace($PackageRoot)) {
    $PackageRoot = Split-Path -Parent $PSScriptRoot
}
$PackageRoot = (Resolve-Path -LiteralPath $PackageRoot).Path
$verPath = Join-Path $PackageRoot 'version.json'
if (-not (Test-Path -LiteralPath $verPath)) {
    throw "version.json missing under $PackageRoot"
}
$ver = (Get-Content -LiteralPath $verPath -Raw | ConvertFrom-Json).packageVersion
if ([string]::IsNullOrWhiteSpace($OutDir)) {
    $OutDir = Join-Path ([IO.Path]::GetTempPath()) ('wau-config-deployer-release-' + [guid]::NewGuid().ToString('N'))
}
New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$zipPath = Join-Path $OutDir 'wau-config-deployer.zip'
if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }

$parent = Split-Path -Parent $PackageRoot
$leaf = Split-Path -Leaf $PackageRoot
Push-Location $parent
try {
    if (Get-Command Compress-Archive -ErrorAction SilentlyContinue) {
        Compress-Archive -Path $leaf -DestinationPath $zipPath -Force
    }
    else {
        throw 'Compress-Archive is required to build the release zip.'
    }
}
finally {
    Pop-Location
}

$hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
$tag = "wau-config-deployer-v$ver"
$url = "https://github.com/gryteklut/Public_repo/releases/download/$tag/wau-config-deployer.zip"
Write-Output "packageVersion=$ver"
Write-Output "zipPath=$zipPath"
Write-Output "sha256=$hash"
Write-Output "suggestedTag=$tag"
Write-Output "suggestedUrl=$url"
Write-Output "ghReleaseHint=gh release create $tag `"$zipPath`" --title `"WAU Config Deployer $ver`" --notes `"Pinned package zip for Bootstrap.`""
