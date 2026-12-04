<#
.SYNOPSIS
    Changes an employee's role and access in the iamstudio.test AD lab.

.DESCRIPTION
    Validates the destination role before modifying an existing account.
    Removes obsolete managed role groups, updates the department, title
    and OU, then grants the approved new role group. Preserves unrelated
    memberships and credentials. Records before and after states.
    Incomplete changes require review; no automatic access restoration.

.EXAMPLE
    .\mover.ps1 -Username ethan.reed -NewDepartment IT -NewJobTitle "IT Helpdesk Technician" -WhatIf

.EXAMPLE
    .\mover.ps1 -Username ethan.reed -NewDepartment IT -NewJobTitle "IT Helpdesk Technician" -Confirm
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]{0,19}$')]
    [string]$Username,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$NewDepartment,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$NewJobTitle,

    [string]$LogDirectory = 'C:\IAM-Lab\logs'
)

$ErrorActionPreference = 'Stop'
$domainDN = 'DC=iamstudio,DC=test'
$domainName = 'iamstudio.test'
$roles = @(
    [pscustomobject]@{ Department = 'Finance'; Title = 'Finance Analyst'; Group = 'Finance-Readers' }
    [pscustomobject]@{ Department = 'HR'; Title = 'HR Administrator'; Group = 'HR-Admins' }
    [pscustomobject]@{ Department = 'IT'; Title = 'IT Helpdesk Technician'; Group = 'IT-Helpdesk' }
    [pscustomobject]@{ Department = 'Marketing'; Title = 'Marketing Editor'; Group = 'Marketing-Editors' }
)
$Username = $Username.ToLowerInvariant()
$properties = @('Department','Title','MemberOf','PrimaryGroupID','AdminCount','ServicePrincipalName','SIDHistory')
$logPath = $server = $userId = $null
$changed = $false
$result = [pscustomobject][ordered]@{
    TimestampUTC = [DateTime]::UtcNow.ToString('o')
    Operator = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    Username = $Username
    Status = 'FAILED'
    ObjectGUID = ''
    OriginalDepartment = ''
    OriginalTitle = ''
    OriginalDN = ''
    OriginalEnabled = ''
    OriginalGroups = ''
    RequestedDepartment = $NewDepartment
    RequestedTitle = $NewJobTitle
    TargetGroup = ''
    FinalDepartment = ''
    FinalTitle = ''
    FinalDN = ''
    FinalGroups = ''
    FinalEnabled = ''
    Detail = ''
}

function Write-Audit {
    $result.TimestampUTC = [DateTime]::UtcNow.ToString('o')
    $result | Export-Csv -LiteralPath $logPath -Append -NoTypeInformation -Encoding UTF8 -WhatIf:$false -Confirm:$false
}

function Test-InOU {
    param([string]$OU)
    $match = Get-ADUser -Filter "SamAccountName -eq '$Username'" `
        -SearchBase $OU -SearchScope OneLevel -Server $server
    return ($null -ne $match -and $match.ObjectGUID -eq $userId)
}

function Read-State {
    $current = Get-ADUser -Identity $userId -Properties $properties -Server $server
    $result.FinalDepartment = $current.Department
    $result.FinalTitle = $current.Title
    $result.FinalDN = $current.DistinguishedName
    $result.FinalGroups = @($current.MemberOf | Where-Object { $_ }) -join '; '
    $result.FinalEnabled = $current.Enabled
    return $current
}

function Test-ProtectedGroup {
    param($Group)
    return ($Group.SID.Value -match '^S-1-5-32-(544|548|549|550|551|552)$' -or
        $Group.SID.Value -match '^S-1-5-21-\d+-\d+-\d+-(512|516|518|519|520|521|526|527)$')
}

function Assert-AccessReady {
    param($Current)
    if (-not $Current.Enabled -or $Current.PrimaryGroupID -ne 513) {
        throw 'Account state changed unexpectedly. Manual review required.'
    }
    $effective = @(Get-ADAccountAuthorizationGroup -Identity $Current -Server $server)
    if ($effective | Where-Object { Test-ProtectedGroup -Group $_ }) {
        throw 'Privileged group membership. Manual review required.'
    }
    # Query live directory membership, not token group information, after removal.
    foreach ($groupDN in $obsoleteDNs) {
        $remaining = Get-ADGroupMember -Identity $groupDN -Recursive -Server $server |
            Where-Object { $_.ObjectGUID -eq $Current.ObjectGUID }
        if ($remaining) {
            throw "Obsolete role membership remains: $groupDN"
        }
    }
}

try {
    if (-not $WhatIfPreference) {
        if (-not (Test-Path -LiteralPath $LogDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $LogDirectory -Force -Confirm:$false | Out-Null
        }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $suffix = [guid]::NewGuid().ToString('N').Substring(0,8)
        $logPath = Join-Path $LogDirectory "mover-$stamp-$suffix.csv"
        $result.Status = 'STARTED'
        $result.Detail = 'Role change requested; no AD changes yet.'
        Write-Audit
    }

    # A department and job title must match an approved pair.
    $role = $roles | Where-Object {
        $_.Department -eq $NewDepartment.Trim() -and $_.Title -eq $NewJobTitle.Trim()
    }
    if (-not $role) { throw 'No approved department and job title mapping.' }
    $result.RequestedDepartment = $role.Department
    $result.RequestedTitle = $role.Title
    $result.TargetGroup = $role.Group

    Import-Module ActiveDirectory
    $domain = Get-ADDomain -Identity $domainName -Server $domainName
    if ($domain.DistinguishedName -ne $domainDN) { throw 'Unexpected domain.' }
    $server = $domain.PDCEmulator
    if (-not $server) { throw 'No writable domain controller selected.' }

    $user = Get-ADUser -Filter "SamAccountName -eq '$Username'" -Properties $properties -Server $server
    if (-not $user) { throw 'Account not found.' }
    $userId = $user.ObjectGUID
    $result.ObjectGUID = $userId.ToString()
    $result.OriginalDepartment = $user.Department
    $result.OriginalTitle = $user.Title
    $result.OriginalDN = $user.DistinguishedName
    $result.OriginalEnabled = $user.Enabled
    $beforeGroups = @($user.MemberOf | Where-Object { $_ })
    $result.OriginalGroups = $beforeGroups -join '; '

    # Only enabled employees in the four managed OUs may be moved.
    $allowedOUs = $roles | ForEach-Object { "OU=$($_.Department),$domainDN" }
    $sourceOU = $allowedOUs | Where-Object {
        $user.DistinguishedName.EndsWith(",$_",
            [System.StringComparison]::OrdinalIgnoreCase)
    } | Select-Object -First 1
    if (-not $sourceOU -or -not (Test-InOU -OU $sourceOU)) {
        throw 'Account is outside the approved employee OUs.'
    }
    $rid = [int]($user.SID.Value.Split('-')[-1])
    if (-not $user.Enabled -or $rid -lt 1000 -or $user.AdminCount -eq 1 -or
        $user.ServicePrincipalName -or $user.SIDHistory -or $user.PrimaryGroupID -ne 513) {
        throw 'Disabled, protected or non-standard account. Manual review required.'
    }
    $effective = @(Get-ADAccountAuthorizationGroup -Identity $user -Server $server)
    if ($effective | Where-Object { Test-ProtectedGroup -Group $_ }) {
        throw 'Privileged group membership. Manual review required.'
    }

    # Resolve every managed group to its actual distinguished name.
    $targetOU = "OU=$($role.Department),$domainDN"
    Get-ADOrganizationalUnit -Identity $targetOU -Server $server | Out-Null
    $managedGroups = @()
    foreach ($entry in $roles) {
        $group = Get-ADGroup -Identity $entry.Group -Properties AdminCount,MemberOf -Server $server
        if ($group.GroupCategory -ne 'Security' -or $group.AdminCount -eq 1 -or
            (Test-ProtectedGroup -Group $group)) {
            throw "Unexpected or protected role group: $($entry.Group)"
        }
        $managedGroups += $group
    }
    $targetGroup = $managedGroups | Where-Object { $_.SamAccountName -eq $role.Group }
    if (-not $targetGroup) { throw 'Approved target group not found.' }
    # Lab role groups are standalone. Refuse unexpected inherited access.
    if ($targetGroup.MemberOf) {
        throw 'Target role group has parent memberships. Manual review required.'
    }
    $targetDN = $targetGroup.DistinguishedName
    $managedDNs = @($managedGroups | ForEach-Object { $_.DistinguishedName })
    $obsoleteDNs = @($managedDNs | Where-Object { $_ -ne $targetDN })
    $removeDNs = @($beforeGroups | Where-Object { $obsoleteDNs -contains $_ })
    $preserveDNs = @($beforeGroups | Where-Object { $managedDNs -notcontains $_ })

    $alreadyDone = ($user.Department -eq $role.Department -and
        $user.Title -eq $role.Title -and $sourceOU -eq $targetOU -and
        $beforeGroups -contains $targetDN -and $removeDNs.Count -eq 0)
    if ($alreadyDone) {
        Assert-AccessReady -Current $user
        $result.Status = 'SKIPPED'
        $result.Detail = 'Role already matches; account unchanged.'
    }
    else {
        $removeText = if ($removeDNs.Count) { $removeDNs -join '; ' } else { '(none)' }
        $action = "Remove: $removeText; set role: $($role.Department) / $($role.Title); move to $targetOU; ensure group: $($role.Group)"
        if (-not $PSCmdlet.ShouldProcess($Username, $action)) {
            $result.Status = if ($WhatIfPreference) { 'PREVIEW' } else { 'SKIPPED' }
            $result.Detail = 'No AD changes made.'
        }
        else {
            $result.Status = 'BEFORE'
            $result.Detail = 'Original access recorded; destination validated.'
            Write-Audit

            # Stop at the first failed change. Never restore obsolete access.
            $changed = $true
            foreach ($groupDN in $removeDNs) {
                Remove-ADGroupMember -Identity $groupDN -Members $user -Server $server -Confirm:$false
            }
            $current = Read-State
            if ($current.MemberOf | Where-Object { $obsoleteDNs -contains $_ }) {
                throw 'Obsolete direct role memberships remain.'
            }
            Assert-AccessReady -Current $current

            if ($current.Department -ne $role.Department -or $current.Title -ne $role.Title) {
                Set-ADUser -Identity $userId -Department $role.Department -Title $role.Title -Server $server -Confirm:$false
            }
            if (-not (Test-InOU -OU $targetOU)) {
                Move-ADObject -Identity $userId -TargetPath $targetOU -Server $server -Confirm:$false
            }

            # Do not grant new access until the role and location are correct.
            $current = Read-State
            if ($current.Department -ne $role.Department -or $current.Title -ne $role.Title -or
                -not (Test-InOU -OU $targetOU)) {
                throw 'Destination attributes or OU could not be verified.'
            }
            Assert-AccessReady -Current $current
            $currentUnrelated = @($current.MemberOf | Where-Object { $managedDNs -notcontains $_ })
            if ($currentUnrelated.Count -ne $preserveDNs.Count -or
                ($preserveDNs | Where-Object { $currentUnrelated -notcontains $_ })) {
                throw 'Unrelated direct memberships changed. Manual review required.'
            }
            if ($current.MemberOf -notcontains $targetDN) {
                Add-ADGroupMember -Identity $targetGroup -Members $current -Server $server -Confirm:$false
            }

            $current = Read-State
            Assert-AccessReady -Current $current
            $finalGroups = @($current.MemberOf | Where-Object { $_ })
            $expectedGroups = @($preserveDNs + $targetDN)
            if ($current.Department -ne $role.Department -or $current.Title -ne $role.Title -or
                -not (Test-InOU -OU $targetOU) -or
                $current.SamAccountName -ne $user.SamAccountName -or
                $current.UserPrincipalName -ne $user.UserPrincipalName -or
                $current.SID.Value -ne $user.SID.Value -or
                $finalGroups.Count -ne $expectedGroups.Count -or
                ($expectedGroups | Where-Object { $finalGroups -notcontains $_ })) {
                throw 'Final state differs from the approved role change.'
            }

            $result.Status = 'SUCCESS'
            $result.Detail = 'Role, OU and group membership verified; unrelated direct memberships retained.'
        }
    }
}
catch {
    $result.Status = if ($changed) { 'REVIEW' } else { 'FAILED' }
    $result.Detail = $_.Exception.Message
}
finally {
    if ($userId -and $server) {
        try { Read-State | Out-Null }
        catch {
            $result.Detail += " | Final read failed: $($_.Exception.Message)"
            if ($changed) { $result.Status = 'REVIEW' }
        }
    }
    if ($logPath) {
        try { Write-Audit }
        catch {
            $result.Status = 'REVIEW'
            $result.Detail += " | Audit write failed: $($_.Exception.Message)"
        }
    }
}

$colour = switch ($result.Status) {
    'SUCCESS' { 'Green' }
    'FAILED'  { 'Red' }
    'PREVIEW' { 'Cyan' }
    default   { 'Yellow' }
}
Write-Host "[$($result.Status)] $Username - $($result.Detail)" -ForegroundColor $colour
$result | Select-Object Username,Status,OriginalDepartment,FinalDepartment,
    OriginalTitle,FinalTitle,OriginalGroups,FinalGroups,FinalDN,FinalEnabled | Format-List
if ($logPath) { Write-Host "Audit log: $logPath" }
