# devops-permissions-diff

PowerShell script that compares two users' permissions in an Azure DevOps organization (access level, project entitlements, group memberships, extensions) and, optionally, Azure RBAC role assignments. Read only.

## Requirements

```powershell
az extension add --name azure-devops
az login
```

The account used for `az login` must be able to read both users in the organization.

## Scripts

- `compare-devops-permissions.ps1`: Azure DevOps access level, project entitlements, groups, extensions (optional Azure RBAC).
- `compare-entra-groups.ps1`: Entra ID (AD) group memberships via Microsoft Graph, with transitive groups, security-only filter and a name regex filter.

Both use the same CONFIG block style (user UPNs at the top).

## Usage

Edit the `CONFIG` block at the top of `compare-devops-permissions.ps1` (old user UPN, new user UPN, org URL), open it in PowerShell ISE and press F5. Or run it from a PowerShell prompt:

```powershell
.\compare-devops-permissions.ps1
```

Optional in the CONFIG block: `$IncluirAzureRbac = $true` (scans all subscriptions, slow) and `$SaidaCsv = 'C:\Temp\diff.csv'`.

The output lists, per category, what exists only on the old user (missing on the new one), what exists only on the new one, and what they share.

Notes: PIM roles only show up in the RBAC comparison while active. The script sets `AZURE_CLI_DISABLE_CONNECTION_VERIFICATION=1` and `PYTHONHTTPSVERIFY=0` for corporate TLS inspection proxies; remove those lines if you do not need them.
