<#
.SYNOPSIS
    Offboards one employee in the iamstudio.test Active Directory lab.

.DESCRIPTION
    Validates the identity, records original access, disables the account,
    removes direct group memberships and moves the account to the Disabled OU.
    Retains the primary group and never deletes or enables an account.
    Verifies the final state and writes a per-run CSV audit log.
    WhatIf previews changes without writing to AD or creating a log.

.EXAMPLE
    .\leaver.ps1 -Username sophia.king -WhatIf

.EXAMPLE
    .\leaver.ps1 -Username sophia.king -Confirm
#>
#Requires -Version 5.1
[CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[a-zA-Z0-9][a-zA-Z0-9._-]{0,19}$')]
    [string]$Username,

    [string]$LogDirectory = 'C:\IAM-Lab\logs'
)

$ErrorActionPreference = 'Stop'
$domainName = 'iamstudio.test'
$domainDN = 'DC=iamstudio,DC=test'
$disabledOU = "OU=Disabled,$domainDN"
$allowedOUs = @('Finance', 'HR', 'IT', 'Marketing', 'Disabled') |
    ForEach-Object { "OU=$_,$domainDN" }

$Username = $Username.ToLowerInvariant()
$logPath = $null
$changed = $false
$userId = $null
$server = $null
$properties = @('MemberOf','PrimaryGroupID','AdminCount','ServicePrincipalName','SIDHistory')
$errors = New-Object 'System.Collections.Generic.List[string]'
$removed = New-Object 'System.Collections.Generic.List[string]'

$result = [pscustomobject][ordered]@{
    TimestampUTC       = [DateTime]::UtcNow.ToString('o')
    Username           = $Username
    Operator           = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
    Status             = 'FAILED'
    ObjectGUID         = ''
    OriginalDN         = ''
    OriginalEnabled    = ''
    OriginalGroups     = ''
    PrimaryGroupID     = ''
    RemovedGroups      = ''
    FinalDN            = ''
    FinalEnabled       = ''
    RemainingGroups    = ''
    Detail             = ''
}

function Write-Audit {
    $result.TimestampUTC = [DateTime]::UtcNow.ToString('o')
    $result | Export-Csv -LiteralPath $logPath -Append -NoTypeInformation -Encoding UTF8 -WhatIf:$false -Confirm:$false
}

function Test-DirectOU {
    param([string]$OU, [guid]$Id)
    $match = Get-ADUser -Filter "SamAccountName -eq '$Username'" `
        -SearchBase $OU -SearchScope OneLevel -Server $server
    return ($null -ne $match -and $match.ObjectGUID -eq $Id)
}

function Read-FinalState {
    $current = Get-ADUser -Identity $userId -Properties $properties -Server $server
    $result.FinalDN = $current.DistinguishedName
    $result.FinalEnabled = $current.Enabled
    $result.RemainingGroups = @($current.MemberOf | Where-Object { $_ }) -join '; '
    return $current
}

try {
    # Open the audit file before any directory changes. Preview writes nothing.
    if (-not $WhatIfPreference) {
        if (-not (Test-Path -LiteralPath $LogDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $LogDirectory -Force -Confirm:$false | Out-Null
        }
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $suffix = [guid]::NewGuid().ToString('N').Substring(0,8)
        $logPath = Join-Path $LogDirectory "leaver-$stamp-$suffix.csv"
        $result.Status = 'STARTED'
        $result.Detail = 'Offboarding requested; no AD changes yet.'
        Write-Audit
    }

    Import-Module ActiveDirectory
    # Use one writable DC throughout to avoid inconsistent replication reads.
    $domain = Get-ADDomain -Identity $domainName -Server $domainName
    if ($domain.DistinguishedName -ne $domainDN) {
        throw 'Unexpected domain. No changes allowed.'
    }
    $server = $domain.PDCEmulator
    if (-not $server) { throw 'No writable domain controller selected.' }

    $user = Get-ADUser -Filter "SamAccountName -eq '$Username'" `
        -Properties $properties -Server $server
    if (-not $user) { throw 'Account not found.' }
    $userId = $user.ObjectGUID
    $result.ObjectGUID = $userId.ToString()
    $result.OriginalDN = $user.DistinguishedName
    $result.OriginalEnabled = $user.Enabled
    $result.PrimaryGroupID = $user.PrimaryGroupID
    $directGroups = @($user.MemberOf | Where-Object { $_ })
    $result.OriginalGroups = $directGroups -join '; '

    # Restrict the workflow to direct members of known employee OUs.
    $sourceOU = $allowedOUs | Where-Object {
        $user.DistinguishedName.EndsWith(",$_",
            [System.StringComparison]::OrdinalIgnoreCase)
    } | Select-Object -First 1
    if (-not $sourceOU -or -not (Test-DirectOU -OU $sourceOU -Id $userId)) {
        throw 'Account is outside the approved employee OUs.'
    }

    # Reject built-in, protected, service and unusual primary-group accounts.
    $rid = [int]($user.SID.Value.Split('-')[-1])
    if ($rid -lt 1000 -or $user.AdminCount -eq 1 -or
        $user.ServicePrincipalName -or $user.SIDHistory -or
        $user.PrimaryGroupID -ne 513) {
        throw 'Protected or non-standard account. Manual review required.'
    }

    # Check effective security groups, including nested membership.
    $effectiveGroups = @(Get-ADAccountAuthorizationGroup -Identity $user -Server $server)
    $privileged = $effectiveGroups | Where-Object {
        $_.SID.Value -match '^S-1-5-32-(544|548|549|550|551|552)$' -or
        $_.SID.Value -match '^S-1-5-21-\d+-\d+-\d+-(512|516|518|519|520|521|526|527)$'
    }
    if ($privileged) { throw 'Privileged group membership. Manual review required.' }

    # Confirm the exact destination exists before changing access.
    Get-ADOrganizationalUnit -Identity $disabledOU -Server $server | Out-Null

    if (-not $user.Enabled -and $directGroups.Count -eq 0 -and $sourceOU -eq $disabledOU) {
        $result.Status = 'SKIPPED'
        $result.Detail = 'Account already offboarded; unchanged.'
    }
    else {
        $groupList = if ($directGroups.Count) { $directGroups -join '; ' } else { '(none)' }
        $action = "Disable account; remove direct groups: $groupList; move to $disabledOU"
        if (-not $PSCmdlet.ShouldProcess($user.SamAccountName, $action)) {
            $result.Status = if ($WhatIfPreference) { 'PREVIEW' } else { 'SKIPPED' }
            $result.Detail = 'No AD changes made.'
        }
        else {
            # Preserve the before-state in the audit log before any mutation.
            $result.Status = 'BEFORE'
            $result.Detail = 'Identity validated; original access recorded.'
            Write-Audit

            $changed = $true
            if ($user.Enabled) {
                Disable-ADAccount -Identity $userId -Server $server -Confirm:$false
            }
            $current = Read-FinalState
            if ($current.Enabled) {
                throw 'Account is still enabled. Group removal and move stopped.'
            }

            # MemberOf excludes the primary group; do not modify PrimaryGroupID.
            foreach ($groupDN in @($current.MemberOf | Where-Object { $_ })) {
                try {
                    Remove-ADGroupMember -Identity $groupDN -Members $current `
                        -Server $server -Confirm:$false
                    $removed.Add($groupDN)
                }
                catch {
                    $errors.Add("Group removal failed for ${groupDN}: $($_.Exception.Message)")
                }
            }

            # Keep the account disabled even if group cleanup was incomplete.
            try {
                if (-not (Test-DirectOU -OU $disabledOU -Id $userId)) {
                    Move-ADObject -Identity $userId -TargetPath $disabledOU `
                        -Server $server -Confirm:$false
                }
            }
            catch { $errors.Add("Move failed: $($_.Exception.Message)") }

            $current = Read-FinalState
            if ($current.Enabled) { $errors.Add('Account is enabled.') }
            if ($current.PrimaryGroupID -ne 513) { $errors.Add('Primary group changed.') }
            if ($current.MemberOf) { $errors.Add('Direct group memberships remain.') }
            if (-not (Test-DirectOU -OU $disabledOU -Id $userId)) {
                $errors.Add('Account is not in the Disabled OU.')
            }

            if ($errors.Count -gt 0) {
                $result.Status = 'REVIEW'
                $result.Detail = $errors -join ' | '
            }
            else {
                $result.Status = 'SUCCESS'
                $result.Detail = 'Account disabled; direct groups removed; destination verified.'
            }
        }
    }
}
catch {
    $result.Status = if ($changed) { 'REVIEW' } else { 'FAILED' }
    $result.Detail = (@($errors.ToArray()) + $_.Exception.Message) -join ' | '
}
finally {
    $result.RemovedGroups = $removed.ToArray() -join '; '
    if ($userId -and $server) {
        try { Read-FinalState | Out-Null }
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
$result | Select-Object Username, Status, OriginalEnabled, FinalEnabled,
    OriginalGroups, RemainingGroups, FinalDN | Format-List
if ($logPath) { Write-Host "Audit log: $logPath" }
