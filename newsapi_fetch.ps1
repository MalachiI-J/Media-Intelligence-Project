<#
Fetches metadata records from NewsAPI for sources configured by the daily run.

NewsAPI records are useful for source diversity, topic/entity signals, and
coverage momentum, but they remain metadata-weighted unless article text is
available elsewhere.
#>
[CmdletBinding()]
param(
    [ValidateSet("TopHeadlines", "Everything", "Sources")]
    [string] $Endpoint = "TopHeadlines",

    [string] $ApiKey,
    [string] $OutputPath,

    [ValidateSet("Auto", "Csv", "Json")]
    [string] $Format = "Auto",

    [string] $Country = "us",
    [ValidateSet("", "business", "entertainment", "general", "health", "science", "sports", "technology")]
    [string] $Category = "",
    [string[]] $Sources = @(),
    [string] $Query,

    [string] $Language = "en",
    [ValidateSet("relevancy", "popularity", "publishedAt")]
    [string] $SortBy = "publishedAt",
    [string] $From,
    [string] $To,

    [int] $PageSize = 20,
    [int] $Page = 1,
    [int] $TimeoutSec = 20
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Join-Values {
    param([string[]] $Values)

    return @(
        $Values |
            ForEach-Object { $_ -split "," } |
            ForEach-Object { $_.Trim() } |
            Where-Object { $_ }
    ) -join ","
}

function Add-QueryParameter {
    param(
        [System.Collections.Generic.List[string]] $Parameters,
        [string] $Name,
        [AllowNull()][string] $Value
    )

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return
    }

    $Parameters.Add(
        "$([System.Uri]::EscapeDataString($Name))=$([System.Uri]::EscapeDataString($Value))"
    )
}

# Request builders keep endpoint/query parameter handling in one place.
function New-NewsApiUri {
    param(
        [string] $SelectedEndpoint,
        [hashtable] $Options
    )

    $baseUri = switch ($SelectedEndpoint) {
        "Everything" { "https://newsapi.org/v2/everything" }
        "Sources" { "https://newsapi.org/v2/top-headlines/sources" }
        default { "https://newsapi.org/v2/top-headlines" }
    }

    $query = New-Object System.Collections.Generic.List[string]
    foreach ($key in $Options.Keys) {
        Add-QueryParameter -Parameters $query -Name $key -Value ([string]$Options[$key])
    }

    if ($query.Count -eq 0) {
        return $baseUri
    }

    return "$baseUri`?$($query -join '&')"
}

function Get-ErrorResponseText {
    param([object] $ErrorRecord)

    $response = $ErrorRecord.Exception.Response
    if ($null -eq $response) {
        return ""
    }

    $reader = $null
    try {
        $stream = $response.GetResponseStream()
        if ($null -eq $stream) {
            return ""
        }

        $reader = New-Object System.IO.StreamReader($stream)
        return $reader.ReadToEnd()
    }
    catch {
        return ""
    }
    finally {
        if ($null -ne $reader) {
            $reader.Dispose()
        }
    }
}

# Error helpers unwrap NewsAPI response bodies so quota/auth failures are easier to diagnose.
function Get-NewsApiErrorMessage {
    param([object] $ErrorRecord)

    $responseText = Get-ErrorResponseText -ErrorRecord $ErrorRecord
    if ([string]::IsNullOrWhiteSpace($responseText)) {
        return [string]$ErrorRecord.Exception.Message
    }

    try {
        $payload = $responseText | ConvertFrom-Json
        if ($payload.message) {
            return [string]$payload.message
        }
    }
    catch {
    }

    return $responseText
}

function Get-OutputFormat {
    param(
        [string] $RequestedFormat,
        [string] $Path
    )

    if ($RequestedFormat -ne "Auto") {
        return $RequestedFormat
    }

    if ($Path -and [System.IO.Path]::GetExtension($Path).ToLowerInvariant() -eq ".csv") {
        return "Csv"
    }

    return "Json"
}

function Test-IsFinancialTimesSource {
    param(
        [string] $SourceName,
        [string] $Url
    )

    $combined = (($SourceName, $Url) | Where-Object { $_ }) -join " "
    return ($combined -match "(?i)financial times|financial-times|(^|//|\.|/)ft\.com\b|www\.ft\.com")
}

function Test-IsMetadataSignalSource {
    param(
        [string] $SourceName,
        [string] $Url
    )

    $combined = (($SourceName, $Url) | Where-Object { $_ }) -join " "
    return ($combined -match "(?i)(financial times|financial-times|(^|//|\.|/)ft\.com\b|bloomberg|wall street journal|\bwsj\b|yahoo finance|finance\.yahoo\.com|axios)")
}

# Source metadata helpers assign role/category/weight before records join the daily pipeline.
function Get-NewsApiSourceRole {
    param(
        [string] $SourceName,
        [string] $Url
    )

    if (Test-IsMetadataSignalSource -SourceName $SourceName -Url $Url) {
        return "metadata_signal"
    }

    return "supporting_source"
}

function Get-NewsApiSourceCategory {
    param(
        [string] $SourceName,
        [string] $Url
    )

    $combined = (($SourceName, $Url) | Where-Object { $_ }) -join " "
    if ($combined -match "(?i)(reuters|associated press|ap news)") { return "primary_grounding" }
    if ($combined -match "(?i)(cnn|fox news|nbc)") { return "us_mainstream" }
    if ($combined -match "(?i)(bbc|al jazeera|deutsche welle|france24|guardian)") { return "international_geopolitical" }
    if ($combined -match "(?i)(cnbc|yahoo finance|finance\.yahoo\.com|financial times|ft\.com|bloomberg|wall street journal|wsj)") { return "financial_economic" }
    if ($combined -match "(?i)(politico|axios)") { return "policy_signal" }

    return ""
}

# Article conversion maps NewsAPI JSON into the same CSV shape as scraped records.
function Convert-Article {
    param([object] $Article)

    $sourceName = [string]$Article.source.name
    $url = [string]$Article.url
    $description = [string]$Article.description
    $content = [string]$Article.content
    $articleText = if (-not [string]::IsNullOrWhiteSpace($description)) { $description } else { $content }
    if ($null -eq $articleText) {
        $articleText = ""
    }

    [pscustomobject][ordered]@{
        canonical_outlet = $sourceName
        source_url = "NewsAPI"
        source_id = [string]$Article.source.id
        source_name = $sourceName
        author = [string]$Article.author
        title = [string]$Article.title
        description = $description
        link = $url
        url = $url
        canonical_url = $url
        image_url = [string]$Article.urlToImage
        published_at = [string]$Article.publishedAt
        modified_at = ""
        access_status = "metadata_only"
        source_role = Get-NewsApiSourceRole -SourceName $sourceName -Url $url
        source_category = Get-NewsApiSourceCategory -SourceName $sourceName -Url $url
        content_weight = 0.35
        full_text_allowed = $false
        article_text = $articleText
        text_length = $articleText.Length
        content = $content
    }
}

function Convert-Source {
    param([object] $Source)

    $sourceName = [string]$Source.name
    $url = [string]$Source.url
    $description = [string]$Source.description
    if ($null -eq $description) {
        $description = ""
    }

    [pscustomobject][ordered]@{
        canonical_outlet = $sourceName
        source_url = "NewsAPI"
        source_id = [string]$Source.id
        source_name = $sourceName
        title = $sourceName
        description = $description
        link = $url
        url = $url
        canonical_url = $url
        category = [string]$Source.category
        language = [string]$Source.language
        country = [string]$Source.country
        published_at = ""
        modified_at = ""
        access_status = "metadata_only"
        source_role = Get-NewsApiSourceRole -SourceName $sourceName -Url $url
        source_category = Get-NewsApiSourceCategory -SourceName $sourceName -Url $url
        content_weight = 0.35
        full_text_allowed = $false
        article_text = $description
        text_length = $description.Length
    }
}

if (-not $ApiKey) {
    $ApiKey = $env:NEWSAPI_KEY
}

if (-not $ApiKey) {
    throw "Set NEWSAPI_KEY or pass -ApiKey to use NewsAPI."
}

# Main execution: validate API key, build query, request pages, convert records, and export them.
$ApiKey = $ApiKey.Trim().Trim('"').Trim("'")
if ($ApiKey -match "^(YOUR_API_KEY|your-api-key|<.*>)$") {
    throw "NEWSAPI_KEY is still set to a placeholder. Set it to your real NewsAPI key, then rerun this script."
}

if ($PageSize -lt 1 -or $PageSize -gt 100) {
    throw "PageSize must be between 1 and 100."
}

$sourceList = Join-Values -Values $Sources
$options = @{}

if ($Endpoint -eq "TopHeadlines") {
    if ($sourceList) {
        $options["sources"] = $sourceList
    }
    else {
        $options["country"] = $Country
        if ($Category) {
            $options["category"] = $Category
        }
    }

    if ($Query) {
        $options["q"] = $Query
    }
}
elseif ($Endpoint -eq "Everything") {
    if (-not $Query -and -not $sourceList) {
        throw "The Everything endpoint needs -Query or -Sources."
    }

    if ($Query) {
        $options["q"] = $Query
    }
    if ($sourceList) {
        $options["sources"] = $sourceList
    }
    if ($Language) {
        $options["language"] = $Language
    }
    if ($SortBy) {
        $options["sortBy"] = $SortBy
    }
    if ($From) {
        $options["from"] = $From
    }
    if ($To) {
        $options["to"] = $To
    }
}
else {
    if ($Category) {
        $options["category"] = $Category
    }
    if ($Language) {
        $options["language"] = $Language
    }
    if ($Country) {
        $options["country"] = $Country
    }
}

if ($Endpoint -ne "Sources") {
    $options["pageSize"] = $PageSize
    $options["page"] = $Page
}

$uri = New-NewsApiUri -SelectedEndpoint $Endpoint -Options $options
Write-Information "Requesting $Endpoint from NewsAPI" -InformationAction Continue

try {
    $response = Invoke-RestMethod `
        -Uri $uri `
        -Method Get `
        -Headers @{ "X-Api-Key" = $ApiKey } `
        -TimeoutSec $TimeoutSec
}
catch {
    $message = Get-NewsApiErrorMessage -ErrorRecord $_
    throw "NewsAPI request failed: $message"
}

if ($response.status -and $response.status -ne "ok") {
    throw "NewsAPI request failed: $($response.message)"
}

if ($Endpoint -eq "Sources") {
    $rows = @($response.sources | ForEach-Object { Convert-Source -Source $_ })
}
else {
    $rows = @($response.articles | ForEach-Object { Convert-Article -Article $_ })
}

$outputFormat = Get-OutputFormat -RequestedFormat $Format -Path $OutputPath

if ($outputFormat -eq "Csv") {
    if ($OutputPath) {
        $rows | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8
    }
    else {
        $rows | ConvertTo-Csv -NoTypeInformation
    }
}
else {
    $json = ConvertTo-Json -InputObject @($rows) -Depth 10
    if ($OutputPath) {
        Set-Content -LiteralPath $OutputPath -Value $json -Encoding UTF8
    }
    else {
        $json
    }
}
