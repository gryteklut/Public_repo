#Requires -Version 5.1
<#
.SYNOPSIS
  One-file RMM-style bootstrap: download a pinned package zip, extract, run Install elevated.
.DESCRIPTION
  Mirrors how an endpoint management / RMM tool would push the package:
  1) Fetch a zip (HTTP(S) URL or local path)
  2) Optionally verify SHA256
  3) Extract and locate winget-patching (or version.json root)
  4) Run scripts/Install-WingetPatching.ps1 -PackageRoot <root>
  5) Exit with the installer's exit code (0 success, 1 failure, 2 config invalid)
.EXAMPLE
  # Pin to a GitHub archive of main (contains winget-patching/):
  .\Bootstrap-WingetPatchingDeploy.ps1 -PackageZipUrl 'https://github.com/gryteklut/Public_repo/archive/refs/heads/main.zip' -SkipHashCheck

  # Local artifact (typical RMM content cache):
  .\Bootstrap-WingetPatchingDeploy.ps1 -PackageZipUrl 'C:\Cache\winget-patching.zip' -SkipHashCheck

  # HTTP(S) zip with optional SHA256 pin:
  .\Bootstrap-WingetPatchingDeploy.ps1 -PackageZipUrl 'https://example.com/winget-patching.zip' -ExpectedSha256 '<sha256>'
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$PackageZipUrl,

    [string]$ExpectedSha256 = '',

    [string]$WorkRoot = '',

    [switch]$SkipHashCheck,

    # Subfolder name inside the zip that contains version.json (default: auto-detect).
    [string]$PackageFolderName = 'winget-patching'
)

$ErrorActionPreference = 'Stop'

function Write-BootLog {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message
    Write-Output $line
}

try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Bootstrap-WingetPatchingDeploy.ps1 must run elevated (Administrator / SYSTEM).'
    }

    if (-not $WorkRoot) {
        $WorkRoot = Join-Path $env:TEMP 'Winget-Patching-Bootstrap'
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

    if (-not (Test-Path -LiteralPath $zipPath)) {
        throw "Package zip missing after download/copy: $zipPath"
    }
    Write-BootLog "Zip size=$((Get-Item -LiteralPath $zipPath).Length) bytes"

    if (-not $SkipHashCheck) {
        if ([string]::IsNullOrWhiteSpace($ExpectedSha256)) {
            throw 'ExpectedSha256 is required unless -SkipHashCheck is set.'
        }
        $hash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        $expected = $ExpectedSha256.ToLowerInvariant()
        if ($hash -ne $expected) {
            throw "Package zip SHA256 mismatch. Expected $expected, got $hash"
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
        $direct = Join-Path $Root $PreferName
        if (Test-Path -LiteralPath (Join-Path $direct 'version.json')) {
            return (Resolve-Path -LiteralPath $direct).Path
        }
        if (Test-Path -LiteralPath (Join-Path $Root 'version.json')) {
            return (Resolve-Path -LiteralPath $Root).Path
        }
        $hits = Get-ChildItem -LiteralPath $Root -Recurse -Filter 'version.json' -File -ErrorAction SilentlyContinue |
            Where-Object {
                $dir = Split-Path -Parent $_.FullName
                (Test-Path -LiteralPath (Join-Path $dir 'scripts\Install-WingetPatching.ps1'))
            } |
            Select-Object -First 5
        if ($PreferName) {
            $preferred = $hits | Where-Object { $_.Directory.Name -eq $PreferName } | Select-Object -First 1
            if ($preferred) { return $preferred.Directory.FullName }
        }
        if ($hits) { return $hits[0].Directory.FullName }
        return $null
    }

    $packageRoot = Find-PackageRoot -Root $extractDir -PreferName $PackageFolderName
    if (-not $packageRoot) {
        throw "Could not locate package root (version.json + Install-WingetPatching.ps1) under $extractDir"
    }
    Write-BootLog "PackageRoot=$packageRoot"

    $installScript = Join-Path $packageRoot 'scripts\Install-WingetPatching.ps1'
    if (-not (Test-Path -LiteralPath $installScript)) {
        throw "Install script missing: $installScript"
    }

    Write-BootLog 'Launching Install-WingetPatching.ps1'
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
    if ($_.ScriptStackTrace) {
        Write-BootLog ("ScriptStackTrace: " + ($_.ScriptStackTrace -replace '\r?\n', ' <- ')) 'ERROR'
    }
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
