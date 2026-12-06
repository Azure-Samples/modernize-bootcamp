# SingleVm: Caldova and SQL Server on one Windows VM

## Deploy together with the bootcamp target

From the parent bootcamp project, `azd up` now deploys both the Azure target
and this source environment by default:

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
azd env new lab04
azd env set AZURE_SUBSCRIPTION_ID '<subscription-id>'
az account set --subscription '<subscription-id>'
azd up
```

The integrated path uses repository-root `data\eshop.bacpac`, defaults to the
`westus2`, and supports `LAB04_SOURCE_VM_LOCATION` as a separate
override. Combined `azd up`/`azd provision` prompt securely for source Windows
and SQL passwords in early parent preprovision, before policy preparation,
provider registration or ARM provisioning. An encrypted owner-only temporary
handoff passes SecureStrings to this script without repeat prompts, and is
deleted before source deployment starts. Source opt-out skips both prompts.
See the [parent credential guidance](../../README.md#integrated-source-vm)
for failure-remnant cleanup and the filesystem security boundary. Configure
synchronizes the Windows account with the supplied password on reruns.
It preserves this scenario's restricted
networking, artifact build, guest configuration, and failure cleanup.

In the integrated path, parent ARM provisioning finishes first. This source
deployment then runs in the foreground while independent target Front
Door/database setup runs in a background process. Password prompts remain
interactive. Each branch is allowed to finish if the other fails; the parent
reports overall failure if either fails. Target participant-access consent
runs in the foreground after successful target setup. The standalone flow
below remains sequential and unchanged.

Parent `azd down` includes the source group and its database/disks in the
normal deletion confirmation. `LAB04_DEPLOY_SOURCE_VM=false` skips source
deployment but does not delete or untrack an existing source group. See the
[parent settings reference](../../README.md#integrated-source-vm).

The standalone instructions below remain supported and retain their existing
defaults. Do not run a standalone environment against the parent's source
resource group; there is no automatic ownership transfer. Copying this folder
elsewhere still produces an independent project with no parent dependency.

This lightweight fourth scenario co-locates IIS/.NET Framework 4.8 Caldova
Retail and SQL Server 2016 SP3 Developer on `app01`. It removes DC promotion,
AD CS, domain joins, Azure Firewall and cross-VM orchestration. It should
deploy more simply than the domain scenarios; actual speed depends on image
allocation, Windows prerequisites, artifact builds and BACPAC import. The
deployment prints measured phase durations, not an estimated completion time.

## What is deployed

- One configurable Windows SQL marketplace VM (default `Standard_D4s_v5`,
  4 vCPU/16 GB), OS disk and 128-GB managed SQL data/log disk.
- One VNet/subnet, NSG and static Standard public IPv4.
- Managed identity, private artifact container in a Storage account, and
  Key Vault for bootstrap credentials. Subnet service endpoints allow guest
  access in the default topology; the approved temporary-policy mode adds
  private endpoints. Authenticated deployer Storage access is removed in `finally`.
- Mandatory import of your BACPAC into `eshop`. No offline seed fallback,
  LegacyLab, LegacyReporting, domain, appliance or synthetic traffic.
- Bicep only. Terraform is explicitly rejected before deployment.

Unlike the other scenarios, this is **not** a domain or multi-server discovery
lab. There is no jumpbox, Bastion or Azure Firewall. It is suitable for
application/database modernization, not Kerberos, enterprise certificates,
Hyper-V discovery or cross-server dependency exercises.

## Copy to another repository

This directory is a self-contained project. Copy its **source-controlled
contents** to a new repository root or any subdirectory; preserve the layout
inside it. No parent-repository files, root lifecycle dispatcher, or other
scenario folders are required:

```text
azure.yaml
infra\                       Bicep and azd discovery templates
scripts\                     Lifecycle, packaging, ARM and preflight helpers
configuration\powershell\    Guest bootstrap, SQL import and IIS configuration
src\                         Caldova application, solution and application tests
database\bacpac\              eshop.bacpac lab input (allowed in Git)
```

Run the commands below from the copied project directory (the directory
containing `azure.yaml`). Azure authentication and your own BACPAC are still
required; local Windows build tools are only required when no prebuilt website
ZIP is supplied and the website is enabled. This is not an offline dependency bundle.
Do not copy `.azure`, `artifacts`, `bin`, `obj`, restored `packages`, local
credential/parameter files or another environment's state. The included
`.gitignore` protects local azd state, database inputs and generated outputs.
Create a new azd environment for a separate deployment; reuse the current
environment only when intentionally managing the same resource group.

SingleVm builds **its own** `src\LegacyWeb` application and packages only its
local guest configuration and supplied BACPAC. Changes to the parent
repository's application/configuration do not automatically update this copy;
the other scenarios continue to use their existing shared sources.
SingleVm packages and inventory are written under this project's `artifacts`,
not the parent repository's output directory.

The application originated from
[Azure-Samples/caldova-retail](https://github.com/Azure-Samples/caldova-retail)
at commit `1980808a7328421ea1d90b44e09a62362c593440`, previously imported with
the repository owner's explicit reuse permission. Upstream had no license
file; this copy grants no additional redistribution rights. Its upstream
infrastructure is not included.

## Prerequisites and policy

Use PowerShell 7.2+ and Azure CLI signed into the target subscription on Windows,
macOS or Linux. Windows, Visual Studio web build tools and the .NET Framework 4.8
targeting pack are needed only for local website builds; other hosts require a
prebuilt ZIP when the website is enabled. The deployed VM always runs Windows.
Use Azure Developer CLI 1.37.3+ for the optional azd workflow.

### Reuse a website package or deploy SQL only

Build once on Windows without authenticating to Azure:

```powershell
.\scripts\Build-Website.ps1
```

This writes `artifacts\LegacyWeb.zip` relative to this standalone project.
That is also the default deployment package location, independent of the current
shell directory. Copy the trusted ZIP to that location on the deployment host;
no package-path setting is needed. This ZIP is allowed in Git; commit an updated
package when the website changes so clones can reuse it. Other generated
artifacts remain ignored.
Reuse it until website code,
dependencies or build settings change; database/infrastructure deployments do
not require a website rebuild. The ZIP must contain `web.config`,
`bin/LegacyWeb.dll` and `bin/Microsoft.Web.Infrastructure.dll` at its application
root, not an extra enclosing directory or an MSDeploy wrapper archive.

For standalone deployment, add `-WebsitePackagePath <local-zip-path>` to
`scripts\Deploy-Lab.ps1`, or save `LAB_WEBSITE_PACKAGE_PATH` in standalone AZD.
With a supplied package, neither deployment nor packaging invokes MSBuild.
With no override, deployments reuse `artifacts\LegacyWeb.zip` when present.
If it is absent, Windows builds locally as before; Mac/Linux fail preflight with
package instructions. Explicit missing paths fail instead of selecting the
default. There is no automatic freshness check; rebuild deliberately when the
application changes. Never reuse an untrusted artifact.

`-DeployWebsite $false` (standalone AZD: `LAB_DEPLOY_WEBSITE=false`) skips the
website entirely while retaining mandatory source `eshop` import and SQL access.
The default is true. In the parent project the settings are instead
`LAB04_SOURCE_VM_DEPLOY_WEBSITE` and `LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH`.
Neither parent source flag disables target `eshop_ai`.

Disabling stops the managed IIS site/app pool, disables their automatic startup
and removes HTTP 80 from NSG/Windows Firewall, preserving files, uploads and
databases. Re-enabling republishes and starts the preserved site. It does not
uninstall IIS or delete SQL principals. Guest SQL import may still install a
required .NET runtime; that is not a local build-tool requirement.

Test/Reset read the recorded VM website-mode tag. An optional `-DeployWebsite`
argument asserts the expected mode and fails on mismatch; use deployment, not
Reset, to change it. SQL-only Reset does not restart IIS or reopen HTTP.
Older deployments without the tag report a warning and retain the historical
website-enabled behavior until reprovisioned. Infrastructure-only
`-SkipGuestConfiguration` cannot confirm website shutdown or guest readiness.

Supply `database\bacpac\eshop.bacpac` inside this project directory or pass an
absolute `-BacpacPath`. This specific lab BACPAC is allowed in Git; other BACPAC
files remain ignored. If absent from your checkout, supply it before deployment. Missing,
schema-only or invalid packages fail before resource changes; packages must
be compatible with SQL Server 2016 and the Caldova schema. Import failures
never trigger sample seeding or a database drop.

The deploying identity needs subscription deployment/resource-group rights,
resource creation rights and role-assignment write/delete permissions for
Storage access. Register `Microsoft.Compute`, `Microsoft.Network`,
`Microsoft.Storage` and `Microsoft.KeyVault` first. The selected SQL image
must be eligible in your region/subscription and compatible with the VM size.
Quota checks do not guarantee physical allocation capacity.

Storage/Key Vault retain public service endpoints with `defaultAction=Deny`,
subnet service-endpoint access, no anonymous blobs, and no Storage shared keys.
The default topology is **not private-endpoint networking**. The vault has no public IP
exceptions; Storage's temporary participant/deployer IP exceptions are removed
after deployment, including failure cleanup. There is no automatic broadening
or policy exemption. Organizational policies requiring disabled public service
endpoints may reject this lightweight baseline.
The deployment checks the actual Storage/vault access state after provisioning
and stops before granting upload roles if either endpoint is disabled. A
successful ARM deployment does not guarantee policy left these values enabled.
Upload retries report the underlying error and are limited to recognized
transient authorization/service failures; confirmed network denials stop.

### Approved temporary policy exclusion

If your organization approves the `SecurityControl=Ignore` resource-group tag,
explicitly opt in with `-UseTemporaryPolicyExemption` or, for azd:

```powershell
azd env set LAB_USE_TEMPORARY_POLICY_EXEMPTION true
azd up
```

Run these commands from this scenario's directory and reuse the existing
environment to resume a failed deployment. This mode:

- Applies the tag **only to the dedicated resource group**, before ARM
  validation/provisioning. Existing ownership and other tags are preserved.
- Keeps service access authenticated and default-deny. Only the supplied
  `/32` sources can upload to Storage; there is no all-networks fallback.
- Adds Blob/Key Vault private endpoints and private DNS in the existing VNet,
  so the VM retains bootstrap, validation and reset access after lockdown.
  These add supporting-resource cost, not another VM or a VPN requirement.
- In `finally`, including partial provisioning and guest failures, explicitly
  disables both public endpoints, removes Storage uploader IP rules and any
  uploader role created by the script, and restores the original tag value
  (or removes the temporary tag if none existed). Endpoint/tag state is checked.
  Cleanup failures fail the deployment and retain the original deployment error.

Removing a tag alone does **not** reliably restore network settings; explicit
lockdown is required. Policies must recognize the resource-group exclusion.
This option does not create policy assignments/exemptions or change policy
definitions. It is off by default for this standalone project. The integrated
bootcamp deployment defaults `LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION`
to true, while preserving explicit false values; organizational approval is
still required. The option must remain enabled for subsequent
redeployments in subscriptions requiring this bootstrap exception.
Do not forcibly terminate the deploying PowerShell process: forced termination
can prevent `finally` cleanup, requiring administrator review of endpoints,
uploader access and the resource-group tag.

If upgrading from the earlier repository-coupled SingleVm layout, move/copy
your ignored database input from the old repository-root `database\bacpac`
directory into this project's `database\bacpac`, or keep using an explicit
absolute BACPAC path. There is no implicit parent-directory fallback.

## Deploy with PowerShell

From this project directory:

```powershell
az login
az account set --subscription <subscription-id>
.\scripts\Deploy-Lab.ps1 `
    -ResourceGroupName rg-opmlab-single-demo `
    -Location westus2 `
    -DeployerAddressPrefix 203.0.113.10/32
```

Replace the example address with your public IPv4. If omitted, deployment
detects it through HTTPS `api.ipify.org`. VPN/proxy egress can differ; use
`-AdditionalDeployerAddressPrefix` for additional **explicit `/32`** sources.
Detection/validation failures stop deployment; there is no broad CIDR fallback.
Use `-VmSize` to override the recommended size, and `-EnableManagementRdp`
only when an RDP desktop is needed. `-NamePrefix` overrides are unsupported;
resource names are fixed inside the dedicated group.

On reruns, the script reads the existing OS and LUN-0 data disk resources and
preserves each disk's actual storage account type. Fresh disks still default
to `StandardSSD_LRS`. This avoids ARM rejecting a VM update with
`Managed disk storage account type change through Virtual Machine ... is not
allowed` when existing disks use another SKU. A disk lookup failure stops
deployment rather than substituting the default. No disk conversion or
deletion is performed; intentional disk conversions are separate operations.

The source Key Vault omits `enablePurgeProtection`, leaving protection disabled
by default, and retains soft delete. Azure rejects an explicit `false` for that
property. Its new name includes a random 12-character hex suffix, checked for
availability and saved under `.azure\keyvault-names` for retries. Existing
active vaults retain their names; an unavailable or soft-deleted saved name
gets a new suffix without recovery or purge. The scripts never delete a
vault to resolve a conflict. Azure cannot disable purge protection on an
already-protected vault, so that case stops with an explicit error.

Standalone deployment securely prompts for the following unless its
SecureString parameters are supplied (the combined parent supplies both):

1. The Windows local `app01\labadmin` password. Configure applies this password
   locally from the Key Vault secret before authenticating the guest session,
   including on redeployment. Updating the VM's ARM `adminPassword` alone does
   not reset an existing Windows account. Test and Reset do not change it.
2. The separate SQL login password (`labdbadmin` by default, configurable via
   `-SqlAdminLogin`). Choose a different password from the Windows account.

The Windows password must contain 14-123 characters; the SQL password must
contain 14-128. Both must meet their respective complexity requirements.
They are passed as secure ARM parameters through a user-only
temporary directory, removed after use, and stored in Key Vault for guest
bootstrap. Never put passwords in azd environment values or command history.
Use the secure-string parameters for your own secure automation.

## Deploy with azd

Run from this project directory. In the original repository, use the location
below; after copying this project elsewhere, use its new directory instead:

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment\infra\single-vm')
azd env new single-demo
azd env set AZURE_SUBSCRIPTION_ID <subscription-id>
azd env set AZURE_LOCATION westus2
azd env set LAB_DEPLOYER_ADDRESS_PREFIX 203.0.113.10/32
# Optional:
azd env set LAB_ENABLE_MANAGEMENT_RDP true
# azd env set LAB_BACPAC_PATH 'C:\datasets\eshop.bacpac'
azd up
```

Azure CLI and azd must select the same subscription; the adapter will not
silently switch it. The default group is `rg-opmlab-single-<environment>`;
`AZURE_RESOURCE_GROUP` overrides it. Other optional settings are `LAB_VM_SIZE`,
`LAB_SQL_ADMIN_LOGIN` and comma-separated
`LAB_ADDITIONAL_DEPLOYER_ADDRESS_PREFIXES`. Empty/invalid settings fail.
`LAB_USE_TEMPORARY_POLICY_EXEMPTION` accepts only `true` or `false` and defaults
to `false`; use it only with organizational approval as described above.
Standalone `azd provision`/`azd deploy` are guarded because they skip the
artifact/bootstrap lifecycle. Inert infrastructure defaults avoid unrelated
azd parameter prompts. The actual tagged subscription deployment owns the
resource group for native `azd down` discovery; no resource adoption is done.
Deployment tags are submitted through ARM's deployment REST API because
`az deployment sub create` does not expose a `--tags` option. The workflow
waits for provisioning to succeed before uploading artifacts or configuring guests.

## Connect and verify

Outputs include website enabled/configured status, a URL only when the website
is enabled and guest configuration ran, SSMS server/database/login, Windows username,
optional RDP endpoint, timings and a secret-free inventory under
`artifacts\single-vm`.

| Purpose | Connection |
|---|---|
| Browser | `http://<public-ip>/Home/Products` |
| SSMS | `<public-ip>,1433`, SQL Server authentication, `labdbadmin`, database `eshop` |
| Optional RDP | `mstsc /v:<public-ip>:3389`, Windows account `app01\labadmin` |

HTTP 80 (website-enabled mode only) and SQL 1433 are restricted to the configured `/32` sources at both
the NSG and Windows Firewall. RDP is off by default; enabling it retains NLA
and the same source restriction. Other inbound traffic, including WinRM/SMB,
is denied. Changing your source IP requires an explicit deployment update.

IIS uses the passwordless local `IIS APPPOOL\LegacyWeb` identity, integrated
authentication to **localhost/eshop**, and reader/writer permissions. It never
uses the SQL administrator login. The remote SQL login has `db_owner` on
**eshop only**, not server `sysadmin`. Local Windows `labadmin` is privileged;
it is not a SQL-authentication username.

Request encryption in SSMS. The lab uses SQL's self-generated certificate;
SSMS may require **Trust server certificate** for this isolated lab. That
encrypts transport but does not validate server identity against a trusted CA.
The deployment-local app connection has the same lab-only trust limitation.
HTTP and the demo application's authentication are unsuitable for production.
SQL Developer licensing is for development/testing, not production.

From this project directory:

```powershell
.\scripts\Test-Lab.ps1 `
    -ResourceGroupName rg-opmlab-single-demo `
    -DeployerAddressPrefix 203.0.113.10/32
```

For an azd deployment also pass `-EnvironmentName single-demo`, and pass
`-EnableManagementRdp` or a custom `-SqlAdminLogin` consistently when used.
The check validates the actual NSG, supporting-service restrictions, guest
firewall, SQL version/authentication/import marker and database-backed products.
Also verify SSMS credentials, checkout/order persistence, and denial from an
authorized unallowlisted source. TCP reachability alone proves none of those.

## Redeploy, reset and remove

Rerun the same deployment/`azd up` to resume after a failure. A matching
completed BACPAC hash preserves `eshop`, participant rows and uploaded files.
An unmarked/partial or different existing database is rejected for manual
review; no database is silently dropped. The .NET runtime is installed only
if missing, with one bounded restart when needed; no domain reboots occur.
SQL memory is capped at 8192 MB, leaving room for IIS and Windows. Preflight
requires at least 16 GB RAM when overriding the VM size.

`.\scripts\Reset-Lab.ps1` restarts SQL/IIS and reapplies ingress,
**preserving eshop and uploads**; it does not restore the BACPAC. Pass the
same environment/login/RDP settings used for validation.
`-SkipGuestConfiguration` stages infrastructure/artifacts only; rerun without
it to finish. No application-ready claim is made for infrastructure-only runs.

From this scenario directory, native teardown prompts for confirmation:

```powershell
azd down
```

Or, from this project directory:

```powershell
.\scripts\Remove-Lab.ps1 `
    -ResourceGroupName rg-opmlab-single-demo
```

For an azd group add `-EnvironmentName single-demo` to the removal script.
Ownership checks refuse other environments/scenarios. Native azd teardown
requires a successful tracked deployment; if provisioning failed partway,
use the ownership-checked removal script instead. An already absent group
blocks the azd hook rather than allowing discovery to fall back elsewhere.
Both removal paths permanently delete **all resources in the dedicated group,
including eshop, uploads and disks**; back up participant data first.
Key Vault soft deletion/name retention and native `azd down --purge` behavior
still apply. No live teardown is run by automated repository tests.

In the original repository, the root `Deploy/Test/Reset/Remove-Lab.ps1`
dispatchers still accept `-Scenario SingleVm`. The root `azure.yaml` remains
the PublicFirewall entrypoint; it is not needed by this standalone project.
