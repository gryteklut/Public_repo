param(
    [Parameter(Mandatory = $true)]
    [string]$CsvPath
)

Connect-MgGraph -Scopes "User.ReadWrite.All", "Directory.ReadWrite.All"

$Users = @(Import-Csv -Path $CsvPath)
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
    #Vi kjører først en gang med update immutableid, deretter ny run med UPN.
    Update-MgUser -UserId $User.Id -OnPremisesImmutableId $User.email
    #Update-MgUser -UserId $User.Id -UserPrincipalName $User.email
}
