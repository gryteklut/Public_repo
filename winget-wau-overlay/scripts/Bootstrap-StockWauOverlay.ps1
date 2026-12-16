#Requires -Version 5.1
<#
.SYNOPSIS
  RMM one-file bootstrap: download overlay zip, extract, install stock WAU + overlay.
.EXAMPLE
  .\Bootstrap-StockWauOverlay.ps1 -PackageZipUrl 'https://github.com/OWNER/Public_repo/archive/refs/heads/main.zip' -SkipHashCheck
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$PackageZipUrl,

    [string]$ExpectedSha256 = '',

    [string]$WorkRoot = '',

    [switch]$SkipHashCheck,

    [string]$PackageFolderName = 'winget-wau-overlay'
)

$ErrorActionPreference = 'Stop'

function Write-BootLog {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Output ('[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message)
}

try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Bootstrap-StockWauOverlay.ps1 must run elevated (Administrator / SYSTEM).'
    }

    if (-not $WorkRoot) {
        $WorkRoot = Join-Path $env:TEMP 'WauOverlay-Bootstrap'
    }
    if (Test-Path -LiteralPath $WorkRoot) {
        Remove-Item -LiteralPath $WorkRoot -Recurse -Force
    }
    New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null
    $zipPath = Join-Path $WorkRoot 'package.zip'
    $extractDir = Join-Path $WorkRoot 'extract'
    New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

    Write-BootLog "WorkRoot=$WorkRoot"

    if (Test-Path -LiteralPath $PackageZipUrl) {
        Write-BootLog "Using local zip: $PackageZipUrl"
        Copy-Item -LiteralPath $PackageZipUrl -Destination $zipPath -Force
    }
    else {
        Write-BootLog "Downloading $PackageZipUrl"
        Invoke-WebRequest -Uri $PackageZipUrl -OutFile $zipPath -UseBasicParsing
    }

    if (-not $SkipHashCheck) {
        if ([string]::IsNullOrWhiteSpace($ExpectedSha256)) {
            throw 'ExpectedSha256 is required unless -SkipHashCheck is set.'
        }
        $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $ExpectedSha256.ToLowerInvariant()) {
            throw "Package zip SHA256 mismatch. Expected $($ExpectedSha256.ToLowerInvariant()), got $hash"
        }
        Write-BootLog "SHA256 OK: $hash"
    }
    else {
        Write-BootLog 'SkipHashCheck set — not verifying zip hash' 'WARN'
    }

    Write-BootLog "Extracting to $extractDir"
    if (Test-Path -LiteralPath "$env:SystemRoot\System32\tar.exe") {
        & "$env:SystemRoot\System32\tar.exe" -xf $zipPath -C $extractDir
        if ($LASTEXITCODE -ne 0) { throw "tar extract failed with exit $LASTEXITCODE" }
    }
    else {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
    }

    function Find-PackageRoot {
        param([string]$Root, [string]$PreferName)
        $hits = Get-ChildItem -LiteralPath $Root -Recurse -Filter 'version.json' -File -ErrorAction SilentlyContinue |
            Where-Object {
                $dir = Split-Path -Parent $_.FullName
                Test-Path -LiteralPath (Join-Path $dir 'scripts\Install-StockWau.ps1')
            }
        if ($PreferName) {
            $preferred = $hits | Where-Object { $_.Directory.Name -eq $PreferName } | Select-Object -First 1
            if ($preferred) { return $preferred.Directory.FullName }
        }
        if ($hits) { return @($hits)[0].Directory.FullName }
        return $null
    }

    $packageRoot = Find-PackageRoot -Root $extractDir -PreferName $PackageFolderName
    if (-not $packageRoot) {
        throw "Could not locate winget-wau-overlay (version.json + Install-StockWau.ps1) under $extractDir"
    }
    Write-BootLog "PackageRoot=$packageRoot"

    $installScript = Join-Path $packageRoot 'scripts\Install-StockWau.ps1'
    $argList = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $installScript,
        '-PackageRoot', $packageRoot
    )
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Wait -PassThru -NoNewWindow
    Write-BootLog "Install exit code=$($p.ExitCode)"
    exit $p.ExitCode
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-BootLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
