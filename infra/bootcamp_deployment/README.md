# Bootcamp Azure deployment

This folder is a standalone export of the Lab 04 Azure foundation. It supports:

- Azure Developer CLI (`azd`) provisioning
- direct subscription-scoped Bicep deployment through PowerShell
- Azure SQL Database Hyperscale
- optional GitHub Actions OIDC provisioning
- exact-match Front Door Private Link approval and endpoint verification

The parent `azd up` also deploys the nested Single-VM source environment by
default, including its legacy application build and database import.
Modernized application image build and release remain separate concerns.

## Quickstart: deploy with AZD

Most non-secret settings are supplied automatically; you normally only need a
**fresh environment name and your Azure subscription ID**. Existing environment
overrides are preserved. The defaults deploy both the Azure target and the
Single-VM source environment, including the legacy website and database import.
Optional target VMs and Bastion stay disabled.

> [!IMPORTANT]
> **Before you start:** complete the [prerequisites](#prerequisites), including
> Azure Developer CLI **1.37.3+**, and review the
> [compatibility and cost warning](#compatibility-and-cost-warning).
> These resources incur charges. The default SQL-server and source-resource-group
> temporary policy exclusions require **administrator approval before deployment**;
> defaults do not grant that approval. Review the
> [defaults and reusable website packages](#defaults-and-reusable-website-packages)
> and [SQL provisioning exception](#temporary-provisioning-exception).

### 1. Sign in and select a fresh environment

Run in PowerShell from a clone of this repository. Use the **nested deployment
project**, not the repository-root AZD project. Replace the subscription
placeholder and choose a new environment name if `lab04` already exists.

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
az login
azd auth login
azd env new lab04
azd env set AZURE_SUBSCRIPTION_ID '<subscription-id>'
az account set --subscription '<subscription-id>'
```

### 2. Review locations, VM capacity and your network

> [!IMPORTANT]
> **Deployment locations:** target primary, secondary and application resources
> default to **`centralus`**. The source VM has a separate default of **`westus2`**.
> Choose regions with the required service availability and quota **before your
> first deployment**. Setting `AZURE_LOCATION` alone does not relocate resources:
> it controls deployment metadata; use the `LAB04_*_LOCATION` settings below.
> Changing settings later is not a supported shortcut for moving existing resources.

Keep the defaults when suitable. To override target locations, set all three
explicitly before deploying; replace `<target-region>` with an Azure region name.

```powershell
azd env set LAB04_PRIMARY_LOCATION '<target-region>'
azd env set LAB04_SECONDARY_LOCATION '<target-region>'
azd env set LAB04_APPLICATION_LOCATION '<target-region>'
```

> [!WARNING]
> **VM capacity is regional and subscription-specific.** The enabled source VM
> defaults to **`Standard_D4s_v5` in `westus2`**. If the selected region cannot
> allocate it, check regional VM-family quota and choose an available, compatible
> size or source region. The region must offer the **SQL Server 2016 SP3 Developer**
> image, and the size must support it. **Quota does not guarantee allocation
> capacity.** Optional target VMs use a different setting, `LAB04_VM_SIZE`
> (default `Standard_D2_v5`), and are disabled unless explicitly enabled.

Only override the settings you need; replace these placeholders with verified
choices. Changing the target VM size does **not** change the source VM.

```powershell
azd env set LAB04_SOURCE_VM_LOCATION '<source-region>'
azd env set LAB04_SOURCE_VM_SIZE '<compatible-source-vm-size>'
# Only relevant if you explicitly enable optional target VMs.
azd env set LAB04_VM_SIZE '<target-vm-size>'
```

> [!WARNING]
> **Company device or VPN? Check before deploying.** VPN/proxy routing can affect
> sign-in, package downloads, uploads and SQL connectivity. For the default
> public-access deployment, consider disconnecting the VPN **before starting and
> throughout deployment, only if company policy permits**. Use an approved,
> stable network; do not bypass required security controls. Keep an approved VPN
> connected when it provides required private-network access.
> HTTPS IP discovery and SQL can use different outbound paths, causing firewall
> failures. If your public IP changes, rerun provisioning to refresh the managed
> `/32` rule; see [SQL access troubleshooting](#persistent-deployment-machine-public-sql-access).

### 3. Deploy

```powershell
azd up
```

Allow the automatic hooks to finish: they provision the target and source,
approve and verify the Front Door Private Link connection, and import the
databases. A successful ARM deployment alone does not mean these steps passed.
If deployment stops, address the reported error and follow the
[detailed AZD guidance](#deploy-with-azd) before retrying.

## Deployment components

| Boundary | Components |
| --- | --- |
| Bootstrap | Resource group, RBAC-enabled Key Vault, optional VM secrets, separate code build/deploy managed identities |
| Primary | Database VNet, Azure Container Registry, Database Migration Service, Azure SQL logical server, and opt-in private Windows/Ubuntu VMs with Bastion |
| Secondary | Database and application VNets, peering, Log Analytics, internal zone-redundant Container Apps environment, placeholder Container App, and private SQL DNS links |
| Global | Front Door Premium, endpoint, route, and Private Link origin |
| Automation | AZD hook, direct-deployment script, optional GitHub OIDC identities/environments/workflow, cleanup script |
| Source | Dedicated resource group containing the Single-VM IIS/SQL Server 2016 source environment, enabled by default for parent AZD deployment |

## Architecture

```mermaid
flowchart TB
    Internet((Internet)) --> AFD[Azure Front Door Premium]
    AFD -->|Private Link| CAE[Internal Container Apps environment]
    CAE --> APP[Placeholder Container App]
    APP -->|Managed identity / AcrPull| ACR[Azure Container Registry]

    subgraph Primary["Primary resource group"]
        BASTION[Optional Azure Bastion]
        WIN[Optional Windows VM]
        LINUX[Optional Ubuntu VM]
        DMS[Database Migration Service]
        SQLDB[(Azure SQL Database)]
        AI[(Hyperscale eshop_ai)]
        RETAIL[(Retail eshop - created by migration labs)]
        SQLDB --> AI
        SQLDB -. created later .-> RETAIL
        ACR
    end

    subgraph Secondary["Secondary resource group"]
        CAE
        APP
        LAW[Log Analytics]
    end

    subgraph Bootstrap["Bootstrap resource group"]
        KV[Key Vault]
        IDS[Managed identities]
    end

    subgraph Global["Global resource group"]
        AFD
    end

    BASTION --> WIN
    BASTION --> LINUX
    WIN --> DMS
    DMS -. migration redesign required .-> SQLDB
    CAE --> LAW
    IDS --> ACR
    IDS --> APP
    KV --> WIN
    KV --> LINUX
```

The deployment uses Azure SQL Database Hyperscale. Bicep creates the logical
server, and post-provision automation creates and populates `eshop_ai` through
SqlPackage on provisioned `HS_Gen5_2` (2 vCores) with zero additional HA replicas.
Target retail `eshop` is not provisioned or validated by deployment automation;
it is created later by the migration labs. Existing retail databases are not
deleted or reconfigured by this change.

## Compatibility and cost warning

- **Fresh environments only.** Existing SQL MI or Standard/General Purpose
  environments are not converted, migrated, or deleted. Create a new AZD
  environment; retain old state separately until you explicitly retire it.
- **The deployed AI database incurs charges.** No Freemium/free-offer setting applies.
  The retail database incurs its own charges once created during the labs.
  Newly created Hyperscale databases are not eligible for reverse tier migration.
- **Lab 05 is not compatible unchanged:** its SQL Server-to-SQL MI online
  backup/restore and DMS workflow needs an Azure SQL Database-specific redesign.
- **Lab 08 is not compatible unchanged:** instance discovery, update policy,
  instance identity, public port 3342, and MI-specific REST setup must be replaced
  with Azure SQL Database equivalents. The exercises are not rewritten here.
- Retail `eshop` must be created/populated during the labs and needs a contained
  runtime-identity user with appropriate database grants before the app works.
- All GitHub/OIDC setup remains manual. Repository-root SQL MI assets and lab
  workflows have not been retargeted to this Skillable package.

## Multi-subscription naming

Every deployment derives one stable eight-character suffix from:

- the Azure subscription resource ID
- the AZD/direct deployment environment name
- the configured resource prefix

The suffix is generated with Bicep `uniqueString()` and is deterministic. A
rerun with the same subscription, environment, and prefix targets the same
resources. Changing any seed value produces a different suffix.

The shared suffix is applied to globally unique names, including Key Vault,
Azure Container Registry, Azure SQL logical server, and
the Front Door endpoint. It is also used on scoped resources and resource
groups so parallel environments are easy to distinguish.

The prefix must be 3-18 lowercase alphanumeric characters with optional single
internal hyphens. It must begin and end with an alphanumeric character. Both
the AZD hook and direct deployment script enforce this contract.

Do not replace the suffix with runtime randomness such as `Get-Random`; doing
so would create different names on every deployment and break idempotent
updates.

## Files

| Path | Purpose |
| --- | --- |
| [`azure.yaml`](./azure.yaml) | AZD project definition |
| [`infra/main.bicep`](./infra/main.bicep) | Subscription-scoped Bicep entry point |
| [`infra/main.parameters.json`](./infra/main.parameters.json) | AZD parameter mapping |
| [`infra/hooks/preprovision.ps1`](./infra/hooks/preprovision.ps1) | AZD validation, identity discovery, and secure VM credential handling |
| [`infra/Deploy-Lab04.ps1`](./infra/Deploy-Lab04.ps1) | Direct validation, what-if, deployment, Private Link approval, and smoke test |
| [`infra/DEPLOYMENT.md`](./infra/DEPLOYMENT.md) | Detailed direct-deployment and troubleshooting guide |
| [`assets/scripts/Invoke-Lab04PostDeployment.ps1`](./assets/scripts/Invoke-Lab04PostDeployment.ps1) | Consolidated AZD post-deployment entry point; runs automatically during `azd up` |
| [`assets/scripts/Configure-Lab04GitHub.ps1`](./assets/scripts/Configure-Lab04GitHub.ps1) | Optional GitHub OIDC, identities, RBAC, environments, and variables |
| [`assets/scripts/Initialize-Lab06RepositoryFromResourceGroups.ps1`](./assets/scripts/Initialize-Lab06RepositoryFromResourceGroups.ps1) | Lab 06-only GitHub OIDC setup from separate resource-group deployment records |
| [`assets/scripts/Test-Lab06ResourceGroupDeploymentValues.ps1`](./assets/scripts/Test-Lab06ResourceGroupDeploymentValues.ps1) | Read-only resource-group deployment discovery and Lab 06 value output |
| [`assets/scripts/Remove-Lab04Environment.ps1`](./assets/scripts/Remove-Lab04Environment.ps1) | Exact-name resource-group cleanup |

## Prerequisites

- PowerShell 7.2+ on Windows or 7.3+ on macOS/Linux for combined/source deployment
- Windows, Visual Studio web build tools, and the .NET Framework 4.8 targeting
  pack only when building the legacy website locally. A prebuilt website ZIP
  or website-disabled mode permits deployment from Windows, macOS or Linux
  without these build tools
- Azure CLI
- Azure Developer CLI for the AZD path
- .NET SDK 8 or later for the automatic SqlPackage bootstrap
- Go `sqlcmd` with `ActiveDirectoryAzCli` support for the default persistent
  deployment-machine public SQL access
- outbound HTTPS access to `https://api.nuget.org` on the first database import
- an Azure subscription where you can create subscription deployments,
  resource groups, role assignments, and a custom role
- Microsoft Graph access to resolve the signed-in Entra user or an explicitly
  supplied Entra administrator user principal name
- regional capacity and quota for DMS, zone-redundant Container Apps, the
  selected database service, and VMs when optional compute is enabled

Authenticate:

```powershell
az login
azd auth login
```

## Deploy with AZD

### Defaults and reusable website packages

The reviewed non-secret defaults are recorded in
[`deployment.defaults.json`](./infra/deployment.defaults.json). AZD fills only
missing settings; existing values, including explicit `false` and approved
policy exceptions, are preserved. Subscription/environment identities, IPs,
passwords, generated names and lifecycle state are not copied into defaults.
Invalid or empty configured inputs fail rather than silently using a default.

| Settings | Default |
| --- | --- |
| `LAB04_PREFIX` | `caldova-lab04` |
| `LAB04_PRIMARY_LOCATION`, `LAB04_SECONDARY_LOCATION`, `LAB04_APPLICATION_LOCATION` | `centralus` |
| `AZURE_LOCATION` | Resolved primary location when missing; explicit deployment-metadata location preserved |
| `LAB04_DATABASE_MODE` | `azureSql` |
| `LAB04_VM_ADMIN_USERNAME`, `LAB04_VM_SIZE` | `labadmin`, `Standard_D2_v5` |
| `LAB04_DEPLOY_VIRTUAL_MACHINES` | `false` |
| `LAB04_DEPLOY_SOURCE_VM`, `LAB04_SOURCE_VM_DEPLOY_WEBSITE` | `true` |
| `LAB04_SOURCE_VM_LOCATION`, `LAB04_SOURCE_VM_SIZE` | `westus2`, `Standard_D4s_v5` |
| `LAB04_SQL_PUBLIC_ACCESS_ENABLED` | `true`, deployment IPv4 `/32` only |
| `LAB04_ENABLE_SQL_PARTICIPANT_ACCESS`, `LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK` | `false` |
| `LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION` | `true`; administrator approval required before deployment |
| `LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION` | `true`; administrator approval for the source resource-group exclusion required before deployment |
| Import-only temporary-policy-exemption setting | `false`; explicit approval/opt-in still required |

The secured `vmAdminUsername` infrastructure parameter also defaults to `labadmin`
before AZD hooks run, avoiding an initial username prompt. Set
`LAB04_VM_ADMIN_USERNAME` to override it.

Build the website once on Windows with the build tools above, without deploying
Azure resources:

```powershell
pwsh -File .\infra\single-vm\scripts\Build-Website.ps1
```

The default ZIP location is `infra\single-vm\artifacts\LegacyWeb.zip`, relative
to this deployment project, not the current shell directory. Deployments
automatically reuse it when present. On another machine, copy the trusted ZIP
to that same relative location; no AZD package-path setting is needed.

To override the default location:

```powershell
# Run in PowerShell on Windows, macOS or Linux; use this machine's package path.
azd env set LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH (Join-Path $HOME 'packages\LegacyWeb.zip')
azd up
```

**No rebuild is required while website code, dependencies and build configuration
are unchanged.** Later deployments reuse this ZIP; database, credentials and
infrastructure changes alone do not require rebuilding it. There is no automatic
remote build or freshness check: rebuild the ZIP when the website changes.
If the default ZIP is absent and no override is set, Windows builds it locally
as before; later deployments reuse it. macOS/Linux fail preflight with package
instructions when the website is enabled but no ZIP is available. ZIP validation
checks the application-root layout before deployment. An explicit path overrides
the default and may be absolute or relative to this project; a missing override
fails rather than silently selecting another ZIP. The default `LegacyWeb.zip`
is allowed in Git; other generated artifacts remain ignored. Commit the updated
ZIP when the website changes so fresh clones can reuse it without a local build.

To keep source SQL but disable the legacy IIS website:

```powershell
azd env set LAB04_SOURCE_VM_DEPLOY_WEBSITE false
azd up
```

This skips web builds and IIS publishing, stops an existing managed site/app
pool, disables its automatic startup, and closes HTTP 80 at the NSG and Windows
Firewall. Website files/uploads and databases remain intact. Set the flag back
to `true` to republish/re-enable it. Source SQL/BACPAC import remains enabled
unless `LAB04_DEPLOY_SOURCE_VM=false`. Target `eshop_ai` always remains included;
neither flag disables target Container Apps or Front Door.

From the bootcamp deployment project directory, not the repository-root AZD
project:

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
azd env new lab04
azd env set AZURE_SUBSCRIPTION_ID '<subscription-id>'
az account set --subscription '<subscription-id>'
azd up
```

This deploys both the Azure target and the Single-VM source environment.
The source VM defaults to `westus2`. Ensure the source region has
SQL Server 2016 SP3 Developer image availability and VM quota.

Provider registration is automatic for the parent `azd up` path. The
pre-provision hook checks the required target providers, adds Compute for
optional target VMs, and includes Compute, Storage and DevTestLab for the source
VM workflow. It registers only missing providers, waits, and verifies they are
Registered before deployment continues. Already registered providers are left
alone. All checks/registrations use the selected AZD subscription; Azure CLI
must select that same subscription.

The deployment identity needs subscription-level provider registration
permission (normally included in Contributor or Owner). If permission or
policy blocks registration, deployment stops with the provider name and a
command for an authorized administrator. Manual registration is only needed
in that case. The nested standalone source project's existing preflight
behavior is unchanged.

The pre-provision hook validates Hyperscale-only settings, Entra administrator
discovery, source prerequisites, and environment compatibility. Optional target
VMs/Bastion remain disabled by default; the integrated source VM is independent.

After Bicep succeeds, the post-provision hook finds the Front Door managed
private endpoint request on the Container Apps environment. It approves only
the request whose description exactly matches the Bicep output, rejects
unknown or duplicate pending requests, verifies the connection and origin,
and waits for the Front Door endpoint to become healthy. This connection is
required whether or not the optional VMs and Bastion are deployed.

The hook then imports the repository-level `data\eshop.bacpac` as `eshop_ai`.
By default, it uses the signed-in Entra administrator, automatically obtains the deployer's
public IPv4 address from `api.ipify.org`, and grants only that `/32` temporary
access. It temporarily enables the logical server public endpoint and a single `/32`
firewall rule for import, then removes that rule and restores the original
public-network setting even on failure. Persistent participant access, when
explicitly enabled, runs afterward.

#### Persistent deployment-machine public SQL access

To keep the endpoint enabled across `azd up` runs with **only the deployment
machine's public IPv4 `/32`** allowed, use the default mode:

```powershell
azd env set LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK false
azd env set LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION false
azd env set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS false
azd env set LAB04_SQL_PUBLIC_ACCESS_ENABLED true
azd up
```

The default for `LAB04_SQL_PUBLIC_ACCESS_ENABLED` is `true`. The pre-provision
hook detects this machine's public IPv4 through `https://api.ipify.org` and
passes it to Bicep as `sqlDeploymentIpAddress`. Bicep enables the logical server
endpoint and manages one `AllowDeploymentMachine` rule with equal start/end
addresses. Each deployment refreshes that same rule, rather than adding IPs.
An import-only retry verifies the current IP matches; rerun provisioning if
your NAT/VPN/public IP changed. Do not copy the IP shown in another browser or
machine unless it is also the deployment machine's SQL egress address.

If SQL rejects a different `Client with IP address '...'`, HTTPS and SQL are
using different outbound paths. Set the **SQL-reported** IPv4 explicitly and
rerun provisioning, for example:

```powershell
azd env set LAB04_SQL_PUBLIC_IP_ADDRESS '<SQL-reported-IPv4>'
azd up
```

This replaces the same managed `/32`; it does not add another rule or enable
"Allow Azure services." `LAB04_SQL_DEPLOYMENT_IP_ADDRESS` is the internally
resolved output, not the override input. An unset or blank override uses HTTPS
discovery. Direct deployment and one-off import accept `-SqlPublicIpAddress`.
An explicit override skips HTTPS discovery/comparison, **not** authenticated
SQL, TLS, subscription or firewall checks. A refusal naming a different IP
fails immediately; only matching-IP or generic firewall refusals receive
propagation retries. If SQL egress keeps changing, use approved stable outbound
networking or private connectivity rather than broadening the allowlist.

Preflight refuses unexpected firewall rules (even another exact `/32`) or
virtual-network service-endpoint rules without deleting them. Ask an
administrator to review conflicts. Private endpoints/DNS are preserved.
This option cannot be combined with private-network import, the older
import-only temporary policy exception, or participant access. By itself it
does **not** add policy tags or change policy assignments; policy-enforced
Disabled state remains an explicit error. The separate provisioning exception
below requires administrator approval.
Use the AZD or direct wrapper so these preflight checks run.

Post-provisioning verifies the effective endpoint state and complete rule
inventory, then runs an encrypted, certificate-validated read-only query on
`master` using Go `sqlcmd --authentication-method ActiveDirectoryAzCli`.
Firewall propagation failures receive bounded retries; authentication errors
are reported without retrying the import. These checks also run when a
previously verified database needs no import. TCP 1433 reachability alone does
not prove a SQL login works. Ensure local egress also permits the server's
SQL connection policy, including redirect traffic where applicable.

Import success or failure retains this deliberately persistent rule and
endpoint. Authentication and database authorization are still required;
the rule applies to the logical server, including future databases, and
clients sharing this public NAT address share the network allowlist.
ARM changes are not transactional: review partial deployment failures or
forced interruption before retrying.

To restore the private-only baseline:

```powershell
azd env set LAB04_SQL_PUBLIC_ACCESS_ENABLED false
azd env set LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION false
azd up
```

Incremental ARM deployment may leave the managed firewall resource in place
behind the disabled endpoint; disabling this mode is not automatic rule
deletion. Any separately enabled participant-access option can reopen the
endpoint, so keep that setting false when restoring private-only access.

##### Temporary provisioning exception

If policy rewrites the ARM request to Disabled before the firewall can be
created, an authorized administrator can approve a temporary **SQL-server-only**
`SecurityControl=Ignore` tag. The shared lab defaults enable this SQL-server-only
exclusion; deployment still requires administrator approval. Explicitly saved
`false` values are preserved. For an approved existing environment that has it
disabled, set:

```powershell
azd env set LAB04_SQL_PUBLIC_ACCESS_ENABLED true
azd env set LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION true
azd env set LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK false
azd env set LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION false
azd env set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS false
azd up
```

Use this default only after organizational approval; set
`LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION=false` before deployment if approval
has not been granted. The setting asserts approval; deployment does not grant
it. It requires persistent deployment-IP-only public
mode and does not relax its rule preflight. Review/remove conflicting portal
client rules and uncheck "Allow Azure services" before retrying; the deployment
will not delete those rules for you.

Bicep includes the tag in the SQL server's own create/update request, alongside
Enabled public access, so the policy can honor the exclusion **before** the
firewall resource is created. Resource-group tags and policy assignments are
not changed. After target/source post-provisioning finishes, on success or
failure, the hook restores the exact original tag value (or removes it when
previously absent), preserves unrelated tags, and verifies Enabled plus the
deployment `/32`. An original Ignore tag is preserved, not silently deleted.

Removing the tag does not grant a lasting exception. Policy may immediately or
later disable the endpoint. If immediate read-back is Disabled, deployment
reports failure without reapplying the exception. An ongoing approved exception
or private connectivity is required if public access cannot remain enabled.

Original tag state is saved under `.azure/<environment>/sql-policy-tag.json`
before ARM. Keep this recovery file until cleanup succeeds. Retries reuse it
rather than treating a leftover temporary Ignore tag as the original tag.
Concurrent administrator tag changes are reported and not overwritten.
After confirmed restoration, pending state moves to
`.azure/<environment>/sql-policy-tag.restored.json`. This receipt lets a
hook-only retry verify the restored tag without restoring it again, including
an original Ignore value. Public-access checks still run and can fail; the
receipt confirms tag restoration, not SQL login or lasting policy approval.
New provisioning takes a fresh snapshot when no cleanup is pending.

Older versions deleted the snapshot after restoration. If both snapshot and
receipt are absent, the post-provision hook performs read-only verification:
the server must not have `SecurityControl=Ignore`, public access must be
Enabled, and the managed rule must match the saved deployment IPv4 `/32`.
No tag value is guessed or changed, and no replacement snapshot is invented.
An active Ignore tag with no original snapshot still requires administrator
review. Manual recovery remains strict unless explicitly requested with
`-VerifyOnlyIfStateMissing` in AZD mode.

**If ARM provisioning fails, AZD does not run the post-provision hook.** A forced
termination can also skip cleanup. Restore the tag explicitly from this project
directory, including after a failed deployment:

```powershell
.\assets\scripts\Restore-Lab04SqlPolicyTag.ps1 -AzdEnvironment 'lab04-hyperscale'
```

This restores only the saved tag and reports the resulting endpoint state.
Add `-VerifyPublicAccess` to require Enabled and the managed `/32`. If recovery
state is missing or belongs to another subscription/environment, cleanup fails
for administrator review rather than guessing. You cannot provision with this
option off while a cleanup record remains pending.

For direct deployment use both `-SqlPublicAccessEnabled` and
`-SqlUseTemporaryPolicyExemption`. Its normal error path also attempts tag
restoration after ARM failure. For interrupted direct deployment, recover with:

```powershell
.\assets\scripts\Restore-Lab04SqlPolicyTag.ps1 `
  -SubscriptionId '<subscription-id>' -EnvironmentName 'lab04-direct'
```

`Validate`/`WhatIf` preview the requested tag but do not apply it or create a
cleanup record. This provisioning option is independent of the older
resource-group/import-only exception below, which cannot fix ARM-stage failure.

#### Import when policy enforces private-only SQL access

An organization may enforce `publicNetworkAccess=Disabled` through Azure Policy,
even when a CLI update returns success. The importer verifies the resulting
state before creating a firewall rule and stops with an explicit error if
public access remains disabled. The `--enable-public-network` preview warning
is informational; it does not explain a policy-enforced Disabled state.
Deployment does not change policy assignments. It does not add policy exception
tags unless one of the separately approved temporary exception options is
explicitly enabled.

To keep SQL private, run from a deployment machine that already has routing
to the SQL private endpoint and private DNS resolution for the server FQDN
(for example, through an approved VPN or a runner in the target VNet):

```powershell
azd env set LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK true
azd env set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS false
.\assets\scripts\Invoke-Lab04PostDeployment.ps1 -AzdEnvironment 'lab04' -Stage Target
```

Replace `lab04` with your environment name. Use `azd up` instead if source
deployment or target provisioning still needs to finish. Private import skips
public-IP discovery and all public endpoint/firewall changes, while retaining
Entra authentication, TLS validation, import verification and cleanup.
The deployment machine must resolve the normal SQL FQDN to the private
endpoint address; enabling this setting alone does not provide VPN, DNS or
network connectivity. The separate source VM is not peered to the target by
default and cannot be assumed to provide that connectivity.

For a one-off import, use `Import-Lab04Database.ps1 -UsePrivateNetwork` with
either `-AzdEnvironment` or `-DeploymentName`. The direct deployment wrapper
supports `-UsePrivateNetworkForDatabaseImport`. Public import remains the
default; an administrator-approved policy exception is required if the
organization chooses that route instead.

#### Approved temporary policy exception for import

Only with organizational approval, the importer can temporarily set
`SecurityControl=Ignore` on the **database resource group**. This follows the
existing source scenario's explicit opt-in pattern, but is a separate setting.
The tag can exclude other resources in the group from multiple policies; it
is not a SQL-only policy exemption.

```powershell
azd env set LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK false
azd env set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS false
azd env set LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION true
.\assets\scripts\Invoke-Lab04PostDeployment.ps1 -AzdEnvironment 'lab04' -Stage Target
```

Replace `lab04` with your environment. Selecting the temporary exception
asserts that an authorized administrator approved it; deployment does not
grant that approval. Private import and persistent public participant access
cannot be combined with this option.

The importer requires a private-only starting state and rejects existing IP
firewall rules that allow anything except the deployment machine's detected
public IPv4 `/32` (including `0.0.0.0`, other participant IPs, or wider ranges).
It does not delete or broaden those existing rules automatically. It snapshots
the original tag, merges only `SecurityControl=Ignore`, verifies the tag and
Enabled network state, then imports using one exact `/32` temporary rule.

On normal success or failure, cleanup removes the temporary rule, disables
public SQL access, verifies lockdown, and restores the original tag value or
removes the tag if it was absent. Unrelated tags are preserved. Concurrent
changes to `SecurityControl` are not overwritten. Cleanup failures are reported
explicitly and no success marker is written until cleanup succeeds.
Forced process termination can prevent cleanup; inspect the server and group
tags before retrying after an interrupted deployment. Do not delete imported
data just to recover a tag/network cleanup failure.

Disable the opt-in for future runs when no longer needed:

```powershell
azd env set LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION false
```

One-off import supports `-UseTemporaryPolicyExemption`; direct deployment uses
`-UseTemporaryPolicyExemptionForDatabaseImport`. Neither creates or disables a
policy assignment, and neither retains public SQL access after import.

The hook automatically installs pinned Microsoft.SqlPackage `170.5.96`. On
Windows it uses the short, per-user cache
`%LOCALAPPDATA%\ModernizeBootcamp\SqlPackage\170.5.96\<process-architecture>`;
on Linux/macOS it retains the ignored project-local
`.azure\tools\sqlpackage\170.5.96` directory. It supplies nuget.org explicitly,
so it does not modify or depend on the user's persistent NuGet sources. The
verified cache is reused on later deployments and no global tool is installed.
Windows readiness checks load the matching SqlClient SNI native libraries in
an isolated process, without contacting SQL. A successful `/Version` alone
does not validate native loading or SQL login. Deep project-local tool paths
can cause Windows error 206 (filename too long), surfaced by SqlPackage as a
`Microsoft.Data.SqlClient.TdsParser` type-initializer exception. The old Windows
project-local cache is left untouched but is no longer selected. See the
[diagnostic and retry procedure](./infra/DEPLOYMENT.md#sqlpackage-native-loading-failure).
Windows, Linux, and macOS deployment machines support target-only deployment
through PowerShell 7 and the .NET SDK. Combined/source deployment requires
PowerShell 7.2+ on Windows or 7.3+ on macOS/Linux, and either a prebuilt website ZIP, website-disabled mode, or
Windows with the local build tools listed above. The source guest remains Windows.

Import creates `eshop_ai` directly as Hyperscale. SqlPackage may initially
allocate its default HA replica; automation explicitly sets zero additional
replicas and verifies the final current service objective and Online state.
The source and re-exported BACPAC must contain the same populated table set
before a SHA-256 import-success tag is written. This checks data presence,
not exact row-count equality. Existing databases are preserved and accepted
only with a matching success tag and expected service configuration; an empty,
partial or unmarked database fails with recovery guidance, never an automatic
drop. Import verification exports contain data in a user-restricted temporary
directory and are removed during cleanup. Target retail `eshop` is left to
the migration labs.
If an interrupted import leaves the default HA replica, the next provisioning
attempt rejects that configuration. Review the database and use the explicit
[import recovery procedure](./infra/DEPLOYMENT.md#reruns-and-diagnostics) before
retrying `azd up`; do not change tiers or delete data just to bypass the guard.

### One post-deployment flow

There is no separate manual post-deployment checklist for the normal AZD path.
After parent ARM provisioning completes, the AZD hook calls
[`Invoke-Lab04PostDeployment.ps1`](./assets/scripts/Invoke-Lab04PostDeployment.ps1)
to:

1. Approve only the expected Front Door Private Link request and verify HTTPS.
2. Import `eshop_ai` if absent, cleaning up temporary import network access.
3. Apply and read back the Container App managed-identity database settings.
4. Optionally retain operator Azure SQL `/32` firewall access, only when explicitly enabled.

When source deployment is enabled, steps 1-3 run in one background process
alongside the foreground source VM lifecycle. Source Windows/SQL passwords
are collected interactively in preprovision, not in this later source flow.
The target worker receives neither passwords nor their handoff. Target output is buffered and replayed after the
source flow finishes. Step 4 then runs in the foreground, preserving any
public-IP discovery consent prompt and waiting for import network cleanup.

If either branch fails, the other is allowed to finish; a successful target
branch still applies the requested participant access even if the source fails.
The hook reports all failures and only reports overall success when every
required stage succeeds. Its worker is joined and removed before the hook
returns. Source opt-out keeps the target setup entirely foreground, without a
background job. Parent ARM provisioning still finishes before either branch
starts; this is not parallel provisioning of the entire infrastructure.
Source Azure CLI failures retain the operation, exit code, and CLI error text
even when the parent enables PowerShell native-command error promotion. A
generic `az.cmd` exit code alone is not evidence of policy, quota, or RBAC
failure; diagnose the reported CLI details before changing source settings.
Native stderr (for example Azure CLI `/ Running ..` progress) is replayed as
diagnostic text, not treated as failure when the worker completes successfully.
Failed workers, nonzero native exits, and genuine PowerShell errors still fail
the hook. This avoids reporting a verified import as failed merely because a
successful CLI command wrote progress or warnings to stderr.

GitHub/OIDC configuration is intentionally not called; it remains a manual lab
step, including Lab 06 repository setup.

To retry only the target post-deployment steps without reprovisioning Bicep or
rerunning source VM setup/password prompts, run from this project directory:

```powershell
.\assets\scripts\Invoke-Lab04PostDeployment.ps1 -AzdEnvironment 'lab04'
```

Omit `-AzdEnvironment` to use the active AZD environment. Azure CLI must select
the same subscription. This reruns verification/configuration, preserves an
existing database, and follows the saved participant-access opt-in settings.
It never opts into database replacement or GitHub setup.

The runner defaults to `-Stage All`. To retry only Front Door/import/app
configuration, use `-Stage Target`; to retry only optional participant access,
use `-Stage ParticipantAccess`. These manual commands run in the foreground
and do not start source deployment.

To rerun the complete post-provision hook without reprovisioning ARM resources,
run `azd hooks run preprovision` followed by `azd hooks run postprovision` from
this project directory when source deployment is enabled. Preprovision collects
fresh passwords; postprovision consumes them once. A postprovision-only retry
with source enabled fails explicitly if the handoff is missing. The foreground
runner above avoids source setup. A matching verified database is retained on
either path.

SQL MI-only package scripts/templates have been removed. Use the consolidated
runner for retries; all GitHub setup remains manual.

### Key Vault names and soft-delete conflicts

Both the bootstrap and source Key Vault templates omit `enablePurgeProtection`,
leaving it disabled by default while retaining soft delete. Do not explicitly
set the property to `false`: the Key Vault API rejects that value. Leaving
purge protection disabled does **not** make a deleted vault name immediately
reusable.

The AZD/direct/source deployment scripts reuse their existing active vault.
For a new vault they select an available name with a random 12-character hex
suffix and save it under the relevant project's ignored
`.azure\keyvault-names` directory. Retries reuse that name; if it becomes
unavailable (including soft-deleted), the scripts select and save another.
Only the vault name changes; other resource names remain deterministic.
The bootstrap name is also saved in `LAB04_KEY_VAULT_NAME`. Do not manually
change that output to rotate a vault; the resolver manages the actual name.

No vault is automatically recovered, purged, or replaced while still active.
Azure cannot disable purge protection once it has been enabled on an existing
vault. The scripts stop with explicit guidance in that case rather than
silently replacing it. An organization policy requiring purge protection must
be resolved with the administrator; these settings do not bypass policy.

### Integrated source VM

The parent ARM deployment tracks a dedicated source resource group. After ARM
provisioning succeeds, the parent calls the existing
Single-VM deployment script to package artifacts, optionally build/publish the
legacy application, configure SQL Server, and import `eshop`, concurrently with target Front
Door/database setup. It does not recursively run the
nested project's `azd up` or change the parent's `AZURE_RESOURCE_GROUP`.

The source name uses a stable eight-character SHA-256 suffix derived from the
subscription ID, environment name, and prefix, independently of the target's
Bicep suffix. Source resource ownership is checked before reuse; an existing
standalone deployment is not automatically adopted.

Source deployment settings (set before `azd up`):

| AZD setting | Default / meaning |
| --- | --- |
| `LAB04_DEPLOY_SOURCE_VM` | `true`; set `false` for target-only deployment |
| `LAB04_SOURCE_VM_LOCATION` | `westus2`; saved for reruns |
| `LAB04_SOURCE_VM_SIZE` | `Standard_D4s_v5` |
| `LAB04_SOURCE_VM_DEPLOY_WEBSITE` | `true`; `false` stops the source site and closes HTTP while preserving files/data |
| `LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH` | Optional override; defaults to reusing `infra\single-vm\artifacts\LegacyWeb.zip` when present; relative overrides resolve from this project |
| `LAB04_SOURCE_VM_BACPAC_PATH` | `..\..\data\eshop.bacpac`, relative to this deployment project; points to the tracked repository-root BACPAC; overrides are supported |
| `LAB04_SOURCE_VM_DEPLOYER_ADDRESS_PREFIX` | Optional explicit public IPv4 `/32`; otherwise the existing source script detects it through `api.ipify.org` |
| `LAB04_SOURCE_VM_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES` | Optional comma-separated explicit IPv4 `/32` sources |
| `LAB04_SOURCE_VM_SQL_ADMIN_LOGIN` | `labdbadmin` |
| `LAB04_SOURCE_VM_ENABLE_RDP` | `false` |
| `LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION` | `true`; requires organizational approval as described in the [source guide](./infra/single-vm/README.md#approved-temporary-policy-exclusion); explicit `false` is preserved |

If source bootstrap reports Storage or Key Vault public network access
`Disabled`, the SQL-server exception above does not cover those resources.
The integrated deployment defaults the source exclusion to true; set it to
false before deployment if organizational approval has not been granted.
For an existing environment with an explicit false value, and with explicit
organizational approval for the **source resource group**:

```powershell
azd env set LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION true
azd up
```

The existing source workflow temporarily applies its own resource-group
exception, retains restricted service/firewall rules, and restores the original
tag and disables Storage/Key Vault public access during cleanup. It is not
enabled by the SQL exception. Without approval, use an approved private-
connectivity topology; RBAC retries cannot repair policy-disabled endpoints.

For example:

```powershell
azd env set LAB04_SOURCE_VM_LOCATION westus2
azd env set LAB04_SOURCE_VM_DEPLOYER_ADDRESS_PREFIX '<your-public-ipv4>/32'
azd up
```

Combined `azd up` and `azd provision` securely prompt once for each source
Windows and SQL password near the start of preprovision, after basic environment
validation and before policy preparation, provider registration or ARM provisioning.
AZD's initial subscription/location setup can still precede these prompts.
Configure applies the supplied Windows password to local `labadmin` on reruns.
Source passwords are never saved in AZD settings or deployment outputs.
The handoff requires PowerShell 7.2+ on Windows and 7.3+ on macOS/Linux,
where owner-only filesystem permissions use .NET Unix file-mode APIs.
The hooks use an authenticated AES-GCM handoff in an owner-only temporary
directory, scoped to this project, subscription, environment and current user.
The random key and ciphertext stay there; no handoff locator is saved in AZD.
The source consumes and deletes it before deployment starts, and handled hook
failures clear unused state. Mutable plaintext/key buffers and recovered
SecureStrings are cleared or disposed after use. Standalone source-script
prompting is unchanged.

An ARM failure before postprovision or forced termination can leave encrypted
files. The next preprovision discards them and prompts again. To discard only
the active environment's handoff manually, run from this project directory:

```powershell
Import-Module .\infra\hooks\SourceVm.psm1 -Force
$values = azd env get-values --output json | ConvertFrom-Json -AsHashtable
if ($LASTEXITCODE -ne 0) { throw 'Unable to read the active AZD environment.' }
Clear-Lab04SourceVmCredentials -Values $values
```

Do not run concurrent deployments of the same environment: a new preprovision
invalidates its previous handoff. Encryption plus owner-only filesystem access
is not protection against the same user, administrators or a compromised host.
Unsafe permissions, links or unexpected files cause explicit cleanup errors;
the helper will not recursively delete unverified content.
Reruns read and preserve the existing OS and LUN-0 data disk storage types;
fresh disks retain the `StandardSSD_LRS` default. The workflow never converts
or deletes disks to work around a storage-type mismatch.
Noninteractive source provisioning without secure password input is not
supported by this parent workflow. Target-only automation must explicitly set
`LAB04_DEPLOY_SOURCE_VM=false`.

Connection details are printed and saved in the nested project's ignored
`infra\single-vm\artifacts\single-vm` inventory. HTTP/SQL and optional RDP
remain restricted to the configured addresses. Source `eshop` and target
`eshop_ai` are independent; this integration does not migrate the retail
database, release a modernized image, or add source-to-target VNet peering.

To omit source deployment:

```powershell
azd env set LAB04_DEPLOY_SOURCE_VM false
azd up
```

If source resources already exist, opt-out neither deletes nor untracks them.
The internal `LAB04_TRACK_SOURCE_VM`, `LAB04_SOURCE_VM_RESOURCE_GROUP`, and
`LAB04_SOURCE_VM_RESOURCE_GROUP_TAGS_BASE64` settings preserve lifecycle
ownership; do not edit them manually. `azd down` still includes the source
group, including after a source bootstrap failure. Fix a failed deployment and
rerun the same environment instead of creating a new one. Do not change the
subscription, prefix, or source region in place.

Source group tags are transported as UTF-8 Base64 and decoded by Bicep so tag
quotes and backslashes cannot break AZD parameter JSON. Preprovision refreshes
this value automatically, including environments with the older
`LAB04_SOURCE_VM_RESOURCE_GROUP_TAGS_JSON` setting; no manual state repair is
needed.

The nested project's [standalone commands](./infra/single-vm/README.md) remain
available for independently managed environments. The existing target
`LAB04_DEPLOY_VIRTUAL_MACHINES` option still controls its separate optional
Windows/Ubuntu VMs and Bastion, not this source VM.

Both deployments incur Azure charges, including the
source VM, disks, Front Door Premium, or other supporting resources.

### Optional VMs and Bastion

The Windows VM, Ubuntu VM, their NSG and subnets, Azure Bastion, and VM
credential secrets are not deployed by default. Enable them before
provisioning:

```powershell
azd env set LAB04_DEPLOY_VIRTUAL_MACHINES true
# Optional: shared SKU for the target Windows and Ubuntu VMs.
azd env set LAB04_VM_SIZE Standard_D4s_v5
azd up
```

`LAB04_VM_SIZE` defaults to `Standard_D2_v5` and applies to both optional
target VMs. It is separate from `LAB04_SOURCE_VM_SIZE`, which controls the
integrated SQL Server 2016 source VM. Choose a SKU available to your subscription
in the primary region and compatible with the target x64 Gen2/Trusted Launch
images. Changing an existing VM's size can cause downtime and change costs.
Setting a size does not enable VM deployment by itself.

The pre-provision hook generates or recovers `LAB04_VM_ADMIN_PASSWORD` only
when this setting is `true`. Supplying an existing password remains supported.
Set the value back to `false` to omit compute from subsequent incremental
deployments. ARM incremental mode does not delete VMs, Bastion, subnets, or
secrets that were already deployed; remove those existing resources explicitly
or recreate the environment when they are no longer required.

### Container App configuration

Azure Container Apps uses revision-scoped environment variables as the
equivalent of App Service App Settings. Bicep owns the stable runtime
configuration and the private logical-server FQDN:

- `ASPNETCORE_ENVIRONMENT=Production`
- `AZURE_CLIENT_ID` selects the dedicated user-assigned runtime identity.
- `ConnectionStrings__StoreDbContext` is a passwordless managed-identity
  connection string for the separate `eshop` database created later by the
  migration lab.

The BACPAC-created `eshop_ai` is independent of retail `eshop`. The retail
database must be created/populated by migration and receive runtime user grants
before app use.

Future sensitive settings should be stored in Key Vault and declared as ACA
Key Vault secret references. The runtime identity has **Key Vault Secrets
User** on the lab vault; literal secret values must not be passed through
Bicep, AZD, GitHub variables, image build arguments, or container layers.
Changing environment variables creates a new ACA revision. Updating an
app-scoped secret alone does not restart an existing revision, so secret
rotation also requires a revision restart or new revision.

### Manage deployment locations

The Bicep entry point defines `centralus` as the default for the primary,
secondary, and application locations. No location configuration is required to
use those defaults; the pre-provision hook mirrors them into the AZD
environment before deployment.

To deploy to different supported regions, set one or more location values
before running `azd up`:

```powershell
azd env set LAB04_PRIMARY_LOCATION centralus
azd env set LAB04_SECONDARY_LOCATION eastus2
azd env set LAB04_APPLICATION_LOCATION centralus
azd up
```

The values map to the Bicep `primaryLocation`, `secondaryLocation`, and
`applicationLocation` parameters, respectively. AZD environment values persist
for subsequent deployments of that environment.

Confirm DMS, Hyperscale, zone-redundant Container Apps, and optional
VM availability and quota before selecting different regions. Do not change
locations in place for an environment that already contains regional resources.
Use a new AZD environment or remove the existing deployment first.

The signed-in deployment user is the default and requires no SQL administrator
input. To select a different Entra user, set the optional override before
deployment:

```powershell
azd env set LAB04_SQL_ADMIN_LOGIN_OVERRIDE '<user-principal-name>'
azd up
```

The hook resolves the effective login and object ID on every run. It stores
those resolved values as `LAB04_SQL_ADMIN_LOGIN` and
`LAB04_SQL_ADMIN_OBJECT_ID` for the Bicep parameter mapping; they are outputs,
not administrator-selection inputs.

The Bicep entry point also defaults `sqlEntraAdminLogin` and
`sqlEntraAdminObjectId` from `deployer()`, so an interactive user invoking
`infra/main.bicep` directly does not need to supply either parameter. Service
principals and managed identities usually have no user principal name and must
provide both values explicitly. Any override must provide a matching login and
object ID.

When optional compute is enabled, AZD local state under `.azure/<environment>`
can contain generated VM credentials and must not be committed or shared.

## Participant Azure SQL access

Private endpoint access is available alongside the default deployment-machine-only
mode, which rejects participant-access opt-in. For a multi-participant scenario,
set `LAB04_SQL_PUBLIC_ACCESS_ENABLED=false`. To enable the operator's public IPv4
on the logical server, including databases created later, explicitly opt in before `azd up`:

```powershell
azd env set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS true
# Optional: omit this to receive the IP-discovery consent prompt.
azd env set LAB04_SQL_PARTICIPANT_IP_ADDRESS '<your-public-ipv4>'
azd up
```

The script uses the exact logical server from deployment outputs, creates a
per-account firewall rule with equal start/end IPv4 addresses, enables public
network access, reads back its configuration, and checks TCP 1433.
It does not enable broad Azure-services access. Entra authentication and
database authorization are still required. Other participants can run
`Enable-Lab04SqlPublicAccess.ps1` with the exact subscription,
resource group, server name and server FQDN supplied by the instructor.

Turning the option off skips future rule changes; existing rules remain.
Provisioning reapplies the private-only server baseline, so a later `azd up`
without the opt-in leaves the public endpoint disabled even if rules remain.
Use the printed firewall-rule delete command to remove the operator rule.
To disable the entire public endpoint explicitly (affecting all public users):

```powershell
az sql server update --resource-group '<database-rg>' --name '<server>' --enable-public-network false
```

## Deploy Bicep directly

The direct script supports validation, what-if, and deployment:

```powershell
$subscriptionId = '<subscription-id>'

.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -Action Validate

.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -DeploymentLocation 'eastus2' `
  -PrimaryLocation 'centralus' `
  -SecondaryLocation 'eastus2' `
  -ApplicationLocation 'centralus' `
  -Action WhatIf

.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -Action Deploy
```

`Deploy` uses `--confirm-with-what-if`, approves only the deterministic Front
Door Private Link request, and waits for the public Front Door endpoint to
respond successfully. It then runs the same idempotent BACPAC import as the
AZD post-provision hook. `Validate` and `WhatIf` do not install SqlPackage or
change SQL networking. With `-SqlPublicAccessEnabled`, they detect the current
public IPv4 and inspect existing rules to produce accurate deployment inputs.
The same switch opts direct deployment into the persistent `/32` mode:

```powershell
.\infra\Deploy-Lab04.ps1 -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' -SqlPublicAccessEnabled -Action Deploy
```

`DeploymentLocation` controls the subscription deployment record.
`PrimaryLocation`, `SecondaryLocation`, and `ApplicationLocation` control the
deployed resource regions. When omitted, the deployment location follows the
primary location and all resource locations default to `centralus`.

The direct script remains target-only. Use the parent `azd up` for the
combined source/target lifecycle.

See the [direct deployment guide](./infra/DEPLOYMENT.md) for location parameters,
Hyperscale configuration, password rules, the optional Entra administrator user
principal name, reruns, and diagnostics.

## Optional GitHub OIDC

All GitHub setup remains manual and is excluded from `azd up` and the
consolidated post-deployment runner. In particular, Lab 06 participants still
configure their own repository as directed by that lab.

First deploy locally with AZD or the direct script. Then run the setup utility
from a Git repository where the authenticated GitHub account has `ADMIN`
permission.

Run these commands from the bootcamp deployment directory:

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
```

For AZD:

```powershell
.\assets\scripts\Configure-Lab04GitHub.ps1 `
  -SubscriptionId '<subscription-id>' `
  -AzdEnvironment 'lab04' `
  -Repository 'owner/repository' `
  -RequiredReviewer '<github-user-login>' `
  -DeploymentBranch 'main'
```

For direct Bicep:

```powershell
.\assets\scripts\Configure-Lab04GitHub.ps1 `
  -SubscriptionId '<subscription-id>' `
  -DeploymentName 'lab04-direct-deploy' `
  -Repository 'owner/repository' `
  -RequiredReviewer '<github-user-login>' `
  -DeploymentBranch 'main'
```

AZD and direct ARM outputs are stored separately. Always use
`-DeploymentName <EnvironmentName>-deploy` after `Deploy-Lab04.ps1`.
If the direct deployment used its optional `-DeploymentName` override, pass
that exact name to `Configure-Lab04GitHub.ps1` instead.

If PowerShell reports that `DeploymentName` is not a recognized parameter,
confirm that the command resolves to this checkout and exposes the current
`Arm` parameter set:

```powershell
$oidcScript = Get-Command .\assets\scripts\Configure-Lab04GitHub.ps1
$oidcScript.Source
$oidcScript.ParameterSets |
  Select-Object Name, @{ Name = 'Parameters'; Expression = { $_.Parameters.Name -join ', ' } }
```

The `Arm` row must include `DeploymentName`. If it does not, update the
checkout or remove the stale script copy being invoked; changing the Azure
deployment name will not fix a PowerShell parameter-binding error.

For a hosted platform deployed through separate resource-group-scope
deployments, configure only the Lab 06 build and deployment environments with:

```powershell
.\assets\scripts\Initialize-Lab06RepositoryFromResourceGroups.ps1 `
  -SubscriptionId '<subscription-id>' `
  -Repository 'owner/repository' `
  -RequiredReviewer '<github-user-login>' `
  -DeploymentBranch 'main'
```

The script discovers the newest successful deployment in each resource group
by its output contract rather than its name. It requires consistent `prefix`
and `suffix` parameters across the selected deployments, validates the existing
identities, resources, and RBAC, and then configures `lab06` and
`lab06-deploy`. Use the optional `-BootstrapDeploymentName`,
`-PrimaryDeploymentName`, `-SecondaryDeploymentName`, or
`-GlobalDeploymentName` parameters to select a specific historical deployment.
The script discovers each resource group independently from its
`rg-caldova-lab04-bootstrap-`, `rg-caldova-lab04-primary-`,
`rg-caldova-lab04-secondary-`, or `rg-caldova-lab04-global-` prefix. If more
than one group matches a prefix, pass that role's resource-group override.

Required reviewers are available for public repositories and private
repositories on GitHub Enterprise. For a private lab repository on GitHub
Free, Pro, or Team, explicitly opt out of the unsupported manual approval rule:

```powershell
.\assets\scripts\Initialize-Lab06RepositoryFromResourceGroups.ps1 `
  -SubscriptionId '<subscription-id>' `
  -Repository 'owner/repository' `
  -AllowDeploymentWithoutRequiredReviewer `
  -DeploymentBranch 'main'
```

Fallback mode retains the `main` branch restriction, emits a warning, and does
not create a manual approval gate.

Test the same discovery and print its JSON result without changing Azure
resources or GitHub:

```powershell
.\assets\scripts\Test-Lab06ResourceGroupDeploymentValues.ps1 `
  -SubscriptionId '<subscription-id>'
```

## Security posture and lab exceptions

This is a training deployment, not a complete production landing zone.

### Intentionally private

- When enabled, VMs have no public IP addresses and are accessed through Bastion.
- Azure SQL uses a private endpoint; public access is disabled unless explicitly opted in.
- The Container Apps environment is internal.
- Front Door reaches Container Apps through Private Link.
- Key Vault uses Azure RBAC.
- Managed identities and OIDC avoid stored Azure client secrets.

### Intentionally public or simplified

- Front Door is the public application entry point.
- When enabled, Bastion exposes its managed public endpoint.
- ACR Basic retains public network access for GitHub-hosted runners, but its
  admin account is disabled and access uses scoped RBAC.
- Optional public SQL TCP 1433 access uses a single operator IPv4 firewall rule.
- Default public-mode database initialization briefly adds one deployment-scoped
  `/32` rule and removes it after SqlPackage finishes, restoring the original
  public-network state. Private-network import does not change endpoint/firewall
  settings.
- The lab does not provide enterprise hub-spoke networking, Firewall,
  DDoS Network Protection, centralized Private DNS, policy assignments, SIEM
  integration, or full multi-region disaster recovery.
- Direct deployment can automatically approve one exact Front Door Private
  Link request. Production environments often preserve a separate approval
  boundary.

For production, deploy inside an
[Azure Landing Zone](https://learn.microsoft.com/azure/cloud-adoption-framework/ready/landing-zone/)
and evaluate the
[Azure Well-Architected Framework](https://learn.microsoft.com/azure/well-architected/)
security, reliability, cost, operational excellence, and performance guidance.

## Validation

Validate automatic provider registration, optional provider scope, read-back
and permission failures without calling Azure:

```powershell
.\tests\Validate-Lab04ResourceProviders.ps1
.\tests\Validate-Lab04SourceCredentials.ps1
```

Build the subscription entry point:

```powershell
az bicep build --file .\infra\main.bicep --stdout | Out-Null
```

Validate the manual GitHub/OIDC setup contracts:

```powershell
.\tests\Validate-Lab04OidcContracts.ps1
```

Validate Front Door approval, Hyperscale application/template configuration,
and optional target compute without changing Azure resources:

```powershell
.\tests\Validate-Lab04AzdFrontDoorApproval.ps1
.\tests\Validate-Lab04ContainerAppConfiguration.ps1
.\tests\Validate-Lab04OptionalCompute.ps1
```

Validate BACPAC import naming, module, hook, path, and temporary-rule
contracts without changing Azure resources:

```powershell
.\tests\Validate-Lab04DatabaseImportContracts.ps1
```

Validate source option mapping, ownership, failure propagation, and combined
lifecycle contracts without creating Azure resources:

```powershell
.\tests\Validate-Lab04SourceVm.ps1
```

Validate optional participant-access targeting and Container App
configuration read-back without changing Azure resources:

```powershell
.\tests\Validate-Lab04PostDeployment.ps1
```

Validate actual process overlap, independent failures, foreground access and
worker cleanup using nonsecret local fixtures without calling Azure:

```powershell
.\tests\Validate-Lab04PostProvisionConcurrency.ps1
```

Parse the PowerShell scripts:

```powershell
Get-ChildItem . -Filter *.ps1 -Recurse | ForEach-Object {
  $tokens = $null
  $errors = $null
  [void][System.Management.Automation.Language.Parser]::ParseFile(
    $_.FullName,
    [ref]$tokens,
    [ref]$errors
  )
  if ($errors.Count) {
    throw "$($_.FullName): $($errors -join '; ')"
  }
}
```

## Cleanup

For an AZD environment:

```powershell
azd down
```

Review the deletion preview before confirming. This deletes all tracked target
groups **and the integrated source group**, including source databases,
uploads, and disks. It also includes source resources retained after opting out.
Use `--purge` only if you also intend to permanently remove soft-deleted
resources such as Key Vaults. Parent teardown validates source ownership and
ARM inventory first; it does not delete the source in a pre-confirmation hook.

For exact resource-group cleanup:

```powershell
.\assets\scripts\Remove-Lab04Environment.ps1 `
  -SubscriptionId '<subscription-id>' `
  -Prefix 'caldova-lab04' `
  -Suffix '<eight-character-suffix>' `
  -Confirm
```

Review the four exact resource-group names before confirming deletion.
This legacy cleanup script removes only the target's four groups. It does not
remove the integrated source group; prefer parent `azd down` for combined
environments.
