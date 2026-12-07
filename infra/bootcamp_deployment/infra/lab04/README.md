# Lab 04 infrastructure

This is the Skillable Hyperscale foundation. From the bootcamp deployment
directory, `azd up` deploys `complete/` and the integrated source VM.

## Provision with AZD

```powershell
Set-Location (Join-Path (git rev-parse --show-toplevel) 'infra\bootcamp_deployment')
azd auth login
azd env new lab04
azd up
```

For Azure CLI validation, what-if, and deployment without AZD, use
[`infra/Deploy-Lab04.ps1`](../Deploy-Lab04.ps1) and follow the
[direct Bicep deployment guide](../DEPLOYMENT.md). A successful direct
deployment approves only the exact expected Front Door Private Link request,
fails closed for unknown or duplicate pending requests, and verifies the public
endpoint. Validation and what-if remain read-only.

The only database target is Azure SQL Database Hyperscale, represented by
`LAB04_DATABASE_MODE=azureSql`. Use a fresh environment; old database targets
are not converted or deleted.

Bicep creates an Entra-only logical server and private endpoint/DNS.
The post-provision importer creates and populates `eshop_ai` on provisioned
HS_Gen5_2 with zero additional HA replicas. This database is paid and is not
eligible for reverse tier migration. Target retail `eshop` is created/populated
later by the migration labs; deployment does not create, validate or modify it.
See [compatibility warnings](../../README.md#compatibility-and-cost-warning)
for Lab 05/08 steps that no longer apply.

## Deployment composition

`infra/main.bicep` is subscription scoped. It creates the bootstrap, primary,
secondary, and global resource groups, then invokes the resource-group-scoped
Lab 04 modules in dependency order:

1. Bootstrap Key Vault plus separate build, deployment, and retail runtime
   managed identities.
2. Primary network, ACR, DMS, optional VMs and Bastion, and Azure SQL Hyperscale.
3. Secondary database network, application network, Container Apps, monitoring,
   and private SQL DNS links.
4. Front Door Premium with a Private Link origin.

AZD captures the selected database endpoint, resource-group names, ACR and
Container App names, identity IDs, and Front Door endpoint as environment
values. Inspect them with `azd env get-values`.

An existing `eshop_ai` database is preserved on rerun. It must have a matching
BACPAC success marker and the expected Hyperscale service configuration to
skip import; partial or unmarked databases stop with recovery guidance.
When import is required, the hook installs pinned Microsoft.SqlPackage
`170.5.96` into the ignored project-local `.azure\tools` cache by using the
.NET SDK and an explicit nuget.org source. It does not change global tools or
persistent NuGet configuration.

## Multi-subscription naming

`infra/main.bicep` computes a stable eight-character suffix from the
subscription resource ID, environment name, and prefix. This makes names
different across subscriptions and environments while preserving the same
names on a rerun.

Key Vault, ACR, Azure SQL logical server, and Front Door
endpoint names all include this shared suffix. The Key Vault prefix is
truncated so the longest allowed input still stays within its 24-character
limit. `LAB04_SUFFIX` exposes the generated value for cleanup and automation.
Supported deployment scripts require a 3-18 character lowercase alphanumeric
prefix with optional single internal hyphens; leading, trailing, and repeated
hyphens are rejected.

## Defaults and address space

| Boundary | Default region | Address space |
| --- | --- | --- |
| Primary database | Central US (`centralus`) | `10.0.0.0/20` |
| Secondary database | Central US (`centralus`) | `10.1.0.0/20` |
| Application | Central US (`centralus`, parameterized) | `10.20.0.0/20` |

The application environment is internal and zone redundant. Front Door Premium
reaches it through Private Link. Database and application VNets are
bidirectionally peered. When enabled, the primary VMs have no public IP
addresses and are reached through Azure Bastion.

ACR intentionally retains public network access on the Basic SKU so
GitHub-hosted runners can push images. Its administrator account is disabled.
The code-build identity receives only `AcrPush`; the code-deployment identity
receives only Container App update and Front Door read permissions; the
Container App's system identity receives only `AcrPull`. The dedicated
user-assigned runtime identity receives Key Vault secret-read access and is
requires a contained database user and grants after retail schema/data setup.

This is a training deployment, not a production security baseline. See
[Security posture and lab exceptions](../../README.md#security-posture-and-lab-exceptions)
for the public-endpoint inventory, accepted lab trade-offs, production
recommendations, and Azure Landing Zone guidance.

Participants do not run Bicep. Public access is off by default. Instructors
can opt into one operator `/32` firewall rule with
`LAB04_ENABLE_SQL_PARTICIPANT_ACCESS=true`; discovery requires consent unless
`LAB04_SQL_PARTICIPANT_IP_ADDRESS` is supplied. The access helper uses exact
logical-server outputs and TCP 1433. Public endpoint changes require SQL
server management permissions, not Network Contributor on an instance NSG.
See the [access guide](../../README.md#participant-azure-sql-access).

GitHub OIDC is not required for provisioning. Configure the repository later in
[Lab 06](../../../../labs/day-2/06-deploy-code-with-github-actions/README.md).

## Validation and cleanup

The validation command is optional and checks Bicep compilation; it does not
replace the deployment's automatic checks or verify deployed resource health.

Build all Bicep files:

```powershell
Get-ChildItem infra -Recurse -Filter *.bicep |
  ForEach-Object { az bicep build --file $_.FullName --stdout | Out-Null }
```

Remove the active environment only after completing dependent labs:

```powershell
azd down --purge
```

When optional compute is enabled, AZD environment files can contain generated
VM credentials. They are local state and must never be committed or printed.
