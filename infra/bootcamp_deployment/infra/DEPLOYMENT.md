# Deploy Lab 04 Bicep directly

The recommended deployment path is `azd up`, but the subscription-scoped
[`main.bicep`](./main.bicep) entry point can also be executed directly with
Azure CLI. Direct deployment bypasses AZD hooks and does not save Bicep outputs
in an AZD environment.

Run every command from the bootcamp deployment project directory:

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
```

## Combined source and target deployment

The parent `azd up` deploys the Azure target and the nested Single-VM source
environment by default. It requires PowerShell 7.2+ on Windows or 7.3+ on
macOS/Linux in addition to the target
prerequisites. Windows/Visual Studio web build tools and the .NET Framework 4.8
targeting pack are needed only to build the legacy website locally. Deploy a
trusted prebuilt ZIP from Windows/macOS/Linux with
`LAB04_SOURCE_VM_WEBSITE_PACKAGE_PATH`, or skip the website with
`LAB04_SOURCE_VM_DEPLOY_WEBSITE=false`. The source region defaults to `westus2`; set
`LAB04_SOURCE_VM_LOCATION` to override it.

```powershell
azd env new lab04
azd env set AZURE_SUBSCRIPTION_ID '<subscription-id>'
az account set --subscription '<subscription-id>'
azd up
```

Set `LAB04_DEPLOY_SOURCE_VM=false` before provisioning for the target-only
path. Existing source resources remain tracked after opt-out. Parent
`azd down` previews and removes both deployments after confirmation, including
the source database and disks. The predown hook checks source-group ownership
against the latest completed parent deployment, filtering deployment tags locally
to avoid Windows Azure CLI query-quoting issues. It refuses teardown if that
deployment does not track the source group.
The source's separate Windows/SQL passwords are prompted securely once per
combined deployment in early preprovision, before policy preparation, provider
registration and ARM provisioning. They must not be put in AZD values or command history.
An authenticated encrypted, owner-only temporary handoff carries them between
hook processes; source deployment consumes and deletes it without prompting
again. Handled failures clean unused state; ARM failures before postprovision
or forced termination may leave encrypted remnants until the next preprovision.
See [credential cleanup and boundaries](../README.md#integrated-source-vm) for
the safe cleanup command. Standalone prompting is unchanged.
Source Configure synchronizes the local `labadmin` password from Key Vault
before localhost authentication, so redeployments do not leave Windows using
an older password. Source Test and Reset do not change the password.
See the [parent guide](../README.md#integrated-source-vm) for options,
prerequisites, reruns, and costs.

Reviewed defaults live in [deployment.defaults.json](./deployment.defaults.json).
AZD fills only absent settings; explicit values are preserved. The direct target
wrapper uses the corresponding defaults unless its parameters are explicitly
bound (including `-SqlPublicAccessEnabled:$false`). `AZURE_LOCATION` is deployment
metadata location; target resource regions use the `LAB04_*_LOCATION` settings.
Neither source flag gates target `eshop_ai`, Container Apps or Front Door.
`LAB04_SOURCE_VM_BACPAC_PATH` defaults to `..\..\data\eshop.bacpac`,
relative to this deployment project, pointing to the tracked repository-root
input. Explicit overrides remain supported; no machine-specific absolute path
is required. The standalone project's `database\bacpac\eshop.bacpac` is also
allowed in Git, while other BACPAC exports remain ignored there.

After moving this deployment project, saved AZD settings still override updated
defaults. If an existing environment retains the old four-level BACPAC path,
run from `infra\bootcamp_deployment`:

```powershell
azd env set LAB04_SOURCE_VM_BACPAC_PATH '..\..\data\eshop.bacpac'
```

Explicit custom artifact paths remain supported; adjust any that depended on
the previous project location. The hook and Bicep module paths remain relative
to this deployment project.

Build a ZIP without Azure access using
`infra\single-vm\scripts\Build-Website.ps1` on Windows. Its default output,
`infra\single-vm\artifacts\LegacyWeb.zip` relative to the parent deployment
project, is automatically reused without an AZD path setting. Explicit package
paths still override it. This ZIP is allowed in Git; commit an updated package
when website code/dependencies/build settings change. Other generated artifacts
remain ignored. If no ZIP exists,
Windows retains local builds; Mac/Linux require a prebuilt ZIP. See the
[package workflow](../README.md#defaults-and-reusable-website-packages).
Disabling an existing website stops its site/app pool and automatic startup and
closes HTTP, preserving files, uploads and all databases. Source Test/Reset honor
the recorded deployed website mode; they do not change it.

The direct Bicep/script commands below remain target-only and do not execute
the source artifact/bootstrap lifecycle. Standalone source deployment remains
available from [its own project](./single-vm/README.md).

Parent ARM provisioning completes first. The AZD postprovision hook then runs
target Front Door/database/app setup in a background process alongside source
VM deployment in the foreground. Source passwords have already been collected
in preprovision and are not passed to the target worker;
target output is replayed after the source flow finishes. Participant access
runs afterward in the foreground, only if target setup succeeded, preserving
IP-discovery consent and waiting for temporary import network cleanup.

A branch failure does not cancel the other branch. Both results, including any
participant-access failure, are collected before the hook reports overall
failure. Rerun `azd up` to resume both flows using their existing preservation
checks. With the source disabled, the target path stays entirely foreground.
No background job is left running after the hook returns.

### Automatic post-deployment configuration

Parent `azd up` invokes
[`Invoke-Lab04PostDeployment.ps1`](../assets/scripts/Invoke-Lab04PostDeployment.ps1)
for Front Door approval/verification, non-destructive `eshop_ai` import,
Container App database settings and read-back verification, and optional
operator Azure SQL firewall access. SQL MI-only resource-group scripts have been removed from this package.

To opt into persistent operator Azure SQL firewall access, set this before deployment:

```powershell
azd env set LAB04_ENABLE_SQL_PARTICIPANT_ACCESS true
# Optional: bypass consent-based public IP discovery with an explicit address.
# azd env set LAB04_SQL_PARTICIPANT_IP_ADDRESS '<your-public-ipv4>'
azd up
```

This uses only the selected logical server and TCP 1433, keeps the `/32`
restriction, and runs after temporary import access cleanup. It is disabled by default. Without an explicit IP, the
existing script asks for discovery consent. Other participants still enable
their own access later. Turning this setting off does not remove existing
access rules.

To retry only these target configuration steps:

```powershell
.\assets\scripts\Invoke-Lab04PostDeployment.ps1 -AzdEnvironment 'lab04'
```

This does not rerun source VM setup or configure GitHub. All GitHub/OIDC setup
remains manual, including Lab 06. The direct ARM deployment script remains
supported; SQL MI-only deployment and post-deployment tools have been removed
from this package.

The retry command defaults to `-Stage All`. Use `-Stage Target` for only Front
Door/import/app setup, or `-Stage ParticipantAccess` for only the optional
participant firewall step. Neither stage starts the source VM lifecycle.

## Prerequisites

- Azure CLI installed and authenticated with `az login`.
- .NET SDK 8 or later and first-run outbound HTTPS access to
  `https://api.nuget.org` for `-Action Deploy`. They are not required for
  `Validate` or `WhatIf`.
- Permission to create subscription deployments and resource groups.
- Contributor and role-assignment permissions in the four generated resource
  groups.
- Regional availability and quota for the selected resources.

The direct script checks required resource providers in `SubscriptionId`.
`-Action Deploy` registers missing providers, waits, and verifies Registered
state. `Validate` and `WhatIf` only check: they fail with an administrator
registration command if a provider is missing, without registering it.
Optional target VMs add the Compute provider; this direct target-only path
does not add the source VM dependencies. Registration needs subscription-level
permission, normally included in Contributor or Owner. Permission/policy
failures stop deployment rather than being ignored.

## Use the deployment script

The VMs and Bastion are disabled by default. When `-DeployVirtualMachines` is
specified, the script prompts securely for the VM administrator password,
resolves the selected Microsoft Entra user for SQL administration, validates
the object ID, and never writes the password to a parameter file. Supply only
the user's principal name; the object ID remains an internal Bicep parameter.

The password must be 12-72 characters, must not contain the VM administrator
username, and must contain lowercase, uppercase, numeric, and at least one of
`! @ $ % * _ - + =`. Restricting input to these characters avoids the
differences between Windows and Linux password rules and native CLI quoting.

The deployment derives a deterministic eight-character resource suffix from
the subscription resource ID, `EnvironmentName`, and `Prefix`. Deploying the
same environment name and prefix to another subscription produces a different
suffix for globally unique resources. Rerunning in the same subscription with
the same inputs reuses the original names.

`Prefix` must be 3-18 lowercase alphanumeric characters with optional single
internal hyphens, and it must begin and end with an alphanumeric character.

Set your subscription:

```powershell
$subscriptionId = '<subscription-id>'
az login
```

If Microsoft Graph reports `InteractionRequired` or
`TokenCreatedWithOutdatedPolicies`, the ARM token is still cached but the Graph
token no longer satisfies current Conditional Access policy. Reauthenticate
interactively for the subscription tenant:

```powershell
$tenantId = az account show --query tenantId --output tsv
az login --tenant $tenantId
az account set --subscription $subscriptionId
az ad signed-in-user show --output table
```

If browser authentication is unavailable, use
`az login --tenant $tenantId --use-device-code`. Do not use a service principal
for the default signed-in-user lookup. To select a different administrator,
set the optional `LAB04_SQL_ADMIN_LOGIN_OVERRIDE` AZD value, or pass
`-SqlEntraAdminLogin` to the direct deployment script, with that user's
principal name. Both paths query Microsoft Graph to obtain the object ID
required by Azure SQL.

When invoking `main.bicep` without the deployment script, the
`sqlEntraAdminLogin` and `sqlEntraAdminObjectId` parameters are optional. They
default to the user principal name and object ID returned by Bicep's
`deployer()` function. Supply a globally unique `keyVaultName` explicitly
when bypassing the wrapper, and reuse it for subsequent deployments. For
example, generate and save this name once (not on every rerun). The VM
password can be omitted while
`deployVirtualMachines` is false:

```powershell
$keyVaultName = "kv-$([guid]::NewGuid().ToString('N').Substring(0, 20))"
az deployment sub what-if `
  --name 'lab04-direct-preview' `
  --location 'centralus' `
  --template-file .\infra\main.bicep `
  --parameters `
    environmentName='lab04-direct' `
    keyVaultName=$keyVaultName `
    primaryLocation='centralus' `
    secondaryLocation='eastus2' `
    applicationLocation='centralus' `
    vmAdminUsername='labadmin'
```

To include the VMs and Bastion, pass both the opt-in flag and a password:

```powershell
az deployment sub what-if `
  --name 'lab04-direct-preview' `
  --location 'centralus' `
  --template-file .\infra\main.bicep `
  --parameters `
    environmentName='lab04-direct' `
    keyVaultName=$keyVaultName `
    vmAdminUsername='labadmin' `
    deployVirtualMachines=true `
    vmAdminPassword='<strong-password>'
```

Service principals and managed identities do not normally have a user
principal name. A workload identity invoking the template must therefore pass
both `sqlEntraAdminLogin` and `sqlEntraAdminObjectId` explicitly. When
overriding the default for any deployment identity, always provide the
matching pair; Bicep cannot resolve an arbitrary login to its Microsoft Entra
object ID.

Validate the template and parameters:

```powershell
.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -Action Validate
```

Preview the changes without deploying:

```powershell
.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -Action WhatIf
```

Deploy after reviewing the interactive what-if result:

```powershell
.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -Action Deploy
```

To deploy the optional VMs and Bastion, add `-DeployVirtualMachines`. The
script requires or prompts for a compliant `-VmAdminPassword` only in that
mode:

```powershell
.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -DeployVirtualMachines `
  -VmSize 'Standard_D4s_v5' `
  -Action Deploy
```

`-VmSize` sets the shared SKU for the optional target Windows and Ubuntu VMs;
it defaults to `Standard_D2_v5`. The AZD equivalent is `LAB04_VM_SIZE`.
It does not affect the integrated source VM's `LAB04_SOURCE_VM_SIZE`.
Select a SKU available in the primary region that supports x64 Gen2 images
and Trusted Launch. Resizing existing VMs can cause downtime and change costs.

The default incremental deployment does not delete compute resources from an
environment where they were previously deployed. Disabling the flag only
omits them from the current template; delete the existing VMs, Bastion,
compute-only subnets/NSG, and credential secrets explicitly if they are no
longer needed.

For AZD deployments, the post-provision hook explicitly approves the expected
Front Door managed private endpoint connection to the Container Apps
environment and waits for the Front Door endpoint to become healthy. It fails
closed if an unknown pending request or multiple matching requests are found.
This approval is independent of the optional VM and Bastion deployment.

`Deploy` runs `az deployment sub create --confirm-with-what-if`, so Azure CLI
asks for confirmation before changing resources. After a successful deployment,
the script automatically:

1. reads the managed environment, Front Door origin, request message, and
   endpoint from the ARM deployment outputs
2. waits for exactly one Private Link request with the expected Front Door
   request message
3. refuses to approve anything if an unknown pending or duplicate matching
   request exists
4. approves only the exact expected request, or accepts it if already approved
5. verifies the connection state and waits for a successful HTTPS response from
   Front Door

The operator therefore needs permission to approve private endpoint connections
on the Container Apps managed environment. Validation and what-if actions never
approve a connection.

This automatic approval is a lab convenience because the same reviewed
deployment creates both ends and the request is bound to deterministic output.
Production landing zones should normally keep Private Link approval as a
separate protected action unless an equivalently constrained deployment
identity and policy-approved automation path are in place.

## Configure optional GitHub OIDC

The deployment script names the subscription deployment
`<EnvironmentName>-deploy` and prints a copyable OIDC setup command after a
successful deployment. Direct deployment outputs are stored on that ARM
deployment; they are not copied into an AZD environment.

`Deploy-Lab04.ps1` also accepts an optional `-DeploymentName` override. This
controls the ARM subscription deployment record only; `-EnvironmentName`
continues to control resource naming and tags. If supplied, use that exact
deployment name when running `Configure-Lab04GitHub.ps1`.

For the default `lab04-direct` environment, run this from the bootcamp
deployment directory:

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')

.\assets\scripts\Configure-Lab04GitHub.ps1 `
  -SubscriptionId $subscriptionId `
  -DeploymentName 'lab04-direct-deploy' `
  -RequiredReviewer '<github-user-login>' `
  -DeploymentBranch 'main'
```

The authenticated GitHub account needs `ADMIN` permission on the repository;
`WRITE` permission is not sufficient for the environments API. Confirm the
automatically selected target before running setup:

```powershell
gh repo view `
  --json nameWithOwner,viewerPermission `
  --jq '{repository: .nameWithOwner, permission: .viewerPermission}'
```

If needed, have a repository administrator run the setup or add
`-Repository 'owner/name'` for a repository you administer.

If PowerShell reports that `DeploymentName` is not a recognized parameter,
inspect the resolved script before retrying:

```powershell
$oidcScript = Get-Command .\assets\scripts\Configure-Lab04GitHub.ps1
$oidcScript.Source
$oidcScript.ParameterSets |
  Select-Object Name, @{ Name = 'Parameters'; Expression = { $_.Parameters.Name -join ', ' } }
```

The `Arm` row must include `DeploymentName`. If it does not, the command is
loading a stale script; update the checkout or remove the stale copy. This
binding error occurs before Azure validates the deployment name.

Do not use `-AzdEnvironment` for infrastructure created by
`Deploy-Lab04.ps1`. To locate the generated ARM deployment and verify its
outputs:

```powershell
az deployment sub list `
  --query "[?properties.provisioningState=='Succeeded'].name" `
  --output table

az deployment sub show `
  --name 'lab04-direct-deploy' `
  --query properties.outputs.LAB04_BOOTSTRAP_RESOURCE_GROUP.value `
  --output tsv
```

If an older checkout fails at `az role definition create` with
`Failed to parse string as JSON`, Windows PowerShell stripped quotes from the
inline JSON argument before Azure CLI parsed it. Update
`assets/scripts/Configure-Lab04GitHub.ps1` and rerun the same OIDC setup
command. The corrected script uses a temporary JSON file and cleans it up;
there is no need to redeploy Lab 04.

## Select deployment and resource locations

The Azure CLI `--location` value stores the subscription deployment record and
does not control resource locations. The direct deployment script exposes this
value as `DeploymentLocation`. By default, it uses the selected
`PrimaryLocation`, preserving the existing behavior.

The Bicep `primaryLocation`, `secondaryLocation`, and `applicationLocation`
parameters independently control resource locations and each defaults to
`centralus`. The deployment script mirrors those defaults, so no location
arguments are required for a default deployment.

Pass one or more location arguments to override the defaults. For example:

```powershell
.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -EnvironmentName 'lab04-direct' `
  -DeploymentLocation 'eastus2' `
  -PrimaryLocation 'centralus' `
  -SecondaryLocation 'eastus2' `
  -ApplicationLocation 'centralus' `
  -Action WhatIf
```

For a raw Azure CLI deployment, set the deployment record with `--location`
and pass the three resource locations through `--parameters`, as shown in the
earlier `az deployment sub what-if` example. A raw
`az deployment sub create` provisions only the infrastructure because ARM
cannot package the repository-local `data\eshop.bacpac`. Use
`Deploy-Lab04.ps1 -Action Deploy` when the `eshop_ai` database must be
initialized.

Confirm Hyperscale and DMS, zone-redundant Container Apps, and optional VM
availability before deploying to different regions. Locations cannot be changed
in place for existing regional resources. Use a new environment name or remove
the old deployment first.

## Hyperscale-only target

Use a fresh environment. The only supported database mode is `azureSql`;
SqlPackage creates/populates `eshop_ai` on Hyperscale HS_Gen5_2 with zero HA
replicas after Bicep creates the logical server. Target retail `eshop` is not
created or validated by this deployment; the migration labs create/populate it.
Existing retail databases and SQL MI/data are not migrated, reconfigured or
removed. The AI database incurs charges and cannot reverse-migrate to another
service tier when created directly as Hyperscale. Retail database costs begin
when the labs create it.

## Use a different Entra administrator

By default, the script uses the signed-in Entra user. For a different Entra
user, pass only the user's principal name:

```powershell
.\infra\Deploy-Lab04.ps1 `
  -SubscriptionId $subscriptionId `
  -SqlEntraAdminLogin '<user-principal-name>' `
  -Action WhatIf
```

The script resolves the user principal name to the object ID required by Azure
SQL and passes both values to Bicep internally. If the user cannot be resolved,
the deployment stops rather than selecting a different administrator.

## Reruns and diagnostics

### Key Vault exists in deleted state

Soft delete reserves the vault name even when purge protection is disabled.
Both vault templates omit `enablePurgeProtection` to leave it disabled by
default, but keep soft delete enabled. An explicit `false` is rejected by the
Key Vault API with `The property "enablePurgeProtection" cannot be set to
false`; omitting the property avoids sending that invalid request. This does
not disable protection on an existing protected vault or purge a deleted one.

Run the normal deployment wrapper or `azd up` again. The naming resolver
preserves an existing active vault; otherwise it uses a random 12-character
hex suffix, checks name availability, and saves the result under the relevant
project's `.azure\keyvault-names` directory. A saved name that is now
unavailable is rotated automatically, without recovering or purging the old
vault. Source and bootstrap vaults have independent naming state. The AZD
bootstrap output/input is `LAB04_KEY_VAULT_NAME`; the wrappers resolve it
before ARM provisioning.

For both `azd up` and `azd provision`, AZD automatically generates an initial
`keyVaultName` parameter value if none is configured, so fresh environments
do not prompt for it before preprovision runs. The preprovision hook still
selects the final availability-checked name, reusing an owned active vault or
the saved naming state, and writes `LAB04_KEY_VAULT_NAME`. That environment
mapping takes precedence over the initially generated parameter value.

Do not delete an active vault to force a new suffix. Existing vaults with purge
protection already enabled cannot have it disabled: the scripts fail explicitly
and preserve that vault. Organizational policy can also require the setting;
involve the administrator rather than disabling a policy or purging resources.
When using Bicep directly, provide and retain the resolved `keyVaultName`;
the script-based availability check and saved naming state are not automatic
for raw ARM commands.

### Retain deployment-machine-only public SQL access

Set `LAB04_SQL_PUBLIC_ACCESS_ENABLED=true` before `azd up`, or supply
`-SqlPublicAccessEnabled` to `Deploy-Lab04.ps1`. AZD and the wrapper default to
true; explicitly set the AZD value to `false` or use
`-SqlPublicAccessEnabled:$false` to disable it. Also disable the default
SQL-server provisioning exclusion with
`LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION=false` or
`-SqlUseTemporaryPolicyExemption:$false`, respectively. Raw Bicep retains its private-only
fallback unless public access is explicitly passed.
The wrapper detects the current deployment machine public IPv4 through
`api.ipify.org`, validates it, and passes `sqlPublicAccessEnabled` and
`sqlDeploymentIpAddress` through the parent and regional Bicep templates.
Bicep keeps the endpoint Enabled and updates one stable
`AllowDeploymentMachine` rule with identical start/end IP addresses.

HTTPS discovery may differ from the address SQL actually sees, for example
with a VPN or protocol-specific outbound proxy. If SQL names a different
`Client with IP address '...'`, set
`LAB04_SQL_PUBLIC_IP_ADDRESS='<SQL-reported-IPv4>'` and rerun `azd up`.
Direct deployment and one-off import accept `-SqlPublicIpAddress`.
This overrides discovery while retaining one managed `/32`, authenticated
SQL/TLS checks and strict rule validation. The internally resolved
`LAB04_SQL_DEPLOYMENT_IP_ADDRESS` is not the override setting. An unset or blank
override returns to automatic discovery. A mismatched SQL-observed IP fails
immediately instead of waiting for firewall propagation; no extra IPs are
automatically allowed. Rotating SQL egress requires approved stable networking
or private connectivity, not a wider firewall rule.

This mode requires Go `sqlcmd` with `ActiveDirectoryAzCli` support. It performs
an authenticated, encrypted read-only `master` query before import, with bounded
retries for firewall propagation only. A matching existing import marker does
not skip access verification. Import failures do not remove intentional
persistent access, and an IP change requires provisioning again rather than
an import-only retry.

Private-network import, temporary policy exception and participant access must
all be false in this mode. Unexpected IP or virtual-network service-endpoint
rules fail preflight; none are silently deleted. Private endpoint connectivity
is preserved. No policy tag is applied by public mode alone. A policy can still rewrite an Enabled
request to Disabled; check effective state rather than relying on a successful
server update or TCP connection.

Turning the mode off and provisioning reapplies Disabled, but incremental ARM
can retain the conditional rule behind the disabled endpoint. No rule deletion
is implied. Partial ARM failures and forced interruption require review.
See the [public access procedure](../README.md#persistent-deployment-machine-public-sql-access)
for complete opt-in and disable commands.

### Temporary policy exclusion during provisioning

For an administrator-approved SQL-server-only exclusion, combine
`LAB04_SQL_USE_TEMPORARY_POLICY_EXEMPTION=true` with
`LAB04_SQL_PUBLIC_ACCESS_ENABLED=true`. Direct deployment uses
`-SqlUseTemporaryPolicyExemption -SqlPublicAccessEnabled`.
Both settings now default to true in the shared lab defaults. These defaults
require administrator approval before deployment; they do not grant approval.
Explicit AZD values and directly bound switch values remain authoritative,
including `false`. The integrated source-VM exclusion also defaults to true
and requires separate source resource-group approval; the import-only
exclusion remains false. No existing environment value is changed by updating
the defaults file.
This is different from `UseTemporaryPolicyExemptionForDatabaseImport`, which
acts too late to fix a firewall resource failing during ARM provisioning.

The server ARM request includes `SecurityControl=Ignore` before firewall
creation. A local `.azure/<environment>/sql-policy-tag.json` records its original
tag value. Post-provisioning restores that value or removes the newly added tag,
then verifies public access and the exact managed `/32`. It fails explicitly if
policy disables access again and does not reapply the tag. Resource-group tags
and policy assignments are unchanged.
Cleanup's endpoint/rule verification is not a successful SQL login check;
the original target/import failure is still reported.

AZD does not run post-provisioning after an ARM failure. After ARM failure or
forced interruption, run
`assets\scripts\Restore-Lab04SqlPolicyTag.ps1 -AzdEnvironment '<environment>'`.
For an interrupted direct deployment, pass `-SubscriptionId` and
`-EnvironmentName` instead. Recovery uses the original saved state and refuses
to overwrite concurrent tag changes. Do not delete the cleanup record to
bypass that check. See the [full procedure and authorization caveats](../README.md#temporary-provisioning-exception).

### Missing SQL policy cleanup state after a hook-only retry

Older cleanup code deleted `sql-policy-tag.json` after restoring the original
tag, but the saved exception opt-in still made a subsequent
`azd hooks run postprovision` try restoration again. No environment reset,
new Ignore tag, or reconstructed original value is required.

Updated cleanup moves confirmed tag-restoration state to
`.azure/<environment>/sql-policy-tag.restored.json`. Repeated cleanup verifies
that receipt without rewriting the tag and still checks Enabled plus the
exact managed `/32`. A receipt is retained even if policy subsequently disables
public access, so retrying reports the real verification failure rather than
a missing-state error. New provisioning creates fresh pending state, which
takes precedence over a previous receipt.

For older runs with neither file, the updated post-provision hook explicitly
allows **read-only verification only**. It checks that no Ignore tag is active
and verifies the current endpoint and firewall against
`LAB04_SQL_DEPLOYMENT_IP_ADDRESS`. It warns that the original tag cannot be
confirmed, does not change tags/networking, and does not fabricate a snapshot
or receipt. An active `SecurityControl=Ignore` without an original snapshot
still fails for administrator review.

After updating the scripts, retry `azd hooks run postprovision` for target-only
deployments. With source enabled, run `azd hooks run preprovision` first to
collect a fresh credential handoff. To run only
this cleanup verification without source setup or target configuration:

```powershell
.\assets\scripts\Restore-Lab04SqlPolicyTag.ps1 `
  -AzdEnvironment '<environment>' `
  -VerifyPublicAccess `
  -VerifyOnlyIfStateMissing
```

Without that explicit switch, manual recovery still refuses a missing
snapshot/receipt. Never delete existing state files to bypass a tag mismatch.

### Successful target setup reported as a worker failure

If the log contains `Hyperscale eshop_ai import verified` and `Target Front
Door/database setup completed`, but the combined error only contains
`NotSpecified ... RemoteException` and `/ Running ..` spinner lines, an older
hook has mistaken successful native stderr for a target failure. PowerShell
jobs serialize native stderr as error records even when the process exits 0.
The updated hook replays those records as diagnostics while still rejecting
failed jobs, nonzero native exits and genuine PowerShell errors.

Do not delete or reimport the verified database, reset AZD, or widen SQL access.
After updating the hook, retry just post-provisioning from the project directory:

```powershell
azd hooks run postprovision
```

This skips parent ARM provisioning but still reruns source setup when enabled.
With source enabled, first run `azd hooks run preprovision` to collect fresh
passwords: the handoff is single-use, so postprovision alone cannot prompt again.
To avoid repeating successful source setup, run the foreground
`assets\scripts\Invoke-Lab04PostDeployment.ps1 -AzdEnvironment '<environment>'`
instead. It verifies/configures the target and performs any opted-in participant
access without a background worker; a database with a matching successful import
marker is preserved. If target setup is already confirmed and only participant
access remains, add `-Stage ParticipantAccess`. The foreground alternatives do
not rerun or certify the complete AZD hook.

### Database import and policy diagnostics

Target setup and source VM deployment are independent branches. The final
combined exception is a summary, not proof that they share a cause. Source
CLI wrappers report the operation, native exit code, and Azure CLI error text,
including compilation, deployment submission, wait, and result-read failures.
They retain this detail under PowerShell 7 native-command error promotion.
Use that error to identify the source failure; do not broaden access or enable
a policy exception based only on `az.cmd` exit code 1. If only that generic
message was captured by an older script, the source cause remains unknown.
After reviewing and correcting the reported cause, rerun `azd up` in the same
environment to retry the combined workflow; this is a live deployment and
prompts again for source credentials.

For `OperationNotAllowed` with target
`osDisk.managedDisk.storageAccountType` and message `Managed disk storage
account type change through Virtual Machine ... is not allowed`, the existing
disk SKU differs from the template's creation default. The source deployment
now reads and passes through each existing OS/LUN-0 data disk's actual SKU,
including `Standard_LRS`, instead of requesting conversion to
`StandardSSD_LRS`. Fresh creation retains the SSD default. Disk metadata
lookup failures stop deployment; no disk is converted, detached, or deleted
by this recovery. Do not change the live disk SKU just to match the template.

Source bootstrap failures naming Storage or Key Vault public access `Disabled`
are independent of the SQL exception. The integrated source exception defaults
to true but preserves an explicitly saved false value. To enable it in an
approved existing environment:
`azd env set LAB04_SOURCE_VM_USE_TEMPORARY_POLICY_EXEMPTION true`, then `azd up`.
Use it only with explicit organizational approval: it temporarily tags the
**source resource group**, not just SQL, and source cleanup restores the tag
and disables Storage/Key Vault public access. Otherwise use an approved private
topology. See the [source policy-exclusion procedure](./single-vm/README.md#approved-temporary-policy-exclusion).

Deployments are deterministic for the subscription, environment name, and
prefix, so a failed deployment can normally be corrected and rerun with the
same values.

An existing `eshop_ai` database is preserved unless explicit recovery is requested.
The deployment checks its current Hyperscale objective and zero HA replicas,
and requires a success tag matching the BACPAC SHA-256 before skipping import.
With the default temporary-access import, empty, partial, unmarked or
differently configured databases fail before public-IP discovery or SQL
network changes. Persistent mode performs read-only access checks even on
existing databases. Inspect the database before
rerunning; normal deployment never drops or repairs it. Import failures report SqlPackage and
temporary-access cleanup errors explicitly.

If import fails with `DenyPublicEndpointEnabled`, check whether Azure Policy
keeps `publicNetworkAccess` Disabled. A successful update is not sufficient:
the importer now verifies Enabled before creating a temporary rule. It does
not bypass organizational policy. Persistent participant access also verifies
Enabled before rule creation and restores an originally disabled endpoint if
setup fails.

For policy-protected deployments, run from a machine with private-endpoint
routing and private SQL DNS resolution. Set
`LAB04_DATABASE_IMPORT_USE_PRIVATE_NETWORK=true` for AZD, or pass
`-UsePrivateNetworkForDatabaseImport` to the direct deployment wrapper.
For an import-only retry:

```powershell
.\assets\scripts\Import-Lab04Database.ps1 `
  -DeploymentName 'lab04-direct-deploy' `
  -UsePrivateNetwork
```

The switch also works with `-AzdEnvironment`. Private mode does not discover a
public IP or change public-network/firewall settings; it still imports and
verifies the data. Keep `LAB04_ENABLE_SQL_PARTICIPANT_ACCESS=false` when policy
prohibits public access. These settings do not establish private connectivity
on their own; use an approved VPN/private runner or involve the administrator.

If an authorized administrator approves the `SecurityControl=Ignore` resource
group exclusion, a separate import-only option is available:

```powershell
.\assets\scripts\Import-Lab04Database.ps1 `
  -DeploymentName 'lab04-direct-deploy' `
  -UseTemporaryPolicyExemption
```

The wrapper switch is `-UseTemporaryPolicyExemptionForDatabaseImport`; AZD uses
`LAB04_DATABASE_IMPORT_USE_TEMPORARY_POLICY_EXEMPTION=true`. This must not be
combined with private import or persistent participant access. The tag affects
the database resource group, potentially excluding resources from multiple
controls, so explicit organizational approval is required.

The importer refuses non-deployer IP firewall rules before opening the
initially disabled endpoint, applies the tag only for import, and keeps the
temporary rule restricted to the detected deployment IPv4 `/32`. Cleanup
removes that rule, verifies public access is Disabled, and restores the prior
tag without overwriting unrelated tags or concurrent tag changes. Normal
success/failure paths run cleanup; forced termination may require administrator
review. Cleanup failure is an error, not import success. See the parent guide's
[temporary exception procedure](../README.md#approved-temporary-policy-exception-for-import).

After confirming that `eshop_ai` was created by a failed import and contains no
data that must be retained, retry only the import with the explicit recovery
switch. The switch deletes exactly that database, waits for deletion, and then
imports the BACPAC again:

```powershell
.\assets\scripts\Import-Lab04Database.ps1 `
  -DeploymentName 'lab04-direct-deploy' `
  -ReplaceExistingDatabase
```

For a different import target, pass `-DatabaseName`; it defaults to `eshop_ai`
when omitted:

```powershell
.\assets\scripts\Import-Lab04Database.ps1 `
  -DeploymentName 'lab04-direct-deploy' `
  -DatabaseName 'eshop_test'
```

The same option works with `-AzdEnvironment` instead of `-DeploymentName`.
Names must be 1-128 characters using letters, digits, underscores, dots, and
hyphens, starting with a letter, digit, or underscore. Existing targets are
preserved unless `-ReplaceExistingDatabase` is supplied; that switch deletes
the selected target, not necessarily `eshop_ai`. This option changes only the
import target, not the deployment outputs or the retail app's configured
database.

### SqlPackage native-loading failure

`The type initializer for 'Microsoft.Data.SqlClient.TdsParser' threw an
exception` can indicate a local native-library loading failure rather than a
SQL firewall or login error. On Windows, the nested dotnet-tool layout under
this repository can cause Win32 error 206 (filename or extension too long).
SqlPackage `/Version` can still succeed because it does not initialize the
SQL connection stack.

The importer now installs the same pinned `170.5.96` package under
`%LOCALAPPDATA%\ModernizeBootcamp\SqlPackage\170.5.96\<process-architecture>`.
It does not select or delete the previous Windows project-local cache. Before
import, it checks the full native-library paths (requiring fewer than 240
characters to leave Windows loader headroom) and tests native SNI loading in
a separate process. A failure reports the missing library, unsafe path, or
Windows loader error. If the per-user path is still too long, use an approved
shorter local user-profile location; do not copy individual native DLLs or
disable encryption/certificate validation. Other loader errors require
diagnosing the named dependency, not automatically installing system software.

After updating the scripts, inspect `eshop_ai` before retrying. An absent
database can be imported normally. An existing partial or unmarked database
is preserved and needs the explicit recovery review described above; fixing
the tool cache never authorizes deleting a database.

To retry target setup only from the deployment project directory:

```powershell
.\assets\scripts\Invoke-Lab04PostDeployment.ps1 `
  -AzdEnvironment '<existing-environment>' `
  -Stage Target
```

This performs live target verification/import/app configuration without
reprovisioning Bicep or starting the source VM/password flow. It does not opt
into database replacement. Native readiness and cleanup's public-access/rule
verification do not establish SQL login or successful import. Check the
import/data-verification result separately, and diagnose the source VM branch
independently.

For current recovery commands and incompatible Lab 05/08 steps, see the
[parent guide](../README.md#compatibility-and-cost-warning).
