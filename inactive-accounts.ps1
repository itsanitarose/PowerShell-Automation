<#
.SYNOPSIS
    Reports enabled AD accounts with no recorded logon for 90 days.

.DESCRIPTION
    Reviews enabled user accounts in iamstudio.test. Uses the latest
    lastLogon value across all domain controllers. If none is recorded,
    account creation time is used. Writes a CSV for manual review.
    Never changes, disables or deletes accounts.

    TestMode uses a zero-day threshold to exercise reporting in a new lab.
    Its output is labelled TEST and is not evidence of 90-day inactivity.

.EXAMPLE
    .\inactive-accounts.ps1

.EXAMPLE
    .\inactive-accounts.ps1 -TestMode
#>
#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateRange(1,3650)]
    [int]$InactiveDays = 90,

    [string]$ReportDirectory = 'C:\IAM-Lab\reports',

    [switch]$TestMode
)

$ErrorActionPreference = 'Stop'
Import-Module ActiveDirectory

$domainName = 'iamstudio.test'
$domainDN = 'DC=iamstudio,DC=test'
$domain = Get-ADDomain -Identity $domainName -Server $domainName
if ($domain.DistinguishedName -ne $domainDN) {
    throw 'Unexpected domain. Report stopped.'
}
$server = $domain.PDCEmulator
if (-not $server) { throw 'No domain controller selected.' }

$mode = if ($TestMode) { 'TEST' } else { 'REVIEW' }
$threshold = if ($TestMode) { 0 } else { $InactiveDays }
$asOf = [DateTime]::UtcNow
$cutoff = $asOf.AddDays(-$threshold)

if ($TestMode) {
    Write-Warning 'TEST MODE: zero-day threshold. These are not confirmed inactive accounts.'
}

# lastLogon is not replicated. Read from every DC and use the latest value.
# If a DC query fails, stop instead of producing a misleading report.
$dcs = @(Get-ADDomainController -Filter * -Server $server |
    Select-Object -ExpandProperty HostName | Sort-Object -Unique)
if ($dcs.Count -eq 0 -or $dcs -notcontains $server) {
    throw 'Domain controller discovery incomplete. Report stopped.'
}

$users = @(Get-ADUser -Filter 'Enabled -eq $true' -SearchBase $domainDN `
    -Server $server -Properties Department,Title,whenCreated,lastLogon)

$rows = @(
    foreach ($user in $users) {
        $latest = [long]$user.lastLogon
        foreach ($dc in $dcs) {
            if ($dc -eq $server) { continue }
            $copy = Get-ADUser -Identity $user.ObjectGUID -Server $dc -Properties lastLogon
            $value = [long]$copy.lastLogon
            if ($value -gt $latest) { $latest = $value }
        }

        $created = $user.whenCreated.ToUniversalTime()
        $last = $null
        if ($latest -gt 0) {
            $last = [DateTime]::FromFileTimeUtc($latest)
            $reference = $last
            $reason = 'No recent recorded domain logon'
        }
        else {
            $reference = $created
            $reason = 'No recorded logon since account creation'
        }

        # Recent accounts with no recorded logon are not inactive by default.
        if ($reference -gt $cutoff) { continue }

        [pscustomobject][ordered]@{
            Username = $user.SamAccountName
            Name = $user.Name
            Enabled = $user.Enabled
            Department = $user.Department
            JobTitle = $user.Title
            CreatedUTC = $created.ToString('o')
            LastLogonUTC = if ($last) { $last.ToString('o') } else { '' }
            DaysInactive = [int][Math]::Floor(($asOf - $reference).TotalDays)
            Reason = $reason
            DistinguishedName = $user.DistinguishedName
            ThresholdDays = $threshold
            ReportMode = $mode
            ReportedUTC = $asOf.ToString('o')
        }
    }
)

# Create one report per run, even when there are no matching accounts.
if (-not (Test-Path -LiteralPath $ReportDirectory -PathType Container)) {
    New-Item -ItemType Directory -Path $ReportDirectory -Force | Out-Null
}
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$suffix = [guid]::NewGuid().ToString('N').Substring(0,8)
$reportPath = Join-Path $ReportDirectory "inactive-$($mode.ToLowerInvariant())-$stamp-$suffix.csv"

if ($rows.Count -gt 0) {
    $rows | Sort-Object DaysInactive -Descending |
        Export-Csv -LiteralPath $reportPath -NoTypeInformation -Encoding UTF8
}
else {
    $header = [pscustomobject][ordered]@{
        Username = ''; Name = ''; Enabled = ''; Department = ''; JobTitle = ''
        CreatedUTC = ''; LastLogonUTC = ''; DaysInactive = ''; Reason = ''
        DistinguishedName = ''; ThresholdDays = ''; ReportMode = ''; ReportedUTC = ''
    }
    $header | ConvertTo-Csv -NoTypeInformation | Select-Object -First 1 |
        Set-Content -LiteralPath $reportPath -Encoding UTF8
}

Write-Host "`nInactive Account Report" -ForegroundColor Cyan
Write-Host "Mode: $mode"
Write-Host "Threshold: $threshold days"
Write-Host "Domain controllers checked: $($dcs.Count)"
Write-Host "Enabled accounts scanned: $($users.Count)"
Write-Host "Accounts matching threshold: $($rows.Count)"
if ($rows.Count -gt 0) {
    $rows | Sort-Object DaysInactive -Descending |
        Format-Table Username,Department,DaysInactive,Reason -AutoSize
}
else {
    Write-Host 'No enabled accounts matched the inactivity threshold.' -ForegroundColor Green
}
Write-Host "Report: $reportPath"
Write-Host 'No Active Directory changes made.'
