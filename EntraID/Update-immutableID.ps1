param(
    [string]$CsvPath = (Join-Path $PSScriptRoot "users.csv")
)

if (-not (Test-Path -LiteralPath $CsvPath -PathType Leaf)) {
    throw "CSV file not found: $CsvPath"
}

Connect-MgGraph -Scopes "User.ReadWrite.All", "Directory.ReadWrite.All"

# Import CSV as UTF-8 and comma-separated.
$Users = @(Import-Csv -LiteralPath $CsvPath -Encoding UTF8 -Delimiter ',')
if ($Users.Count -eq 0) {
    throw "CSV file contains no user rows: $CsvPath"
}

foreach ($User in $Users) {
    foreach ($Column in @("Id", "email")) {
        if ($User.PSObject.Properties.Name -notcontains $Column) {
            throw "CSV is missing the required column '$Column'."
        }
        if ([string]::IsNullOrWhiteSpace($User.$Column)) {
            throw "CSV column '$Column' is empty for user '$($User.Id)'."
        }
    }
}

$UserCount = $Users.Count
Write-Host "Found $UserCount users in $CsvPath"
Write-Host "This script will do the following in order:"
Write-Host "  1) Update OnPremisesImmutableId using the email column"
Write-Host "  2) Update UserPrincipalName using the email column"
$Confirmation = Read-Host "Type YES to start the update process"
if ($Confirmation -ne "YES") {
    Write-Host "Update cancelled by user. No changes were made."
    return
}

# Phase 1: immutable ID
for ($Index = 0; $Index -lt $UserCount; $Index++) {
    $User = $Users[$Index]
    $Current = $Index + 1
    Write-Progress -Activity "Phase 1 - Updating OnPremisesImmutableId" -Status "User $Current of $UserCount: $($User.Id)" -PercentComplete (($Current / $UserCount) * 100)
    Write-Host "[$Current/$UserCount] Updating immutabe ID for $($User.Id) -> $($User.email)"
    Update-MgUser -UserId $User.Id -OnPremisesImmutableId $User.email -ErrorAction Stop
}
Write-Progress -Activity "Phase 1 - Updating OnPremisesImmutableId" -Completed

# Phase 2: UPN
for ($Index = 0; $Index -lt $UserCount; $Index++) {
    $User = $Users[$Index]
    $Current = $Index + 1
    Write-Progress -Activity "Phase 2 - Updating UserPrincipalName" -Status "User $Current of $UserCount: $($User.Id)" -PercentComplete (($Current / $UserCount) * 100)
    Write-Host "[$Current/$UserCount] Updating UPN for $($User.Id) -> $($User.email)"
    Update-MgUser -UserId $User.Id -UserPrincipalName $User.email -ErrorAction Stop
}
Write-Progress -Activity "Phase 2 - Updating UserPrincipalName" -Completed

Write-Host "Completed both update phases for $UserCount users."
