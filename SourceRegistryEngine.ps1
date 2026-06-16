<#
Source Registry Engine

Defines the source catalog, source defaults, source selection flags, and normalized combined article rows produced from scraped and metadata records.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function New-SourceDefinition {
  param(
    [string] $Name,
    [string] $Slug,
    [string] $BaseUrl,
    [string] $NewsApiId,
    [string] $SourceRole,
    [double] $DefaultWeight,
    [bool] $FullTextAllowed,
    [string] $Category,
    [int] $Priority,
    [string] $Notes,
    [bool] $EnabledByDefault = $false,
    [string[]] $EnableFlags = @()
  )

  [pscustomobject][ordered]@{
    Name = $Name
    Slug = $Slug
    BaseUrl = $BaseUrl
    NewsApiId = $NewsApiId
    SourceRole = $SourceRole
    DefaultWeight = $DefaultWeight
    FullTextAllowed = $FullTextAllowed
    Category = $Category
    Priority = $Priority
    Notes = $Notes
    EnabledByDefault = $EnabledByDefault
    EnableFlags = $EnableFlags
  }
}

# Return the configured source registry used by the daily scrape workflow.
function Get-SourceDefinitions {
  @(
    New-SourceDefinition -Name "Reuters" -Slug "reuters" -BaseUrl "https://www.reuters.com" -NewsApiId "reuters" -SourceRole "primary_grounding" -DefaultWeight 1.0 -FullTextAllowed $true -Category "primary_grounding" -Priority 1 -EnabledByDefault $true -Notes "Neutral geopolitical, financial, and institutional grounding."
    New-SourceDefinition -Name "AP News" -Slug "ap" -BaseUrl "https://apnews.com" -NewsApiId "associated-press" -SourceRole "primary_grounding" -DefaultWeight 1.0 -FullTextAllowed $true -Category "primary_grounding" -Priority 2 -EnabledByDefault $true -Notes "Neutral institutional baseline."
    New-SourceDefinition -Name "CNN" -Slug "cnn" -BaseUrl "https://www.cnn.com" -NewsApiId "cnn" -SourceRole "supporting_source" -DefaultWeight 0.85 -FullTextAllowed $true -Category "us_mainstream" -Priority 3 -EnabledByDefault $true -Notes "U.S. politics, legal/institutional framing, center-left mainstream framing."
    New-SourceDefinition -Name "Fox News" -Slug "fox" -BaseUrl "https://www.foxnews.com" -NewsApiId "fox-news" -SourceRole "supporting_source" -DefaultWeight 0.85 -FullTextAllowed $true -Category "us_mainstream" -Priority 4 -EnabledByDefault $true -Notes "U.S. right-leaning framing and security-oriented domestic/political narratives."
    New-SourceDefinition -Name "BBC News" -Slug "bbc" -BaseUrl "https://www.bbc.com/news" -NewsApiId "bbc-news" -SourceRole "supporting_source" -DefaultWeight 0.85 -FullTextAllowed $true -Category "international_geopolitical" -Priority 5 -EnabledByDefault $true -Notes "International institutional framing."
    New-SourceDefinition -Name "Al Jazeera" -Slug "aljazeera" -BaseUrl "https://www.aljazeera.com" -NewsApiId "al-jazeera-english" -SourceRole "supporting_source" -DefaultWeight 0.85 -FullTextAllowed $true -Category "international_geopolitical" -Priority 6 -EnabledByDefault $true -Notes "Middle East, Global South, regional, and humanitarian framing."
    New-SourceDefinition -Name "NBC News" -Slug "nbc" -BaseUrl "https://www.nbcnews.com" -NewsApiId "nbc-news" -SourceRole "supporting_source" -DefaultWeight 0.85 -FullTextAllowed $true -Category "us_mainstream" -Priority 7 -EnableFlags @("expanded") -Notes "Mainstream U.S. institutional reporting and domestic politics balance."
    New-SourceDefinition -Name "CNBC" -Slug "cnbc" -BaseUrl "https://www.cnbc.com" -NewsApiId "cnbc" -SourceRole "supporting_source" -DefaultWeight 0.8 -FullTextAllowed $true -Category "financial_economic" -Priority 9 -EnableFlags @("expanded", "financial") -Notes "Market sentiment, business, economy, Fed, inflation, oil, and trade."
    New-SourceDefinition -Name "The Guardian" -Slug "guardian" -BaseUrl "https://www.theguardian.com/international" -NewsApiId "the-guardian-uk" -SourceRole "supporting_source" -DefaultWeight 0.75 -FullTextAllowed $true -Category "international_geopolitical" -Priority 10 -EnableFlags @("expanded") -Notes "Humanitarian, climate, international, and UK/European perspective."
    New-SourceDefinition -Name "Deutsche Welle" -Slug "dw" -BaseUrl "https://www.dw.com/en/top-stories/s-9097" -NewsApiId "" -SourceRole "supporting_source" -DefaultWeight 0.8 -FullTextAllowed $true -Category "international_geopolitical" -Priority 11 -EnableFlags @("international") -Notes "EU, NATO, Germany, Russia/Ukraine, and European institutional framing."
    New-SourceDefinition -Name "France24" -Slug "france24" -BaseUrl "https://www.france24.com/en/" -NewsApiId "" -SourceRole "supporting_source" -DefaultWeight 0.8 -FullTextAllowed $true -Category "international_geopolitical" -Priority 12 -EnableFlags @("international") -Notes "Europe, Africa, Middle East, and French/international diplomatic framing."
    New-SourceDefinition -Name "Yahoo Finance" -Slug "yahoo_finance" -BaseUrl "https://finance.yahoo.com/news/" -NewsApiId "" -SourceRole "metadata_signal" -DefaultWeight 0.35 -FullTextAllowed $false -Category "financial_economic" -Priority 13 -EnableFlags @("financial", "metadata") -Notes "Financial headline aggregation and entity/topic signals."
    New-SourceDefinition -Name "Financial Times" -Slug "ft" -BaseUrl "https://www.ft.com" -NewsApiId "financial-times" -SourceRole "metadata_signal" -DefaultWeight 0.35 -FullTextAllowed $false -Category "financial_economic" -Priority 14 -EnableFlags @("financial", "metadata") -Notes "Premium financial/geopolitical metadata signal. No paywall bypass."
    New-SourceDefinition -Name "Bloomberg" -Slug "bloomberg" -BaseUrl "https://www.bloomberg.com" -NewsApiId "bloomberg" -SourceRole "metadata_signal" -DefaultWeight 0.35 -FullTextAllowed $false -Category "financial_economic" -Priority 15 -EnableFlags @("financial", "metadata") -Notes "Markets, finance, and macroeconomic metadata signal. No paywall bypass."
    New-SourceDefinition -Name "Wall Street Journal" -Slug "wsj" -BaseUrl "https://www.wsj.com" -NewsApiId "the-wall-street-journal" -SourceRole "metadata_signal" -DefaultWeight 0.35 -FullTextAllowed $false -Category "financial_economic" -Priority 16 -EnableFlags @("financial", "metadata") -Notes "Business, legal, and institutional metadata signal. No paywall bypass."
    New-SourceDefinition -Name "Politico" -Slug "politico" -BaseUrl "https://www.politico.com" -NewsApiId "politico" -SourceRole "supporting_source" -DefaultWeight 0.8 -FullTextAllowed $true -Category "policy_signal" -Priority 17 -EnableFlags @("policy") -Notes "U.S. politics, Congress, elections, and policy maneuvering."
    New-SourceDefinition -Name "Axios" -Slug "axios" -BaseUrl "https://www.axios.com" -NewsApiId "axios" -SourceRole "metadata_signal" -DefaultWeight 0.35 -FullTextAllowed $false -Category "policy_signal" -Priority 18 -EnableFlags @("policy", "metadata") -Notes "Political momentum and Washington metadata signal."
  )
}

# Apply source flags such as expanded, international, financial, policy, and metadata.
function Select-SourceDefinitions {
  param([object[]] $Definitions)

  $enabledFlags = New-Object System.Collections.Generic.List[string]
  if ($UseExpandedSources) { $enabledFlags.Add("expanded") }
  if ($UseFinancialSources) { $enabledFlags.Add("financial") }
  if ($UseInternationalSources) { $enabledFlags.Add("international") }
  if ($UsePolicySources) { $enabledFlags.Add("policy") }
  if ($UseMetadataSources) { $enabledFlags.Add("metadata") }

  return @(
    $Definitions |
      Where-Object {
        if ($_.EnabledByDefault) {
          return $true
        }

        foreach ($flag in @($_.EnableFlags)) {
          if ($enabledFlags.Contains($flag)) {
            return $true
          }
        }

        return $false
      } |
      Sort-Object Priority
  )
}

function Get-SourceDefinitionByName {
  param(
    [object[]] $Definitions,
    [string] $Name
  )

  if ([string]::IsNullOrWhiteSpace($Name)) {
    return $null
  }

  return @($Definitions | Where-Object { $_.Name -eq $Name } | Select-Object -First 1)
}

function Add-SourceColumns {
  param(
    [string] $InputPath,
    [string] $OutputPath,
    [object] $Source
  )

  $outlet = [string]$Source.Name
  $rows = @(
    Import-Csv -LiteralPath $InputPath |
      Select-Object *,
        @{ Name = "source_name"; Expression = { $outlet } },
        @{ Name = "outlet"; Expression = { $outlet } },
        @{ Name = "source_role"; Expression = { $Source.SourceRole } },
        @{ Name = "source_category"; Expression = { $Source.Category } },
        @{ Name = "content_weight"; Expression = { [string]$Source.DefaultWeight } },
        @{ Name = "full_text_allowed"; Expression = { [string]$Source.FullTextAllowed } },
        @{ Name = "source_priority"; Expression = { [string]$Source.Priority } }
  )

  $rows | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8
}

function Get-DefaultSourceCategory {
  param([string] $Outlet)

  if ($Outlet -match "(?i)^(reuters|ap news|associated press)$") { return "primary_grounding" }
  if ($Outlet -match "(?i)cnn|fox|nbc") { return "us_mainstream" }
  if ($Outlet -match "(?i)bbc|al jazeera|deutsche welle|dw|france24|guardian") { return "international_geopolitical" }
  if ($Outlet -match "(?i)cnbc|yahoo finance|financial times|bloomberg|wall street journal|wsj") { return "financial_economic" }
  if ($Outlet -match "(?i)politico|axios") { return "policy_signal" }

  return ""
}

function Get-DefaultContentWeightForOutlet {
  param(
    [string] $Outlet,
    [string] $AccessStatus,
    [string] $SourceRole
  )

  switch ($AccessStatus) {
    "metadata_only" { return "0.35" }
    "blocked" { return "0.2" }
    "failed" { return "0.0" }
  }

  if ($SourceRole -eq "primary_grounding" -or $Outlet -match "(?i)^(reuters|ap news|associated press)$") {
    return "1.0"
  }
  if ($Outlet -match "(?i)deutsche welle|france24|cnbc|politico") {
    return "0.8"
  }
  if ($Outlet -match "(?i)guardian") {
    return "0.75"
  }
  if ($SourceRole -eq "supporting_source") {
    return "0.85"
  }

  return "1.0"
}

# Normalize one scraped/metadata record into the combined article schema.
function New-CombinedArticleRow {
  param(
    [object] $Row,
    [string] $DefaultOutlet
  )

  $outlet = Get-RowValue -Row $Row -Name "outlet"
  if (-not $outlet) {
    $outlet = Get-RowValue -Row $Row -Name "source_name"
  }
  if (-not $outlet) {
    $outlet = $DefaultOutlet
  }

  $description = Get-RowValue -Row $Row -Name "description"
  $articleText = Get-RowValue -Row $Row -Name "article_text"
  $content = Get-RowValue -Row $Row -Name "content"
  if (-not $articleText -and $description) {
    $articleText = $description
  }
  elseif (-not $articleText -and $content) {
    $articleText = $content
  }

  $accessStatus = Get-RowValue -Row $Row -Name "access_status"
  if (-not $accessStatus) {
    if ($articleText -and -not $content) {
      $accessStatus = "full_text"
    }
    elseif ($description -or $content) {
      $accessStatus = "metadata_only"
    }
    else {
      $accessStatus = "failed"
    }
  }

  $sourceRole = Get-RowValue -Row $Row -Name "source_role"
  if (-not $sourceRole) {
    if ($outlet -match "(?i)financial times|ft\.com|bloomberg|wall street journal|wsj|yahoo finance|axios") {
      $sourceRole = "metadata_signal"
    }
    elseif ($outlet -match "(?i)reuters|ap news|associated press" -and $accessStatus -ne "failed") {
      $sourceRole = "primary_grounding"
    }
    else {
      $sourceRole = "supporting_source"
    }
  }
  if ($accessStatus -eq "failed") {
    $sourceRole = "supporting_source"
  }

  $sourceCategory = Get-RowValue -Row $Row -Name "source_category"
  if (-not $sourceCategory) {
    $sourceCategory = Get-DefaultSourceCategory -Outlet $outlet
  }

  $contentWeight = Get-RowValue -Row $Row -Name "content_weight"
  if (-not $contentWeight) {
    $contentWeight = Get-DefaultContentWeightForOutlet -Outlet $outlet -AccessStatus $accessStatus -SourceRole $sourceRole
  }

  [pscustomobject][ordered]@{
    canonical_outlet = $outlet
    outlet = $outlet
    source_name = Get-RowValue -Row $Row -Name "source_name"
    source_url = Get-RowValue -Row $Row -Name "source_url"
    source_id = Get-RowValue -Row $Row -Name "source_id"
    author = Get-RowValue -Row $Row -Name "author"
    title = Get-RowValue -Row $Row -Name "title"
    description = $description
    published_at = Get-RowValue -Row $Row -Name "published_at"
    modified_at = Get-RowValue -Row $Row -Name "modified_at"
    access_status = $accessStatus
    source_role = $sourceRole
    source_category = $sourceCategory
    content_weight = $contentWeight
    full_text_allowed = ConvertTo-BoolString -Value (Get-RowValue -Row $Row -Name "full_text_allowed")
    source_priority = Get-RowValue -Row $Row -Name "source_priority"
    article_text = $articleText
    text_length = if ($articleText) { $articleText.Length } else { Get-RowValue -Row $Row -Name "text_length" }
    content = $content
    link = if (Get-RowValue -Row $Row -Name "link") { Get-RowValue -Row $Row -Name "link" } else { Get-RowValue -Row $Row -Name "url" }
    url = Get-RowValue -Row $Row -Name "url"
    canonical_url = Get-RowValue -Row $Row -Name "canonical_url"
    image_url = Get-RowValue -Row $Row -Name "image_url"
    category = Get-RowValue -Row $Row -Name "category"
    language = Get-RowValue -Row $Row -Name "language"
    country = Get-RowValue -Row $Row -Name "country"
  }
}
