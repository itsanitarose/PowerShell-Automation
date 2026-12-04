# PowerShell Identity Lifecycle Automation

## From Manual to Automated

Building on my [Active Directory Identity Management Lab](https://github.com/itsanitarose/Active-Directory-Lab), I wanted to explore how PowerShell could make identity lifecycle management safer, more consistent and less dependent on manual intervention.

The project covers employee onboarding, role changes, offboarding and inactive account reporting.

<BR>


## Lab Environment

- Windows Server 2022
- Active Directory Domain Services
- Domain: `iamstudio.test`
- Windows PowerShell 5.1
- PowerShell ISE
- Visual Studio Code (Web)
- Oracle VirtualBox

<BR>


## Lifecycle Workflows

| Workflow | Purpose | Script |
|---|---|---|
| Joiner | Account provisioning | [joiner.ps1](joiner.ps1) |
| Leaver | Account deprovisioning | [leaver.ps1](leaver.ps1) |
| Mover | Role and access changes | [mover.ps1](mover.ps1) |
| Access Review | Inactive account reporting | [inactive-accounts.ps1](inactive-accounts.ps1) |

<BR>

## Role-Based Access

Department determines where the account lives in Active Directory. Department and job title together determine group membership.

| Department | Job Title | Security Group |
|---|---|---|
| Finance | Finance Analyst | Finance-Readers |
| HR | HR Administrator | HR-Admins |
| IT | IT Helpdesk Technician | IT-Helpdesk |
| Marketing | Marketing Editor | Marketing-Editors |

<BR>

## Security Controls

- Role-based access control and least privilege.
- Secure credential handling.
- Protection against duplicate provisioning.
- Account and group membership verification.
- Change previews using `-WhatIf`.
- Error handling and manual review.
- CSV audit logging.

---

## 1. Joiner Automation

The script pulls new employee details from a simulated HR CSV file and sets up the right access using approved role mappings.

![Successful account provisioning](screenshots/02-joiner-success.png)

<details>
<summary><b>View technical details and test results (click to expand)</b></summary>

### Design Reasoning

- Validate approved role mappings before provisioning.
- Prevent duplicate accounts and leave existing identities unchanged.
- Create accounts disabled until credentials and group membership are configured and verified.
- Request temporary passwords securely without storing them in the script or CSV.
- Report individual failures without stopping the remaining records.
- Flag existing disabled accounts for manual review rather than automatically enabling them.

### Execution

```powershell
.\joiner.ps1 -CsvPath .\test-starters.csv -WhatIf
```

```powershell
.\joiner.ps1 -CsvPath .\test-starters.csv
```

### Testing and Validation

| Test | Result |
|---|---|
| [CSV validation](screenshots/01-csv-validation.png) | Input records checked |
| [Account provisioning](screenshots/02-joiner-success.png) | Four accounts created successfully |
| [Account verification](screenshots/03-joiner-account-verification.png) | Correct OUs, departments and job titles |
| [Duplicate prevention](screenshots/04-duplicate-prevention.png) | Four existing accounts skipped |
| [Invalid role](screenshots/05-invalid-role-rejection.png) | Unapproved access request rejected |
| [Password validation](screenshots/06-password-policy-rejection.png) | Short password rejected |
| [Dry-run mode](screenshots/07-whatif-preview.png) | No AD changes made |
| [Audit logging](screenshots/08-audit-log-verification.png) | Ten audit records captured |

### Known Limitation

Incomplete accounts require manual review before activation. Failure handling after account creation requires further testing.

</details>

---

## 2. Leaver Automation

When someone leaves the organisation, the script disables their account, removes their direct group memberships and moves their account to a dedicated Disabled OU.

The original identity stays intact, and the changes are recorded in an audit log.

![Successful account deprovisioning](screenshots/10-leaver-success.png)

<details>
<summary><b>View technical details and test results (click to expand)</b></summary>

### Design Reasoning

- Disable the account before removing group memberships.
- Retain the identity rather than deleting it.
- Preserve the primary group.
- Check for privileged and protected accounts.
- Leave already offboarded accounts unchanged.
- Report incomplete offboarding without automatically restoring access.

### Test Scenario

Sophia King leaves the organisation.

| Attribute | Before | After |
|---|---|---|
| Username | sophia.king | sophia.king |
| Account Status | Enabled | Disabled |
| OU | Marketing | Disabled |
| Role-Based Group | Marketing-Editors | Removed |
| Primary Group | Domain Users | Domain Users |

### Execution

```powershell
.\leaver.ps1 -Username sophia.king -WhatIf
```

```powershell
.\leaver.ps1 -Username sophia.king -Confirm
```

### Testing and Validation

| Test | Result |
|---|---|
| [Dry-run preview](screenshots/09-leaver-whatif-preview.png) | No AD changes made |
| [Successful offboarding](screenshots/10-leaver-success.png) | Account disabled and direct memberships removed |
| [Account verification](screenshots/11-leaver-account-verification.png) | Disabled OU and primary group verified |
| [Repeat execution](screenshots/12-leaver-repeat-execution.png) | Account left unchanged |
| [Audit logging](screenshots/13-leaver-audit-log-verification.png) | Original account state and outcomes recorded |

### Known Limitation

Disabling an Active Directory account does not immediately terminate all existing sessions or revoke previously issued authentication tickets.

</details>

---

## 3. Mover Automation

When an employee changes roles or departments, their identity stays the same, but their access requirements change.

The main risk is **privilege creep**, where employees accumulate permissions from previous roles.

![Successful role transition](screenshots/15-mover-success.png)
<details>
<summary><b>View technical details and test results (click to expand)</b></summary>

### Design Reasoning

- Preserve the employee's existing identity and credentials.
- Validate the new role before changing access.
- Remove outdated role-based permissions and assign approved access.
- Preserve unrelated group memberships.
- Update account attributes and OU.
- Preview planned changes and maintain an audit trail.

### Test Scenario

Ethan Reed moves from Finance to IT.

| Attribute | Before | After |
|---|---|---|
| Username | ethan.reed | ethan.reed |
| Department | Finance | IT |
| Job Title | Finance Analyst | IT Helpdesk Technician |
| OU | Finance | IT |
| Security Group | Finance-Readers | IT-Helpdesk |
| Account Status | Enabled | Enabled |

### Execution

```powershell
.\mover.ps1 -Username ethan.reed -NewDepartment IT -NewJobTitle "IT Helpdesk Technician" -WhatIf
```

```powershell
.\mover.ps1 -Username ethan.reed -NewDepartment IT -NewJobTitle "IT Helpdesk Technician" -Confirm
```

### Testing and Validation

| Test | Result |
|---|---|
| [Dry-run preview](screenshots/14-mover-whatif-preview.png) | No AD changes made |
| [Verification issue](screenshots/19-mover-verification-issue.png) | New access withheld pending verification |
| [Successful retry](screenshots/15-mover-success.png) | Role change completed |
| [Account verification](screenshots/16-mover-account-verification.png) | New role, OU and group verified |
| [Repeat execution](screenshots/17-mover-repeat-execution.png) | Account left unchanged |
| [Audit logging](screenshots/18-mover-audit-log-verification.png) | REVIEW, SUCCESS and SKIPPED recorded |

### Troubleshooting

During the initial test, Finance-Readers was removed, but the authorisation check continued to report obsolete access.

I corrected the verification method to query current directory group memberships directly, including nested memberships. The subsequent execution completed the role change without restoring previous access.

### Known Limitation

Removing previous permissions before granting new access reduces the risk of overlapping privileges but can temporarily disrupt access if the role change fails.

A complete single-run transition using the corrected script and preservation of unrelated memberships require further testing.

</details>

---

## 4. Inactive Account Reporting

Accounts that are no longer used can create unnecessary security risks if they remain enabled.

The script identifies potentially inactive accounts and generates a CSV report for manual access review.

![90-day inactive account report](screenshots/20-inactive-accounts-report.png)


<details>
<summary><b>View technical details and test results (click to expand)</b></summary>

### Design Reasoning

- Identify enabled accounts with no recorded logon for 90 days.
- Use the creation date when no logon has been recorded.
- Check the latest recorded logon across domain controllers.
- Export results without modifying Active Directory.

### Test Scenario

Since my Active Directory lab is new, no accounts met the 90-day inactivity threshold.

I used test mode with a zero-day threshold to verify that the script collects account details, excludes disabled accounts and exports the results to CSV.

### Execution

```powershell
.\inactive-accounts.ps1
```

```powershell
.\inactive-accounts.ps1 -TestMode
```

### Testing and Validation

| Test | Result |
|---|---|
| [90-day report](screenshots/20-inactive-accounts-report.png) | 17 enabled accounts scanned; none met the threshold |
| [Test mode](screenshots/21-inactive-accounts-test-mode.png) | 17 enabled accounts captured |
| [CSV verification](screenshots/22-inactive-accounts-csv-verification.png) | CSV exported and correctly labelled TEST |

### Known Limitation

The reporting functionality was verified, but detection of genuinely inactive accounts requires further testing.

Inactivity alone does not justify removing access. Accounts should be reviewed before any action is taken.

</details>

---

## Test Results

[View all test screenshots](screenshots/)

<BR>

## Reflections

Moving from manual administration to PowerShell automation required a different way of thinking. I had to consider not only the expected outcome but also what would happen if the input was incorrect, an account already existed or an operation failed halfway through.

I was deliberately conservative when designing the prompts used to develop the scripts. I wanted to prioritise safe execution, input validation, error handling and verification. It may seem like a lot of work for a small lab, but I'd rather be cautious than risk unintended changes.

Imagine working under pressure from management, dealing with hundreds of identities and tight deadlines. A poorly designed script could assign incorrect permissions, disable the wrong accounts or disrupt business operations at scale.

The mover workflow was probably the most interesting part of the project. During testing, the script removed the previous security group membership but continued to report that obsolete access remained. An independent PowerShell query showed that the user was no longer a member of that group.

Rather than bypassing the security check, I changed the verification logic to query group membership directly, including nested memberships. The revised script completed the transition successfully.

This made me appreciate the risks involved in access changes. Removing old permissions before assigning new ones helps prevent privilege creep. But if the script fails between those two steps, the employee could be left without the access they need to work. That balance between security and business continuity is something I need to keep in mind.

Testing duplicate provisioning, invalid role assignments and repeated executions also reinforced the importance of anticipating different outcomes rather than testing only successful scenarios.

My biggest takeaway was that identity automation needs to be predictable, verifiable and traceable. A well-designed script should account for human error, protect business operations and recognise when human intervention is needed.


