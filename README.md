# PowerShell Identity Lifecycle Automation

## Overview

Automate how employees gain, change and lose access in Active Directory, while reducing manual errors and keeping access aligned with business needs.

## Lab Environment

- Windows Server 2022
- Active Directory Domain Services
- Domain: `iamstudio.test`
- Windows PowerShell 5.1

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

### Design Reasoning

| Design Decision | Why |
|---|---|
| Input validation | Prevent incorrect account creation and group assignments. |
| Duplicate prevention | Protect existing identities from unintended changes. |
| Disabled account creation | Prevent access before provisioning is complete. |
| Secure password input | Keep credentials out of the script, CSV and logs. |
| Dry-run mode | Review proposed changes before applying them. |
| Audit logging | Keep a record of successful and failed operations. |
| Individual error handling | Allow remaining requests to continue if one fails. |

### Workflow

1. Import and validate employee records.
2. Check for existing accounts.
3. Validate role mappings, OUs and security groups.
4. Request a temporary password securely.
5. Create the account in a disabled state.
6. Configure credentials and group membership.
7. Verify provisioning before enabling the account.
8. Record the outcome in a CSV audit log.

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

### Known Limitation

Incomplete accounts require manual review before recovery. Automatically enabling a disabled account could restore access that was intentionally revoked.

Further validation is in progress.
