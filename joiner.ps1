<#
.SYNOPSIS
    Provisions new employees in the iamstudio.test AD lab.

.DESCRIPTION
    Validates CSV records and approved role mappings. Creates disabled
    accounts, configures credentials and group membership, verifies the
    assignment, then enables the account. Existing accounts are never
    changed. Writes a per-run CSV log unless WhatIf is used.

.EXAMPLE
    .\joiner.ps1 -WhatIf

.EXAMPLE
    .\joiner.ps1 -CsvPath .\new-starters.csv
#>

#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [string]$CsvPath = (Join-Path $PSScriptRoot "new-starters.csv")
)

Import-Module ActiveDirectory -ErrorAction Stop
$ErrorActionPreference = "Stop"

# Configuration: use the same domain controller for reads and writes.
$domainName = "iamstudio.test"
$domain = Get-ADDomain -Identity $domainName -Server $domainName
$server = $domain.PDCEmulator
$minLength = (Get-ADDefaultDomainPasswordPolicy -Server $server).MinPasswordLength

$roleToGroup = @{
    "Finance|Finance Analyst" = "Finance-Readers"
    "HR|HR Administrator" = "HR-Admins"
    "IT|IT Helpdesk Technician" = "IT-Helpdesk"
    "Marketing|Marketing Editor" = "Marketing-Editors"
}

# Validate the input file before making changes.
$users = @(Import-Csv -LiteralPath $CsvPath)
if ($users.Count -eq 0) {
    throw "The CSV contains no employee records."
}
$required = "FirstName", "LastName", "Department", "JobTitle"
foreach ($column in $required) {
    if ($column -notin $users[0].PSObject.Properties.Name) {
        throw "Missing CSV column: $column"
    }
}

# Normalise names and roles and detect ambiguous duplicate input.
$records = @(foreach ($user in $users) {
    $first = ([string]$user.FirstName).Trim()
    $last = ([string]$user.LastName).Trim()
    [pscustomobject]@{
        FirstName = $first
        LastName = $last
        Department = ([string]$user.Department).Trim()
        JobTitle = ([string]$user.JobTitle).Trim()
        Username = "$first.$last".ToLowerInvariant()
    }
})
$duplicates = @($records | Group-Object Username |
    Where-Object Count -gt 1 | Select-Object -ExpandProperty Name)

# A unique audit file for each live run. Preview does not write files.
$logPath = $null
if (-not $WhatIfPreference) {
    $logDir = Join-Path $PSScriptRoot "logs"
    New-Item -Path $logDir -ItemType Directory -Force | Out-Null
    $runId = (Get-Date -Format "yyyyMMdd-HHmmss") + "-" +
        [guid]::NewGuid().ToString("N").Substring(0,8)
    $logPath = Join-Path $logDir "joiner-$runId.csv"
    'TimestampUTC,Username,Department,JobTitle,OU,Group,Status,Stage,Detail' |
        Set-Content -LiteralPath $logPath -Encoding UTF8
}

$results = @()

foreach ($user in $records) {
    $username = $user.Username
    $name = "$($user.FirstName) $($user.LastName)"
    $role = "$($user.Department)|$($user.JobTitle)"
    $groupName = $roleToGroup[$role]
    $ou = "OU=$($user.Department),$($domain.DistinguishedName)"
    $password = $null
    $created = $null

    $result = [pscustomobject][ordered]@{
        TimestampUTC = [DateTime]::UtcNow.ToString("o")
        Username = $username
        Department = $user.Department
        JobTitle = $user.JobTitle
        OU = $ou
        Group = $groupName
        Status = "SKIPPED"
        Stage = "Validation"
        Detail = ""
    }

    try {
        # Validate required fields and this lab's naming convention.
        if (-not $user.FirstName -or -not $user.LastName -or
            -not $user.Department -or -not $user.JobTitle) {
            $result.Detail = "Missing required employee data"
            continue
        }
        if ($username -notmatch '^[a-z0-9]+\.[a-z0-9]+$' -or
            $username.Length -gt 20) {
            $result.Detail = "Username requires manual review"
            continue
        }
        if ($username -in $duplicates) {
            $result.Detail = "Duplicate username in input CSV"
            continue
        }
        if (-not $groupName) {
            $result.Detail = "No approved department and job title mapping"
            continue
        }

        $result.Stage = "Existing account check"
        $existing = Get-ADUser -Filter {SamAccountName -eq $username} -Server $server
        if ($existing) {
            if ($existing.Enabled) {
                $result.Detail = "Account already exists; unchanged"
            }
            else {
                $result.Status = "REVIEW"
                $result.Detail = "Disabled account exists; investigate before recovery"
            }
            continue
        }

        # Confirm the OU and security group exist before account creation.
        $result.Stage = "Directory validation"
        Get-ADOrganizationalUnit -Identity $ou -Server $server | Out-Null
        $group = Get-ADGroup -Identity $groupName -Server $server
        if ($group.GroupCategory -ne "Security") {
            throw "Mapped group is not a security group."
        }

        if (-not $PSCmdlet.ShouldProcess(
            $username, "Create in $ou and assign $groupName"
        )) {
            $result.Status = "PREVIEW"
            $result.Detail = "No AD changes made"
            continue
        }

        # Passwords are entered securely and never written to the log.
        $result.Stage = "Password input"
        $password = Read-Host "Temporary password for $username (minimum $minLength characters)" -AsSecureString
        if ($null -eq $password -or $password.Length -lt $minLength) {
            throw "Password cancelled or below the domain minimum length."
        }

        # Create a disabled account and retain its unique AD identity.
        $result.Stage = "Create disabled account"
        $newUser = @{
            Name = $name
            DisplayName = $name
            GivenName = $user.FirstName
            Surname = $user.LastName
            SamAccountName = $username
            UserPrincipalName = "$username@$domainName"
            Department = $user.Department
            Title = $user.JobTitle
            Path = $ou
            Enabled = $false
            Server = $server
        }
        $created = New-ADUser @newUser -PassThru -Confirm:$false

        # Configure the password before enabling the account.
        $result.Stage = "Password configuration"
        Set-ADAccountPassword -Identity $created.ObjectGUID -Reset -NewPassword $password -Server $server -Confirm:$false
        Set-ADUser -Identity $created.ObjectGUID -ChangePasswordAtLogon $true -Server $server -Confirm:$false

        $result.Stage = "Group assignment"
        Add-ADGroupMember -Identity $group.ObjectGUID -Members $created -Server $server -Confirm:$false

        # Independently verify OU, identity attributes and direct membership.
        $result.Stage = "Pre-activation verification"
        $check = Get-ADUser -Identity $created.ObjectGUID -Properties Department,Title,MemberOf -Server $server
        if ($check.Enabled -or
            $check.DistinguishedName -notlike "*,$ou" -or
            $check.Department -ne $user.Department -or
            $check.Title -ne $user.JobTitle -or
            $group.DistinguishedName -notin $check.MemberOf) {
            throw "Account or group assignment failed verification."
        }

        $result.Stage = "Activation"
        Enable-ADAccount -Identity $created.ObjectGUID -Server $server -Confirm:$false

        $result.Stage = "Final verification"
        $check = Get-ADUser -Identity $created.ObjectGUID -Properties MemberOf -Server $server
        if (-not $check.Enabled -or $group.DistinguishedName -notin $check.MemberOf) {
            throw "Account activation or group membership could not be verified."
        }

        $result.Status = "SUCCESS"
        $result.Stage = "Complete"
        $result.Detail = "Account enabled; direct group membership verified"
    }
    catch {
        $result.Status = "FAILED"
        $result.Detail = $_.Exception.Message

        # If this run created an account, attempt to leave it disabled.
        # Never disable or reactivate an account that existed beforehand.
        if ($null -ne $created) {
            try {
                Disable-ADAccount -Identity $created.ObjectGUID -Server $server -Confirm:$false
                $result.Detail += "; new account disabled; manual review required"
            }
            catch {
                $result.Detail += "; could not confirm disabled state; investigate immediately"
            }
        }
        elseif ($result.Stage -eq "Create disabled account") {
            $result.Detail += "; account creation uncertain; check AD"
        }
    }
    finally {
        if ($null -ne $password) { $password.Dispose() }
        $results += $result

        $colour = switch ($result.Status) {
            "SUCCESS" { "Green" }
            "FAILED"  { "Red" }
            "PREVIEW" { "Cyan" }
            default   { "Yellow" }
        }
        Write-Host "[$($result.Status)] $username - $($result.Detail)" -ForegroundColor $colour

        if ($logPath) {
            # A logging failure stops further provisioning.
            $result | Export-Csv -LiteralPath $logPath -Append -NoTypeInformation -Encoding UTF8
        }
    }
}

Write-Host "`nJoiner run summary:"
$results | Group-Object Status | Select-Object Name,Count | Format-Table -AutoSize
if ($logPath) { Write-Host "Audit log: $logPath" }
