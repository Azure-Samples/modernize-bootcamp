# ![Modernization bootcamp](../assets/icons/bootcamp.svg) Modernize with Confidence Bootcamp

This lab is the hands-on learning environment for **Modernize with Confidence**, a bootcamp for CSAs who want to understand agentic modernization and guide customers through early modernization conversations.

## Self-paced starting point

For the self-paced bootcamp, **deploy your own lab infrastructure before starting the challenges**. An instructor-provisioned Azure environment is not supplied.

1. Install the [prerequisite tools](#-prerequisites) and confirm your Azure subscription permissions.
2. Clone this repository and [deploy the source and Azure target environments](#deploy-your-lab-infrastructure).
3. Verify the deployment and save your own connection details.
4. Begin Challenge 01, then follow each challenge's additional prerequisites.

![Agentic modernization journey](../assets/agentic-modernization-journey.svg)

The bootcamp goes beyond moving existing servers to the cloud. Attendees learn how AI-assisted tools, architectural judgment, and Azure services can work together to assess an application estate, identify practical modernization opportunities, and shape a phased path from legacy infrastructure toward secure, resilient, and manageable cloud platforms.

The repository deliberately contains legacy .NET Framework applications and a SQL Server data tier. This legacy architecture is the starting point for a realistic modernization opportunity.

## ![The application](../assets/icons/repository.svg) The Application

The app we will be working with is **Caldova Retail**, an ASP.NET MVC 5 storefront on .NET Framework 4.8, backed by Entity Framework 6 and a SQL Server database. Its dated project structure, dependencies, authentication, and hosting assumptions are what the labs assess and modernize.

## ![Audience](../assets/icons/audience.svg) Who This Is For

The bootcamp is designed primarily for infrastructure and cloud architects who participate in application and data modernization discussions. It is especially relevant to architects who need to connect infrastructure concerns with application architecture, security, operations, data platforms, and software delivery practices.

Deep application development experience is not the goal. Attendees will instead build enough understanding of the complete modernization lifecycle to ask better discovery questions, recognize constraints and opportunities, involve the right specialists, and help customers move from an initial conversation to an actionable modernization direction.

## ![Learning outcomes](../assets/icons/learning.svg) What Attendees Will Learn

By working through the bootcamp, attendees will learn how to:

- Use an agentic modernization approach to accelerate discovery, assessment, planning, and implementation while keeping architectural decisions and validation under human control.
- Assess legacy applications, virtual machines, databases, dependencies, and operational constraints before recommending a migration strategy.
- Frame customer conversations around business outcomes, technical risk, readiness, and the tradeoffs between rehost, replatform, refactor, rearchitect, rebuild, and retire.
- Use GitHub Copilot and modernization tooling to examine existing code, surface technical debt, identify upgrade paths, and assist with targeted changes.
- Evaluate Azure compute and application hosting options, including Azure Virtual Machines, Azure App Service, Azure Container Apps, and Azure Kubernetes Service.
- Plan the evolution of SQL Server workloads toward managed Azure data services such as Azure SQL Managed Instance and Azure SQL Database.
- Apply identity, secrets management, governance, and security capabilities using Microsoft Entra ID, Azure Key Vault, Azure Policy, and Microsoft Defender for Cloud.
- Introduce DevSecOps practices with GitHub, GitHub Actions, GitHub Copilot, and Azure DevOps.
- Include resiliency, business continuity, cost management, and FinOps considerations in a modernization roadmap.
- Turn lessons from a pilot workload into repeatable patterns that can be applied across a larger application portfolio.

## ![Learning approach](../assets/icons/approach.svg) Learning Approach

The labs follow the progression of a real modernization engagement:

1. Understand the current environment and establish a reliable baseline.
2. Assess application, data, infrastructure, security, and operational readiness.
3. Select an appropriate modernization strategy for each workload component.
4. Use agentic tools to support analysis and implementation without replacing engineering review.
5. Validate functionality, security, observability, resiliency, and operational readiness.
6. Capture decisions and reusable patterns for the next modernization wave.

The emphasis is not on finding a single "correct" Azure service. It is on developing a defensible decision process that balances business continuity, modernization value, delivery risk, and the customer's capacity for change.

## ✅ Prerequisites

Set these up once before you start. Each lab's **Setup** section still covers the steps you do during that lab, such as forking and cloning a repository.

Use a **Windows 10 or 11** computer. The commands below use [winget](https://learn.microsoft.com/windows/package-manager/winget/), which is included with current versions of Windows. Run them in PowerShell, then close and reopen PowerShell so new tools are on your `PATH`.

| Requirement | Needed for | How to install |
| --- | --- | --- |
| **Personal GitHub account** | All labs | [Sign up at github.com](https://github.com/signup). |
| **GitHub Copilot license** | All labs | [Choose a Copilot plan](https://github.com/features/copilot) on the account above. |
| **Azure subscription and permissions** | Infrastructure prerequisite and Labs 04-08 | Use a subscription where you can create subscription deployments, resource groups, role assignments, and a custom role. Confirm Microsoft Graph access, regional quota, and organizational policy approvals using the [deployment prerequisites](../infra/bootcamp_deployment/README.md#prerequisites). Some labs also require SQL and data-plane permissions described in their instructions. |
| **Azure CLI** (`az`) | Infrastructure prerequisite and Azure labs | `winget install Microsoft.AzureCLI`, then run `az login`. |
| **Azure Developer CLI** (`azd`) **1.37.3+** | Infrastructure prerequisite | `winget install Microsoft.Azd`; confirm the version with `azd version`, then run `azd auth login`. |
| **Go sqlcmd** with `ActiveDirectoryAzCli` support | Default deployment-machine SQL access verification | Install the Go version of [sqlcmd](https://github.com/microsoft/go-sqlcmd). The older ODBC-based utility is not a substitute for this deployment check. |
| **SQL Server Management Studio** (SSMS) | Data challenges and source SQL verification | Install [SSMS](https://learn.microsoft.com/ssms/install/install) on your own Windows computer; do not assume a preconfigured lab desktop is supplied. |
| **Visual Studio Code** | All labs | `winget install Microsoft.VisualStudioCode` |
| **GitHub Copilot modernization** extension | All labs | `code --install-extension vscjava.migrate-java-to-azure`, or open the **Extensions** tab in VS Code and search for it. |
| **GitHub Copilot upgrade** extension | Lab 02 | `code --install-extension ms-dotnettools.upgrade-agent`, or open the **Extensions** tab in VS Code and search for it. |
| **Git CLI** | All labs | `winget install Git.Git` |
| **PowerShell 7.2+** (`pwsh`) | Infrastructure prerequisite and labs | `winget install Microsoft.PowerShell`. Run deployment commands in PowerShell 7, not the built-in Windows PowerShell 5.1. |
| **.NET 10 SDK** | Labs 02 and later | `winget install Microsoft.DotNet.SDK.10` |
| **.NET Framework 4.8** | Lab 02 (legacy app) | The runtime is included with Windows 10 (version 1903 or later) and Windows 11. The targeting pack is added by the Build Tools command in the next row. |
| **MSBuild** (Visual Studio Build Tools) | Lab 02 (legacy app) | `winget install Microsoft.VisualStudio.2022.BuildTools --override "--wait --passive --add Microsoft.VisualStudio.Workload.WebBuildTools --add Microsoft.Net.Component.4.8.TargetingPack"` |
| **NuGet CLI** (`nuget.exe`) | Lab 02 (legacy app) | `winget install Microsoft.NuGet` |
| **IIS Express** | Lab 02 (legacy app) | Download and run the 64-bit installer from [IIS 10.0 Express](https://www.microsoft.com/download/details.aspx?id=48264). |
| **GitHub CLI** (`gh`) | Lab 07 | `winget install GitHub.cli`, then run `gh auth login`. |
| **Modernization CLI** (`modernize`) | Lab 07 | `winget install GitHub.Copilot.modernization.agent`, then run `modernize --help` in a new terminal to confirm. |

## Deploy your lab infrastructure

This is a setup prerequisite, not Challenge 04. Challenge 04 examines the Azure foundation; this step creates the environment you will use throughout the self-paced bootcamp.

### 1. Clone the bootcamp repository

If you do not already have a local clone, run:

```powershell
git clone https://github.com/Azure-Samples/modernize-bootcamp.git
Set-Location modernize-bootcamp
```

Keep this checkout separate from the application repositories you fork during the challenges.

### 2. Review costs, permissions, and compatibility

> [!WARNING]
> The source VM, Azure Front Door Premium, Container Apps, and Azure SQL Database resources incur Azure charges. Review the [compatibility and cost warning](../infra/bootcamp_deployment/README.md#compatibility-and-cost-warning) before provisioning. Use a fresh environment and plan to [remove it when finished](../infra/bootcamp_deployment/README.md#cleanup).

> [!IMPORTANT]
> The deployment defaults include temporary policy exclusions that require explicit organizational administrator approval. Defaults do not grant approval. Review the [SQL provisioning exception](../infra/bootcamp_deployment/README.md#temporary-provisioning-exception) and [source-environment policy requirements](../infra/bootcamp_deployment/infra/single-vm/README.md#approved-temporary-policy-exclusion). Without approval, disable the corresponding exclusions as documented and use an approved deployment/network path; do not bypass policy.

Check service availability, VM capacity, and quota for your subscription. The target defaults to `centralus`; the source VM separately defaults to `westus2`. Review the deployment guide's region and network guidance before your first run.

### 3. Deploy both the source and the Azure target

Follow the **[Deployment Quickstart](../infra/bootcamp_deployment/QUICKSTART.md)**.

Run it from **`infra\bootcamp_deployment`**, not the repository-root AZD project. The normal `azd up` path deploys:

- the source Windows VM with the legacy Caldova website and source `eshop` database
- the Azure target foundation, including Container Apps, Front Door, registry, and Azure SQL
- the target `eshop_ai` database used for AI exercises

Keep source deployment and the source website enabled for the complete bootcamp. Target retail `eshop` is created/populated during the data challenges, not by this setup. The modernized application release and GitHub/OIDC setup are also later challenge work.

The quickstart covers authentication, environment selection, secure password prompts, provisioning, and readiness. The [deployment reference](../infra/bootcamp_deployment/README.md) is optional reading for architecture and configuration; use [deployment details and troubleshooting](../infra/bootcamp_deployment/infra/DEPLOYMENT.md) if needed. The direct Bicep path alone does not run the complete source-environment lifecycle.

### 4. Verify readiness before Challenge 01

- Wait for `azd up` and **all automatic hooks** to finish successfully. A successful ARM deployment alone is not sufficient.
- Verify the source website and SQL connection using [Source environment: Connect and verify](../infra/bootcamp_deployment/infra/single-vm/README.md#connect-and-verify).
- Save the printed source SQL connection details and your SQL password securely. If you missed the output, follow [Save the source SQL Server connection details](../infra/bootcamp_deployment/README.md#4-save-the-source-sql-server-connection-details) to find the secret-free inventory and recover access.
- Confirm target Front Door/Private Link and database configuration checks passed. If needed, follow [One post-deployment flow](../infra/bootcamp_deployment/README.md#one-post-deployment-flow) to retry the target checks without unnecessarily reprovisioning.
- Keep your selected subscription and environment name available for later challenges. Never put passwords or tokens in screenshots or shared notes.

> [!IMPORTANT]
> Some challenge instructions still reference Skillable sign-in, instructor-provided credentials, preconfigured desktops, or database-target assumptions. This deployment does not supply Skillable accounts or access to restricted repositories. Use the connection inventory for your own environment and review the deployment guide's compatibility caveats before data exercises; do not run commands against a different database service just to match a screenshot. Those audience-specific lab steps still need a separate self-paced content review.