#Requires -Version 5.1
<#
.SYNOPSIS
  Self-contained RMM bootstrap: fetch the WAU Config Deployer package and run Deploy-All.
.DESCRIPTION
  Easy install: download this script from Public_repo main and run it elevated with powershell -File.
  No PackageZipUrl argument is required; the editable default at the top of this file is used.

  Custom package host: edit PackageZipUrl at the top, then upload and run this script.

  One elevated run copies or downloads the package, extracts a zip when needed, runs Deploy-All.ps1
  (Core with settings + Toast Mod + Simplistic + Uninstall addon register), and exits with that code.

  This file does not download another bootstrap.
  PackageZipUrl may be an HTTPS zip URL, a local zip path, or a local package folder.

  Command-line values override the defaults when supplied. A run with no arguments uses the top defaults.

  A thinner package zip is not published yet, so the default URL is the Public_repo main archive.
  The extractor finds wau-config-deployer inside that zip (or a zip/folder that contains only this package).
.EXAMPLE
  # Uses the pinned PackageZipUrl + ExpectedSha256 defaults at the top.
  powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Bootstrap-WauConfigDeployer.ps1
.EXAMPLE
  # Custom host (rebuild zip with scripts/New-WauConfigDeployerReleaseZip.ps1 and update these three):
  #   $PackageZipUrl  = 'https://files.example.com/wau-config-deployer.zip'
  #   $ExpectedSha256 = '<sha256>'
  #   $SkipHashCheck  = $false
#>

# ---------------------------------------------------------------------------
# Operator settings — pinned release zip (not floating main). Rebuild + re-pin after each package bump.
# ---------------------------------------------------------------------------
[CmdletBinding()]
param(
    # HTTPS URL, local zip path, or local package folder (package root or a parent that contains wau-config-deployer).
    [string]$PackageZipUrl = 'https://github.com/gryteklut/Public_repo/releases/download/wau-config-deployer-v0.1.36/wau-config-deployer.zip',

    # SHA256 of the release zip. Always checked when set; required unless SkipHashCheck is true.
    [string]$ExpectedSha256 = 'f29c700ba9c18e163827a4a3842e265251d628eb645c5da2dd5351d0fd5f03dd',

    # false = require ExpectedSha256 (production default). true only for local unsigned zips.
    [bool]$SkipHashCheck = $false,

    [string]$PackageFolderName = 'wau-config-deployer'
)

$ErrorActionPreference = 'Stop'

if ($env:OS -eq 'Windows_NT' -and [Environment]::Is64BitOperatingSystem -and -not [Environment]::Is64BitProcess) {
    $nativePs = Join-Path $env:SystemRoot 'Sysnative\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $nativePs) {
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
        if (-not [string]::IsNullOrWhiteSpace($PackageZipUrl)) {
            $argList += @('-PackageZipUrl', $PackageZipUrl)
        }
        if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
            $argList += @('-ExpectedSha256', $ExpectedSha256)
        }
        # Default is $true; omit the switch. PS 5.1 does not coerce "True"/"False" strings to [bool].
        if (-not $SkipHashCheck) {
            $argList += '-SkipHashCheck:$false'
        }
        if (-not [string]::IsNullOrWhiteSpace($PackageFolderName)) {
            $argList += @('-PackageFolderName', $PackageFolderName)
        }
        foreach ($a in $argList) {
            if ($null -eq $a -or ([string]$a).Length -eq 0) {
                throw 'Sysnative relaunch ArgumentList contained an empty element.'
            }
        }
        $child = Start-Process -FilePath $nativePs -ArgumentList $argList -Wait -PassThru -NoNewWindow
        exit $child.ExitCode
    }
}

function Write-BootLog {
    param([string]$Message, [string]$Level = 'INFO')
    Write-Output ('[{0}] [{1}] {2}' -f ([DateTime]::UtcNow.ToString('o')), $Level, $Message)
}

function Test-WauConfigDeployerPackageRoot {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Container)) {
        return $false
    }
    if (-not (Test-Path -LiteralPath (Join-Path $Path 'version.json'))) {
        return $false
    }
    return (
        (Test-Path -LiteralPath (Join-Path $Path 'Deploy-All.ps1')) -or
        (Test-Path -LiteralPath (Join-Path $Path 'scripts\Install-StockWau.ps1'))
    )
}

function Find-PackageRoot {
    # Fixed candidates only: <root>, <root>\<name>, <root>\<single top folder>\<name> (GitHub archive).
    param([string]$Root, [string]$PreferName)
    $candidates = @($Root, (Join-Path $Root $PreferName))
    $top = @(Get-ChildItem -LiteralPath $Root -Directory -Force -ErrorAction SilentlyContinue)
    if ($top.Count -eq 1) { $candidates += Join-Path $top[0].FullName $PreferName }
    foreach ($c in $candidates) {
        if (Test-WauConfigDeployerPackageRoot -Path $c) { return (Resolve-Path -LiteralPath $c).Path }
    }
    return $null
}

function Expand-PackageZip {
    param([string]$ZipPath, [string]$ExtractDir)
    Write-BootLog "Extracting to $ExtractDir"
    if (Test-Path -LiteralPath "$env:SystemRoot\System32\tar.exe") {
        & "$env:SystemRoot\System32\tar.exe" -xf $ZipPath -C $ExtractDir
        if ($LASTEXITCODE -ne 0) { throw "tar extract failed with exit $LASTEXITCODE" }
    }
    else {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $ExtractDir)
    }
}

function Assert-PackageZipHash {
    param([string]$ZipPath, [string]$Expected, [bool]$Skip)
    $want = ([string]$Expected).Trim()
    if (-not [string]::IsNullOrWhiteSpace($want)) {
        $hash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($hash -ne $want.ToLowerInvariant()) {
            throw "Package zip SHA256 mismatch. Expected $($want.ToLowerInvariant()), got $hash"
        }
        Write-BootLog "SHA256 OK: $hash"
        return
    }
    if (-not $Skip) {
        throw 'ExpectedSha256 is required unless SkipHashCheck is true.'
    }
    Write-BootLog 'SkipHashCheck set — not verifying zip hash' 'WARN'
}

try {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Bootstrap-WauConfigDeployer.ps1 must run elevated (Administrator / SYSTEM).'
    }

    if ([string]::IsNullOrWhiteSpace($PackageZipUrl)) {
        throw 'PackageZipUrl is empty. Edit the operator setting at the top of this script.'
    }

    Write-BootLog "PackageZipUrl=$PackageZipUrl"

    $packageRoot = $null
    if (Test-Path -LiteralPath $PackageZipUrl -PathType Container) {
        Write-BootLog "Using local package folder: $PackageZipUrl"
        $packageRoot = Find-PackageRoot -Root $PackageZipUrl -PreferName $PackageFolderName
        if (-not $packageRoot) {
            throw "Could not locate wau-config-deployer (version.json + Deploy-All.ps1 or Install-StockWau.ps1) under $PackageZipUrl"
        }
    }
    else {
        # Same rules as New-WauConfigDeployerSecureDirectory in Shared\WauConfigDeployer.Paths.ps1:
        # drop a planted junction, owner Administrators, SYSTEM/Administrators full, Users read. No icacls /T.
        $base = Join-Path $env:ProgramData 'WauConfigDeployer-Bootstrap'
        $item = Get-Item -LiteralPath $base -Force -ErrorAction SilentlyContinue
        if ($item) { [IO.Directory]::Delete($base, -not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) }
        New-Item -ItemType Directory -Path $base -Force | Out-Null
        & icacls.exe $base /setowner '*S-1-5-32-544' /C /Q | Out-Null
        & icacls.exe $base /inheritance:r /grant:r '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' /C /Q | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "icacls failed on $base (exit $LASTEXITCODE)" }
        $WorkRoot = Join-Path $base ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $WorkRoot | Out-Null
        $zipPath = Join-Path $WorkRoot 'package.zip'
        $extractDir = Join-Path $WorkRoot 'extract'
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

        Write-BootLog "WorkRoot=$WorkRoot"

        if (Test-Path -LiteralPath $PackageZipUrl -PathType Leaf) {
            Write-BootLog "Using local zip: $PackageZipUrl"
            Copy-Item -LiteralPath $PackageZipUrl -Destination $zipPath -Force
        }
        else {
            Write-BootLog "Downloading $PackageZipUrl"
            Invoke-WebRequest -Uri $PackageZipUrl -OutFile $zipPath -UseBasicParsing
        }

        if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf)) {
            throw "Package zip missing after download/copy: $zipPath"
        }
        Write-BootLog "Zip size=$((Get-Item -LiteralPath $zipPath).Length) bytes"

        Assert-PackageZipHash -ZipPath $zipPath -Expected $ExpectedSha256 -Skip ([bool]$SkipHashCheck)
        Expand-PackageZip -ZipPath $zipPath -ExtractDir $extractDir

        $packageRoot = Find-PackageRoot -Root $extractDir -PreferName $PackageFolderName
        if (-not $packageRoot) {
            throw "Could not locate wau-config-deployer (version.json + Deploy-All.ps1 or Install-StockWau.ps1) under $extractDir"
        }
    }

    Write-BootLog "PackageRoot=$packageRoot"

    $deployAll = Join-Path $packageRoot 'Deploy-All.ps1'
    $installScript = Join-Path $packageRoot 'scripts\Install-StockWau.ps1'
    $entry = $null
    if (Test-Path -LiteralPath $deployAll) {
        $entry = $deployAll
    }
    elseif (Test-Path -LiteralPath $installScript) {
        $entry = $installScript
    }
    else {
        throw "Deploy-All.ps1 (or scripts\Install-StockWau.ps1) missing under $packageRoot"
    }

    $argList = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $entry,
        '-PackageRoot', $packageRoot
    )
    $p = Start-Process -FilePath 'powershell.exe' -ArgumentList $argList -Wait -PassThru -NoNewWindow
    Write-BootLog "Deploy exit code=$($p.ExitCode) ($([IO.Path]::GetFileName($entry)))"
    exit $p.ExitCode
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-BootLog $msg 'ERROR'
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
