# Deployment Quickstart

Deploy the simulated on-premises source and Azure target before starting the
challenges. This is the normal self-paced setup; the
[deployment reference](./README.md) contains optional architecture,
configuration, and troubleshooting details.

## Before you deploy

- Complete the [bootcamp prerequisites](../../labs/README.md#-prerequisites).
  Deployment requires PowerShell 7.2+ on Windows, Git, Azure CLI, Azure
  Developer CLI **1.37.3+**, .NET SDK 8 or later, and Go `sqlcmd` with
  `ActiveDirectoryAzCli` support. The first database import requires outbound
  HTTPS access to `api.nuget.org`. Use the separate
  [deployment prerequisites](./README.md#prerequisites) for permission and
  build-tool details.
- Use an Azure subscription with permission to create subscription deployments,
  resource groups, role assignments, and a custom role, plus Microsoft Graph
  access to resolve the SQL administrator. Use a fresh AZD environment.
- **Azure resources incur charges**, including the source VM, Front Door,
  Container Apps, and Azure SQL Hyperscale. Plan to
  [clean up when finished](./README.md#cleanup).
- **Get administrator approval** for the default temporary SQL-server and
  source-resource-group policy exclusions before deployment. Defaults do not
  grant approval. Without approval, disable the exclusions and follow the
  [SQL exception guidance](./README.md#temporary-provisioning-exception) and
  [source policy guidance](./infra/single-vm/README.md#approved-temporary-policy-exclusion)
  for an approved deployment path; do not bypass policy.
- Check service availability and quota. The target defaults to `centralus`;
  the source defaults to `westus2` and `Standard_D4s_v5`. The source region
  must offer the SQL Server 2016 SP3 Developer image, and quota does not
  guarantee VM capacity. See [region and VM options](./README.md#manage-deployment-locations)
  if you need different settings.
- Use an approved, stable network. VPN or proxy routing can affect downloads,
  sign-in, and SQL access. Do not disconnect a required VPN or bypass company
  security controls. Source SQL access is limited to configured IP addresses.

> [!IMPORTANT]
> The deployment creates target `eshop_ai`, not the retail `eshop` database.
> Labs 05 and 08 contain SQL Managed Instance assumptions and are **not
> compatible unchanged** with the deployed Azure SQL Database target. See the
> [compatibility warning](./README.md#compatibility-and-cost-warning) before
> those exercises.

## 1. Sign in and select an environment

From a clone of this repository, open PowerShell 7 and use the nested deployment
project, not the repository-root AZD project. Replace `<subscription-id>` and
choose a fresh name if `lab04` already exists.

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
az login
azd auth login
azd env new lab04
azd env set AZURE_SUBSCRIPTION_ID '<subscription-id>'
az account set --subscription '<subscription-id>'
```

## Deployment variables and defaults

> [!TIP]
> **Defaults are already provided.** Other than the subscription ID you set
> in step 1, you only need to change a variable if your environment requires
> it. This section shows the defaults and how to override them. The default
> policy exclusions still require administrator approval.

After creating the environment and **before** running `azd up`, review these
non-secret settings. Defaults are applied when a setting is missing; existing
environment values, including `false`, are preserved.

| Variable | Default | Purpose |
| --- | --- | --- |
| `AZURE_SUBSCRIPTION_ID` | Set in step 1 | Subscription for both source and target. |
| `LAB04_PREFIX` | `caldova-lab04` | Prefix used to name resources. |
| `LAB04_PRIMARY_LOCATION` | `centralus` | Primary target region. |
| `LAB04_SECONDARY_LOCATION` | `centralus` | Secondary target region. |
| `LAB04_APPLICATION_LOCATION` | `centralus` | Container Apps region. |
| `LAB04_SOURCE_VM_LOCATION` | `westus2` | Simulated on-premises VM region. |
| `LAB04_SOURCE_VM_SIZE` | `Standard_D4s_v5` | Source VM size. |
| `LAB04_DEPLOY_SOURCE_VM` | `true` | Deploy the source VM; keep enabled for the bootcamp. |
| `LAB04_SOURCE_VM_DEPLOY_WEBSITE` | `true` | Deploy the legacy website; keep enabled for the bootcamp. |
| `LAB04_SOURCE_VM_SQL_ADMIN_LOGIN` | `labdbadmin` | Source SQL Server login; its password is prompted securely. |
| `LAB04_SOURCE_VM_ENABLE_RDP` | `false` | Allow restricted management RDP when explicitly enabled. |
| `LAB04_DEPLOY_VIRTUAL_MACHINES` | `false` | Deploy optional target VMs and Bastion. These are separate from the source VM. |
| `LAB04_VM_SIZE` | `Standard_D2_v5` | Size of the optional target VMs. |
| `LAB04_VM_ADMIN_USERNAME` | `labadmin` | Administrator username for the optional target VMs. |
| `LAB04_DATABASE_MODE` | `azureSql` | Azure SQL Database target. |
| `LAB04_SQL_PUBLIC_ACCESS_ENABLED` | `true` | Keep target SQL public access restricted to the deployment machine's detected IPv4 `/32`. |
| `LAB04_ENABLE_SQL_PARTICIPANT_ACCESS` | `false` | Optional separate participant SQL access mode. |
| `LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK` | `false` | Use private networking for the target database import when enabled. |
| `LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION` | `false` | Opt into an import-only policy exception; approval is required. |
| `LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION` | `true` | Temporary SQL-server policy exclusion; administrator approval is required. |
| `LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION` | `true` | Temporary source-resource-group policy exclusion; administrator approval is required. |
| `LAB04_SOURCE_VM_BACPAC_PATH` | `..\..\data\eshop.bacpac` | Source database import file, relative to `infra\bootcamp_deployment`. |

Use `azd env set <variable> <value>` to override a setting in the active
environment. For example, to choose a supported source region and VM size:

```powershell
azd env set LAB04_SOURCE_VM_LOCATION '<source-region>'
azd env set LAB04_SOURCE_VM_SIZE '<compatible-source-vm-size>'
```

Replace the placeholders with values available to your subscription. To use
different target regions, set `LAB04_PRIMARY_LOCATION`,
`LAB04_SECONDARY_LOCATION`, and `LAB04_APPLICATION_LOCATION` individually.
`AZURE_LOCATION` alone controls deployment metadata, not resource locations.
See [region and VM configuration](./README.md#manage-deployment-locations).

If you do **not** have approval for the default policy exclusions, disable both
before deployment and follow the approved paths in the linked policy guidance
above:

```powershell
azd env set LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION false
azd env set LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION false
```

For private SQL or alternative participant access, follow the
[SQL network guidance](./README.md#persistent-deployment-machine-public-sql-access);
these modes have prerequisites and cannot all be combined. Changing a setting
does not itself update Azure resources. Choose the subscription, prefix, and
regions before the first deployment; do not change them in place to move an
existing environment. Use a new environment instead.

After defaults have been applied, you can inspect one non-secret value with,
for example, `azd env get-value LAB04_SOURCE_VM_LOCATION`. A missing value
before the first deployment may simply mean its default has not yet been
applied. Never put passwords or tokens in AZD environment values.
See the [full defaults and package options](./README.md#defaults-and-reusable-website-packages)
for additional settings.

## 2. Deploy

```powershell
azd up
```

Enter the requested source Windows and SQL passwords securely. Keep both source
deployment and the source website enabled for the bootcamp. The deployment
creates the source VM and website, Azure foundation, and target `eshop_ai`;
application release and GitHub OIDC setup happen later in the challenges.
Wait for **all automatic hooks** to finish successfully; ARM provisioning alone
is not sufficient. If the deployment fails, use the
[troubleshooting guide](./infra/DEPLOYMENT.md) before retrying.

## 3. Save your source connection details

> [!IMPORTANT]
> Copy the Single-VM `SqlServer`, `Database`, and `SqlLogin` values printed
> during deployment; later target output can follow them. You will need them
> to connect to the simulated on-premises SQL Server.

`SqlServer` is `<public-ip>,1433`, `Database` is `eshop`, and `SqlLogin`
defaults to `labdbadmin`. Use SQL Server Authentication and the **SQL
password** you entered during deployment, not the separate Windows password.
The SQL password is not printed. Save it in an approved password manager,
never in the repository or shared notes.

Missed the output? Use the
[source connection recovery instructions](./README.md#4-save-the-source-sql-server-connection-details)
to find the secret-free local inventory or recover access.

## 4. Check readiness

- Confirm `azd up` and all hooks succeeded, including Front Door and target
  database checks.
- Verify the source website and SQL connection using
  [Connect and verify](./infra/single-vm/README.md#connect-and-verify). Use
  your own source connection values and SQL password.
- Keep your subscription and environment name for later challenges.

The [deployment reference](./README.md) and its related guides are optional
reading for architecture, configuration, troubleshooting, and additional
validation. Return to [Getting Started](../../labs/README.md) for the labs.
