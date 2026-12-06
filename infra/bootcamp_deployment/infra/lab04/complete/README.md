# Complete Lab 04 Bicep

The known-good implementation is composed by the subscription-scoped
`infra/main.bicep` entry point used by Azure Developer CLI. The files in this
directory remain resource-group scoped and can still be built independently.

## Entry points

### `bootstrap.bicep`

Creates the RBAC-enabled Key Vault, optional VM credential secrets, separate
code build and deployment identities, and a dedicated retail runtime identity.
It grants the selected Microsoft Entra administrator Key Vault Secrets Officer
and the runtime identity Key Vault Secrets User.

### `primary.bicep`

Creates the primary database VNet, ACR, DMS, and workload role assignments.
Its `deployVirtualMachines` parameter optionally creates private Windows/Ubuntu
VMs and Bastion. The SQL logical server is Entra-only with private endpoint/DNS.
Bicep does not create application databases. Post-provision SqlPackage
creates/populates `eshop_ai` on provisioned Hyperscale HS_Gen5_2 with zero
additional HA replicas and verifies its final replica count. Target retail
`eshop` is created/populated by the migration labs, not by deployment automation.

### `secondary.bicep`

Creates secondary/application VNets, peerings and SQL private DNS links,
Log Analytics, the Container Apps environment and placeholder app. The runtime
connection targets retail `eshop`; migration must create/populate it and contained
user grants are still required. SQL MI modules, delegated subnet/NSG/routes and instance-only
entry points are no longer included.

### `global.bicep`

Creates Front Door Premium, its endpoint and route, and one Private Link origin
targeting the Container Apps environment.

## Design caveats

- Fresh Hyperscale environments only; no existing data migration or free offer.
- The AI database is paid; retail costs begin when the labs create it.
  See the parent deployment guide for lab incompatibilities.
- The optional GitHub setup creates separate infrastructure preview and
  deployment identities. Preview receives Reader on the four lab resource
  groups. Only deployment receives the custom subscription deployment role,
  Contributor, RBAC Administrator, and Key Vault Secrets User.
- The code-build identity receives only ACR push. The code-deployment identity
  receives only Container App contributor and Front Door reader permissions at
  resource scope.
- The retail runtime identity receives ACR pull before Container App creation
  and is used for registry authentication, avoiding the creation-time cycle of
  a system-assigned image-pull identity.
- The user-assigned retail runtime identity resolves Key Vault-backed ACA
  secrets. Lab 05 grants its contained `eshop` database user only
  `db_datareader` and `db_datawriter` after migration.
- Deployment environments require a reviewer and exact branch policy. GitHub
  setup verifies both controls and stops when they cannot be enforced.
- The workflow approves only the expected Front Door Private Link request and
  fails closed when unknown or duplicate pending requests are present.
- ACR stays publicly reachable for GitHub-hosted runners, with its administrator
  account disabled. Private ACR would require Premium, Private Link/DNS, and a
  VNet-connected build runner or ACR Tasks.
- The Container Apps environment is internal, zone redundant, and reached by
  Front Door through Private Link.
