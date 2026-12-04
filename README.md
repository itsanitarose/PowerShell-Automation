# PowerShell Identity Lifecycle Automation

## Overview

Automate how employees gain, change and lose access in Active Directory, while reducing manual errors and keeping access aligned with business needs.

## Lab Environment

- Windows Server 2022
- Active Directory Domain Services
- Domain: `iamstudio.test`
- Windows PowerShell 5.1
- Visual Studio Code (Web)

## Lifecycle Workflows

- **Joiner:** Account provisioning
- **Mover:** Role and access changes
- **Leaver:** Account deprovisioning
- **Access Review:** Inactive account reporting

---

## 1. Joiner Automation

The script pulls new employee details from a simulated HR CSV file and sets up the right access using the approved role mappings.

**Script:** [joiner.ps1](joiner.ps1)

### Role-Based Access

Department determines where the account lives in Active Directory. Department and job title together determine group membership.

| Department | Job Title | Security Group |
|---|---|---|
| Finance | Finance Analyst | Finance-Readers |
| HR | HR Administrator | HR-Admins |
| IT | IT Helpdesk Technician | IT-Helpdesk |
| Marketing | Marketing Editor | Marketing-Editors |

<BR>

### Script Design Reasoning

Before writing the script, I considered a few things:

- **Access assignment:** Department tells me where an employee belongs. Department and job title together determine what access they need.
- **Duplicate prevention:** Running the script twice should not create duplicate accounts or modify existing users.
- **Account activation:** An account should remain disabled until its password and group membership have been configured and verified.
- **Credential security:** Passwords should never be stored in the script, CSV or audit logs.
- **Change control:** I want to review planned changes using `-WhatIf` before modifying Active Directory.
- **Error handling:** If provisioning fails for one employee, the script should report the issue and continue processing the remaining records.
- **Audit logging:** I want a clear record of what succeeded, what failed and what requires further review.
- **Account recovery:** A disabled account should never be automatically reactivated without understanding why it was disabled.

  <BR>
  
### How the Script Works

1. Reads employee names, departments and job titles from the CSV file.
2. Generates a username using the `firstname.lastname` format.
3. Checks whether the account already exists. If it does, the script leaves it unchanged.
4. Determines the correct OU and security group. Unrecognised roles are rejected.
5. Requests a temporary password securely.
6. Creates the account but keeps it disabled.
7. Sets the password, requires a password change at first sign-in and assigns group membership.
8. Verifies the account configuration before enabling it.
9. Records the result in an audit log.

If provisioning fails after account creation, the script attempts to ensure the account remains disabled and flags the failure for manual review.

<BR>

### Execution

```powershell
C:\IAM-Lab\joiner.ps1 -CsvPath C:\IAM-Lab\test-starters.csv
```

### Test Results

| Test | Result | Screenshot |
|---|---|---|
| CSV import | Passed | [View](screenshots/01-csv-validation.png) |
| Account provisioning | 4 accounts created successfully | [View](screenshots/02-joiner-success.png) |
| Account verification | Correct OUs, departments and job titles | [View](screenshots/03-joiner-account-verification.png) |
| Duplicate prevention | 4 existing accounts skipped | [View](screenshots/04-duplicate-prevention.png) |
| Invalid role | Unapproved access request rejected | [View](screenshots/05-invalid-role-rejection.png) |
| Password validation | Short password rejected; no account created | [View](screenshots/06-password-policy-rejection.png) |
| Dry-run mode | No AD changes made | [View](screenshots/07-whatif-preview.png) |
| Audit logging | All 10 records captured correctly | [View](screenshots/08-audit-log-verification.png) |
### Known Limitation

<BR>

## 2. Leaver Automation

When someone leaves the organisation, the script disables their account, removes their direct group memberships and moves their account to a dedicated Disabled OU. The original identity stays intact, and all changes are recorded in an audit log.

**Script:** [leaver.ps1](leaver.ps1)

### Design Reasoning

- **Access revocation:** Disable the account before removing group memberships.
- **Identity retention:** Retain the account rather than deleting it.
- **Account protection:** Prevent accidental offboarding of privileged and protected accounts.
- **Repeat execution:** Leave already offboarded accounts unchanged.
- **Change control:** Preview changes using `-WhatIf`.
- **Error handling:** Report incomplete offboarding without automatically restoring access.
- **Audit logging:** Record access before and after offboarding.
<BR>

### Test Scenario

Sophia King leaves the Marketing department and no longer requires access to organisational resources.

| Attribute | Before | After |
|---|---|---|
| Username | sophia.king | sophia.king |
| Account Status | Enabled | Disabled |
| Organisational Unit | Marketing | Disabled |
| Role-Based Group | Marketing-Editors | Removed |
| Primary Group | Domain Users | Domain Users |
| Identity | Retained | Retained |

<BR>

### Execution

```powershell
.\leaver.ps1 -Username sophia.king -WhatIf
```

Offboard:

```powershell
.\leaver.ps1 -Username sophia.king -Confirm
```

### Testing and Validation

| Test | Result |
|---|---|
| [Dry-run preview](screenshots/09-leaver-whatif-preview.png) | No changes made to Active Directory |
| [Successful offboarding](screenshots/10-leaver-success.png) | Account disabled and direct group memberships removed |
| [Account verification](screenshots/11-leaver-account-verification.png) | Disabled OU placement and primary group verified |
| [Repeat execution](screenshots/12-leaver-repeat-execution.png) | Already offboarded account left unchanged |
| [Audit log verification](screenshots/13-leaver-audit-log-verification.png) | Original account state and outcomes recorded |

### Limitation

Disabling an Active Directory account does not immediately terminate all existing sessions or revoke previously issued authentication tickets.
Incomplete accounts require manual review before recovery. Automatically enabling a disabled account could restore access that was intentionally revoked.

Further validation is in progress.

<BR>

## 3. Mover Automation

When an employee changes roles or departments, their identity stays the same, but their access requirements change.

The main risk is **privilege creep**, where employees accumulate permissions from previous roles.

**Script:** [mover.ps1](mover.ps1)

### Design Reasoning

- Preserve the employee's existing identity and credentials.
- Validate the new role before changing access.
- Remove outdated role-based permissions, assign the new access and preserve unrelated memberships.
- Update account attributes to reflect the employee's new position.
- Preview planned changes and maintain an audit trail.

### Test Scenario

Ethan Reed moves from Finance to IT.

| Attribute | Before | After |
|---|---|---|
| Username | ethan.reed | ethan.reed |
| Department | Finance | IT |
| Job Title | Finance Analyst | IT Helpdesk Technician |
| Organisational Unit | Finance | IT |
| Security Group | Finance-Readers | IT-Helpdesk |
| Account Status | Enabled | Enabled |

The existing identity and credentials are preserved.

### Execution

Preview:

```powershell
.\mover.ps1 -Username ethan.reed -NewDepartment IT -NewJobTitle "IT Helpdesk Technician" -WhatIf
```

Execute:

```powershell
.\mover.ps1 -Username ethan.reed -NewDepartment IT -NewJobTitle "IT Helpdesk Technician" -Confirm
```

### Testing and Validation

| Test | Result |
|---|---|
| [Dry-run preview](screenshots/14-mover-whatif-preview.png) | No changes made to Active Directory |
| [Verification issue](screenshots/19-mover-verification-issue.png) | New access withheld pending verification |
| [Successful retry](screenshots/15-mover-success.png) | Role change completed successfully |
| [Account verification](screenshots/16-mover-account-verification.png) | New role, OU and group membership verified |
| [Repeat execution](screenshots/17-mover-repeat-execution.png) | Existing account left unchanged |
| [Audit log verification](screenshots/18-mover-audit-log-verification.png) | REVIEW, SUCCESS and SKIPPED outcomes recorded |

### Troubleshooting

During the initial test, Finance-Readers was successfully removed, but the authorisation check continued to report obsolete access. The script stopped before granting the new permissions.

I corrected the verification method to check current directory group memberships directly, including nested memberships. The subsequent execution completed the role change without restoring the previous access.

### Known Limitation
## 4. Inactive Account Reporting

Accounts that are no longer used can create unnecessary security risks if they remain enabled.

The script identifies potentially inactive accounts and generates a report for manual access review.

**Script:** [inactive-accounts.ps1](inactive-accounts.ps1)

### Design Reasoning

- Identify enabled accounts with no recorded logon for 90 days.
- Use the account creation date when no logon has been recorded.
- Check the latest recorded logon across domain controllers.
- Export results to CSV for manual review without modifying accounts.

### Test Scenario

Since the Active Directory lab is new, no accounts meet the 90-day inactivity threshold. Test mode uses a zero-day threshold to validate the reporting functionality.

### Execution

Standard report:

```powershell
.\inactive-accounts.ps1
```

Test mode:

```powershell
.\inactive-accounts.ps1 -TestMode
```

### Testing and Validation

| Test | Result |
|---|---|
| [90-day inactivity report](screenshots/20-inactive-accounts-report.png) | 17 enabled accounts scanned, none met the threshold |
| [Test mode](screenshots/21-inactive-accounts-test-mode.png) | 17 enabled accounts captured |
| [CSV verification](screenshots/22-inactive-accounts-csv-verification.png) | Report exported successfully and test results correctly labelled |

### Known Limitation

The lab does not contain accounts that have been inactive for 90 days. The reporting functionality was verified, but detection of genuinely inactive accounts requires further testing.

Inactivity alone does not justify removing access. Accounts should be reviewed before any action is taken.
Removing previous permissions before granting new access reduces the risk of overlapping privileges but can temporarily disrupt an employee's access if the role change fails.

Further testing is needed to demonstrate the preservation of unrelated direct group memberships.
