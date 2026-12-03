# 🧠 Lab 08: AI-Powered Database in Azure

Now that the database is migrated to Azure, let us use the power of AI for some easy applications out of the database. In this exercise, you will connect Azure AI to SQLDB and create an advertisement for one of the product using AI.

## Lab architecture

![Lab architecture showing SQLDB calling the Azure Foundry Responses API using managed identity, with a Foundry project and model deployment](./images/lab8-architecture.svg)

SQLDB reads product data, builds a JSON prompt, and calls the Foundry resource's model endpoint using `sys.sp_invoke_external_rest_endpoint` and a managed-identity database-scoped credential. The JSON response is parsed into advertisement text and returned to SSMS. The Foundry project organizes assets; it is not in the direct SQL request path.

> [!NOTE] This lab requires additional Azure resources to be deployed.   
> - Azure Foundry resource
> - Foundry project
> - Model deployment
>
> 

## Connect Azure SQL Database to Microsoft Foundry

This guide discovers an existing Azure SQL database and connects it to a model deployed in Microsoft Foundry (formerly Azure AI Foundry). The SQL database uses a system-assigned managed identity, so no API key is stored in SQL

All Azure control-plane commands use Azure CLI. Run them from PowerShell or Bash. The database configuration and model call are T-SQL because Azure CLI doesn't execute queries inside SQLDB.


## 1. Connect to your Azure SQL database 

> [Note] 
>

 You can browse for your Azure SQL database and using SSMS connect to it. You did it in the earlier, challenge 5.

![Picture](../../day-2/05-modernize-data/images/SSMS_Connect_Azure_SQLDB_PW.png)

Now lookup a particular product in the database **eshop**, say product_id 9

```sql
select * from dbo.Product where ID = 9 ;
```
You will come back to this at the end of this lab. Now we need to create some AI resources. Ypu can view the product image - it is a camping tent.

[![View the Product 9 AI advertisement](./images/AI_Data_Product_9.png)](./images/AI_Data_Product_9.png).

You can also view the product image at the on-premises <b>*application* </b> <a href="https://app01/Home/Product/9">Camping Tent - eShopLite</a>  that is still running on-premises in this lab. 


## 2. Discover the SQL Database and set the lab values

In this lab, we will use the same resource group that hosts SQL Database to host a Foundry resource.

Also we will use the same location and the same respurce group.

First launch powershell or from commandline bash and then log into azure.

```command
az login
```

Next, set to your proper subscription if not already set to your subscription Id.

```command
 az account set -s <subscription_id>
```

Once logged in it automatically sets your subscription. 

Next we will deploy AI resources in the same resourcegroup but you can specify a different one if you want.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
read -r -p "Enter resource group: " rg
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
$rg = Read-Host "Enter resource group"
```

</details>

</td>
</tr>
</table>


Find out the name of the SQL server in your resource group. This example below assumes you have only one SQL server in your resource group.

If you have more than one, change 0 to 1, 2 etc as needed.

>Note
>
> We also try to keep the AI foundry resource in the same region as your SQL Database if possible. 
>
> In some regions, it may not be possible.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
sqlservername=` az sql server list -g $rg -o json --query "[1].name" -o tsv`
location=`az sql server list -g $rg -o json --query "[0].location" -o tsv`
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
$sqlservername = az sql server list -g $rg -o json --query "[1].name" -o tsv
$location = az sql server list -g $rg -o json --query "[0].location" -o tsv
```

</details>

</td>
</tr>
</table>

Our first attempt is to deploy a Foundry resource in the same region as SQLDB.

But given that there are far more regions that support SQLDB than Foundry, we may want to choose a different region.


## Important corrections and assumptions

- All Foundry and OpenAI resources created by this guide use the same resource group as SQLDB.
- The SQL server managed identity needs the **Cognitive Services OpenAI User** role on the Foundry resource.
- The credential name must match the request URL's scheme and fully qualified domain name.
- This lab assumes that the Foundry public data endpoint is enabled and that SQLDB can reach `*.openai.azure.com` over outbound HTTPS port 443.


## 4. Register the Foundry resource provider and check model availability

Before we can create any resources, we need to register for it our current subscription

```command
az provider register --namespace Microsoft.CognitiveServices
```

* It may take a minute or so to get it registered. 

Wait until the provider state is `Registered`.*

Run the following command. Click the triangle next to Bash or PowerShell to expand either or both sections independently.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
while true; do
    if ! registrationState=$(az provider show \
        --namespace Microsoft.CognitiveServices \
        --query registrationState \
        --output tsv); then
        printf '%s\n' "Failed to retrieve the Microsoft.CognitiveServices provider registration state." >&2
        exit 1
    fi
    printf '%s Provider registration state: %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$registrationState"
    if [ "$registrationState" = "Registered" ]; then
        break
    fi
    sleep 30
done
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
do {
    $registrationState = az provider show `
        --namespace Microsoft.CognitiveServices `
        --query registrationState `
        --output tsv
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to retrieve the Microsoft.CognitiveServices provider registration state."
    }
    Write-Host "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') Provider registration state: $registrationState"
    if ($registrationState -ne "Registered") {
        Start-Sleep -Seconds 30
    }
} until ($registrationState -eq "Registered")
```

</details>

</td>
</tr>
</table>


#### Now that we can create an AI service in azure, we can deploy an AI service using a model

Not every model is available in every region. This block tries `gpt-5-mini`, `gpt-4o-mini`, `gpt-4.1-mini`, `gpt-4o`, and `gpt-4.1`, in that order, and stops at the first model with a supported pay-as-you-go SKU. 

As of this writing, there are `13 regions` where your SQLDB can be hosted, but no Foundry resource.

If your SQLDB location is one of the regions listed below, use `eastus2` as the Foundry location.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
foundrylocation=$(printf '%s' "$location" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
case "$foundrylocation" in
    chilecentral | mexicocentral | eastasia | \
    centralindia | australiasoutheast | australiacentral | \
    indonesiacentral | malaysiawest | newzealandnorth | \
    austriaeast | belgiumcentral | israelcentral | \
    qatarcentral)
        foundrylocation="eastus2" ;;
esac

printf '%s\n' "$foundrylocation"
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
$foundrylocation = $location.Trim().ToLowerInvariant()
if ($foundrylocation -in @(
    "chilecentral", "mexicocentral", "eastasia",
    "centralindia", "australiasoutheast", "australiacentral",
    "indonesiacentral", "malaysiawest", "newzealandnorth",
    "austriaeast", "belgiumcentral", "israelcentral",
    "qatarcentral"
)) {
    $foundrylocation = "eastus2"
}

$foundrylocation
```

</details>

</td>
</tr>
</table>

Now we have finalized the `foundry location`.

We need to figure out a few more things 

- Model
- SKU
- Model Format
- Model Version

***Note*** Regional availability does not guarantee that your subscription has sufficient deployment quota.

The Bash model-selection block requires `jq` in addition to Azure CLI. Use the same shell session for the remaining steps so the selected values remain available.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
if ! command -v jq >/dev/null 2>&1; then
    printf '%s\n' "Install jq before running this block." >&2
    exit 1
fi
foundrylocation=$(printf '%s' "$foundrylocation" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | tr '[:upper:]' '[:lower:]')
modelCandidates=("gpt-5-mini" "gpt-4o-mini" "gpt-4.1-mini" "gpt-4o" "gpt-4.1" "gpt-5.4-mini")
# Standard deployment options: https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability?pivots=standard
skuCandidates='["GlobalStandard", "DataZoneStandard", "Standard"]'
modelName=""
modelVersion=""
modelFormat=""
modelSkuName=""
modelCapacity=""
if ! modelJson=$(az cognitiveservices model list \
    --location "$foundrylocation" \
    --query "[?model.format=='OpenAI'].{Name:model.name, Version:model.version, Format:model.format, SKUs:model.skus}" \
    --output json \
    --only-show-errors); then
    printf "Failed to retrieve the model catalog for location '%s'.\n" "$foundrylocation" >&2
    exit 1
fi
for candidateName in "${modelCandidates[@]}"; do
    if ! candidateOptions=$(jq -r \
        --arg name "$candidateName" \
        --argjson skus "$skuCandidates" '
        sort_by(.Version) | reverse | .[] |
        select(.Name == $name) as $model |
        $skus[] as $skuName |
        ([$model.SKUs[]? | select(.name == $skuName)][0]) as $sku |
        select($sku != null) |
        $sku.capacity as $capacity |
        (if (($capacity.allowedValues // []) | length) > 0 then
            ([$capacity.allowedValues[] | select(. > 0)] | min)
         elif ($capacity.minimum // 0) > 0 then $capacity.minimum
         elif ($capacity.default // 0) > 0 then $capacity.default
         else null end) as $selectedCapacity |
        [$model.Version, $model.Format, $skuName,
         ($selectedCapacity // "null"), ($capacity.maximum // "null")] |
        @tsv
    ' <<< "$modelJson"); then
        printf '%s\n' "Failed to process the model catalog." >&2
        exit 1
    fi
    while IFS=$'\t' read -r candidateVersion candidateFormat candidateSku capacity maximum; do
        [ -n "$candidateVersion" ] || continue
        if [ "$capacity" = "null" ] || [ "$capacity" -le 0 ]; then
            printf "Skipping '%s' version '%s' SKU '%s': no positive allowed, minimum, or default capacity was advertised.\n" \
                "$candidateName" "$candidateVersion" "$candidateSku" >&2
            continue
        fi
        if [ "$maximum" != "null" ] && [ "$capacity" -gt "$maximum" ]; then
            printf "Skipping '%s' version '%s' SKU '%s': advertised capacity exceeds the maximum.\n" \
                "$candidateName" "$candidateVersion" "$candidateSku" >&2
            continue
        fi
        modelName="$candidateName"
        modelVersion="$candidateVersion"
        modelFormat="$candidateFormat"
        modelSkuName="$candidateSku"
        modelCapacity="$capacity"
        break
    done <<< "$candidateOptions"
    [ -z "$modelName" ] || break
    printf "No supported deployment found for '%s' in '%s'; trying the next model.\n" "$candidateName" "$foundrylocation"
done
if [ -z "$modelName" ]; then
    printf "None of the candidate models has a supported deployment in '%s'. Change foundrylocation to another Azure region and rerun this code block before continuing.\n" "$foundrylocation" >&2
    exit 1
fi
printf 'Regional catalog selection succeeded:\n  Location: %s\n  Model:    %s\n  Version:  %s\n  Format:   %s\n  Deployment SKU: %s\n  Capacity: %s\n' \
    "$foundrylocation" "$modelName" "$modelVersion" "$modelFormat" "$modelSkuName" "$modelCapacity"
printf '%s\n' "Catalog availability does not guarantee deployment: subscription quota, model access, and service capacity must also permit it."
if [ "$modelSkuName" = "GlobalStandard" ]; then
    printf "GlobalStandard inference can run in other Azure regions, even though the resource is in '%s'.\n" "$foundrylocation"
elif [ "$modelSkuName" = "DataZoneStandard" ]; then
    printf "DataZoneStandard inference stays within the deployment's data zone, not necessarily '%s'.\n" "$foundrylocation"
fi
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
$foundrylocation = $foundrylocation.Trim().ToLowerInvariant()
$modelCandidates = @("gpt-5-mini", "gpt-4o-mini", "gpt-4.1-mini", "gpt-4o", "gpt-4.1", "gpt-5.4-mini")
# Standard deployment options: https://learn.microsoft.com/en-us/azure/foundry/foundry-models/concepts/models-sold-directly-by-azure-region-availability?pivots=standard
$skuCandidates = @("GlobalStandard", "DataZoneStandard", "Standard")
$selectedModel = $null
$modelName = $modelVersion = $modelFormat = $modelSkuName = $modelCapacity = $null
$modelJson = az cognitiveservices model list `
    --location $foundrylocation `
    --query "[?model.format=='OpenAI'].{Name:model.name, Version:model.version, Format:model.format, SKUs:model.skus}" `
    --output json `
    --only-show-errors
if ($LASTEXITCODE -ne 0) {
    throw "Failed to retrieve the model catalog for location '$foundrylocation'."
}
$availableModels = @($modelJson | ConvertFrom-Json | ForEach-Object { $_ })
foreach ($candidateName in $modelCandidates) {
    $candidateVersions = @($availableModels |
        Where-Object { $_.Name -eq $candidateName } |
        Sort-Object Version -Descending)
    foreach ($candidateModel in $candidateVersions) {
        foreach ($candidateSku in $skuCandidates) {
            $sku = $candidateModel.SKUs |
                Where-Object { $_.name -eq $candidateSku } |
                Select-Object -First 1
            if (-not $sku) {
                continue
            }
            $capacity = $null
            if ($sku.capacity.allowedValues.Count -gt 0) {
                $capacity = $sku.capacity.allowedValues |
                    Where-Object { $_ -gt 0 } |
                    Sort-Object |
                    Select-Object -First 1
            } elseif ($sku.capacity.minimum -gt 0) {
                $capacity = $sku.capacity.minimum
            } elseif ($sku.capacity.default -gt 0) {
                $capacity = $sku.capacity.default
            }
            if ($null -eq $capacity -or $capacity -le 0) {
                Write-Warning "Skipping '$candidateName' version '$($candidateModel.Version)' SKU '$candidateSku': no positive allowed, minimum, or default capacity was advertised."
                continue
            }
            if ($null -ne $sku.capacity.maximum -and $capacity -gt $sku.capacity.maximum) {
                Write-Warning "Skipping '$candidateName' version '$($candidateModel.Version)' SKU '$candidateSku': advertised capacity exceeds the maximum."
                continue
            }
            $selectedModel = $candidateModel
            $modelSkuName = $candidateSku
            $modelCapacity = $capacity
            break
        }
        if ($selectedModel) { break }
    }
    if ($selectedModel) { break }
    Write-Host "No supported deployment found for '$candidateName' in '$foundrylocation'; trying the next model."
}
if (-not $selectedModel) {
    throw "None of the candidate models has a supported deployment in '$foundrylocation'. Change `$foundrylocation to another Azure region and rerun this code block before continuing."
}
$modelName = $selectedModel.Name
$modelVersion = $selectedModel.Version
$modelFormat = $selectedModel.Format
Write-Host "Regional catalog selection succeeded:`n  Location: $foundrylocation`n  Model:    $modelName`n  Version:  $modelVersion`n  Format:   $modelFormat`n  Deployment SKU: $modelSkuName`n  Capacity: $modelCapacity"
Write-Host "Catalog availability does not guarantee deployment: subscription quota, model access, and service capacity must also permit it."
if ($modelSkuName -eq "GlobalStandard") {
    Write-Host "GlobalStandard inference can run in other Azure regions, even though the resource is in '$foundrylocation'."
} elseif ($modelSkuName -eq "DataZoneStandard") {
    Write-Host "DataZoneStandard inference stays within the deployment's data zone, not necessarily '$foundrylocation'."
}

```

</details>

</td>
</tr>
</table>

#### At this point, we have enough data to proceed creating the foundry resource.

## 5. Create the Foundry resource and project in the SQLDB resource group

First, set the deployment name using the selected model. Deployment names only need to be unique within each Foundry resource, so no participant-specific suffix is needed:

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
modelDeployment="$modelName"
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
$modelDeployment = $modelName

```

</details>

</td>
</tr>
</table>


Create a Foundry resource of kind `AIServices`. 

The custom domain supplies the `caldova-lab08-ai-<sqlservername>.openai.azure.com` endpoint used later. In the SQL examples below, replace `<sqlservername>` with the value of `$sqlservername` obtained earlier; SSMS does not expand shell variables.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
# Must be globally unique. Use lowercase letters, numbers, and hyphens. 
# We are adding your sqlservername here to make it unique

foundryResource="caldova-lab08-ai-$sqlservername"
az cognitiveservices account create \
    -n "$foundryResource" \
    -g "$rg" \
    --kind AIServices \
    --sku S0 \
    --location "$foundrylocation" \
    --custom-domain "$foundryResource" \
    --assign-identity \
    --allow-project-management true \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
# Must be globally unique. Use lowercase letters, numbers, and hyphens.
$foundryResource = "caldova-lab08-ai-$sqlservername"
az cognitiveservices account create `
    -n $foundryResource `
    -g $rg `
    --kind AIServices `
    --sku S0 `
    --location $foundrylocation `
    --custom-domain $foundryResource `
    --assign-identity `
    --allow-project-management true `
    --output table

```

</details>

</td>
</tr>
</table>

If creation fails because `$foundryResource` or its custom domain is already in use, set a different globally unique name and rerun the `az cognitiveservices account create` command.

Verify the foundry resource was created:

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az cognitiveservices account show \
    -n "$foundryResource" \
    -g "$rg" \
    --query "{Name:name, Kind:kind, Location:location, ProvisioningState:properties.provisioningState, CustomDomain:properties.customSubDomainName, PublicNetworkAccess:properties.publicNetworkAccess}" \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
az cognitiveservices account show `
    -n $foundryResource `
    -g $rg `
    --query "{Name:name, Kind:kind, Location:location, ProvisioningState:properties.provisioningState, CustomDomain:properties.customSubDomainName, PublicNetworkAccess:properties.publicNetworkAccess}" `
    --output table

```

</details>

</td>
</tr>
</table>

The expected provisioning state is `Succeeded`. This lab also expects `PublicNetworkAccess` to be `Enabled`.

The next step is to create a Foundry project under the Foundry resource.

You will use the project to run an AI query later.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
# The project name doesn't need to be globally unique; it must only be unique within this Foundry resource.
foundryProject="caldova-lab08-proj-$sqlservername"
az cognitiveservices account project create \
    -n "$foundryResource" \
    -g "$rg" \
    --project-name "$foundryProject" \
    --location "$foundrylocation" \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
# The project name doesn't need to be globally unique; it must only be unique within this Foundry resource.
$foundryProject = "caldova-lab08-proj-$sqlservername"
az cognitiveservices account project create `
    -n $foundryResource `
    -g $rg `
    --project-name $foundryProject `
    --location $foundrylocation `
    --output table

```

</details>

</td>
</tr>
</table>

Verify the project creation and list its endpoints:

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az cognitiveservices account project show \
    -n "$foundryResource" \
    -g "$rg" \
    --project-name "$foundryProject" \
    --query "{Project:name, ProvisioningState:properties.provisioningState, Endpoints:properties.endpoints}" \
    --output json
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
az cognitiveservices account project show `
    -n $foundryResource `
    -g $rg `
    --project-name $foundryProject `
    --query "{Project:name, ProvisioningState:properties.provisioningState, Endpoints:properties.endpoints}" `
    --output json

```

</details>

</td>
</tr>
</table>

Use the value named `AI Foundry API` when a later Foundry project workflow asks for the project endpoint. The project organizes Foundry assets, but the SQL call in this guide goes directly to the resource's OpenAI-compatible model endpoint.

## 6. Deploy the model

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az cognitiveservices account deployment create \
    -n "$foundryResource" \
    -g "$rg" \
    --deployment-name "$modelDeployment" \
    --model-name "$modelName" \
    --model-version "$modelVersion" \
    --model-format "$modelFormat" \
    --sku-name "$modelSkuName" \
    --sku-capacity "$modelCapacity" \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
az cognitiveservices account deployment create `
    -n $foundryResource `
    -g $rg `
    --deployment-name $modelDeployment `
    --model-name $modelName `
    --model-version $modelVersion `
    --model-format $modelFormat `
    --sku-name $modelSkuName `
    --sku-capacity $modelCapacity `
    --output table
```

</details>

</td>
</tr>
</table>

Verify that the deployment is ready:

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az cognitiveservices account deployment show \
    -n "$foundryResource" \
    -g "$rg" \
    --deployment-name "$modelDeployment" \
    --query "{Deployment:name, ProvisioningState:properties.provisioningState, Model:properties.model.name, Version:properties.model.version, Format:properties.model.format}" \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
az cognitiveservices account deployment show `
    -n $foundryResource `
    -g $rg `
    --deployment-name $modelDeployment `
    --query "{Deployment:name, ProvisioningState:properties.provisioningState, Model:properties.model.name, Version:properties.model.version, Format:properties.model.format}" `
    --output table
```

</details>

</td>
</tr>
</table>

Don't continue until `ProvisioningState` is `Succeeded`.

## 7. Grant the SQLDB identity permission to invoke the model

Our SQL server needst to have permission to invoke OpenAI model.

First we need to assign a managed identity to your SQL server

And store that identity in a local variable

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az sql server update -g "$rg" -n "$sqlservername" --assign_identity -o none
sqlserverPrincipalId=$(az sql server show \
    -g bootcamp \
    -n bootcamp-cus \
    --query identity.principalId \
    --output tsv)

printf '%s\n' "$sqlserverPrincipalId"
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
 az sql server update -g $rg -n $sqlservername --assign_identity -o none
 $sqlserverPrincipalId = az sql server show `
    -g bootcamp `
    -n bootcamp-cus `
    --query identity.principalId `
    --output tsv

$sqlserverPrincipalId
```


</details>

</td>
</tr>
</table>

Next, find the full URI for the foundry resource and the Id for OpenAI role.

Such that we can grant the role to SQLDB in the "context" of the Foundry resource.

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
foundryResourceId=$(az cognitiveservices account show \
    -n "$foundryResource" \
    -g "$rg" \
    --query id \
    --output tsv)
openAiUserRoleId=$(az role definition list \
    -n "Cognitive Services OpenAI User" \
    --query "[0].name" \
    --output tsv)
printf 'Foundry resource ID: %s\n' "$foundryResourceId"
printf 'OpenAI user role ID: %s\n' "$openAiUserRoleId"
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
$foundryResourceId = az cognitiveservices account show `
    -n $foundryResource `
    -g $rg `
    --query id `
    --output tsv
$openAiUserRoleId = az role definition list `
    -n "Cognitive Services OpenAI User" `
    --query "[0].name" `
    --output tsv
Write-Host "Foundry resource ID: $foundryResourceId"
Write-Host "OpenAI user role ID: $openAiUserRoleId"
```

</details>

</td>
</tr>
</table>

Grant role **Cognitive Services OpenAI User** at the Foundry resource scope to SQLDB:

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az role assignment create \
    --assignee-object-id "$sqlserverPrincipalId" \
    --assignee-principal-type ServicePrincipal \
    --role "$openAiUserRoleId" \
    --scope "$foundryResourceId" \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
az role assignment create `
    --assignee-object-id $sqlserverPrincipalId `
    --assignee-principal-type ServicePrincipal `
    --role $openAiUserRoleId `
    --scope $foundryResourceId `
    --output table
```

</details>

</td>
</tr>
</table>

The preceding `az role definition list` command populates `$openAiUserRoleId`. If Azure CLI reports `argument --role: expected one argument`, rerun that lookup command in the current Bash or PowerShell session before creating the assignment.

Verify the assignment was created successfully:

<table width="100%">
<tr>
<td valign="top" width="50%">

<details>
<summary>Bash</summary>

```bash
az role assignment list \
    --scope "$foundryResourceId" \
    --include-inherited \
    --query "[?principalId=='$sqlserverPrincipalId' && roleDefinitionName=='Cognitive Services OpenAI User'].{Role:roleDefinitionName, PrincipalId:principalId, Scope:scope}" \
    --output table
```

</details>

</td>
<td valign="top" width="50%">

<details>
<summary>PowerShell</summary>

```powershell
az role assignment list `
    --scope $foundryResourceId `
    --include-inherited `
    --query "[?principalId=='$sqlserverPrincipalId' && roleDefinitionName=='Cognitive Services OpenAI User'].{Role:roleDefinitionName, PrincipalId:principalId, Scope:scope}" `
    --output table
```

</details>

</td>
</tr>
</table>

Azure role assignments can take several minutes to propagate.

At this point we are done with creating AI services and setting access control.

Next we will finish up this lab running commands on the SQL using SSMS. 


## 9. Create the database master key and scoped credential


Enabling REST calls does not grant access to the Foundry resource. This section configures a database-scoped credential so SQLDB can authenticate using its managed identity and the role assignment created earlier.

Connect to the database `eshop`.

Replace the  `database master` with your strong password. SQL Server's default minimum is 8 characters from at least three of these four categories: uppercase letters, lowercase letters, base-10 digits, and nonalphanumeric symbols.

```sql
USE [eshop];

 CREATE MASTER KEY ENCRYPTION BY PASSWORD = '<strong-unique-password>';

 CREATE DATABASE SCOPED CREDENTIAL
        [https://caldova-lab08-ai-<sqlservername>.openai.azure.com]
    WITH
        IDENTITY = 'Managed Identity',
        SECRET = '{"resourceid":"https://ai.azure.com"}';
```

The `SECRET` value above isn't an API key. It tells SQLDB which audience to request when it obtains a Microsoft Entra token for its managed identity.

## 10. Final Query - Invoke the Foundry Responses API from T-SQL Generate Advertisement for a product

### Run the following query in SSMS. 

This query reads the name and description of product `9` from `dbo.Product`, builds an advertisement prompt, and calls the Foundry Responses API directly from T-SQL:

- `JSON_OBJECT` builds the JSON request payload containing the model deployment name, prompt, and output-token limit. It handles JSON formatting and escaping rather than requiring manually constructed JSON strings.
- `sys.sp_invoke_external_rest_endpoint` sends the payload in an HTTPS `POST` request. Its `@credential` parameter references the database-scoped credential created in step 9, allowing SQLDB to authenticate with its managed identity instead of an API key.
- SQL's built-in JSON support also processes the response: `OPENJSON` reads the nested output and content arrays under `$.result`, and `CROSS APPLY` expands each message's content to find the `output_text` value returned as `AdCopy`. This example stores JSON in `nvarchar(max)` variables; it does not require the native `json` data type.

The query checks for a missing product, a failed REST call, and missing advertisement text before returning the result.

Set the SQL `@modelDeployment` value below to the Bash or PowerShell `$modelDeployment` value from step 5. The example uses `gpt-5-mini`; replace it with the selected model name if a fallback was chosen.

```sql
USE [eshop];

SET NOCOUNT ON;

DECLARE @response nvarchar(max);
DECLARE @returnCode int;
DECLARE @adCopySource nvarchar(max);
DECLARE @modelDeployment nvarchar(128) =
    N'gpt-5-mini';

SELECT @adCopySource =
    CONCAT([Name], N': ', [Description])
FROM dbo.Product
WHERE ID = 9;

IF @adCopySource IS NULL
    THROW 50000, 'Product ID 9 was not found in dbo.Product.', 1;

DECLARE @input nvarchar(max) =
    CONCAT(
        N'Generate approximately 2,000 characters of compelling ad copy for "',
        @adCopySource,
        N'". Return only the ad copy.'
    );

DECLARE @payload nvarchar(max) =
    JSON_OBJECT(
        'model': @modelDeployment,
        'input': @input,
        'max_output_tokens': 2500
    );

EXEC @returnCode = sys.sp_invoke_external_rest_endpoint
    @url =
        N'https://caldova-lab08-ai-<sqlservername>.openai.azure.com/openai/v1/responses',
    @method = N'POST',
    @credential =
        [https://caldova-lab08-ai-<sqlservername>.openai.azure.com],
    @payload = @payload,
    @timeout = 120,
    @retry_count = 2,
    @response = @response OUTPUT;

IF @returnCode <> 0
BEGIN
    SELECT
        @returnCode AS ReturnCode,
        @response AS FullResponse;

    THROW 50001, 'The Foundry REST request failed. Inspect FullResponse.', 1;
END;

DECLARE @modelResponse nvarchar(max);

SELECT TOP (1)
    @modelResponse = contentItem.[text]
FROM OPENJSON(@response, '$.result.output')
WITH
(
    [type] nvarchar(50) '$.type',
    [content] nvarchar(max) '$.content' AS JSON
) AS outputItem
CROSS APPLY OPENJSON(outputItem.[content])
WITH
(
    [type] nvarchar(50) '$.type',
    [text] nvarchar(max) '$.text'
) AS contentItem
WHERE outputItem.[type] = N'message'
  AND contentItem.[type] = N'output_text';

IF @modelResponse IS NULL
    THROW 50002, 'The request succeeded, but no output_text item was found. Inspect FullResponse.', 1;

SELECT @modelResponse AS AdCopy;
```

### Copy the AdCopy column full text and paste it into a text file. 

***If you run the query again, see that you get a different text.***

`sp_invoke_external_rest_endpoint` wraps the service response under `$.result`. The `OPENJSON` extraction skips the preceding `reasoning` item, finds the `message` item containing `output_text`, and returns only its `text` value as `AdCopy`.


## 11. Verify the Adverstisement with Application

In SSMS, run a query to see the product for which you created AI generated ad.

```sql
select * from dbo.Product where ID = 9 ;
```

In the retail application pull up the product page from  <b>*application* </b> <a href="https://app01/Home/Product/9">Camping Tent - eShopLite</a>  that is still running on-premises in this lab.

[![View the Product 9 AI advertisement](./images/AI_Data_Product_9.png)](./images/AI_Data_Product_9.png)

Your ad campaign text can be different from this example below.

Imagine your next weekend escape: the smell of pine, the sound of a crackling fire, and a shelter that feels like a home away from home. The Camping Tent is built for those moments—the effortless, protective, comfortable centerpiece of every camping trip. Whether you’re chasing sunrises on a mountain ridge or settling in for a starry night by the lake, this tent makes every outdoor stay easy, cozy, and memorable.  Designed for simple setup, the intuitive pole system and color-coded seams mean you’ll be pitched and ready in minutes—less time wrestling with gear, more time exploring. Crafted from durable, water-resistant fabric and a robust rainfly, the tent keeps you dry when weather turns, while taped seams and a reinforced floor protect against damp ground and unexpected showers. Strong, flexible poles and secure guy lines give solid stability in breezy conditions so you can sleep soundly even when the wind picks up.  Inside, thoughtful details turn practicality into comfort. The roomy interior fits sleeping pads or an air mattress with room for gear, and multiple mesh windows and vents promote airflow to reduce condensation and keep the air fresh. Interior storage pockets and gear lofts organize flashlights, phones, and small essentials so everything stays within reach. A wide, zippered door makes entry easy and doubles as an awning for a shaded doorway.  Lightweight and compact when packed, this tent travels easily in the included carry bag—ideal for car campers and backpackers alike. Built to last from rugged materials and dependable hardware, it’s a tent you’ll reach for season after season.  From spontaneous weekend trips to planned backcountry adventures, the Camping Tent is designed to enhance every outdoor experience: quick to set up, solid in storms, comfortable at night, and easy to carry. Make your next camping trip the best one yet—bring a tent that’s as ready for the wild as you are. Ready to go? Pack up adventure and step into the great outdoors with confidence.


## References

- [SQLDB overview](https://learn.microsoft.com/azure/azure-sql/database/sql-database-paas-overview)
- [`sp_invoke_external_rest_endpoint`](https://learn.microsoft.com/sql/relational-databases/system-stored-procedures/sp-invoke-external-rest-endpoint-transact-sql)
- [Set up Microsoft Foundry resources with Azure CLI](https://learn.microsoft.com/azure/foundry/tutorials/quickstart-create-foundry-resources)
- [Deploy Foundry models with Azure CLI](https://learn.microsoft.com/azure/foundry/foundry-models/how-to/create-model-deployments)
- [Azure OpenAI-compatible v1 API](https://learn.microsoft.com/azure/foundry/openai/api-version-lifecycle)
- [Azure CLI: `az cognitiveservices account deployment`](https://learn.microsoft.com/cli/azure/cognitiveservices/account/deployment)
