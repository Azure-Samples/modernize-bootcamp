Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function New-LabSubscriptionDeployment {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][guid]$SubscriptionId,
        [Parameter(Mandatory)][ValidatePattern('^[-\w.()]{1,64}$')][string]$Name,
        [Parameter(Mandatory)][string]$Location,
        [Parameter(Mandatory)][string]$TemplateFile,
        [Parameter(Mandatory)][string]$ParametersFile,
        [Parameter(Mandatory)][hashtable]$Tags
    )

    $PSNativeCommandUseErrorActionPreference = $false
    $compiled = & az bicep build --file $TemplateFile --stdout --only-show-errors 2>&1
    if ($LASTEXITCODE -ne 0) { throw "Compiling the subscription deployment failed (exit $LASTEXITCODE): $($compiled -join [Environment]::NewLine)" }
    $template = ($compiled -join [Environment]::NewLine) | ConvertFrom-Json -AsHashtable
    $parameters = Get-Content -LiteralPath $ParametersFile -Raw | ConvertFrom-Json -AsHashtable
    # Inherit the parameter directory's ACL: SingleVm stores credentials in a user-only directory.
    $requestPath = Join-Path (Split-Path (Resolve-Path -LiteralPath $ParametersFile).Path -Parent) "arm-request-$([guid]::NewGuid().ToString('N')).json"
    try {
        @{
            location = $Location
            tags = $Tags
            properties = @{
                mode = 'Incremental'
                template = $template
                parameters = $parameters.parameters
            }
        } | ConvertTo-Json -Depth 100 | Set-Content -LiteralPath $requestPath -Encoding utf8
        # The deployment API supports tags, but az deployment sub create has no --tags argument.
        $uri = "/subscriptions/$SubscriptionId/providers/Microsoft.Resources/deployments/${Name}?api-version=2025-04-01"
        $result = & az rest --method put --uri $uri --headers 'Content-Type=application/json' `
            --body "@$requestPath" --output none --only-show-errors 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Submitting tagged subscription deployment $Name failed (exit $LASTEXITCODE): $($result -join [Environment]::NewLine)" }

        $result = & az deployment sub wait --subscription $SubscriptionId --name $Name `
            --created --interval 15 --timeout 7200 --only-show-errors 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Waiting for subscription deployment $Name failed (exit $LASTEXITCODE): $($result -join [Environment]::NewLine)" }

        $result = & az deployment sub show --subscription $SubscriptionId --name $Name --output json --only-show-errors 2>&1
        if ($LASTEXITCODE -ne 0) { throw "Reading subscription deployment $Name failed (exit $LASTEXITCODE): $($result -join [Environment]::NewLine)" }
        ($result -join [Environment]::NewLine) | ConvertFrom-Json
    } finally {
        if (Test-Path -LiteralPath $requestPath) { Remove-Item -LiteralPath $requestPath -Force }
    }
}

Export-ModuleMember -Function New-LabSubscriptionDeployment
