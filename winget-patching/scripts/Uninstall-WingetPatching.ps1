#Requires -Version 5.1
<#
.SYNOPSIS
  Remove Winget Patching policy files and optionally uninstall WAU MSI.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [switch]$RemoveWau,
    # Default empty: $PSScriptRoot can be '' on Windows PowerShell 5.1 (-File), which breaks Join-Path.
    [string]$PackageRoot = ''
)

$ErrorActionPreference = 'Stop'

$script:InvocationPath = $null
if ($MyInvocation -and $MyInvocation.MyCommand -and $MyInvocation.MyCommand.Path) {
    $script:InvocationPath = [string]$MyInvocation.MyCommand.Path
}
$script:CommandPath = ''
if ($PSCommandPath) { $script:CommandPath = [string]$PSCommandPath }
$script:CapturedScriptRoot = ''
if ($PSScriptRoot) { $script:CapturedScriptRoot = [string]$PSScriptRoot }

function Resolve-WPBootstrapRoot {
    param([string]$Hint)

    $candidates = New-Object System.Collections.Generic.List[string]
    function Add-Candidate([string]$Path) {
        if ([string]::IsNullOrWhiteSpace($Path)) { return }
        try { $full = [System.IO.Path]::GetFullPath($Path) } catch { $full = $Path.TrimEnd('\', '/') }
        if (-not [string]::IsNullOrWhiteSpace($full) -and -not $candidates.Contains($full)) {
            [void]$candidates.Add($full)
        }
    }

    Add-Candidate $Hint

    $scriptDir = $null
    if (-not [string]::IsNullOrWhiteSpace($script:CapturedScriptRoot)) {
        $scriptDir = $script:CapturedScriptRoot
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:InvocationPath)) {
        $scriptDir = Split-Path -Parent $script:InvocationPath
    }
    elseif (-not [string]::IsNullOrWhiteSpace($script:CommandPath)) {
        $scriptDir = Split-Path -Parent $script:CommandPath
    }
    else {
        $scriptDir = (Get-Location).Path
    }

    Add-Candidate $scriptDir
    if (-not [string]::IsNullOrWhiteSpace($scriptDir)) {
        Add-Candidate (Split-Path -Parent $scriptDir)
    }

    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath (Join-Path $c 'version.json')) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }

    $tried = if ($candidates.Count -gt 0) { $candidates -join '; ' } else { '(none)' }
    throw "Could not locate package root (version.json not found). Tried: $tried. Pass -PackageRoot to the package folder that contains version.json."
}

try {
    $root = Resolve-WPBootstrapRoot -Hint $PackageRoot
    . (Join-Path $root 'Shared\WingetPatching.Paths.ps1')

    & (Join-Path $root 'scripts\Disable-WingetPatchingTasks.ps1')

    $paths = Get-WingetPatchingPathBag
    if (Test-Path -LiteralPath $paths.PolicyRoot) {
        Remove-Item -LiteralPath $paths.PolicyRoot -Recurse -Force
        Write-Output "Removed $($paths.PolicyRoot)"
    }

    if ($RemoveWau) {
        # Prefer Uninstall registry + msiexec /x (Win32_Product is slow and often misses WiX packages).
        $uninstKeys = @(
            'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
            'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
        )
        $apps = Get-ItemProperty -Path $uninstKeys -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -match 'Winget-AutoUpdate|Winget AutoUpdate' }

        $removed = $false
        foreach ($app in @($apps)) {
            $productCode = [string]$app.PSChildName
            if ($productCode -match '^\{[0-9A-Fa-f\-]+\}$') {
                Write-Output "msiexec /x $productCode ($($app.DisplayName))"
                $p = Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x', $productCode, '/qn', '/norestart') -Wait -PassThru
                Write-Output "msiexec /x exit $($p.ExitCode)"
                if ($p.ExitCode -in @(0, 1605, 1614, 3010)) {
                    $removed = $true
                }
            }
            elseif ($app.UninstallString) {
                Write-Output "UninstallString present but not a product code: $($app.UninstallString)"
            }
        }

        if (-not $removed) {
            $product = Get-CimInstance -ClassName Win32_Product -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match 'Winget-AutoUpdate|Winget AutoUpdate' } |
                Select-Object -First 1
            if ($product) {
                $product.Uninstall() | Out-Null
                Write-Output "Uninstalled WAU product via Win32_Product $($product.Name)"
                $removed = $true
            }
        }

        if (-not $removed) {
            Write-Output 'WAU product not found in Uninstall registry or Win32_Product'
        }

        # WAU custom actions may leave \WAU\ tasks; remove known names after MSI uninstall.
        $taskPath = '\WAU\'
        foreach ($name in @('Winget-AutoUpdate', 'Winget-AutoUpdate-UserContext', 'Winget-AutoUpdate-Notify', 'Winget-AutoUpdate-Policies')) {
            $task = Get-ScheduledTask -TaskName $name -TaskPath $taskPath -ErrorAction SilentlyContinue
            if (-not $task) {
                $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue | Select-Object -First 1
            }
            if ($task) {
                Unregister-ScheduledTask -TaskName $task.TaskName -TaskPath $task.TaskPath -Confirm:$false -ErrorAction SilentlyContinue
                Write-Output "Unregistered leftover task $($task.TaskPath)$($task.TaskName)"
            }
        }
    }

    exit 0
}
catch {
    $msg = $_.Exception.Message
    if ([string]::IsNullOrWhiteSpace($msg)) { $msg = [string]$_ }
    Write-Output ("[{0}] [ERROR] {1}" -f ([DateTime]::UtcNow.ToString('o')), $msg)
    Write-Error -Message $msg -ErrorAction Continue
    exit 1
}
