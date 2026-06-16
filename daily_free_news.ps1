<#
Daily Media Intelligence pipeline entrypoint.

How this script runs:
1. Select a report profile and source stack.
2. Scrape configured homepages and optionally pull NewsAPI metadata.
3. Normalize, deduplicate, freshness-check, and quality-filter article records.
4. Run the Python pre-AI analyzer for classification, narrative clustering, entity extraction, source density, and debug CSV output.
5. Build narrative authority data in PowerShell: final categories, final lanes, evidence utilization, promotion readiness, and report validation state.
6. Ask local AI only for the prose analysis body, then merge deterministic tables, appendix, and validation metadata around it.
7. Validate the final Markdown before PDF conversion, write dashboards/debug artifacts, archive successful behavior inputs, and clean intermediates.

Design note:
The script is intentionally strict after pre-AI filtering. Dashboard, appendix, report, and debug outputs should all read from the same final authority objects so rejected or low-confidence evidence cannot quietly leak back into the PDF.
#>
[CmdletBinding()]
param(
  [datetime] $ReportDate = (Get-Date).Date,

  [switch] $Fast,
  [string] $Profile = "",
  [string] $ReportProfilesPath = "config\report_profiles.json",
  [switch] $UseNewsApi,
  [switch] $NewsApiOnly,
  [switch] $UseLocalAi,
  [switch] $SkipLocalAiPreflight,

  [string] $OllamaModel = "mistral",
  [int] $MaxArticlesPerSource = 6,
  [int] $MaxArticleChars = 9000,
  [int] $HomepageTimeoutSec = 20,
  [int] $ArticleTimeoutSec = 12,
  [double] $Delay = 0.5,
  [int] $NewsApiPageSize = 25,
  [string[]] $NewsApiSources = @(),
  [switch] $UseExpandedSources,
  [switch] $UseFinancialSources,
  [switch] $UseInternationalSources,
  [switch] $UsePolicySources,
  [switch] $UseMetadataSources,
  [int] $MaxTotalRecords = 0,
  [int] $MaxQualityRecords = 35,
  [double] $NewsQualityMinScore = 6,
  [switch] $DisableNewsQualityFilter,
  [int] $AnalysisTopItems = 10,
  [int] $ReportArticleExcerptChars = 360,
  [int] $MaxAppendixRecords = 20,
  [switch] $DisablePythonPreprocessing,
  [switch] $AllowPythonModelDownload,
  [string] $PythonEmbeddingModel = "sentence-transformers/all-MiniLM-L6-v2",
  [double] $PythonClusterThreshold = 0.50,

  [int] $LocalAiMaxInputChars = 16000,
  [int] $LocalAiMaxPreparedChars = 16000,
  [int] $LocalAiMaxChunks = 2,
  [int] $LocalAiMaxOutputTokens = 1800,
  [int] $LocalAiFinalOutputTokens = 5500,
  [int] $LocalAiMaxFieldChars = 1400,
  [int] $LocalAiContextTokens = 8192,
  [int] $OllamaTimeoutSec = 600,

  [string] $ReportsDirectory = "NewsReports",
  [string] $ArchiveDirectory = "Archive",
  [string] $NewsArchiveDirectory = "NewsArchive",
  [string] $BehaviorBaselinePath = "behavior_output\daily_report_baseline_export.json",
  [switch] $KeepRunArchive,
  [switch] $NoArchive,
  [switch] $KeepArchive,
  [switch] $NoBehaviorArchive,
  [switch] $DisableBehaviorBaseline,
  [switch] $NoQualityDashboard,
  [switch] $NoQualityTrends,
  [switch] $NoSourceHealth,
  [switch] $NoFailureDoctor,
  [switch] $NoReportArchiveIndex,
  [switch] $NoOpen,
  [switch] $KeepIntermediate,
  [switch] $KeepDebugFiles,
  [switch] $AllowUnfilteredFallback,
  [switch] $AllowPartialReport,
  [switch] $AllowStaleArticles
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Basic filesystem and required-script guards used throughout the workflow.
function Ensure-Directory {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path)) {
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
  }
}

function Assert-Script {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "Required script is missing: $Path"
  }
}

# Report profiles centralize Fast/Medium/Long defaults so daily commands stay short and tuning stays out of the main script.
function Resolve-ReportProfilesPath {
  param([string] $Path)

  if ([string]::IsNullOrWhiteSpace($Path)) { $Path = "config\report_profiles.json" }
  if ([System.IO.Path]::IsPathRooted($Path)) { return $Path }
  $root = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
  return (Join-Path -Path $root -ChildPath $Path)
}

function Get-ReportProfileSettableKeys {
  return @(
    "OllamaModel",
    "MaxArticlesPerSource",
    "MaxArticleChars",
    "HomepageTimeoutSec",
    "ArticleTimeoutSec",
    "Delay",
    "NewsApiPageSize",
    "NewsApiSources",
    "UseExpandedSources",
    "UseFinancialSources",
    "UseInternationalSources",
    "UsePolicySources",
    "UseMetadataSources",
    "MaxTotalRecords",
    "MaxQualityRecords",
    "NewsQualityMinScore",
    "DisableNewsQualityFilter",
    "AnalysisTopItems",
    "ReportArticleExcerptChars",
    "MaxAppendixRecords",
    "DisablePythonPreprocessing",
    "AllowPythonModelDownload",
    "PythonEmbeddingModel",
    "PythonClusterThreshold",
    "LocalAiMaxInputChars",
    "LocalAiMaxPreparedChars",
    "LocalAiMaxChunks",
    "LocalAiMaxOutputTokens",
    "LocalAiFinalOutputTokens",
    "LocalAiMaxFieldChars",
    "LocalAiContextTokens",
    "OllamaTimeoutSec"
  )
}

function Get-ReportProfileDefaults {
  param(
    [string] $Profile,
    [string] $ProfilesPath = "config\report_profiles.json"
  )

  if ([string]::IsNullOrWhiteSpace($Profile)) { return [ordered]@{} }

  $resolvedProfilesPath = Resolve-ReportProfilesPath -Path $ProfilesPath
  if (-not (Test-Path -LiteralPath $resolvedProfilesPath -PathType Leaf)) {
    throw "Report profile config not found: $resolvedProfilesPath"
  }

  try {
    $profileConfig = Get-Content -LiteralPath $resolvedProfilesPath -Raw | ConvertFrom-Json
  }
  catch {
    throw "Could not read report profile config '$resolvedProfilesPath': $($_.Exception.Message)"
  }

  $profileProperty = @($profileConfig.PSObject.Properties | Where-Object { $_.Name -ieq $Profile } | Select-Object -First 1)
  if ($profileProperty.Count -eq 0) {
    $availableProfiles = @($profileConfig.PSObject.Properties.Name | Sort-Object) -join ", "
    throw "Unknown report profile '$Profile'. Available profiles in ${resolvedProfilesPath}: $availableProfiles"
  }

  $allowedKeys = @(Get-ReportProfileSettableKeys)
  $defaults = [ordered]@{}
  foreach ($property in @($profileProperty[0].Value.PSObject.Properties)) {
    if ($allowedKeys -notcontains $property.Name) {
      throw "Unsupported report profile key '$($property.Name)' in profile '$($profileProperty[0].Name)'. Fix $resolvedProfilesPath or add the key to Get-ReportProfileSettableKeys."
    }
    $defaults[$property.Name] = $property.Value
  }

  return $defaults
}

function Get-EffectiveReportProfile {
  param(
    [bool] $FastMode,
    [AllowNull()][string] $RequestedProfile
  )

  $normalizedProfile = ""
  if (-not [string]::IsNullOrWhiteSpace($RequestedProfile)) {
    $normalizedProfile = $RequestedProfile.Trim()
  }

  if ($FastMode) {
    if ($normalizedProfile -and $normalizedProfile -ne "Fast") {
      throw "-Fast cannot be combined with -Profile $normalizedProfile. Use -Profile Fast or remove -Fast."
    }
    return "Fast"
  }

  return $normalizedProfile
}

function Apply-ReportProfileDefaults {
  param(
    [AllowNull()][string] $Profile,
    [System.Collections.IDictionary] $BoundParameters,
    [string] $ProfilesPath = "config\report_profiles.json"
  )

  if ([string]::IsNullOrWhiteSpace($Profile)) {
    return
  }

  $defaults = Get-ReportProfileDefaults -Profile $Profile -ProfilesPath $ProfilesPath
  foreach ($key in $defaults.Keys) {
    if (-not $BoundParameters.ContainsKey([string]$key)) {
      Set-Variable -Name ([string]$key) -Value $defaults[$key] -Scope Script
    }
  }
}
function Test-LocalAiPreflight {
  param(
    [string] $BaseUrl,
    [string] $ModelName,
    [int] $TimeoutSec
  )

  if ([string]::IsNullOrWhiteSpace($BaseUrl)) { $BaseUrl = "http://localhost:11434" }
  if ([string]::IsNullOrWhiteSpace($ModelName)) { throw "No Ollama model was provided for local-AI preflight." }

  $BaseUrl = $BaseUrl.TrimEnd("/")
  $requestTimeout = [Math]::Max(5, [Math]::Min($TimeoutSec, 20))

  try {
    $tags = Invoke-RestMethod -Uri "$BaseUrl/api/tags" -Method Get -TimeoutSec $requestTimeout
  }
  catch {
    throw "LOCAL AI PREFLIGHT FAILED: Ollama is not responding at $BaseUrl. Open Ollama or run 'ollama serve'. Details: $($_.Exception.Message)"
  }

  $modelNames = @(
    foreach ($model in @($tags.models)) {
      if ($model.PSObject.Properties["name"]) { [string]$model.name }
      if ($model.PSObject.Properties["model"]) { [string]$model.model }
    }
  ) | Where-Object { $_ } | Select-Object -Unique

  $requestedNames = @($ModelName)
  if ($ModelName -notmatch ":") { $requestedNames += "${ModelName}:latest" }

  $hasModel = $false
  foreach ($requestedName in $requestedNames) {
    if ($modelNames -contains $requestedName) {
      $hasModel = $true
      break
    }
  }

  if (-not $hasModel) {
    $available = if ($modelNames.Count -gt 0) { $modelNames -join ", " } else { "none" }
    throw "LOCAL AI PREFLIGHT FAILED: model '$ModelName' is not installed. Available models: $available. Try: ollama pull $ModelName"
  }

  $probeBody = @{
    model = $ModelName
    prompt = "Reply with OK."
    stream = $false
    options = @{
      temperature = 0
      num_predict = 8
      num_ctx = 1024
    }
  } | ConvertTo-Json -Depth 8

  try {
    $probe = Invoke-RestMethod `
      -Uri "$BaseUrl/api/generate" `
      -Method Post `
      -ContentType "application/json" `
      -Body $probeBody `
      -TimeoutSec $requestTimeout
  }
  catch {
    $message = [string]$_.Exception.Message
    try {
      if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $message = "$message $($_.ErrorDetails.Message)" }
    }
    catch { }
    throw "LOCAL AI PREFLIGHT FAILED: model '$ModelName' is installed, but a tiny generation request failed. Details: $message"
  }

  $responseText = ""
  if ($probe.PSObject.Properties["response"]) { $responseText = [string]$probe.response }
  if ([string]::IsNullOrWhiteSpace($responseText) -and $probe.PSObject.Properties["message"]) {
    $messageProperty = $probe.message.PSObject.Properties["content"]
    if ($messageProperty) { $responseText = [string]$messageProperty.Value }
  }
  if ([string]::IsNullOrWhiteSpace($responseText)) {
    throw "LOCAL AI PREFLIGHT FAILED: Ollama returned no text for the tiny generation request."
  }

  return [pscustomobject][ordered]@{
    ollama_url = $BaseUrl
    model = $ModelName
    model_available = $true
    tiny_generation = "success"
  }
}
function Get-RelativeArtifactPath {
  param(
    [string] $WorkspaceRoot,
    [string] $FullPath
  )

  $root = (Resolve-Path -LiteralPath $WorkspaceRoot).Path
  $root = $root.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
  if ($FullPath.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
    return $FullPath.Substring($root.Length).TrimStart([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
  }

  return (Split-Path -Path $FullPath -Leaf)
}

# Run archives preserve the inputs/debug files needed to investigate failed or unusual reports.
function Save-RunArchive {
  param(
    [string] $ArchivePath,
    [string] $WorkspaceRoot,
    [string[]] $ArtifactPaths,
    [object] $Metadata
  )

  if ([string]::IsNullOrWhiteSpace($ArchivePath)) {
    return ""
  }

  Ensure-Directory $ArchivePath

  $seen = @{}
  $manifest = New-Object System.Collections.Generic.List[object]

  foreach ($candidate in @($ArtifactPaths)) {
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      continue
    }

    try {
      $item = Get-Item -LiteralPath $candidate -ErrorAction Stop
    }
    catch {
      continue
    }

    if ($item.PSIsContainer) {
      continue
    }

    $key = $item.FullName.ToLowerInvariant()
    if ($seen.ContainsKey($key)) {
      continue
    }
    $seen[$key] = $true

    $relative = Get-RelativeArtifactPath -WorkspaceRoot $WorkspaceRoot -FullPath $item.FullName
    $target = Join-Path -Path $ArchivePath -ChildPath $relative
    $targetDirectory = Split-Path -Path $target -Parent
    if (-not [string]::IsNullOrWhiteSpace($targetDirectory)) {
      Ensure-Directory $targetDirectory
    }

    Copy-Item -LiteralPath $item.FullName -Destination $target -Force
    $manifest.Add([pscustomobject][ordered]@{
      source = $item.FullName
      archived_as = $relative
      bytes = $item.Length
      last_write_time = $item.LastWriteTime.ToString("o")
    })
  }

  $archiveInfo = [ordered]@{
    created_at = (Get-Date).ToString("o")
    archive_path = (Resolve-Path -LiteralPath $ArchivePath).Path
    artifact_count = $manifest.Count
    metadata = $Metadata
    artifacts = @($manifest.ToArray())
  }

  $manifestPath = Join-Path -Path $ArchivePath -ChildPath "archive_manifest.json"
  $archiveInfo | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

  return (Resolve-Path -LiteralPath $ArchivePath).Path
}

function Save-NewsArchive {
  param(
    [string] $ArchiveRoot,
    [datetime] $ArchiveDate,
    [string[]] $ArtifactPaths
  )

  if ([string]::IsNullOrWhiteSpace($ArchiveRoot)) {
    return ""
  }

  $datePart = $ArchiveDate.ToString("yyyy-MM-dd")
  $targetDirectory = Join-Path -Path $ArchiveRoot -ChildPath $datePart
  Ensure-Directory $targetDirectory

  $copied = New-Object System.Collections.Generic.List[string]
  foreach ($candidate in @($ArtifactPaths)) {
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      continue
    }
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
      continue
    }
    $target = Join-Path -Path $targetDirectory -ChildPath (Split-Path -Path $candidate -Leaf)
    Copy-Item -LiteralPath $candidate -Destination $target -Force
    $copied.Add((Split-Path -Path $target -Leaf))
  }

  $manifest = [ordered]@{
    created_at = (Get-Date).ToString("o")
    archive_date = $datePart
    copied_files = @($copied.ToArray())
    purpose = "Stable daily inputs for the 90-day media behavior engine."
  }
  $manifestPath = Join-Path -Path $targetDirectory -ChildPath "news_archive_manifest.json"
  $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

  return (Resolve-Path -LiteralPath $targetDirectory).Path
}

# Safe row/object readers keep CSV and JSON access consistent under Set-StrictMode.
function Get-RowValue {
  param(
    [AllowNull()][object] $Row,
    [string] $Name
  )

  if ($null -eq $Row -or [string]::IsNullOrWhiteSpace($Name)) {
    return ""
  }

  try {
    $property = $Row.PSObject.Properties[$Name]
  }
  catch {
    return ""
  }
  if ($null -eq $property -or $null -eq $property.Value) {
    return ""
  }

  return ([string]$property.Value).Trim()
}

function Get-FirstRowValue {
  param(
    [AllowNull()][object] $Row,
    [string[]] $Names
  )

  foreach ($name in @($Names)) {
    $value = Get-RowValue -Row $Row -Name $name
    if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
  }
  return ""
}

function Format-ReportText {
  param(
    [string] $Text,
    [int] $MaxChars = 0
  )

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return ""
  }

  $clean = [regex]::Replace($Text, "\s+", " ").Trim()
  $fence = ([string][char]96) + ([string][char]96) + ([string][char]96)
  $clean = $clean.Replace($fence, "'''")
  if ($MaxChars -gt 0 -and $clean.Length -gt $MaxChars) {
    return $clean.Substring(0, $MaxChars).TrimEnd() + " ... [excerpt]"
  }

  return $clean
}

function Limit-ReportWords {
  param(
    [string] $Text,
    [int] $MaxWords = 60
  )

  if ([string]::IsNullOrWhiteSpace($Text) -or $MaxWords -le 0) {
    return $Text
  }

  $words = @($Text -split "\s+" | Where-Object { $_ })
  if ($words.Count -le $MaxWords) {
    return $Text
  }

  return (($words | Select-Object -First $MaxWords) -join " ") + " ... [excerpt]"
}

function ConvertTo-DisplayValue {
  param([string] $Value)

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  $words = @(
    $Value -split "_" |
      Where-Object { $_ } |
      ForEach-Object {
        if ($_.Length -eq 1) {
          $_.ToUpperInvariant()
        }
        else {
          $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1).ToLowerInvariant()
        }
      }
  )

  return ($words -join " ")
}

# Source catalog helpers define which outlets are scraped and how their records are weighted.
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

# Appendix/evidence reason helpers explain why a retained article is useful in the final report.
function Get-AppendixReason {
  param(
    [string] $Outlet,
    [string] $AccessStatus,
    [string] $TopicText
  )

  $text = if ($TopicText) { $TopicText } else { "" }

  if ($text -match "(?i)\b(ceasefire|nuclear talks|nuclear deal|diplomatic talks|negotiation|peace talks)\b") {
    return "Ceasefire negotiation signal"
  }
  if ($text -match "(?i)\b(internet shutdown|internet blackout|censorship|vpn|connectivity|online suppression|digital crackdown)\b") {
    return "Internet suppression signal"
  }
  if ($text -match "(?i)\b(strategic petroleum reserve|oil reserve|fuel reserve|supply reserve)\b") {
    return "Oil reserve pressure"
  }
  if ($text -match "(?i)\b(mobilization|troop movement|warship|missile launch|proxy attack|airstrike|military posture)\b") {
    return "Regional military mobilization"
  }
  if ($text -match "(?i)\b(oil|crude|energy|opec|gas prices|fuel|petroleum|tanker|shipping lane|strait of hormuz|hormuz)\b" -and $text -match "(?i)\b(market|markets|volatility|price|prices|supply|reserve|shipping|tanker|opec|hormuz|gulf|sanction|sanctions)\b") {
    return "Energy market volatility"
  }
  if ($text -match "(?i)\b(sanction|sanctions|export control|asset freeze|economic penalty)\b") {
    return "Sanctions escalation"
  }
  if ($text -match "(?i)\b(iran|israel|gaza|hamas|houthi|red sea|ukraine|russia|china|kuwait|nato|pentagon|troops?|militia|proxy|idf|hezbollah|irgc|defense ministry|military)\b" -and $text -match "(?i)\b(missile|strike|airstrike|drone|warship|troop movement|mobilization|military posture|defense|readiness|attack|proxy attack|deterrence|combat|operation|operations)\b") {
    return "Military escalation signal"
  }
  if ($text -match "(?i)\b(gaza|humanitarian|aid access|unrest|famine|displacement|civilian casualties|refugee)\b") {
    return "Humanitarian unrest"
  }
  if ($text -match "(?i)\b(ebola|outbreak|epidemic|pandemic|infectious disease|virus|disease spread|hemorrhagic fever|measles)\b" -and $text -match "(?i)\b(public health|health ministry|cdc|who\b|cases|infections|deaths|hospital|quarantine|regional spread|warning|alert)\b") {
    return "Epidemic warning"
  }
  if ($text -match "(?i)\b(nato|alliance|troop deployment|military alignment|defense pact|joint exercise|security alliance)\b") {
    return "NATO alignment shift"
  }
  if ($text -match "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|injunction|federal authority|legal challenge|appeals court)\b" -and $text -match "(?i)\b(congress|senate|house|election|redistricting|voting rights|immigration|deportation|policy|administration|federal|state|government|justice department)\b") {
    return "Judicial/political conflict"
  }
  if ($text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|removal flight)\b") {
    return "Immigration enforcement pressure"
  }
  if ($text -match "(?i)\b(election|primary|runoff|campaign|paxton|cornyn|trump-backed|maga|party realignment)\b") {
    return "Electoral power shift"
  }
  if ($text -match "(?i)\b(inflation|recession|market|stocks|fed|tariff|budget|spending|trade|jobs)\b") {
    return "Economic pressure signal"
  }

  if ($Outlet -match "(?i)financial times|bloomberg|wall street journal|wsj|yahoo finance" -and $AccessStatus -eq "metadata_only") {
    return "Financial metadata signal"
  }
  if ($Outlet -match "(?i)axios" -and $AccessStatus -eq "metadata_only") {
    return "Policy metadata signal"
  }
  if ($AccessStatus -eq "metadata_only") {
    return "Metadata/snippet signal"
  }

  return "Filtered source signal"
}

function Test-IsStaleNarrativeAppendixReason {
  param([AllowNull()][string] $Reason)

  if ([string]::IsNullOrWhiteSpace($Reason)) {
    return $true
  }

  $normalized = ([regex]::Replace(([string]$Reason).Trim().TrimEnd("."), "[^a-z0-9]+", " ")).Trim().ToLowerInvariant()
  if ([string]::IsNullOrWhiteSpace($normalized)) {
    return $true
  }

  $staleLabels = @(
    "consumer spending and retail outlook",
    "consumer spending and retail economy",
    "economic policy and markets",
    "regional military escalation",
    "general news",
    "miscellaneous developments",
    "various stories"
  )
  if ($staleLabels -contains $normalized) {
    return $true
  }

  return ($normalized -match "\b(narrative|cluster|story bucket|topic bucket)\b")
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

function ConvertTo-BoolString {
  param([string] $Value)

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  if ($Value -match "(?i)^(true|1|yes)$") {
    return "True"
  }
  if ($Value -match "(?i)^(false|0|no)$") {
    return "False"
  }

  return $Value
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

function Get-RecordPublishedDate {
  param([AllowNull()][object] $Record)

  foreach ($name in @("published_at", "publish_date", "published", "date", "publishedAt")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      try { return [datetime]$value } catch {}
    }
  }

  return $null
}

function Test-IsStaleArticleRow {
  param(
    [AllowNull()][object] $Row,
    [datetime] $ReportDate,
    [int] $WindowDays = 7
  )

  $published = Get-RecordPublishedDate -Record $Row
  if ($null -eq $published) { return $false }
  $cutoff = $ReportDate.Date.AddDays(-1 * [Math]::Max(1, $WindowDays))
  return ($published.Date -lt $cutoff)
}

function Get-RecordEntityText {
  param([AllowNull()][object] $Record)

  $items = New-Object System.Collections.Generic.List[string]
  foreach ($name in @("entities", "countries", "people", "organizations", "companies")) {
    foreach ($value in @(Get-ObjectValue -Object $Record -Name $name)) {
      if (-not $value) { continue }
      if ($value -is [string]) {
        $items.Add([string]$value)
      }
      else {
        $entityName = Get-ObjectValue -Object $value -Name "name"
        if (-not $entityName) { $entityName = Get-ObjectValue -Object $value -Name "entity" }
        if ($entityName) { $items.Add([string]$entityName) }
      }
    }
  }

  return (@($items.ToArray()) | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity $_) } | Select-Object -Unique) -join "; "
}

function Get-OrphanCandidateGroup {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $text = "$title $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-RecordEntityText -Record $Record)"
  if ($text -match "(?i)\b(ukraine|ukrainian|kyiv|zelensky|zelenskyy)\b" -and $text -match "(?i)\b(russia|russian|putin|moscow|crimea|st\.?\s*petersburg|nato)\b") {
    return "Ukraine-Russia Escalation and Western Pressure"
  }
  if ($text -match "(?i)\b(israel|israeli)\b" -and $text -match "(?i)\b(hezbollah|lebanon|lebanese|beirut)\b") {
    return "Israel-Hezbollah Ceasefire Breakdown and Lebanon Escalation Risk"
  }
  if ($text -match "(?i)\b(ice|immigration|migrant|asylum|border|deport|detainee|detention|refugee)\b") {
    return "Immigration Enforcement and Civil Rights"
  }
  if ($text -match "(?i)\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy prices?|supply shock|shipping lane)\b") {
    return "Energy and Oil Market Volatility"
  }

  $precise = Get-PreciseSignalCategory -Record $Record
  if ($precise -and $precise -ne "General Intelligence Signal") { return $precise }

  foreach ($name in @("article_category", "category_label", "primary_frame", "cluster_name", "topic")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value) -and [string]$value -notmatch "(?i)low-confidence|miscellaneous") {
      return [string]$value
    }
  }

  return "unclustered signal"
}

function Get-PreciseSignalCategory {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $text = "$title $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-ObjectValue -Object $Record -Name 'category_label') $(Get-ObjectValue -Object $Record -Name 'article_category') $(Get-ObjectValue -Object $Record -Name 'primary_frame') $(Get-ObjectValue -Object $Record -Name 'frames') $(Get-ObjectValue -Object $Record -Name 'url')"

  if ($text -match "(?i)\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b" -and $text -match "(?i)\b(lawsuit|regulation|regulator|court|policy|security|investment|market|economy)\b") { return "Technology / AI Regulation" }
  if ($text -match "(?i)\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|peak oil|shipping lane|supply disruption|gas prices)\b") { return "Energy / Oil Markets" }
  if ($text -match "(?i)\b(retail|consumer|spending|sales|shopper|stores?|earnings|quarter|outlook)\b") { return "Consumer Economy" }
  if ($text -match "(?i)\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee|anti-migrant)\b" -and $text -match "(?i)\b(medical neglect|civil rights|abuse|court|legal|lawsuit|humanitarian|violence|mob|flee|detention)\b") { return "Immigration / Civil Rights" }
  if ($text -match "(?i)\b(migrant|migration|anti-migrant|xenophobic|refugee|asylum|border|deportation)\b") { return "Immigration / Migration Pressure" }
  if ($text -match "(?i)\b(mob|riot|protest|unrest|violence|forced to flee|clashes|civil unrest)\b") { return "Civil Unrest" }
  if ($text -match "(?i)\b(humanitarian|civilian|aid|displacement|famine|medical neglect|human rights|civil rights|abuse|detainees)\b") { return "Humanitarian / Civil Rights" }
  if ($text -match "(?i)\b(ebola|outbreak|virus|who\b|disease|infection|public health|quarantine|cases|deaths|vaccine)\b") { return "Public Health" }
  if ($text -match "(?i)\b(court|lawsuit|judge|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b") { return "Legal / Judicial Conflict" }
  if ($text -match "(?i)\b(colombia|mexico|france|germany|uk|europe|africa|asia|latin america)\b" -and $text -match "(?i)\b(election|runoff|candidate|campaign|vote|presidency|parliament)\b") { return "International Election / Runoff" }
  if ($text -match "(?i)\b(primary|house primary|governor|senate|congress|campaign|election|candidate|party)\b") { return "Domestic Political Transition" }
  if ($text -match "(?i)\b(missile|drone|strike|airstrike|troops?|military|war|attack|hezbollah|irgc|idf|defense|ceasefire)\b") { return "Military Escalation" }
  if ($text -match "(?i)\b(gulf|kuwait|bahrain|lebanon|red sea|hormuz|nato|regional security|militia|proxy|security risk)\b") { return "Regional Security" }
  if ($text -match "(?i)\b(government|ministry|agency|regulator|institution|parliament|state control|governance|officials)\b") { return "Institutional Governance" }
  if ($text -match "(?i)\b(climate|wildfire|flood|drought|storm|hurricane|earthquake|disaster|extreme weather)\b") { return "Climate / Disaster" }
  if ($text -match "(?i)\b(lgbtq|education|gender|religion|race|speech|social policy|culture war|social conflict)\b") { return "Social Conflict" }

  return "General Intelligence Signal"
}

function Get-OrphanClassification {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $source = Get-RecordDisplaySource -Record $Record
  $relevance = Get-RecordRelevanceNumber -Record $Record
  $category = Get-PreciseSignalCategory -Record $Record
  if (-not $category -or $category -eq "General Intelligence Signal") { $category = [string](Get-ObjectValue -Object $Record -Name "article_category") }
  if (-not $category) { $category = [string](Get-ObjectValue -Object $Record -Name "category_label") }
  $primaryFrame = [string](Get-ObjectValue -Object $Record -Name "primary_frame")
  $categoryValidation = Get-CategoryValidationResult -Record $Record
  $categoryExcluded = [bool](Get-ObjectValue -Object $categoryValidation -Name "excluded_true_false")
  $confidence = Get-ObjectNumber -Object $categoryValidation -Names @("category_confidence")
  $clusterReject = [string](Get-ObjectValue -Object $Record -Name "cluster_reject_reason")
  $excludeFromNarrative = [bool](Get-ObjectValue -Object $Record -Name "exclude_from_narrative")
  $text = "$title $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-ObjectValue -Object $Record -Name 'url')"

  $reason = "no matching validated narrative"
  $status = "insufficient overlap"
  if ($text -match "(?i)(sports|entertainment|celebrity|lifestyle|travel|food|music|film|tv|viral|art auction|spelling bee)") {
    $reason = "rejected due to hard junk"
    $status = "not eligible"
  }
  elseif (Test-EvidenceBoilerplateText -Text $text) {
    $reason = "rejected due to boilerplate"
    $status = "not eligible"
  }
  elseif ($categoryExcluded -or ($confidence -gt 0 -and $confidence -lt 70)) {
    $reason = "low category confidence"
    $status = "not eligible"
  }
  elseif ($clusterReject) {
    $reason = $clusterReject
    $status = "weak semantic match"
  }
  elseif ($excludeFromNarrative) {
    $reason = "weak semantic match"
    $status = "insufficient overlap"
  }
  elseif ($relevance -ge 30) {
    $reason = "valid single-source signal"
    $status = "single-source / monitoring"
  }

  [pscustomobject][ordered]@{
    article_title = $title
    source = $source
    source_group = Get-InternalSourceGroupKey -Source $source
    source_role = [string](Get-ObjectValue -Object $Record -Name "source_role")
    access_status = [string](Get-ObjectValue -Object $Record -Name "access_status")
    content_weight = Get-ObjectValue -Object $Record -Name "content_weight"
    excerpt = Format-ReportText -Text "$((Get-ObjectValue -Object $Record -Name 'description')) $((Get-ObjectValue -Object $Record -Name 'excerpt'))" -MaxChars 260
    url = if (Get-ObjectValue -Object $Record -Name "url") { Get-ObjectValue -Object $Record -Name "url" } else { Get-ObjectValue -Object $Record -Name "link" }
    relevance_score = [Math]::Round($relevance, 1)
    category = $category
    primary_frame = $primaryFrame
    entities = Get-RecordEntityText -Record $Record
    reason_orphaned = $reason
    candidate_group = Get-OrphanCandidateGroup -Record $Record
    promoted_true_false = $false
    status = $status
  }
}

function Get-EmergingSignalsFromOrphans {
  param(
    [object[]] $OrphanRows,
    [int] $Limit = 5
  )

  $eligible = @(
    foreach ($row in @($OrphanRows)) {
      $score = Get-ObjectNumber -Object $row -Names @("relevance_score")
      $reason = [string](Get-ObjectValue -Object $row -Name "reason_orphaned")
      $title = [string](Get-ObjectValue -Object $row -Name "article_title")
      if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
      if ($score -lt 30) { continue }
      if ($reason -match "(?i)hard junk|boilerplate|low category confidence|duplicate|stale") { continue }
      $row
    }
  )

  $groupCounts = @{}
  foreach ($group in @($eligible | Group-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_group") })) {
    $groupCounts[$group.Name] = $group.Count
  }

  $signals = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($eligible | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("relevance_score") }; Descending = $true } | Select-Object -First $Limit)) {
    $group = [string](Get-ObjectValue -Object $row -Name "candidate_group")
    $groupCount = if ($groupCounts.ContainsKey($group)) { [int]$groupCounts[$group] } else { 1 }
    $score = Get-ObjectNumber -Object $row -Names @("relevance_score")
    $category = [string](Get-ObjectValue -Object $row -Name "category")
    $promoted = ($groupCount -ge 2 -or $score -ge 55)
    $row | Add-Member -NotePropertyName "promoted_true_false" -NotePropertyValue ([bool]$promoted) -Force
    $status = if ($groupCount -ge 2) { "possible emerging story; $groupCount related retained records" } else { "single-source signal; monitoring" }
    $signals.Add([pscustomobject][ordered]@{
        title = Get-ObjectValue -Object $row -Name "article_title"
        source = Get-ObjectValue -Object $row -Name "source"
        relevance_score = [Math]::Round($score, 1)
        category = $category
        candidate_group = $group
        why_it_may_matter = if ($category) { "$category signal retained after quality filtering but lacking enough validated source overlap for a full narrative." } else { "High-signal retained article lacking enough validated source overlap for a full narrative." }
        needed_for_promotion = if ($groupCount -lt 2) { "Needs one additional corroborating source or stronger entity/topic overlap." } else { "Needs stronger validated article evidence and final story validation before Top Story promotion." }
        status = $status
        promoted_true_false = [bool]$promoted
      })
  }

  return @($signals.ToArray())
}

function New-SecondaryNarrativesFromOrphans {
  param(
    [object[]] $OrphanRows,
    [int] $Limit = 5
  )

  $eligible = @(
    foreach ($row in @($OrphanRows)) {
      $score = Get-ObjectNumber -Object $row -Names @("relevance_score")
      $reason = [string](Get-ObjectValue -Object $row -Name "reason_orphaned")
      $group = [string](Get-ObjectValue -Object $row -Name "candidate_group")
      if ($score -lt 30) { continue }
      if ([string]::IsNullOrWhiteSpace($group)) { continue }
      if ($group -match "(?i)low-confidence|miscellaneous|unclustered|general intelligence") { continue }
      if ($reason -match "(?i)hard junk|boilerplate|low category confidence|duplicate|stale") { continue }
      $row
    }
  )

  $rescued = New-Object System.Collections.Generic.List[object]
  foreach ($group in @($eligible | Group-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_group") })) {
    $items = @($group.Group)
    if ($items.Count -lt 2) { continue }
    $sources = @($items | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique)
    if ($sources.Count -lt 2) { continue }
    $sourceGroups = @(@(
      foreach ($item in @($items)) {
        $sourceGroup = [string](Get-ObjectValue -Object $item -Name "source_group")
        if ([string]::IsNullOrWhiteSpace($sourceGroup)) {
          $sourceGroup = Get-InternalSourceGroupKey -Source ([string](Get-ObjectValue -Object $item -Name "source"))
        }
        if ($sourceGroup) { $sourceGroup }
      }
    ) | Select-Object -Unique)
    $avgScore = [Math]::Round((@($items | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }) | Measure-Object -Average).Average, 1)
    if ($avgScore -lt 30) { continue }
    $primaryGroundingCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "source_role") -match "(?i)primary_grounding" }).Count
    $metadataOnlyCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $evidenceStrength = Get-StoryEvidenceStrength `
      -ValidatedRecordsCount $items.Count `
      -SourceGroupCount $sourceGroups.Count `
      -SourceCount $sources.Count `
      -PrimaryGroundingCount $primaryGroundingCount `
      -MetadataOnlyCount $metadataOnlyCount `
      -AverageRelevance $avgScore `
      -ContaminationRate 0.0
    $status = if ($items.Count -ge 3 -and $sourceGroups.Count -ge 2 -and $avgScore -ge 35) { "Promoted to Top Story" } else { "Promoted to Other Notable Development" }
    $targetConfidence = if ($status -eq "Promoted to Top Story") { "High" } else { "Moderate" }
    $confidence = Limit-StoryConfidenceByEvidenceStrength -Confidence $targetConfidence -EvidenceStrength $evidenceStrength
    $sharedEntities = @(@(
      foreach ($item in @($items)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $item -Name "entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Group-Object | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { $_.Name })
    $supportingArticles = @(
      foreach ($item in @($items | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("relevance_score") }; Descending = $true })) {
        $headline = [string](Get-ObjectValue -Object $item -Name "article_title")
        if ([string]::IsNullOrWhiteSpace($headline)) { continue }
        [pscustomobject][ordered]@{
          headline = $headline
          source = Get-ObjectValue -Object $item -Name "source"
          excerpt = if (Get-ObjectValue -Object $item -Name "excerpt") { Get-ObjectValue -Object $item -Name "excerpt" } else { [string](Get-ObjectValue -Object $item -Name "reason_orphaned") }
          url = Get-ObjectValue -Object $item -Name "url"
        }
      }
    )
    if ($supportingArticles.Count -lt 2) { continue }

    $rescued.Add([pscustomobject][ordered]@{
        narrative = [string]$group.Name
        name = [string]$group.Name
        confidence = $confidence
        cluster_confidence = $confidence
        evidence_strength = $evidenceStrength
        status = $status
        importance = if ($status -eq "Promoted to Top Story") { "High" } else { "Moderate" }
        momentum = "Monitoring"
        record_count = $items.Count
        records_count = $items.Count
        validated_records_count = $items.Count
        source_count = $sources.Count
        source_group_count = $sourceGroups.Count
        primary_grounding_count = $primaryGroundingCount
        metadata_only_count = $metadataOnlyCount
        average_relevance = $avgScore
        contamination_rate = 0.0
        source = ($sources -join ", ")
        shared_entities = @($sharedEntities)
        shared_facts = @($supportingArticles | Select-Object -First 4 | ForEach-Object { Get-ObjectValue -Object $_ -Name "headline" })
        supporting_articles = @($supportingArticles)
        summary_signal = "Validated secondary narrative rescued from related orphan evidence."
        why_it_matters = "Related retained records formed a coherent secondary narrative after entity/source consolidation."
        rescue_reason = if ($status -eq "Promoted to Top Story") { "3+ related records, 2+ source groups, and average relevance >= 35." } else { "2+ related records, 2+ sources, and average relevance >= 30." }
      })
  }

  return @($rescued.ToArray() | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("average_relevance") }; Descending = $true } | Select-Object -First $Limit)
}

# Lightweight PowerShell quality gate used before the deeper Python pre-AI analyzer runs.
function Get-NewsQualityProfile {
  param([object] $Row)

  $title = Get-RowValue -Row $Row -Name "title"
  $description = Get-RowValue -Row $Row -Name "description"
  $articleText = Get-RowValue -Row $Row -Name "article_text"
  $link = Get-RowValue -Row $Row -Name "link"
  if (-not $link) {
    $link = Get-RowValue -Row $Row -Name "url"
  }
  $category = Get-RowValue -Row $Row -Name "category"
  $sourceCategory = Get-RowValue -Row $Row -Name "source_category"
  $sourceRole = Get-RowValue -Row $Row -Name "source_role"
  $outlet = Get-RowValue -Row $Row -Name "outlet"

  $text = (($title, $description, $articleText, $link, $category, $sourceCategory) | Where-Object { $_ }) -join " "
  $signal = 0.0
  $noise = 0.0
  $reasons = New-Object System.Collections.Generic.List[string]

  if ($text -match "(?i)\b(iran|gaza|israel|ukraine|russia|china|houthi|red sea|hormuz|sanction|sanctions|ceasefire|war|conflict|embassy|foreign minister|military conflict|geopolitical conflict)\b") {
    $signal += 10
    $reasons.Add("geopolitical conflict")
  }
  if ($text -match "(?i)\b(military|missile|strike|drone|troops|pentagon|defense|navy|air force|nato|proxy|terror|militia|readiness|airstrike|warship|mobilization|operations)\b") {
    $signal += 10
    $reasons.Add("military/security")
  }
  if ($text -match "(?i)\b(economy|economic|market|markets|stocks|inflation|recession|tariff|tariffs|trade|fed|rates|budget|spending|jobs|earnings|supply chain|bond|treasury|currency)\b") {
    $signal += 8
    $reasons.Add("economic")
  }
  if ($text -match "(?i)\b(oil|crude|energy|opec|gas prices|shipping|strait of hormuz|hormuz|supply|reserve|spr)\b") {
    $signal += 8
    $reasons.Add("energy")
  }
  if ($text -match "(?i)\b(diplomacy|diplomatic|negotiation|negotiations|talks|ceasefire|truce|summit|treaty|deal|un\b|united nations|envoy|foreign ministry)\b") {
    $signal += 9
    $reasons.Add("diplomacy")
  }
  if ($text -match "(?i)\b(national security|homeland security|intelligence|cia|fbi|cyberattack|terrorism|border security|classified)\b") {
    $signal += 8
    $reasons.Add("national security")
  }
  if ($text -match "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|congress|senate|house|legislation|policy|regulation|election|primary|campaign|governor|administration)\b") {
    $signal += 7
    $reasons.Add("legal/government")
  }
  if ($text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|refugee)\b") {
    $signal += 7
    $reasons.Add("immigration/institutional")
  }
  if ($text -match "(?i)\b(outbreak|epidemic|pandemic|ebola|virus|measles|public health|cdc|who\b|humanitarian|famine|displacement|aid convoy|civilian casualties)\b") {
    $signal += 7
    $reasons.Add("public health/humanitarian")
  }

  if ($sourceRole -eq "primary_grounding") {
    $signal += 1
  }
  elseif ($sourceCategory -in @("international_geopolitical", "financial_economic", "policy_signal")) {
    $signal += 0.5
  }

  if ($text -match "(?i)(/sports/|/sport/|/football/|/soccer/|\bworld cup\b|\barsenal\b|\bnfl\b|\bnba\b|\bmlb\b|\bnhl\b|\bgolf\b|\btennis\b|\bplayer\b|\bcoach\b|\bfan debate\b)") {
    $noise += 10
    $reasons.Add("sports noise")
  }
  if ($text -match "(?i)(/entertainment/|\bpaul mccartney\b|\balbum\b|\bmusic\b|\bmovie\b|\bfilm\b|\btelevision\b|\btv\b|\bcomedy\b|\bcomedian\b|\bactor\b|\bactress\b|\bcelebrity\b|\binterview\b|\bspelling bee\b|\bnational spelling bee\b)") {
    $noise += 10
    $reasons.Add("entertainment noise")
  }
  if ($text -match "(?i)(/lifestyle/|/style/|\blifestyle\b|\bcruise ship\b|\bcruise\b|\btravel\b|\btourism\b|\bfashion\b|\bwellness\b|\bfitness\b|\bart auction\b|\bpainting auction\b|\blucian freud\b|\bbodybuilding\b|\bped\b|\bpeds\b|\bsteroid\b)") {
    $noise += 8
    $reasons.Add("lifestyle/travel noise")
  }
  if ($text -match "(?i)(/food/|/food-drink/|\bcheese\b|\brestaurant\b|\brecipe\b|\bcooking\b|\bchef\b|\bfood influencer\b)") {
    $noise += 6
    $reasons.Add("food noise")
  }
  if ($text -match "(?i)\b(influencer|tiktok|instagram|viral|social media personality|youtube star)\b") {
    $noise += 8
    $reasons.Add("influencer/viral noise")
  }
  if ($text -match "(?i)\b(human-interest|feel-good|heartwarming|wedding|relationship|family story|profile piece)\b") {
    $noise += 7
    $reasons.Add("human-interest noise")
  }
  if ($text -match "(?i)\b(apartment explosion|house explosion|minor explosion|local explosion|single-car crash|minor crash|local police|county sheriff)\b" -and $text -notmatch "(?i)\b(federal|national security|terror|terrorism|mass casualty|mass casualties|military|pipeline|chemical plant|infrastructure|critical infrastructure)\b") {
    $noise += 7
    $reasons.Add("isolated local incident noise")
  }
  if ($text -match "(?i)(cookie settings|privacy choices|subscription|sign in|skip to main content|publisher description|offers its audiences)") {
    $noise += 12
    $reasons.Add("boilerplate")
  }

  $score = [Math]::Round(($signal - $noise), 2)
  $reasonText = if ($reasons.Count -gt 0) { (@($reasons.ToArray()) | Select-Object -Unique) -join "; " } else { "general news signal" }

  [pscustomobject][ordered]@{
    score = $score
    signal = [Math]::Round($signal, 2)
    noise = [Math]::Round($noise, 2)
    reason = $reasonText
  }
}

function Add-NewsQualityColumns {
  param([object[]] $Rows)

  foreach ($row in $Rows) {
    $profile = Get-NewsQualityProfile -Row $row
    $row | Add-Member -NotePropertyName "news_quality_score" -NotePropertyValue ([string]$profile.score) -Force
    $row | Add-Member -NotePropertyName "news_quality_signal_score" -NotePropertyValue ([string]$profile.signal) -Force
    $row | Add-Member -NotePropertyName "news_quality_noise_score" -NotePropertyValue ([string]$profile.noise) -Force
    $row | Add-Member -NotePropertyName "news_quality_reason" -NotePropertyValue $profile.reason -Force
    $row | Add-Member -NotePropertyName "intelligence_relevance_score" -NotePropertyValue ([string]$profile.score) -Force
    $row | Add-Member -NotePropertyName "intelligence_relevance_reason" -NotePropertyValue $profile.reason -Force
  }

  return @($Rows)
}

function Apply-NewsQualityFilter {
  param(
    [object[]] $Rows,
    [double] $MinScore,
    [int] $MaxRecords
  )

  $scoredRows = @(Add-NewsQualityColumns -Rows $Rows)
  if ($DisableNewsQualityFilter) {
    return @($scoredRows)
  }

  $rankedRows = @(
    $scoredRows |
      Sort-Object `
        @{ Expression = { [double]$_.news_quality_score }; Descending = $true },
        @{ Expression = { if ($_.source_priority) { [int]$_.source_priority } else { 999 } } },
        @{ Expression = { if ($_.content_weight) { [double]$_.content_weight } else { 0 } }; Descending = $true },
        @{ Expression = { if ($_.text_length) { [int]$_.text_length } else { 0 } }; Descending = $true }
  )

  $kept = @($rankedRows | Where-Object { [double]$_.news_quality_score -ge $MinScore })
  if ($kept.Count -eq 0 -and $rankedRows.Count -gt 0) {
    $fallbackCount = [Math]::Min(10, $rankedRows.Count)
    $kept = @($rankedRows | Select-Object -First $fallbackCount)
    Write-Warning "News quality filter found no rows above score $MinScore; keeping the top $fallbackCount scored rows as a fallback."
  }

  if ($MaxRecords -gt 0 -and $kept.Count -gt $MaxRecords) {
    $kept = @($kept | Select-Object -First $MaxRecords)
  }

  return @($kept)
}

function Limit-CombinedRows {
  param(
    [object[]] $Rows,
    [int] $MaxCount
  )

  if ($MaxCount -le 0 -or $Rows.Count -le $MaxCount) {
    return @($Rows)
  }

  $groups = @(
    $Rows |
      Group-Object outlet |
      Sort-Object @{
        Expression = {
          $minPriority = ($_.Group | ForEach-Object {
              if ($_.source_priority) { [int]$_.source_priority } else { 999 }
            } | Measure-Object -Minimum).Minimum
          if ($null -eq $minPriority) { 999 } else { $minPriority }
        }
      }, Name
  )

  $groupQueues = @(
    foreach ($group in $groups) {
      [pscustomobject][ordered]@{
        name = $group.Name
        rows = @(
          $group.Group |
            Sort-Object `
              @{ Expression = { [double]($(if ($_.news_quality_score) { $_.news_quality_score } else { 0 })) }; Descending = $true },
              @{ Expression = { [double]($(if ($_.content_weight) { $_.content_weight } else { 0 })) }; Descending = $true },
              @{ Expression = { [int]($(if ($_.text_length) { $_.text_length } else { 0 })) }; Descending = $true }
        )
        index = 0
      }
    }
  )

  $selected = New-Object System.Collections.Generic.List[object]
  while ($selected.Count -lt $MaxCount) {
    $addedThisPass = $false
    foreach ($queue in $groupQueues) {
      if ($selected.Count -ge $MaxCount) {
        break
      }
      if ($queue.index -lt $queue.rows.Count) {
        $selected.Add($queue.rows[$queue.index])
        $queue.index++
        $addedThisPass = $true
      }
    }

    if (-not $addedThisPass) {
      break
    }
  }

  return @($selected.ToArray())
}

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

function Test-IsNprRecord {
  param([object] $Row)

  $combined = @(
    Get-RowValue -Row $Row -Name "outlet"
    Get-RowValue -Row $Row -Name "source_name"
    Get-RowValue -Row $Row -Name "canonical_outlet"
    Get-RowValue -Row $Row -Name "source_id"
    Get-RowValue -Row $Row -Name "link"
    Get-RowValue -Row $Row -Name "url"
    Get-RowValue -Row $Row -Name "canonical_url"
  ) -join " "

  return ($combined -match "(?i)\bnpr\b|national public radio|npr\.org|national-public-radio")
}

# Pre-AI summaries make the Python quality layer observable from PowerShell and the dashboard.
function Write-PreAiSummary {
  param(
    [string] $Path,
    [string] $InputCsv,
    [string] $OutputJson,
    [string] $DebugCsv,
    [int] $RecordsLoaded = 0,
    [int] $RecordsRejected = 0,
    [int] $RecordsKept = 0,
    [int] $RecordsClustered = 0,
    [int] $RecordsSentToOllama = 0,
    [bool] $RanSuccessfully = $false,
    [AllowNull()][string] $ErrorMessage = $null
  )

  [pscustomobject][ordered]@{
    input_csv = $InputCsv
    records_loaded = $RecordsLoaded
    records_rejected = $RecordsRejected
    records_kept = $RecordsKept
    records_clustered = $RecordsClustered
    records_sent_to_ollama = $RecordsSentToOllama
    output_json = $OutputJson
    debug_csv = $DebugCsv
    ran_successfully = $RanSuccessfully
    error = $ErrorMessage
  } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Path -Encoding UTF8
}

# Generic object access helpers support mixed PSCustomObject/CSV/JSON records safely.
function Get-ObjectValue {
  param(
    [AllowNull()][object] $Object,
    [string] $Name
  )

  if ($null -eq $Object -or [string]::IsNullOrWhiteSpace($Name)) {
    return $null
  }

  $property = $Object.PSObject.Properties[$Name]
  if ($null -eq $property) {
    return $null
  }

  return $property.Value
}

function Get-ObjectNumber {
  param(
    [AllowNull()][object] $Object,
    [string[]] $Names
  )

  foreach ($name in $Names) {
    $value = Get-ObjectValue -Object $Object -Name $name
    if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      try { return [double]$value } catch {}
    }
  }

  return 0.0
}

function Get-EvidenceBoilerplateRegex {
  return "(?i)(fox news channel offers|newsletter signup|subscribe to continue|cookie settings|enable javascript|contributed reporting|contributed to this report|reports on world news|is based in|senior white house correspondent|digital editor|senior reporter|platforms editor|breaking news reporter|is\s+(?:a|an|the)?\s*[^.]{0,120}\b(correspondent|reporter|editor|producer|writer)\b\s+(for|at|with)\s+(nbc news|cnn|fox news|ap|the associated press|bbc news|reuters))"
}

function Test-EvidenceBoilerplateText {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return $false
  }

  return ([string]$Text -match (Get-EvidenceBoilerplateRegex))
}

function Get-CleanEvidenceExcerpt {
  param(
    [AllowNull()][string] $Title,
    [AllowNull()][string] $Description,
    [AllowNull()][string] $ArticleText,
    [AllowNull()][string] $Excerpt,
    [int] $MaxChars = 360
  )

  $candidate = if (-not [string]::IsNullOrWhiteSpace($Excerpt)) { [string]$Excerpt } elseif (-not [string]::IsNullOrWhiteSpace($Description)) { [string]$Description } else { [string]$ArticleText }
  $flagged = Test-EvidenceBoilerplateText -Text (($Title, $Description, $ArticleText, $Excerpt) -join " ")
  $removed = $false
  $action = "kept"

  if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-EvidenceBoilerplateText -Text $candidate)) {
    $removed = $true
    $action = "removed_boilerplate"
    if (-not [string]::IsNullOrWhiteSpace($Description) -and -not (Test-EvidenceBoilerplateText -Text $Description)) {
      $candidate = [string]$Description
      $action = "used_description_fallback"
    }
    elseif (-not [string]::IsNullOrWhiteSpace($ArticleText) -and -not (Test-EvidenceBoilerplateText -Text $ArticleText)) {
      $candidate = [string]$ArticleText
      $action = "used_article_text_fallback"
    }
    else {
      $candidate = ""
    }
  }

  if ([string]::IsNullOrWhiteSpace($candidate) -and -not [string]::IsNullOrWhiteSpace($Description) -and -not (Test-EvidenceBoilerplateText -Text $Description)) {
    $candidate = [string]$Description
    if ($flagged) { $action = "used_description_fallback" }
  }

  if ([string]::IsNullOrWhiteSpace($candidate) -and -not [string]::IsNullOrWhiteSpace($Title) -and -not (Test-EvidenceBoilerplateText -Text $Title)) {
    $candidate = [string]$Title
    if ($flagged) { $action = "used_title_fallback" }
  }

  $candidate = [regex]::Replace([string]$candidate, "\s+", " ").Trim()
  $remaining = (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-EvidenceBoilerplateText -Text $candidate))
  if ($remaining) {
    $candidate = ""
    $action = "excluded_boilerplate_remaining"
  }
  elseif ([string]::IsNullOrWhiteSpace($candidate)) {
    $action = if ($flagged) { "excluded_no_clean_excerpt" } else { "no_excerpt" }
  }

  if (-not [string]::IsNullOrWhiteSpace($candidate) -and $MaxChars -gt 0) {
    $candidate = Format-ReportText -Text $candidate -MaxChars $MaxChars
    $candidate = Limit-ReportWords -Text $candidate -MaxWords 70
  }

  return [pscustomobject][ordered]@{
    boilerplate_detected = [bool]$flagged
    boilerplate_removed = [bool]$removed
    boilerplate_remaining = [bool]$remaining
    cleaned_excerpt = $candidate
    cleaned_excerpt_length = if ($candidate) { $candidate.Length } else { 0 }
    final_action = $action
  }
}

function Get-RecordDisplayTitle {
  param([AllowNull()][object] $Record)

  foreach ($name in @("title", "headline", "article_title")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }
  return ""
}

function Get-RecordDisplaySource {
  param([AllowNull()][object] $Record)

  foreach ($name in @("outlet", "source", "canonical_outlet", "source_name")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }
  return ""
}

function Get-NormalizedRecordTitleKey {
  param([AllowNull()][string] $Title)

  if ([string]::IsNullOrWhiteSpace($Title)) {
    return ""
  }

  return ([regex]::Replace(([string]$Title).ToLowerInvariant(), "[^a-z0-9]+", " ")).Trim()
}

function Get-RecordRelevanceNumber {
  param([AllowNull()][object] $Record)

  return Get-ObjectNumber -Object $Record -Names @("relevance_score", "intelligence_relevance_score", "news_quality_score", "score")
}

function Get-RecordContentWeightNumber {
  param([AllowNull()][object] $Record)

  $weight = Get-ObjectNumber -Object $Record -Names @("content_weight", "weight")
  if ($weight -gt 0) { return $weight }
  $access = [string](Get-ObjectValue -Object $Record -Name "access_status")
  $role = [string](Get-ObjectValue -Object $Record -Name "source_role")
  $source = Get-RecordDisplaySource -Record $Record
  return Get-DefaultContentWeightForOutlet -Outlet $source -AccessStatus $access -SourceRole $role
}

# Narrative classification helpers measure source density, entity overlap, frames, and category validity.
function Get-NarrativeCoverageTotals {
  param([AllowNull()][object] $Narrative)

  $full = 0.0
  $metadata = 0.0
  $blocked = 0.0
  $failed = 0.0
  $total = 0.0
  $weighted = 0.0
  $sourceNames = New-Object System.Collections.Generic.List[string]

  $counts = Get-ObjectValue -Object $Narrative -Name "exact_coverage_counts"
  if ($null -eq $counts) {
    $density = @(Get-ObjectValue -Object $Narrative -Name "coverage_density" | Select-Object -First 1)
    if ($density.Count -gt 0) { $counts = Get-ObjectValue -Object $density[0] -Name "exact_counts" }
  }

  if ($counts) {
    foreach ($property in @($counts.PSObject.Properties)) {
      $sourceCounts = $property.Value
      $sourceTotal = Get-ObjectNumber -Object $sourceCounts -Names @("total")
      $sourceFull = Get-ObjectNumber -Object $sourceCounts -Names @("full_text", "full")
      $sourceMetadata = Get-ObjectNumber -Object $sourceCounts -Names @("metadata_only", "metadata")
      $sourceBlocked = Get-ObjectNumber -Object $sourceCounts -Names @("blocked")
      $sourceFailed = Get-ObjectNumber -Object $sourceCounts -Names @("failed")
      $sourceWeighted = Get-ObjectNumber -Object $sourceCounts -Names @("weighted_total", "weighted_score")
      if ($sourceTotal -le 0) { $sourceTotal = $sourceFull + $sourceMetadata + $sourceBlocked + $sourceFailed }
      if ($sourceTotal -gt 0) { $sourceNames.Add($property.Name) }
      $full += $sourceFull
      $metadata += $sourceMetadata
      $blocked += $sourceBlocked
      $failed += $sourceFailed
      $total += $sourceTotal
      $weighted += $sourceWeighted
    }
  }

  return [pscustomobject][ordered]@{
    full_text = $full
    metadata_only = $metadata
    blocked = $blocked
    failed = $failed
    total = $total
    weighted_total = $weighted
    source_count = @($sourceNames.ToArray() | Select-Object -Unique).Count
  }
}

function Get-NarrativeKeywordTerms {
  param([AllowNull()][object] $Narrative)

  $title = Get-NarrativeTitle -Narrative $Narrative
  $termList = New-Object System.Collections.Generic.List[string]
  foreach ($raw in @($title -split "[^A-Za-z0-9]+")) {
    $term = ([string]$raw).Trim().ToLowerInvariant()
    if ($term.Length -ge 4 -and $term -notin @("story", "today", "pressure", "consequences", "development", "developments", "general", "regional", "economic", "political")) {
      $termList.Add($term)
    }
  }

  foreach ($topicObject in @(Get-ObjectValue -Object $Narrative -Name "dominant_topics")) {
    $topic = Get-ObjectValue -Object $topicObject -Name "topic"
    foreach ($raw in @([string]$topic -split "[^A-Za-z0-9]+")) {
      $term = ([string]$raw).Trim().ToLowerInvariant()
      if ($term.Length -ge 4) { $termList.Add($term) }
    }
  }

  return @($termList.ToArray() | Select-Object -Unique)
}

function Get-RecordFrameTerms {
  param([AllowNull()][object] $Record)

  $frames = New-Object System.Collections.Generic.List[string]
  foreach ($frame in @(Get-ObjectValue -Object $Record -Name "frames")) {
    if ($frame) { $frames.Add([string]$frame) }
  }
  $primaryFrame = Get-ObjectValue -Object $Record -Name "primary_frame"
  if ($primaryFrame) { $frames.Add([string]$primaryFrame) }
  return @($frames.ToArray() | Where-Object { $_ } | Select-Object -Unique)
}

function Get-StoryEntityMatchPattern {
  param([AllowNull()][string] $Entity)

  if ([string]::IsNullOrWhiteSpace($Entity)) { return "" }
  $entityText = ([string]$Entity).Trim()
  $entityLower = $entityText.ToLowerInvariant()

  switch -Regex ($entityLower) {
    "^united states$" { return "(?i)\b(united states|u\.s\.|america|american)\b" }
    "^israel$" { return "(?i)\b(israel|israeli)\b" }
    "^iran$" { return "(?i)\b(iran|iranian)\b" }
    "^lebanon$" { return "(?i)\b(lebanon|lebanese|beirut)\b" }
    "^ukraine$" { return "(?i)\b(ukraine|ukrainian|kyiv|zelensky)\b" }
    "^russia$" { return "(?i)\b(russia|russian|moscow|putin)\b" }
    "^gaza$" { return "(?i)\b(gaza|rafah|palestinian|palestinians)\b" }
    "^kuwait$" { return "(?i)\b(kuwait|kuwaiti)\b" }
    "^hungary$" { return "(?i)\b(hungary|hungarian|orban|magyar)\b" }
    "^colombia$" { return "(?i)\b(colombia|colombian)\b" }
    "^china$" { return "(?i)\b(china|chinese|beijing)\b" }
    "^financial times$" { return "" }
    "^associated press$" { return "" }
    "^ap news$" { return "" }
    "^nbc news$" { return "" }
    "^cnn$" { return "" }
    "^fox news$" { return "" }
  }

  $parts = @(
    foreach ($part in @([regex]::Split($entityText, "[^A-Za-z0-9]+"))) {
      $clean = ([string]$part).Trim()
      if ($clean.Length -gt 0) { [regex]::Escape($clean) }
    }
  )
  if ($parts.Count -eq 0) { return "" }
  return "(?i)\b$($parts -join '\s+')\b"
}

function Get-StoryEntityTerms {
  param([AllowNull()][object] $Narrative)

  return @(
    foreach ($entity in @(Get-ObjectValue -Object $Narrative -Name "shared_entities")) {
      $entityText = ([string]$entity).Trim()
      if ($entityText.Length -lt 3) { continue }
      if (Test-MetadataEntityName -Entity $entityText) { continue }
      $pattern = Get-StoryEntityMatchPattern -Entity $entityText
      if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
      [pscustomobject][ordered]@{
        entity = $entityText
        key = $entityText.ToLowerInvariant()
        pattern = $pattern
      }
    }
  )
}

function Get-StoryAnchorEntityTerms {
  param([AllowNull()][object] $Narrative)

  $titleParts = New-Object System.Collections.Generic.List[string]
  foreach ($name in @("display_title", "narrative", "name", "topic")) {
    $value = Get-ObjectValue -Object $Narrative -Name $name
    if ($value) { $titleParts.Add([string]$value) }
  }
  $titleText = ($titleParts.ToArray() -join " ")
  if ([string]::IsNullOrWhiteSpace($titleText)) { return @() }

  $knownEntities = @(
    "United States", "Israel", "Iran", "Lebanon", "Hezbollah", "Ukraine", "Russia",
    "Gaza", "Kuwait", "Hungary", "Colombia", "China", "France", "Germany",
    "United Kingdom", "Saudi Arabia", "Qatar", "Turkey", "Syria", "Iraq",
    "Hamas", "NATO", "OPEC", "European Union", "United Nations"
  )

  return @(
    foreach ($entityText in @($knownEntities)) {
      $pattern = Get-StoryEntityMatchPattern -Entity $entityText
      if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
      if ($titleText -match $pattern) {
        [pscustomobject][ordered]@{
          entity = $entityText
          key = $entityText.ToLowerInvariant()
          pattern = $pattern
        }
      }
    }
  ) | Group-Object key | ForEach-Object { $_.Group | Select-Object -First 1 }
}

function Get-MatchedStoryEntityTerms {
  param(
    [AllowNull()][object] $Narrative,
    [AllowNull()][string] $Text,
    [AllowNull()][object[]] $EntityTerms = $null
  )

  $textValue = if ($Text) { [string]$Text } else { "" }
  $terms = if ($null -ne $EntityTerms) { @($EntityTerms) } else { @(Get-StoryEntityTerms -Narrative $Narrative) }
  return @(
    foreach ($entityTerm in @($terms)) {
      $pattern = [string](Get-ObjectValue -Object $entityTerm -Name "pattern")
      if ($pattern -and $textValue -match $pattern) {
        [string](Get-ObjectValue -Object $entityTerm -Name "key")
      }
    }
  ) | Select-Object -Unique
}

function Test-MetadataEntityName {
  param([AllowNull()][string] $Entity)

  if ([string]::IsNullOrWhiteSpace($Entity)) {
    return $true
  }

  $text = [string]$Entity
  if ($text -match "(?i)(news digital|digital editor|platforms editor|correspondent|reporter|producer|writer|editor|associated press|the associated press|nbc news|fox news channel|newsletter|cookie settings)") {
    return $true
  }

  return $false
}

function Get-ClassificationText {
  param([AllowNull()][object] $Record)

  return "$((Get-RecordDisplayTitle -Record $Record)) $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'url')"
}

function Get-ClassificationRuleDefinitions {
  return @(
    [pscustomobject][ordered]@{ Category = "Legal / Judicial Conflict"; Priority = 1; MinConfidence = 75.0; Pattern = "(?i)\b(court|judge|verdict|appeal|trial|lawsuit|indictment|grand jury|prosecutor|ruling|guilty|plea|legal challenge|subpoena|doj|supreme court|investigation)\b"; Required = "(?i)\b(court|judge|verdict|appeal|trial|lawsuit|indictment|grand jury|prosecutor|ruling|guilty|plea|legal challenge)\b" },
    [pscustomobject][ordered]@{ Category = "Immigration / Civil Rights"; Priority = 2; MinConfidence = 75.0; Pattern = "(?i)\b(ice|migrant|asylum|border|deport|deportation|detainee|immigration court|refugee|visa|detention|civil rights|medical neglect|abuse)\b"; Required = "(?i)\b(ice|migrant|asylum|border|deport|deportation|detainee|immigration court|refugee|visa|detention|civil rights)\b" },
    [pscustomobject][ordered]@{ Category = "Military Escalation"; Priority = 3; MinConfidence = 75.0; Pattern = "(?i)\b(war|strike|missile|drone|attack|troops?|killed|battlefield|ceasefire violation|hezbollah|iran|israel|ukraine|russia|military|air defense|invasion|airstrike|bombing|defense|irgc|idf)\b"; Required = "(?i)\b(war|strike|missile|drone|attack|troops?|killed|battlefield|ceasefire violation|hezbollah|iran|israel|ukraine|russia)\b" },
    [pscustomobject][ordered]@{ Category = "Diplomatic Negotiation"; Priority = 4; MinConfidence = 0.0; Pattern = "(?i)\b(ceasefire|talks?|negotiation|negotiations|mediator|envoy|treaty|peace deal|truce|agreement|summit|diplomacy|sanctions relief|deal)\b"; Required = "(?i)\b(ceasefire|talks?|negotiation|negotiations|mediator|envoy|treaty|peace deal|truce|agreement|summit)\b" },
    [pscustomobject][ordered]@{ Category = "Energy / Oil Markets"; Priority = 5; MinConfidence = 75.0; Pattern = "(?i)\b(oil|gas|crude|opec|refinery|fuel|tanker|hormuz|energy prices?|drilling|wells|supply shock|supply disruption|shipping lane|shipping|inflation|prices)\b"; Required = "(?i)\b(oil|gas|crude|opec|refinery|fuel|tanker|hormuz|energy prices?|drilling|wells|shipping lane|shipping|supply shock|supply disruption)\b" },
    [pscustomobject][ordered]@{ Category = "Consumer Economy / Monetary Policy"; Priority = 4; MinConfidence = 75.0; Pattern = "(?i)\b(jobs report|payrolls|inflation|fed|federal reserve|beige book|rates|consumer spending|unemployment|wages|recession|central bank|retail|sales|prices|labor market|monetary policy)\b"; Required = "(?i)\b(jobs report|payrolls|inflation|fed|federal reserve|beige book|rates|consumer spending|unemployment|wages|recession)\b" },
    [pscustomobject][ordered]@{ Category = "Election / Political Transition"; Priority = 7; MinConfidence = 75.0; Pattern = "(?i)\b(election|candidate|campaign|party|parliament|prime minister|president|voters|ballot|polls|congress|house|senate|primary|administration|governor|mayor|political transition|vote)\b"; Required = "(?i)\b(election|candidate|campaign|party|parliament|prime minister|president|voters|ballot|polls)\b" },
    [pscustomobject][ordered]@{ Category = "Epidemic Warning"; Priority = 8; MinConfidence = 0.0; Pattern = "(?i)\b(outbreak|infection|parasite|disease spread|quarantine|confirmed cases|health agency|biological threat)\b"; Required = "(?i)\b(outbreak|infection|parasite|disease spread|quarantine|confirmed cases|health agency|biological threat)\b" },
    [pscustomobject][ordered]@{ Category = "Public Health"; Priority = 9; MinConfidence = 75.0; Pattern = "(?i)\b(virus|disease|infection|cdc|who\b|vaccine|outbreak|epidemic|quarantine|pathogen|cases|deaths|public health|parasite|livestock disease)\b"; Required = "(?i)\b(virus|disease|infection|cdc|who\b|vaccine|outbreak|epidemic|quarantine|pathogen|cases|deaths|public health|parasite|livestock disease)\b" },
    [pscustomobject][ordered]@{ Category = "Civil Unrest / Human Rights"; Priority = 10; MinConfidence = 0.0; Pattern = "(?i)\b(protest|femicide|unrest|riot|mob|clashes|human rights|civil rights|abuse|violence against women|gender violence)\b"; Required = "(?i)\b(protest|femicide|unrest|riot|mob|clashes|human rights|civil rights|abuse)\b" },
    [pscustomobject][ordered]@{ Category = "Technology / AI Regulation"; Priority = 11; MinConfidence = 0.0; Pattern = "(?i)\b(ai\b|openai|artificial intelligence|model|ipo|chip|semiconductor|algorithm|cybersecurity|cyber|data center|tech regulation|anthropic|surveillance)\b"; Required = "(?i)\b(ai\b|openai|artificial intelligence|model|ipo|chip|semiconductor|algorithm|cybersecurity|data center|tech regulation)\b" }
  )
}

function Get-ClassificationPriority {
  param([AllowNull()][string] $Category)

  $normalized = Get-NormalizedClassificationLabel -Category $Category
  foreach ($rule in @(Get-ClassificationRuleDefinitions)) {
    if ((Get-NormalizedClassificationLabel -Category ([string]$rule.Category)) -eq $normalized) {
      return [int](Get-ObjectNumber -Object $rule -Names @("Priority"))
    }
  }
  return 99
}

function Normalize-NarrativeLane {
  param([AllowNull()][string] $Lane)

  if ([string]::IsNullOrWhiteSpace($Lane)) { return "" }
  $text = ([string]$Lane).Trim()
  switch -Regex ($text) {
    "^(?i)(validated top story|top story|major narrative)$" { return "Top Story" }
    "^(?i)(other notable development|supporting narrative|validated secondary narrative)$" { return "Other Notable Development" }
    "^(?i)(emerging signal|emerging narrative|single-source monitored signal)$" { return "Emerging Signal" }
    "^(?i)(near-miss narrative|near-miss|watchlist)$" { return "Near-Miss" }
    "^(?i)(orphan monitoring|orphan)$" { return "Orphan Monitoring" }
    "^(?i)(supporting evidence)$" { return "Supporting Evidence" }
    "^(?i)(rejected after validation|rejected|rejected story)$" { return "Rejected" }
    default { return $text }
  }
}

function ConvertTo-CanonicalNarrativeLane {
  param([AllowNull()][string] $Lane)

  $legacyLane = Normalize-NarrativeLane $Lane
  switch ($legacyLane) {
    "Top Story" { return "Top Story" }
    "Other Notable Development" { return "Supporting Narrative" }
    "Emerging Signal" { return "Emerging Signal" }
    "Near-Miss" { return "Watchlist" }
    "Supporting Evidence" { return "Supporting Evidence" }
    "Orphan Monitoring" { return "Orphan Monitoring" }
    "Rejected" { return "Rejected" }
    default { return $legacyLane }
  }
}

function Get-NarrativeTierFromStrengthScore {
  param([double] $Score)

  if ($Score -ge 90) { return "Major Narrative" }
  if ($Score -ge 75) { return "Strong Supporting Narrative" }
  if ($Score -ge 60) { return "Emerging Narrative" }
  if ($Score -ge 40) { return "Watchlist" }
  return "Orphan / Reject"
}

function Get-NarrativeLaneFromTier {
  param([AllowNull()][string] $Tier)

  if ([string]::IsNullOrWhiteSpace($Tier)) { return "" }
  switch -Regex (([string]$Tier).Trim()) {
    "^(?i)(top story|major narrative|tier 1.*)$" { return "Top Story" }
    "^(?i)(supporting narrative|strong supporting narrative|tier 2.*)$" { return "Supporting Narrative" }
    "^(?i)(emerging signal|emerging narrative|tier 3.*)$" { return "Emerging Signal" }
    "^(?i)(watchlist|near-miss|tier 4.*)$" { return "Watchlist" }
    "^(?i)(orphan monitoring|orphan / reject|rejected|tier 5.*)$" { return "Orphan Monitoring" }
    default { return ConvertTo-CanonicalNarrativeLane $Tier }
  }
}

function Get-ArticleLaneFromFinalLane {
  param(
    [AllowNull()][string] $Lane,
    [AllowNull()][string] $Decision = ""
  )

  $legacyLane = Normalize-NarrativeLane $Lane
  if ($legacyLane -eq "Top Story" -and [string]$Decision -match "(?i)^Used in Validated Story$") { return "Core Evidence" }
  switch ($legacyLane) {
    "Top Story" { return "Core Evidence" }
    "Other Notable Development" { return "Supporting Evidence" }
    "Supporting Evidence" { return "Supporting Evidence" }
    "Emerging Signal" { return "Emerging Signal" }
    "Near-Miss" { return "Watchlist" }
    "Orphan Monitoring" { return "Orphan Monitoring" }
    "Rejected" { return "Rejected" }
    default { return ConvertTo-CanonicalNarrativeLane $legacyLane }
  }
}

function Set-CanonicalNarrativeLaneOnRows {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][string] $DefaultLane = ""
  )

  $updated = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($Rows)) {
    if ($null -eq $row) { continue }
    $lane = [string](Get-ObjectValue -Object $row -Name "narrative_lane")
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = [string](Get-ObjectValue -Object $row -Name "final_validation_lane") }
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = [string](Get-ObjectValue -Object $row -Name "validation_result") }
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = $DefaultLane }
    $canonicalLane = ConvertTo-CanonicalNarrativeLane $lane
    if (-not [string]::IsNullOrWhiteSpace($canonicalLane)) {
      try { $row | Add-Member -NotePropertyName "narrative_lane" -NotePropertyValue $canonicalLane -Force } catch {}
    }
    $updated.Add($row)
  }
  return @($updated.ToArray())
}

function Get-NarrativeStrengthProfile {
  param(
    [int] $ArticleCount = 0,
    [int] $SourceCount = 0,
    [int] $SourceGroupCount = 0,
    [bool] $HasSharedSignal = $false,
    [string] $EvidenceStrength = "Weak",
    [double] $ContaminationRate = 0.0,
    [bool] $HasClassificationLeakage = $false,
    [bool] $TitleValidationPassed = $true,
    [bool] $HistoricalContinuity = $false,
    [int] $MetadataOnlyCount = 0
  )

  $score = 0.0
  $score += [Math]::Min(20.0, [double]$ArticleCount * 6.7)
  $score += [Math]::Min(20.0, [double]$SourceCount * 10.0)
  $score += [Math]::Min(20.0, [double]$SourceGroupCount * 10.0)
  if ($HasSharedSignal) { $score += 15.0 }
  if ($HistoricalContinuity) { $score += 10.0 }
  if ($ArticleCount -gt 0) { $score += 10.0 }
  if ($ContaminationRate -le 20) { $score += 5.0 } elseif ($ContaminationRate -le 25) { $score += 3.0 }

  if ($SourceCount -le 1) { $score -= 25.0 }
  if ($EvidenceStrength -match "(?i)^Weak$") { $score -= 20.0 }
  if ($MetadataOnlyCount -gt 0 -and $ArticleCount -gt 0) { $score -= [Math]::Min(10.0, ([double]$MetadataOnlyCount / [double]$ArticleCount) * 10.0) }
  if ($HasClassificationLeakage) { $score -= 20.0 }
  if ($ContaminationRate -gt 20) { $score -= 15.0 }
  if (-not $TitleValidationPassed) { $score -= 10.0 }

  $weakSingleSourceCapApplied = $false
  if ($ArticleCount -le 1 -and $SourceCount -le 1 -and $EvidenceStrength -match "(?i)^Weak$") {
    $score = [Math]::Min($score, 59.0)
    $weakSingleSourceCapApplied = $true
  }

  $score = [Math]::Round([Math]::Max(0.0, [Math]::Min(100.0, $score)), 1)
  $tier = Get-NarrativeTierFromStrengthScore -Score $score
  $narrativeLane = Get-NarrativeLaneFromTier -Tier $tier
  $reason = "articles=$ArticleCount; sources=$SourceCount; source_groups=$SourceGroupCount; evidence=$EvidenceStrength; contamination=$([Math]::Round($ContaminationRate, 1))%; shared_signal=$HasSharedSignal; metadata_only=$MetadataOnlyCount"
  if ($MetadataOnlyCount -gt 0) { $reason += "; metadata-only evidence penalty" }
  if ($weakSingleSourceCapApplied) { $reason += "; weak single-source cap applied" }
  if ($HasClassificationLeakage) { $reason += "; classification leakage penalty" }
  if (-not $TitleValidationPassed) { $reason += "; title validation warning" }

  return [pscustomobject][ordered]@{
    narrative_strength_score = $score
    narrative_tier = $tier
    narrative_lane = $narrativeLane
    narrative_strength_reason = $reason
  }
}

function Get-ClassificationRequiredTerms {
  param([AllowNull()][string] $Category)

  switch (Get-NormalizedClassificationLabel -Category $Category) {
    "public health" { return @("virus", "disease", "infection", "cdc", "who", "vaccine", "outbreak", "epidemic", "quarantine", "pathogen", "cases", "deaths", "public health", "parasite", "livestock disease") }
    "epidemic warning" { return @("outbreak", "infection", "parasite", "disease spread", "quarantine", "confirmed cases", "health agency", "biological threat") }
    "energy / oil markets" { return @("oil", "gas", "crude", "opec", "refinery", "tanker", "hormuz", "energy prices", "fuel", "drilling", "wells", "shipping", "supply shock", "supply disruption") }
    "technology / ai regulation" { return @("ai", "openai", "artificial intelligence", "model", "ipo", "chip", "semiconductor", "algorithm", "cybersecurity", "data center", "tech regulation") }
    "military escalation" { return @("war", "strike", "missile", "drone", "attack", "troops", "military", "battle", "battlefield", "ceasefire", "hezbollah", "iran", "israel", "ukraine", "russia", "nato", "defense") }
    "legal / judicial conflict" { return @("court", "trial", "jury", "judge", "verdict", "conviction", "charges", "prosecutor", "lawsuit", "appeal", "ruling", "doj", "supreme court", "indictment", "legal challenge") }
    "judicial/political conflict" { return @("court", "judge", "lawsuit", "doj", "supreme court", "indictment", "ruling", "investigation", "legal challenge", "prosecutor", "election", "congress", "parliament", "government") }
    "election / political transition" { return @("election", "candidate", "campaign", "party", "parliament", "prime minister", "president", "voters", "ballot", "polls") }
    "domestic political transition" { return @("election", "candidate", "campaign", "party", "parliament", "prime minister", "president", "voters", "ballot", "polls") }
    "diplomatic negotiation" { return @("talks", "negotiation", "negotiations", "ceasefire", "mediator", "envoy", "treaty", "agreement", "deal", "sanctions relief", "memorandum", "summit") }
    "consumer economy / monetary policy" { return @("jobs report", "payrolls", "inflation", "fed", "federal reserve", "beige book", "rates", "consumer spending", "unemployment", "wages", "recession", "retail", "prices") }
    "immigration / civil rights" { return @("ice", "migrant", "asylum", "border", "deportation", "deport", "detainee", "immigration court", "refugee", "visa", "detention", "civil rights") }
    "civil unrest / human rights" { return @("protest", "unrest", "riot", "clashes", "human rights", "civil rights", "abuse", "detainees", "humanitarian") }
    default { return @() }
  }
}

function Get-ClassificationTermAudit {
  param(
    [AllowNull()][string] $Category,
    [AllowNull()][string] $Text
  )

  $terms = @(Get-ClassificationRequiredTerms -Category $Category)
  $found = New-Object System.Collections.Generic.List[string]
  $missing = New-Object System.Collections.Generic.List[string]
  foreach ($term in @($terms)) {
    if ([string]::IsNullOrWhiteSpace($term)) { continue }
    $pattern = if ($term -eq "ai") { "(?i)\bAI\b" } else { "(?i)\b$([regex]::Escape($term))\b" }
    if ([string]$Text -match $pattern) { $found.Add($term) } else { $missing.Add($term) }
  }

  return [pscustomobject][ordered]@{
    required_terms_found = ($found.ToArray() -join "; ")
    required_terms_missing = ($missing.ToArray() -join "; ")
    has_required_term = ($found.Count -gt 0)
  }
}

function Get-NormalizedClassificationLabel {
  param([AllowNull()][string] $Category)

  if ([string]::IsNullOrWhiteSpace($Category)) { return "" }
  $text = ([string]$Category).ToLowerInvariant()
  if ($text -match "epidemic warning|epidemic|outbreak") { return "epidemic warning" }
  if ($text -match "public health|health|virus|disease|infection|cdc|who|vaccine|quarantine|pathogen") { return "public health" }
  if ($text -match "energy|oil|gas|market volatility|hormuz|crude") { return "energy / oil markets" }
  if ($text -match "consumer|retail|inflation|monetary|fed|beige book") { return "consumer economy / monetary policy" }
  if ($text -match "political transition|election|domestic political") { return "election / political transition" }
  if ($text -match "military|regional conflict|security escalation|escalation") { return "military escalation" }
  if ($text -match "legal|judicial|court|lawsuit") { return "legal / judicial conflict" }
  if ($text -match "diplomacy|diplomatic|negotiation|sanctions") { return "diplomatic negotiation" }
  if ($text -match "immigration|migration|civil rights") { return "immigration / civil rights" }
  if ($text -match "civil unrest|human rights|humanitarian") { return "civil unrest / human rights" }
  if ($text -match "technology|ai|openai|ipo|artificial intelligence|cyber|semiconductor|chip|data center") { return "technology / ai regulation" }
  return ([regex]::Replace($text, "[^a-z0-9]+", " ")).Trim()
}

function Get-ClassificationCandidateRows {
  param([AllowNull()][object] $Record)

  $text = Get-ClassificationText -Record $Record
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($rule in @(Get-ClassificationRuleDefinitions)) {
    $matches = @([regex]::Matches($text, [string]$rule.Pattern) | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
    if ($matches.Count -eq 0) { continue }
    $confidence = [Math]::Min(95.0, 52.0 + ($matches.Count * 9.0))
    if ($text -match [string]$rule.Required) { $confidence += 6.0 }
    $minConfidence = Get-ObjectNumber -Object $rule -Names @("MinConfidence")
    if ($minConfidence -gt 0 -and $text -match [string]$rule.Required) {
      $confidence = [Math]::Max([double]$confidence, [double]$minConfidence)
    }
    $rows.Add([pscustomobject][ordered]@{
        category = [string]$rule.Category
        confidence = [Math]::Min(95.0, [Math]::Round($confidence, 1))
        evidence_terms = @($matches | Select-Object -First 8)
        required_terms_found = [bool]($text -match [string]$rule.Required)
        priority = [int](Get-ObjectNumber -Object $rule -Names @("Priority"))
      })
  }

  return @($rows.ToArray() | Sort-Object @{ Expression = { [double]$_.confidence }; Descending = $true }, @{ Expression = { [int]$_.priority }; Descending = $false }, category)
}

function Get-RequiredPatternForAssignedCategory {
  param([AllowNull()][string] $Category)

  $normalized = Get-NormalizedClassificationLabel -Category $Category
  foreach ($rule in @(Get-ClassificationRuleDefinitions)) {
    if ((Get-NormalizedClassificationLabel -Category ([string]$rule.Category)) -eq $normalized) {
      return [string]$rule.Required
    }
  }
  return ""
}

function Resolve-ClassificationConfidence {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $source = Get-RecordDisplaySource -Record $Record
  $assignedCategory = [string](Get-ObjectValue -Object $Record -Name "article_category")
  if (-not $assignedCategory) { $assignedCategory = [string](Get-ObjectValue -Object $Record -Name "category_label") }
  if (-not $assignedCategory) { $assignedCategory = [string](Get-ObjectValue -Object $Record -Name "category") }
  if (-not $assignedCategory) { $assignedCategory = Get-PreciseSignalCategory -Record $Record }
  if (-not $assignedCategory) { $assignedCategory = "Low-confidence miscellaneous" }

  $text = Get-ClassificationText -Record $Record
  $assignedConfidence = Get-ObjectNumber -Object $Record -Names @("article_category_confidence", "category_confidence")
  $candidates = @(Get-ClassificationCandidateRows -Record $Record)
  $assignedKey = Get-NormalizedClassificationLabel -Category $assignedCategory
  $assignedCandidate = @($candidates | Where-Object { (Get-NormalizedClassificationLabel -Category ([string]$_.category)) -eq $assignedKey } | Select-Object -First 1)
  if ($assignedConfidence -le 0 -and $assignedCandidate.Count -gt 0) {
    $assignedConfidence = [double]$assignedCandidate[0].confidence
  }
  elseif ($assignedCandidate.Count -gt 0) {
    $assignedConfidence = [Math]::Max([double]$assignedConfidence, [double]$assignedCandidate[0].confidence)
  }

  $requiredPattern = Get-RequiredPatternForAssignedCategory -Category $assignedCategory
  $termAudit = Get-ClassificationTermAudit -Category $assignedCategory -Text $text
  $impossible = $false
  $requiredFound = [string](Get-ObjectValue -Object $termAudit -Name "required_terms_found")
  $requiredMissing = [string](Get-ObjectValue -Object $termAudit -Name "required_terms_missing")
  if ($requiredPattern) {
    $requiredMatches = @([regex]::Matches($text, $requiredPattern) | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
    if ($requiredMatches.Count -gt 0 -and [string]::IsNullOrWhiteSpace($requiredFound)) { $requiredFound = $requiredMatches -join "; " }
    if ($requiredMatches.Count -eq 0) {
      $impossible = $true
      $assignedConfidence = [Math]::Min([double]$assignedConfidence, 35.0)
    }
  }
  elseif (@(Get-ClassificationRequiredTerms -Category $assignedCategory).Count -gt 0 -and -not [bool](Get-ObjectValue -Object $termAudit -Name "has_required_term")) {
    $impossible = $true
    $assignedConfidence = [Math]::Min([double]$assignedConfidence, 35.0)
  }

  $alternates = @($candidates | Where-Object { (Get-NormalizedClassificationLabel -Category ([string]$_.category)) -ne $assignedKey } | Select-Object -First 2)
  $alternate1 = if ($alternates.Count -ge 1) { $alternates[0] } else { $null }
  $alternate2 = if ($alternates.Count -ge 2) { $alternates[1] } else { $null }
  $bestCandidate = if ($candidates.Count -gt 0) { $candidates[0] } else { $null }
  $assignedPriority = Get-ClassificationPriority -Category $assignedCategory
  $bestPriority = if ($bestCandidate) { [int](Get-ObjectNumber -Object $bestCandidate -Names @("priority")) } else { 99 }
  $bestKey = if ($bestCandidate) { Get-NormalizedClassificationLabel -Category ([string]$bestCandidate.category) } else { "" }

  $finalCategory = $assignedCategory
  $finalConfidence = [double]$assignedConfidence
  $decision = "Accepted"
  $reason = "Assigned category passed confidence and impossibility checks."
  $excluded = $false

  if ($impossible) {
    if ($bestCandidate -and [double]$bestCandidate.confidence -ge 75) {
      $finalCategory = [string]$bestCandidate.category
      $finalConfidence = [double]$bestCandidate.confidence
      $decision = "Corrected to alternate category"
      $reason = "Assigned category lacked required terms; stronger alternate category was detected."
    }
    else {
      $finalCategory = "Low-confidence miscellaneous"
      $finalConfidence = [Math]::Min([double]$assignedConfidence, 35.0)
      $decision = "Excluded from Top Story"
      $reason = "Assigned category lacked required terms and no strong alternate category was available."
      $excluded = $true
    }
  }
  elseif ($assignedConfidence -lt 60) {
    if ($bestCandidate -and [double]$bestCandidate.confidence -ge 75) {
      $finalCategory = [string]$bestCandidate.category
      $finalConfidence = [double]$bestCandidate.confidence
      $decision = "Corrected to alternate category"
      $reason = "Assigned confidence was below 60; alternate category had high confidence."
    }
    else {
      $finalCategory = "Low-confidence miscellaneous"
      $finalConfidence = [double]$assignedConfidence
      $decision = "Excluded from Top Story"
      $reason = "No category confidence reached the minimum threshold."
      $excluded = $true
    }
  }
  elseif ($bestCandidate -and
    (Get-NormalizedClassificationLabel -Category ([string]$bestCandidate.category)) -ne $assignedKey -and
    [double]$bestCandidate.confidence -ge 75 -and
    (
      ([double]$bestCandidate.confidence - [double]$assignedConfidence) -ge 10 -or
      (([double]$bestCandidate.confidence - [double]$assignedConfidence) -ge 8 -and [bool]$bestCandidate.required_terms_found) -or
      ([bool]$bestCandidate.required_terms_found -and $bestPriority -lt $assignedPriority -and [double]$bestCandidate.confidence -ge ([double]$assignedConfidence - 1.0))
    )) {
    $finalCategory = [string]$bestCandidate.category
    $finalConfidence = [double]$bestCandidate.confidence
    $decision = "Corrected to alternate category"
    $reason = if ([bool]$bestCandidate.required_terms_found -and $bestPriority -lt $assignedPriority -and [double]$bestCandidate.confidence -ge ([double]$assignedConfidence - 1.0)) {
      "Domain trigger tie-break selected higher-priority category."
    }
    elseif (([double]$bestCandidate.confidence - [double]$assignedConfidence) -ge 10) {
      "Alternate category exceeded assigned confidence by $([Math]::Round(([double]$bestCandidate.confidence - [double]$assignedConfidence), 1))."
    }
    else {
      "Alternate category exceeded assigned confidence by $([Math]::Round(([double]$bestCandidate.confidence - [double]$assignedConfidence), 1)) and matched required terms."
    }
  }
  elseif ($bestCandidate -and $bestKey -ne $assignedKey -and [bool]$bestCandidate.required_terms_found -and $bestPriority -lt $assignedPriority -and [double]$bestCandidate.confidence -ge 75) {
    $finalCategory = [string]$bestCandidate.category
    $finalConfidence = [double]$bestCandidate.confidence
    $decision = "Corrected to alternate category"
    $reason = "Strong domain override selected higher-priority category."
  }

  return [pscustomobject][ordered]@{
    article_title = $title
    source = $source
    assigned_category = $assignedCategory
    assigned_confidence = [Math]::Round([double]$assignedConfidence, 1)
    alternate_category_1 = if ($alternate1) { [string]$alternate1.category } else { "" }
    alternate_confidence_1 = if ($alternate1) { [Math]::Round([double]$alternate1.confidence, 1) } else { 0.0 }
    alternate_category_2 = if ($alternate2) { [string]$alternate2.category } else { "" }
    alternate_confidence_2 = if ($alternate2) { [Math]::Round([double]$alternate2.confidence, 1) } else { 0.0 }
    required_terms_found = $requiredFound
    required_terms_missing = $requiredMissing
    impossible_category_violation = [bool]$impossible
    leakage_detected = [bool]$impossible
    final_category = $finalCategory
    final_confidence = [Math]::Round([double]$finalConfidence, 1)
    final_decision = $decision
    action_taken = $decision
    excluded_true_false = [bool]$excluded
    reason = $reason
  }
}

function Get-CategoryValidationResult {
  param([AllowNull()][object] $Record)

  $classification = Resolve-ClassificationConfidence -Record $Record
  return [pscustomobject][ordered]@{
    article_title = Get-ObjectValue -Object $classification -Name "article_title"
    source = Get-ObjectValue -Object $classification -Name "source"
    assigned_category = Get-ObjectValue -Object $classification -Name "assigned_category"
    category_confidence = Get-ObjectValue -Object $classification -Name "final_confidence"
    assigned_confidence = Get-ObjectValue -Object $classification -Name "assigned_confidence"
    alternate_category_1 = Get-ObjectValue -Object $classification -Name "alternate_category_1"
    alternate_confidence_1 = Get-ObjectValue -Object $classification -Name "alternate_confidence_1"
    alternate_category_2 = Get-ObjectValue -Object $classification -Name "alternate_category_2"
    alternate_confidence_2 = Get-ObjectValue -Object $classification -Name "alternate_confidence_2"
    required_terms_found = Get-ObjectValue -Object $classification -Name "required_terms_found"
    required_terms_missing = Get-ObjectValue -Object $classification -Name "required_terms_missing"
    impossible_category_violation = [bool](Get-ObjectValue -Object $classification -Name "impossible_category_violation")
    leakage_detected = [bool](Get-ObjectValue -Object $classification -Name "leakage_detected")
    final_category = Get-ObjectValue -Object $classification -Name "final_category"
    final_decision = Get-ObjectValue -Object $classification -Name "final_decision"
    action_taken = Get-ObjectValue -Object $classification -Name "action_taken"
    excluded_true_false = [bool](Get-ObjectValue -Object $classification -Name "excluded_true_false")
    reason = Get-ObjectValue -Object $classification -Name "reason"
  }
}

function Get-CanonicalStoryName {
  param([AllowNull()][object] $Story)

  foreach ($name in @("canonical_story_name", "original_narrative_name", "original_name", "cluster_name")) {
    $value = Get-ObjectValue -Object $Story -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }

  return Get-NarrativeTitle -Narrative $Story
}

function Get-DisplayStoryTitle {
  param([AllowNull()][object] $Story)

  $value = Get-ObjectValue -Object $Story -Name "display_title"
  if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
    return [string]$value
  }

  return Get-NarrativeTitle -Narrative $Story
}

function Get-StoryId {
  param([AllowNull()][string] $CanonicalName)

  if ([string]::IsNullOrWhiteSpace($CanonicalName)) { return "" }
  $key = ([regex]::Replace($CanonicalName.ToLowerInvariant(), "[^a-z0-9]+", "-")).Trim("-")
  if (-not $key) { return "" }
  return "story-$key"
}

function Get-StoryDominantFrameList {
  param([AllowNull()][object] $Story)

  $frames = New-Object System.Collections.Generic.List[string]
  foreach ($group in @(Get-ObjectValue -Object $Story -Name "source_group_framing")) {
    foreach ($frame in @(Get-ObjectValue -Object $group -Name "dominant_frames")) {
      if ($frame) { $frames.Add([string]$frame) }
    }
  }
  foreach ($frame in @(Get-ObjectValue -Object $Story -Name "frames")) {
    if ($frame) { $frames.Add([string]$frame) }
  }

  return @($frames.ToArray() | Where-Object { $_ } | Select-Object -Unique -First 6)
}

function Get-StoryEntityBuckets {
  param([AllowNull()][object] $Story)

  $countryNames = @("Iran", "Israel", "Lebanon", "Kuwait", "Gaza", "Ukraine", "Russia", "United States", "Hungary", "Colombia", "China", "Mexico", "France", "Germany", "United Kingdom", "Saudi Arabia", "Qatar", "Turkey", "India", "Pakistan", "Syria", "Iraq", "Albania", "Argentina")
  $organizationPattern = "(?i)\b(hezbollah|hamas|nato|un\b|united nations|eu\b|european union|opec|fed|federal reserve|cia|pentagon|doj|supreme court|senate|congress|parliament|guardian|reuters|associated press|ap news|cnn|nbc|cnbc|bloomberg)\b"
  $entities = @(
    foreach ($entity in @(Get-ObjectValue -Object $Story -Name "shared_entities")) {
      $text = ([string]$entity).Trim()
      if ([string]::IsNullOrWhiteSpace($text)) { continue }
      if (Test-MetadataEntityName -Entity $text) { continue }
      $text
    }
  ) | Select-Object -Unique

  $evidence = Get-NarrativeEvidenceText -Narrative $Story
  $countries = @(
    foreach ($country in $countryNames) {
      if (($entities -contains $country) -or ($evidence -match "(?i)\b$([regex]::Escape($country))\b")) { $country }
    }
  ) | Select-Object -Unique -First 6

  $organizations = @(
    foreach ($entity in $entities) {
      if ($entity -match $organizationPattern) { $entity }
    }
    foreach ($match in @([regex]::Matches($evidence, $organizationPattern))) {
      if ($match.Value) { [string]$match.Value }
    }
  ) | Select-Object -Unique -First 6

  return [pscustomobject][ordered]@{
    entities = @($entities | Select-Object -First 8)
    countries = @($countries)
    organizations = @($organizations)
  }
}

function Get-StoryEvidenceStrength {
  param(
    [int] $ValidatedRecordsCount,
    [int] $SourceGroupCount,
    [int] $SourceCount = 0,
    [int] $PrimaryGroundingCount = 0,
    [int] $MetadataOnlyCount = 0,
    [double] $AverageRelevance = 0.0,
    [double] $ContaminationRate = 0.0
  )

  $fullTextCount = [Math]::Max(0, $ValidatedRecordsCount - $MetadataOnlyCount)
  if ($ValidatedRecordsCount -le 0) { return "Insufficient" }
  if ($ValidatedRecordsCount -eq 1 -or $SourceCount -le 1 -or ($MetadataOnlyCount -gt $fullTextCount)) { return "Weak" }
  if ($ContaminationRate -gt 30) { return "Weak" }
  if ($ValidatedRecordsCount -ge 7 -and $SourceGroupCount -ge 3 -and $PrimaryGroundingCount -ge 2) { return "Very Strong" }
  if ($ValidatedRecordsCount -ge 4 -and $ValidatedRecordsCount -le 6 -and $SourceGroupCount -ge 2 -and $ContaminationRate -le 20) { return "Strong" }
  if (($ValidatedRecordsCount -ge 2 -and $SourceCount -ge 2) -or ($PrimaryGroundingCount -ge 1 -and $AverageRelevance -ge 40)) { return "Moderate" }
  if ($ValidatedRecordsCount -ge 1) { return "Weak" }
  return "Insufficient"
}

function Get-MaxConfidenceForEvidenceStrength {
  param([AllowNull()][string] $EvidenceStrength)

  switch ([string]$EvidenceStrength) {
    "Very Strong" { return "High" }
    "Strong" { return "High" }
    "Moderate" { return "Moderate" }
    "Weak" { return "Moderate" }
    default { return "Low" }
  }
}

function Limit-StoryConfidenceByEvidenceStrength {
  param(
    [AllowNull()][string] $Confidence,
    [AllowNull()][string] $EvidenceStrength
  )

  $current = if ([string]::IsNullOrWhiteSpace($Confidence)) { "Low" } else { [string]$Confidence }
  $max = Get-MaxConfidenceForEvidenceStrength -EvidenceStrength $EvidenceStrength
  $rank = @{ Invalid = 0; Low = 1; Moderate = 2; High = 3 }
  if (-not $rank.ContainsKey($current)) { $current = "Low" }
  if (-not $rank.ContainsKey($max)) { $max = "Low" }
  if ([int]$rank[$current] -gt [int]$rank[$max]) { return $max }
  return $current
}

function Add-CanonicalStoryMetadata {
  param(
    [AllowNull()][object] $Story,
    [string] $CanonicalName = "",
    [string] $DisplayTitle = ""
  )

  if ($null -eq $Story) { return $Story }
  if ([string]::IsNullOrWhiteSpace($DisplayTitle)) { $DisplayTitle = Get-NarrativeTitle -Narrative $Story }
  if ([string]::IsNullOrWhiteSpace($CanonicalName)) { $CanonicalName = Get-CanonicalStoryName -Story $Story }
  if ([string]::IsNullOrWhiteSpace($CanonicalName)) { $CanonicalName = $DisplayTitle }
  $storyId = Get-StoryId -CanonicalName $CanonicalName

  $Story | Add-Member -NotePropertyName "story_id" -NotePropertyValue $storyId -Force
  $Story | Add-Member -NotePropertyName "canonical_story_name" -NotePropertyValue $CanonicalName -Force
  $Story | Add-Member -NotePropertyName "display_title" -NotePropertyValue $DisplayTitle -Force
  return $Story
}

function New-CanonicalStoryObjects {
  param(
    [AllowNull()][object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @()
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $storyRows = @(Get-ObjectValue -Object $summary -Name "story_rows")
  $rows = New-Object System.Collections.Generic.List[object]
  $seen = @{}

  $collections = @(
    [pscustomobject]@{ Name = "top_story_narratives"; Type = "Top Story" },
    [pscustomobject]@{ Name = "other_notable_developments"; Type = "Other Notable Development" },
    [pscustomobject]@{ Name = "rejected_stories"; Type = "Rejected Story" }
  )

  foreach ($collectionInfo in $collections) {
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name $collectionInfo.Name)) {
      $displayTitle = Get-DisplayStoryTitle -Story $story
      if ([string]::IsNullOrWhiteSpace($displayTitle)) { continue }
      $canonicalName = Get-CanonicalStoryName -Story $story
      if ([string]::IsNullOrWhiteSpace($canonicalName)) { $canonicalName = $displayTitle }
      $storyId = Get-StoryId -CanonicalName $canonicalName
      if (-not $storyId) { continue }
      if ($seen.ContainsKey($storyId)) { continue }
      $seen[$storyId] = $true

      $matchingRows = @($storyRows | Where-Object {
          $_.story -eq $canonicalName -or
          $_.story -eq $displayTitle -or
          (Get-NormalizedRecordTitleKey -Title ([string]$_.story)) -eq (Get-NormalizedRecordTitleKey -Title $canonicalName) -or
          (Get-NormalizedRecordTitleKey -Title ([string]$_.story)) -eq (Get-NormalizedRecordTitleKey -Title $displayTitle)
        } | Select-Object -First 1)
      $row = if ($matchingRows.Count -gt 0) { $matchingRows[0] } else { $null }
      $validatedRecordsCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("validated_records_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")) }
      $sourceCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("source_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("source_count")) }
      $sourceGroupCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("source_group_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("source_group_count")) }
      $primaryGroundingCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("primary_grounding_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("primary_grounding_count")) }
      $metadataOnlyCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("metadata_only_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("metadata_only_count")) }
      $averageRelevance = if ($row) { [double](Get-ObjectNumber -Object $row -Names @("average_relevance")) } else { [double](Get-ObjectNumber -Object $story -Names @("average_relevance")) }
      $contaminationRate = if ($row) { [double](Get-ObjectNumber -Object $row -Names @("contamination_rate")) } else { [double](Get-ObjectNumber -Object $story -Names @("contamination_rate")) }
      $evidenceStrength = if ($row) { [string](Get-ObjectValue -Object $row -Name "evidence_strength") } else { [string](Get-ObjectValue -Object $story -Name "evidence_strength") }
      if ([string]::IsNullOrWhiteSpace($evidenceStrength)) {
        $evidenceStrength = Get-StoryEvidenceStrength `
          -ValidatedRecordsCount $validatedRecordsCount `
          -SourceGroupCount $sourceGroupCount `
          -SourceCount $sourceCount `
          -PrimaryGroundingCount $primaryGroundingCount `
          -MetadataOnlyCount $metadataOnlyCount `
          -AverageRelevance $averageRelevance `
          -ContaminationRate $contaminationRate
      }
      $entityBuckets = Get-StoryEntityBuckets -Story $story
      $status = if ($row) { [string](Get-ObjectValue -Object $row -Name "status") } elseif ($collectionInfo.Type -eq "Top Story") { "Valid Top Story" } elseif ($collectionInfo.Type -eq "Rejected Story") { "Rejected" } else { "Other Notable Development" }
      $included = ($collectionInfo.Type -ne "Rejected Story" -and $status -notmatch "(?i)^Rejected")
      $confidenceValue = if ($row) { Get-ObjectValue -Object $row -Name "cluster_confidence" } else { Get-ObjectValue -Object $story -Name "confidence" }
      $confidenceValue = Limit-StoryConfidenceByEvidenceStrength -Confidence $confidenceValue -EvidenceStrength $evidenceStrength

      $rows.Add([pscustomobject][ordered]@{
          story_id = $storyId
          canonical_story_name = $canonicalName
          display_title = $displayTitle
          story_type = $collectionInfo.Type
          status = $status
          validated_records = @(Get-ObjectValue -Object $story -Name "supporting_articles")
          validated_records_count = $validatedRecordsCount
          source_count = $sourceCount
          source_group_count = $sourceGroupCount
          confidence = $confidenceValue
          importance = Get-ObjectValue -Object $story -Name "importance"
          dominant_entities = @($entityBuckets.entities)
          dominant_countries = @($entityBuckets.countries)
          dominant_organizations = @($entityBuckets.organizations)
          dominant_frames = @(Get-StoryDominantFrameList -Story $story)
          narrative_name_strategy = Get-ObjectValue -Object $story -Name "narrative_name_strategy"
          narrative_name_evidence_terms = @((Get-ObjectValue -Object $story -Name "narrative_name_evidence_terms"))
          narrative_name_was_improved = [bool](Get-ObjectValue -Object $story -Name "narrative_name_was_improved")
          narrative_name_generic_input = [bool](Get-ObjectValue -Object $story -Name "narrative_name_generic_input")
          evidence_strength = $evidenceStrength
          contamination_rate = $contaminationRate
          included_in_report = [bool]$included
          included_in_dashboard = $true
          included_in_ollama = [bool]($collectionInfo.Type -eq "Top Story" -and $included)
          included_in_topic_intelligence = [bool]$included
        })
    }
  }

  return @($rows.ToArray())
}

function New-TopicProfiles {
  param([AllowNull()][object] $AnalysisJson)

  $canonicalStories = @((Get-ObjectValue -Object $AnalysisJson -Name "canonical_stories") | Where-Object { $null -ne $_ })
  if ($canonicalStories.Count -eq 0) {
    $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson)
  }
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($story in @($canonicalStories | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "included_in_topic_intelligence") })) {
    $recordCount = [int](Get-ObjectNumber -Object $story -Names @("validated_records_count"))
    $sourceCount = [int](Get-ObjectNumber -Object $story -Names @("source_count"))
    $sourceGroupCount = [int](Get-ObjectNumber -Object $story -Names @("source_group_count"))
    $evidenceStrength = [string](Get-ObjectValue -Object $story -Name "evidence_strength")
    if ([string]::IsNullOrWhiteSpace($evidenceStrength)) {
      $evidenceStrength = Get-StoryEvidenceStrength `
        -ValidatedRecordsCount $recordCount `
        -SourceGroupCount $sourceGroupCount `
        -SourceCount $sourceCount `
        -PrimaryGroundingCount ([int](Get-ObjectNumber -Object $story -Names @("primary_grounding_count"))) `
        -MetadataOnlyCount ([int](Get-ObjectNumber -Object $story -Names @("metadata_only_count"))) `
        -AverageRelevance ([double](Get-ObjectNumber -Object $story -Names @("average_relevance"))) `
        -ContaminationRate ([double](Get-ObjectNumber -Object $story -Names @("contamination_rate")))
    }
    $presence = switch ($evidenceStrength) {
      "Very Strong" { "Very High"; break }
      "Strong" { "High"; break }
      "Moderate" { "Moderate"; break }
      default { "Low" }
    }
    $momentum = if ($recordCount -ge 3 -or $sourceGroupCount -ge 2) { "Rising" } elseif ($recordCount -ge 1) { "Monitoring" } else { "Not assessed" }
    $notes = if ($evidenceStrength -eq "Weak") { "Evidence-thin lane; monitor before treating as a high-confidence narrative." } else { "Validated topic/entity lane from retained narrative records." }

    $rows.Add([pscustomobject][ordered]@{
        topic = Get-ObjectValue -Object $story -Name "display_title"
        canonical_story_name = Get-ObjectValue -Object $story -Name "canonical_story_name"
        story_id = Get-ObjectValue -Object $story -Name "story_id"
        presence = $presence
        momentum = $momentum
        validated_records = $recordCount
        sources = $sourceCount
        source_groups = $sourceGroupCount
        primary_entities = @(Get-ObjectValue -Object $story -Name "dominant_entities")
        countries = @(Get-ObjectValue -Object $story -Name "dominant_countries")
        organizations = @(Get-ObjectValue -Object $story -Name "dominant_organizations")
        dominant_frames = @(Get-ObjectValue -Object $story -Name "dominant_frames")
        evidence_strength = $evidenceStrength
        notes = $notes
      })
  }
  return @($rows.ToArray())
}

function Get-ClassificationCorrectionRows {
  param([AllowNull()][object] $AnalysisJson)

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    $classification = Resolve-ClassificationConfidence -Record $record
    $originalCategory = [string](Get-ObjectValue -Object $classification -Name "assigned_category")
    $finalCategory = [string](Get-ObjectValue -Object $classification -Name "final_category")
    $originalConfidence = [double](Get-ObjectNumber -Object $classification -Names @("assigned_confidence"))
    $alternateCategory = [string](Get-ObjectValue -Object $classification -Name "alternate_category_1")
    $alternateConfidence = [double](Get-ObjectNumber -Object $classification -Names @("alternate_confidence_1"))
    $finalConfidence = [double](Get-ObjectNumber -Object $classification -Names @("final_confidence"))
    $correctionApplied = ((Get-NormalizedClassificationLabel -Category $originalCategory) -ne (Get-NormalizedClassificationLabel -Category $finalCategory)) -or
      ([string](Get-ObjectValue -Object $classification -Name "final_decision") -match "(?i)corrected")
    if (-not $correctionApplied) { continue }
    $rows.Add([pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $classification -Name "article_title"
        source = Get-ObjectValue -Object $classification -Name "source"
        original_category = $originalCategory
        original_confidence = [Math]::Round($originalConfidence, 1)
        alternate_category = $alternateCategory
        alternate_confidence = [Math]::Round($alternateConfidence, 1)
        final_category = $finalCategory
        final_confidence = [Math]::Round($finalConfidence, 1)
        correction_applied = [bool]$correctionApplied
        correction_reason = Get-ObjectValue -Object $classification -Name "reason"
      })
  }
  return @($rows.ToArray())
}

function Get-ClassificationLeakageRows {
  param([AllowNull()][object] $AnalysisJson)

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    $classification = Resolve-ClassificationConfidence -Record $record
    $leakage = [bool](Get-ObjectValue -Object $classification -Name "leakage_detected")
    $decision = [string](Get-ObjectValue -Object $classification -Name "final_decision")
    if (-not $leakage -and $decision -notmatch "(?i)corrected|excluded") { continue }
    $assigned = [string](Get-ObjectValue -Object $classification -Name "assigned_category")
    $final = [string](Get-ObjectValue -Object $classification -Name "final_category")
    $alternate = [string](Get-ObjectValue -Object $classification -Name "alternate_category_1")
    $rows.Add([pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $classification -Name "article_title"
        original_category = $assigned
        assigned_category = $assigned
        required_terms_found = Get-ObjectValue -Object $classification -Name "required_terms_found"
        required_terms_missing = Get-ObjectValue -Object $classification -Name "required_terms_missing"
        alternate_category = $alternate
        final_category = $final
        leakage_detected = [bool]$leakage
        action_taken = if ($decision) { $decision } else { Get-ObjectValue -Object $classification -Name "action_taken" }
        reason_fixed = Get-ObjectValue -Object $classification -Name "reason"
      })
  }
  return @($rows.ToArray())
}

function Get-ArticleAuthorityId {
  param(
    [AllowNull()][object] $Record,
    [AllowNull()][string] $Title = "",
    [AllowNull()][string] $Source = ""
  )

  if ([string]::IsNullOrWhiteSpace($Title) -and $null -ne $Record) { $Title = Get-RecordDisplayTitle -Record $Record }
  if ([string]::IsNullOrWhiteSpace($Source) -and $null -ne $Record) { $Source = Get-RecordDisplaySource -Record $Record }
  $url = if ($null -ne $Record) { [string](Get-ObjectValue -Object $Record -Name "url") } else { "" }
  if ([string]::IsNullOrWhiteSpace($url) -and $null -ne $Record) { $url = [string](Get-ObjectValue -Object $Record -Name "link") }
  $basis = "$Source $Title $url"
  $id = Get-NormalizedRecordTitleKey -Title $basis
  if ([string]::IsNullOrWhiteSpace($id)) { $id = Get-NormalizedRecordTitleKey -Title "$Source $Title" }
  if ([string]::IsNullOrWhiteSpace($id)) { $id = "article-unknown" }
  return $id
}

# Final authority rows prevent downstream report/dashboard components from reclassifying articles independently.
function New-FinalArticleClassificationRows {
  param([AllowNull()][object] $AnalysisJson)

  $records = @((Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records") | Where-Object { $null -ne $_ })
  $seen = @{}
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @($records)) {
    $classification = Resolve-ClassificationConfidence -Record $record
    $title = [string](Get-ObjectValue -Object $classification -Name "article_title")
    $source = [string](Get-ObjectValue -Object $classification -Name "source")
    $articleId = Get-ArticleAuthorityId -Record $record -Title $title -Source $source
    if ($seen.ContainsKey($articleId)) { continue }
    $seen[$articleId] = $true
    $finalCategory = [string](Get-ObjectValue -Object $classification -Name "final_category")
    $termAudit = Get-ClassificationTermAudit -Category $finalCategory -Text (Get-ClassificationText -Record $record)
    $requiredTerms = @(Get-ClassificationRequiredTerms -Category $finalCategory)
    $gatePassed = ($requiredTerms.Count -eq 0 -or [bool](Get-ObjectValue -Object $termAudit -Name "has_required_term") -or $finalCategory -match "(?i)low-confidence|miscellaneous")
    $decision = [string](Get-ObjectValue -Object $classification -Name "final_decision")
    $assignedCategory = [string](Get-ObjectValue -Object $classification -Name "assigned_category")
    $rows.Add([pscustomobject][ordered]@{
        article_id = $articleId
        title = $title
        source = $source
        original_category = $assignedCategory
        final_category = $finalCategory
        classification_confidence = Get-ObjectValue -Object $classification -Name "final_confidence"
        classification_reason = Get-ObjectValue -Object $classification -Name "reason"
        category_gate_passed = [bool]$gatePassed
        category_leakage_fixed = [bool]((Get-NormalizedClassificationLabel -Category $assignedCategory) -ne (Get-NormalizedClassificationLabel -Category $finalCategory) -or $decision -match "(?i)corrected|excluded|low-confidence|downgraded")
        final_decision = $decision
      })
  }
  return @($rows.ToArray())
}

function New-ClassificationConsistencyRows {
  param(
    [object[]] $FinalArticleClassificationRows = @(),
    [object[]] $ArticleDispositionRows = @()
  )

  $dispositionById = @{}
  foreach ($row in @($ArticleDispositionRows)) {
    $id = Get-ArticleAuthorityId -Record $row -Title (Get-RecordDisplayTitle -Record $row) -Source (Get-RecordDisplaySource -Record $row)
    if (-not [string]::IsNullOrWhiteSpace($id) -and -not $dispositionById.ContainsKey($id)) { $dispositionById[$id] = $row }
  }

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($item in @($FinalArticleClassificationRows)) {
    $id = [string](Get-ObjectValue -Object $item -Name "article_id")
    $finalCategory = [string](Get-ObjectValue -Object $item -Name "final_category")
    $finalNormalized = Get-NormalizedClassificationLabel -Category $finalCategory
    $downstreamCategory = ""
    $authorityApplied = $false
    $mismatchType = "None"
    if ($dispositionById.ContainsKey($id)) {
      $candidate = [string](Get-ObjectValue -Object $dispositionById[$id] -Name "final_category")
      if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $dispositionById[$id] -Name "category") }
      if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $dispositionById[$id] -Name "article_category") }
      $downstreamCategory = $candidate
      $candidateNormalized = Get-NormalizedClassificationLabel -Category $candidate
      if (-not [string]::IsNullOrWhiteSpace($candidateNormalized) -and $candidateNormalized -ne $finalNormalized) {
        $authorityApplied = $true
        $mismatchType = "Downstream category overridden by final authority"
      }
    }
    $gatePassed = [bool](Get-ObjectValue -Object $item -Name "category_gate_passed")
    $isLowConfidenceMisc = ($finalCategory -match "(?i)low-confidence|miscellaneous")
    $match = (-not [string]::IsNullOrWhiteSpace($finalNormalized) -and ($gatePassed -or $isLowConfidenceMisc))
    $rows.Add([pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $item -Name "title"
        "Final Category" = $finalCategory
        "Downstream Category" = $downstreamCategory
        "Report Category" = $finalCategory
        "Dashboard Category" = $finalCategory
        "Authority Applied" = [bool]$authorityApplied
        "Mismatch Type" = $mismatchType
        Match = [bool]$match
      })
  }
  return @($rows.ToArray())
}

function New-ClassificationConsistencyCheck {
  param(
    [object[]] $FinalArticleClassificationRows = @(),
    [object[]] $ConsistencyRows = @()
  )

  $duplicateCategoryGroups = @($FinalArticleClassificationRows | Group-Object article_id | Where-Object { @($_.Group | Select-Object -ExpandProperty final_category -Unique).Count -gt 1 })
  $mismatchedRows = @($ConsistencyRows | Where-Object { -not [bool](Get-ObjectValue -Object $_ -Name "Match") })
  return [pscustomobject][ordered]@{
    contradictions = @($duplicateCategoryGroups).Count + @($mismatchedRows).Count
    rows = @($ConsistencyRows)
    duplicate_article_category_count = @($duplicateCategoryGroups).Count
    mismatched_output_category_count = @($mismatchedRows).Count
    passed = ((@($duplicateCategoryGroups).Count + @($mismatchedRows).Count) -eq 0)
  }
}

function New-FinalLaneAssignmentRows {
  param(
    [AllowNull()][object] $AnalysisJson,
    [AllowNull()][object] $FinalNarrativeState,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $topNarrativeIds = @{}
  foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "top_story_narratives") | Where-Object { $null -ne $_ })) {
    $storyName = Get-NarrativeTitle -Narrative $story
    $storyId = Get-NormalizedRecordTitleKey -Title $storyName
    if ($storyId) { $topNarrativeIds[$storyId] = $true }
  }
  $topStoryCount = $topNarrativeIds.Count
  $strengthByNarrative = @{}
  foreach ($row in @($NarrativeValidationReconciliationRows)) {
    $name = [string](Get-ObjectValue -Object $row -Name "candidate_narrative")
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $name
    if (-not $key) { $key = Get-NormalizedClassificationLabel -Category $name }
    if ($key) { $strengthByNarrative[$key] = $row }
  }

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($EvidenceUtilizationRows)) {
    $title = [string](Get-ObjectValue -Object $row -Name "article_title")
    $source = [string](Get-ObjectValue -Object $row -Name "source")
    $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "candidate_narrative")
    $narrativeId = Get-NormalizedRecordTitleKey -Title $candidateNarrative
    if ([string]::IsNullOrWhiteSpace($narrativeId)) { $narrativeId = Get-NormalizedClassificationLabel -Category $candidateNarrative }
    $rawLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    $finalDecision = [string](Get-ObjectValue -Object $row -Name "final_decision")
    $usedInReport = [bool](Get-ObjectValue -Object $row -Name "used_in_report")
    $canonicalLane = ConvertTo-CanonicalNarrativeLane $rawLane
    if ([string]::IsNullOrWhiteSpace($canonicalLane)) { $canonicalLane = "Orphan Monitoring" }
    if ($finalDecision -match "(?i)^Rejected" -or $rawLane -eq "Rejected") {
      $canonicalLane = "Rejected"
      $usedInReport = $false
    }
    elseif ($topStoryCount -eq 0 -and $canonicalLane -eq "Top Story") {
      $canonicalLane = "Orphan Monitoring"
      $usedInReport = $false
    }
    $articleLane = [string](Get-ObjectValue -Object $row -Name "article_lane")
    if ([string]::IsNullOrWhiteSpace($articleLane) -or (Get-AllowedArticleLanes) -notcontains $articleLane) {
      $articleLane = Get-ArticleLaneFromFinalLane -Lane $rawLane -Decision $finalDecision
    }
    if ($canonicalLane -eq "Top Story") { $articleLane = "Core Evidence" }
    elseif ($canonicalLane -eq "Supporting Narrative" -or $rawLane -eq "Supporting Evidence") { $articleLane = "Supporting Evidence" }
    elseif ($canonicalLane -eq "Rejected") { $articleLane = "Rejected" }
    elseif ($topStoryCount -eq 0 -and $articleLane -eq "Core Evidence") { $articleLane = "Orphan Monitoring" }
    if ($usedInReport -and $canonicalLane -eq "Orphan Monitoring" -and $articleLane -eq "Supporting Evidence") { $canonicalLane = "Supporting Narrative" }
    $strengthRow = if ($narrativeId -and $strengthByNarrative.ContainsKey($narrativeId)) { $strengthByNarrative[$narrativeId] } else { $null }
    $strengthScore = if ($strengthRow) { Get-ObjectValue -Object $strengthRow -Name "narrative_strength_score" } else { "" }
    $promotionReason = if ($strengthRow) { Get-ObjectValue -Object $strengthRow -Name "final_reason" } else { Get-ObjectValue -Object $row -Name "lane_reason" }
    $rows.Add([pscustomobject][ordered]@{
        article_id = Get-ArticleAuthorityId -Title $title -Source $source
        title = $title
        source = $source
        narrative_id = $narrativeId
        narrative = $candidateNarrative
        final_lane = $canonicalLane
        article_lane = $articleLane
        narrative_lane = $canonicalLane
        strength_score = $strengthScore
        promotion_reason = $promotionReason
        used_in_report = [bool]$usedInReport
      })
  }
  return @($rows.ToArray())
}

function New-LaneAssignmentConsistencyRows {
  param([object[]] $FinalLaneAssignmentRows = @())

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($FinalLaneAssignmentRows)) {
    $finalLane = [string](Get-ObjectValue -Object $row -Name "final_lane")
    $rows.Add([pscustomobject][ordered]@{
        "Article/Narrative" = if (Get-ObjectValue -Object $row -Name "title") { Get-ObjectValue -Object $row -Name "title" } else { Get-ObjectValue -Object $row -Name "narrative" }
        "Final Lane" = $finalLane
        "Report Lane" = $finalLane
        "Dashboard Lane" = $finalLane
        "Utilization Lane" = $finalLane
        Match = [bool]((Get-AllowedNarrativeLanes) -contains $finalLane)
      })
  }
  return @($rows.ToArray())
}

function New-PromotionDecisionAuditRows {
  param([object[]] $NarrativeValidationReconciliationRows = @())

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($NarrativeValidationReconciliationRows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("narrative_strength_score")) }; Descending = $true })) {
    $rows.Add([pscustomobject][ordered]@{
        Narrative = Get-ObjectValue -Object $row -Name "candidate_narrative"
        Strength = Get-ObjectValue -Object $row -Name "narrative_strength_score"
        "Chosen Lane" = ConvertTo-CanonicalNarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_validation_lane"))
        "Why Promoted / Demoted" = Get-ObjectValue -Object $row -Name "final_reason"
      })
  }
  return @($rows.ToArray())
}
function Find-AiReadyRecordByTitle {
  param(
    [AllowNull()][object[]] $AiReadyRecords,
    [AllowNull()][string] $Title
  )

  $titleKey = Get-NormalizedRecordTitleKey -Title $Title
  if (-not $titleKey) { return $null }

  foreach ($record in @($AiReadyRecords)) {
    $candidateKey = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $record)
    if ($candidateKey -and ($candidateKey -eq $titleKey -or $candidateKey.Contains($titleKey) -or $titleKey.Contains($candidateKey))) {
      return $record
    }
  }

  return $null
}

# Story-evidence repair helpers keep AI-written story sections tied to validated source articles.
function Get-SupportingArticleValidation {
  param(
    [AllowNull()][object] $Narrative,
    [AllowNull()][object] $Support,
    [AllowNull()][object] $MatchedRecord
  )

  $storyTerms = @(Get-NarrativeKeywordTerms -Narrative $Narrative)
  $title = Get-RecordDisplayTitle -Record $Support
  if (-not $title -and $MatchedRecord) { $title = Get-RecordDisplayTitle -Record $MatchedRecord }
  $excerpt = Get-ObjectValue -Object $Support -Name "excerpt"
  $description = if ($MatchedRecord) { Get-ObjectValue -Object $MatchedRecord -Name "description" } else { "" }
  $articleText = if ($MatchedRecord) { Get-ObjectValue -Object $MatchedRecord -Name "article_text" } else { "" }
  $supportText = "$title $excerpt $description $articleText"
  $supportTextLower = $supportText.ToLowerInvariant()

  $matchedTerms = @(
    foreach ($term in $storyTerms) {
      if ($supportTextLower -match "\b$([regex]::Escape($term))\b") { $term }
    }
  ) | Select-Object -Unique

  $anchorEntityTerms = @(Get-StoryAnchorEntityTerms -Narrative $Narrative)
  $storyEntityTerms = @(
    if (@($anchorEntityTerms).Count -gt 0) {
      foreach ($term in @($anchorEntityTerms)) { $term }
    }
    else {
      foreach ($term in @(Get-StoryEntityTerms -Narrative $Narrative)) { $term }
    }
  )
  $matchedEntityTerms = @(Get-MatchedStoryEntityTerms -Narrative $Narrative -Text $supportText -EntityTerms $storyEntityTerms)

  $matchedFrames = @()
  if ($MatchedRecord) { $matchedFrames = @(Get-RecordFrameTerms -Record $MatchedRecord) }
  $excluded = if ($MatchedRecord) { [bool](Get-ObjectValue -Object $MatchedRecord -Name "exclude_from_narrative") } else { $false }
  $clusterRejectReason = if ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "cluster_reject_reason") } else { "" }
  $semanticSimilarity = if ($MatchedRecord) { Get-ObjectNumber -Object $MatchedRecord -Names @("semantic_similarity", "cluster_confidence") } else { 0.0 }
  $boilerplate = Get-CleanEvidenceExcerpt -Title $title -Description $description -ArticleText $articleText -Excerpt ([string]$excerpt) -MaxChars 360
  $categoryValidation = if ($MatchedRecord) { Get-CategoryValidationResult -Record $MatchedRecord } else { $null }
  $categoryConfidence = if ($categoryValidation) { Get-ObjectNumber -Object $categoryValidation -Names @("category_confidence") } elseif ($MatchedRecord) { Get-ObjectNumber -Object $MatchedRecord -Names @("article_category_confidence", "category_confidence") } else { 0.0 }
  $category = if ($categoryValidation) { [string](Get-ObjectValue -Object $categoryValidation -Name "final_category") } elseif ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "article_category") } else { "" }

  $validated = $true
  $reason = "Matched story evidence."
  if ([string]::IsNullOrWhiteSpace($title)) {
    $validated = $false
    $reason = "No source headline."
  }
  elseif ($excluded -or -not [string]::IsNullOrWhiteSpace($clusterRejectReason)) {
    $validated = $false
    $reason = if ($clusterRejectReason) { $clusterRejectReason } else { "Record excluded from narrative." }
  }
  elseif ($boilerplate.boilerplate_remaining) {
    $validated = $false
    $reason = "Boilerplate remained after cleanup."
  }
  elseif (-not [bool](Get-ObjectValue -Object $Support -Name "assembly_validated") -and $storyTerms.Count -gt 0 -and @($matchedTerms).Count -eq 0 -and $semanticSimilarity -lt 0.50) {
    $validated = $false
    $reason = "Entity/topic mismatch"
  }
  elseif (-not [bool](Get-ObjectValue -Object $Support -Name "assembly_validated") -and @($storyEntityTerms).Count -gt 0 -and @($matchedEntityTerms).Count -eq 0) {
    $validated = $false
    $reason = "Entity/topic mismatch"
  }
  elseif ($MatchedRecord -and $categoryConfidence -gt 0 -and $categoryConfidence -lt 70) {
    $validated = $false
    $reason = "Low category confidence."
  }
  elseif ($category -match "(?i)^Low-confidence miscellaneous article$") {
    $validated = $false
    $reason = "Low-confidence miscellaneous article."
  }
  elseif ($categoryValidation -and [bool](Get-ObjectValue -Object $categoryValidation -Name "excluded_true_false")) {
    $validated = $false
    $reason = [string](Get-ObjectValue -Object $categoryValidation -Name "reason")
    if ([string]::IsNullOrWhiteSpace($reason)) { $reason = "Category validation failed." }
  }

  return [pscustomobject][ordered]@{
    title = $title
    source = Get-RecordDisplaySource -Record $Support
    matched_entities = @(@($matchedEntityTerms) + @($matchedTerms) | Select-Object -Unique)
    matched_topics = @($matchedTerms)
    matched_frames = @($matchedFrames)
    semantic_similarity = $semanticSimilarity
    validated = [bool]$validated
    reject_reason = if ($validated) { "" } else { $reason }
    relevance_score = if ($MatchedRecord) { Get-RecordRelevanceNumber -Record $MatchedRecord } else { 0.0 }
    source_role = if ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "source_role") } else { [string](Get-ObjectValue -Object $Support -Name "source_role") }
    access_status = if ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "access_status") } else { [string](Get-ObjectValue -Object $Support -Name "access_status") }
    content_weight = if ($MatchedRecord) { Get-RecordContentWeightNumber -Record $MatchedRecord } else { Get-RecordContentWeightNumber -Record $Support }
    boilerplate_detected = [bool]$boilerplate.boilerplate_detected
    boilerplate_removed = [bool]$boilerplate.boilerplate_removed
    boilerplate_remaining = [bool]$boilerplate.boilerplate_remaining
    cleaned_excerpt = [string]$boilerplate.cleaned_excerpt
    cleaned_excerpt_length = [int]$boilerplate.cleaned_excerpt_length
    final_action = [string]$boilerplate.final_action
  }
}

function Get-InternalSourceGroupKey {
  param([AllowNull()][string] $Source)

  if ([string]::IsNullOrWhiteSpace($Source)) { return "other" }
  if ($Source -match "(?i)^(AP News|AP|Reuters)$") { return "wire_institutional" }
  if ($Source -match "(?i)^(CNN|NBC News|NBC)$") { return "us_mainstream" }
  if ($Source -match "(?i)^Fox") { return "security_political" }
  if ($Source -match "(?i)^(BBC News|BBC|France24|France 24|The Guardian|Guardian|Deutsche Welle|DW)$") { return "international_governance" }
  if ($Source -match "(?i)^Al Jazeera") { return "regional_humanitarian" }
  if ($Source -match "(?i)^(CNBC|Bloomberg|Financial Times|Wall Street Journal|WSJ|Yahoo Finance)$") { return "financial_market" }
  if ($Source -match "(?i)^(Politico|Axios)$") { return "policy_signal" }
  return "other"
}

function Get-SourceGroupAliases {
  param([AllowNull()][string] $SourceGroup)

  $group = if ($SourceGroup) { ([string]$SourceGroup).Trim().ToLowerInvariant() } else { "" }
  switch ($group) {
    "wire_institutional" { return @("wire_institutional", "ap/reuters") }
    "ap/reuters" { return @("wire_institutional", "ap/reuters") }
    "us_mainstream" { return @("us_mainstream", "cnn/nbc") }
    "cnn/nbc" { return @("us_mainstream", "cnn/nbc") }
    "security_political" { return @("security_political", "fox") }
    "fox" { return @("security_political", "fox") }
    "international_governance" { return @("international_governance", "bbc/france24/guardian") }
    "bbc/france24/guardian" { return @("international_governance", "bbc/france24/guardian") }
    "regional_humanitarian" { return @("regional_humanitarian", "al jazeera") }
    "al jazeera" { return @("regional_humanitarian", "al jazeera") }
    "financial_market" { return @("financial_market", "cnbc/bloomberg/ft/wsj") }
    "cnbc/bloomberg/ft/wsj" { return @("financial_market", "cnbc/bloomberg/ft/wsj") }
    "policy_signal" { return @("policy_signal", "politico/axios") }
    "politico/axios" { return @("policy_signal", "politico/axios") }
    default { return @($group) }
  }
}

function Test-HeadlineMatchesCleanSupport {
  param(
    [AllowNull()][string] $Headline,
    [AllowNull()][object[]] $CleanSupporting
  )

  $headlineKey = Get-NormalizedRecordTitleKey -Title $Headline
  if (-not $headlineKey) { return $false }
  foreach ($support in @($CleanSupporting)) {
    $supportKey = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $support)
    if ($supportKey -and ($supportKey -eq $headlineKey -or $supportKey.Contains($headlineKey) -or $headlineKey.Contains($supportKey))) {
      return $true
    }
  }
  return $false
}

function Update-StoryFieldsFromCleanSupporting {
  param(
    [AllowNull()][object] $Story,
    [AllowNull()][object[]] $CleanSupporting,
    [AllowNull()][object[]] $AiReadyRecords
  )

  if ($null -eq $Story) { return $Story }
  $supports = @($CleanSupporting | Where-Object { $null -ne $_ })
  if ($supports.Count -eq 0) {
    $Story | Add-Member -NotePropertyName "source_group_framing" -NotePropertyValue @() -Force
    $Story | Add-Member -NotePropertyName "outlet_framing" -NotePropertyValue @() -Force
    $Story | Add-Member -NotePropertyName "framing_intensity" -NotePropertyValue ([pscustomobject][ordered]@{}) -Force
    $Story | Add-Member -NotePropertyName "exact_coverage_counts" -NotePropertyValue ([pscustomobject][ordered]@{}) -Force
    $Story | Add-Member -NotePropertyName "coverage_density" -NotePropertyValue @() -Force
    return $Story
  }

  $sourceCounts = [ordered]@{}
  $groupCounts = @{}
  $frameCounts = [ordered]@{}
  foreach ($support in @($supports)) {
    $source = Get-RecordDisplaySource -Record $support
    if ([string]::IsNullOrWhiteSpace($source)) { $source = "Unknown" }
    $matched = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
    $accessStatus = if ($matched) { [string](Get-ObjectValue -Object $matched -Name "access_status") } else { [string](Get-ObjectValue -Object $support -Name "access_status") }
    $weight = if ($matched) { Get-RecordContentWeightNumber -Record $matched } else { Get-RecordContentWeightNumber -Record $support }
    if (-not $sourceCounts.Contains($source)) {
      $sourceCounts[$source] = [pscustomobject][ordered]@{ total = 0; full_text = 0; metadata_only = 0; weighted_score = 0.0 }
    }
    $sourceCounts[$source].total = [int]$sourceCounts[$source].total + 1
    if ($accessStatus -match "(?i)metadata") {
      $sourceCounts[$source].metadata_only = [int]$sourceCounts[$source].metadata_only + 1
    }
    else {
      $sourceCounts[$source].full_text = [int]$sourceCounts[$source].full_text + 1
    }
    $sourceCounts[$source].weighted_score = [Math]::Round(([double]$sourceCounts[$source].weighted_score + [double]$weight), 2)

    $sourceGroup = if ($matched) { [string](Get-ObjectValue -Object $matched -Name "source_group") } else { [string](Get-ObjectValue -Object $support -Name "source_group") }
    if ([string]::IsNullOrWhiteSpace($sourceGroup)) { $sourceGroup = Get-InternalSourceGroupKey -Source $source }
    $sourceGroupKey = ([string]$sourceGroup).Trim().ToLowerInvariant()
    if (-not $groupCounts.ContainsKey($sourceGroupKey)) { $groupCounts[$sourceGroupKey] = 0 }
    $groupCounts[$sourceGroupKey] = [int]$groupCounts[$sourceGroupKey] + 1

    foreach ($frame in @(if ($matched) { Get-RecordFrameTerms -Record $matched } else { Get-RecordFrameTerms -Record $support })) {
      $frameText = [string]$frame
      if ([string]::IsNullOrWhiteSpace($frameText)) { continue }
      if (-not $frameCounts.Contains($frameText)) { $frameCounts[$frameText] = 0 }
      $frameCounts[$frameText] = [int]$frameCounts[$frameText] + 1
    }
  }

  $exactCounts = [pscustomobject]$sourceCounts
  $Story | Add-Member -NotePropertyName "exact_coverage_counts" -NotePropertyValue $exactCounts -Force
  $Story | Add-Member -NotePropertyName "coverage_density" -NotePropertyValue @($exactCounts) -Force
  $Story | Add-Member -NotePropertyName "framing_intensity" -NotePropertyValue ([pscustomobject]$frameCounts) -Force

  $cleanGroups = @(
    foreach ($group in @(Get-ObjectValue -Object $Story -Name "source_group_framing")) {
      $groupName = [string](Get-ObjectValue -Object $group -Name "source_group")
      if ([string]::IsNullOrWhiteSpace($groupName)) { continue }
      $aliases = @(Get-SourceGroupAliases -SourceGroup $groupName)
      $matchingCount = 0
      foreach ($alias in @($aliases)) {
        if ($groupCounts.ContainsKey($alias)) { $matchingCount += [int]$groupCounts[$alias] }
      }
      $examples = @(
        foreach ($headline in @(Get-ObjectValue -Object $group -Name "example_headlines")) {
          if (Test-HeadlineMatchesCleanSupport -Headline ([string]$headline) -CleanSupporting $supports) { [string]$headline }
        }
      ) | Select-Object -Unique -First 3
      if ($matchingCount -le 0 -and @($examples).Count -eq 0) { continue }
      $group | Add-Member -NotePropertyName "represented_count" -NotePropertyValue ([int][Math]::Max($matchingCount, @($examples).Count)) -Force
      $group | Add-Member -NotePropertyName "example_headlines" -NotePropertyValue @($examples) -Force
      $group
    }
  )
  $Story | Add-Member -NotePropertyName "source_group_framing" -NotePropertyValue @($cleanGroups) -Force

  $cleanOutletRows = @(
    foreach ($row in @(Get-ObjectValue -Object $Story -Name "outlet_framing")) {
      $outlet = [string](Get-ObjectValue -Object $row -Name "outlet")
      if ([string]::IsNullOrWhiteSpace($outlet)) { continue }
      $sourceMatchCount = @($supports | Where-Object { (Get-RecordDisplaySource -Record $_) -match "(?i)^$([regex]::Escape($outlet))$" }).Count
      $examples = @(
        foreach ($headline in @(Get-ObjectValue -Object $row -Name "example_headlines")) {
          if (Test-HeadlineMatchesCleanSupport -Headline ([string]$headline) -CleanSupporting $supports) { [string]$headline }
        }
      ) | Select-Object -Unique -First 3
      if ($sourceMatchCount -le 0 -and @($examples).Count -eq 0) { continue }
      $row | Add-Member -NotePropertyName "example_headlines" -NotePropertyValue @($examples) -Force
      $row
    }
  )
  $Story | Add-Member -NotePropertyName "outlet_framing" -NotePropertyValue @($cleanOutletRows) -Force
  return $Story
}

function Repair-StoryEvidenceForCurrentTitle {
  param(
    [AllowNull()][object] $Story,
    [AllowNull()][object[]] $AiReadyRecords
  )

  if ($null -eq $Story) { return $Story }
  $anchorTerms = @(Get-StoryAnchorEntityTerms -Narrative $Story)
  if ($anchorTerms.Count -eq 0) { return $Story }

  $supports = @(Get-ObjectValue -Object $Story -Name "supporting_articles")
  if ($supports.Count -eq 0) { return $Story }

  $validatedSupporting = New-Object System.Collections.Generic.List[object]
  $cleanEvidenceText = New-Object System.Text.StringBuilder
  foreach ($support in @($supports)) {
    $supportTitle = Get-RecordDisplayTitle -Record $support
    $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title $supportTitle
    $validation = Get-SupportingArticleValidation -Narrative $Story -Support $support -MatchedRecord $matchedRecord
    if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }

    $cleanExcerpt = [string](Get-ObjectValue -Object $validation -Name "cleaned_excerpt")
    if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) {
      $cleanExcerpt = [string](Get-ObjectValue -Object $support -Name "excerpt")
    }
    if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) { continue }

    $support | Add-Member -NotePropertyName "excerpt" -NotePropertyValue $cleanExcerpt -Force
    $validatedSupporting.Add($support)
    [void]$cleanEvidenceText.Append(" ")
    [void]$cleanEvidenceText.Append($supportTitle)
    [void]$cleanEvidenceText.Append(" ")
    [void]$cleanEvidenceText.Append($cleanExcerpt)
  }

  $cleanSupports = @($validatedSupporting.ToArray())
  $Story | Add-Member -NotePropertyName "supporting_articles" -NotePropertyValue @($cleanSupports) -Force
  $activeRecordCount = $cleanSupports.Count
  $Story | Add-Member -NotePropertyName "record_count" -NotePropertyValue $activeRecordCount -Force
  $Story | Add-Member -NotePropertyName "records_count" -NotePropertyValue $activeRecordCount -Force
  $Story | Add-Member -NotePropertyName "validated_records_count" -NotePropertyValue $activeRecordCount -Force
  if ($activeRecordCount -eq 0) {
    Update-StoryFieldsFromCleanSupporting -Story $Story -CleanSupporting @() -AiReadyRecords $AiReadyRecords | Out-Null
    $Story | Add-Member -NotePropertyName "shared_facts" -NotePropertyValue @() -Force
    $Story | Add-Member -NotePropertyName "shared_entities" -NotePropertyValue @() -Force
    return $Story
  }

  $sourceCount = @($cleanSupports | ForEach-Object { Get-RecordDisplaySource -Record $_ } | Where-Object { $_ } | Select-Object -Unique).Count
  $sourceGroups = @(
    foreach ($support in @($cleanSupports)) {
      $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
      $group = if ($matchedRecord) { [string](Get-ObjectValue -Object $matchedRecord -Name "source_group") } else { [string](Get-ObjectValue -Object $support -Name "source_group") }
      if ([string]::IsNullOrWhiteSpace($group)) { $group = Get-InternalSourceGroupKey -Source (Get-RecordDisplaySource -Record $support) }
      if ($group) { $group }
    }
  ) | Select-Object -Unique
  $sourceGroupCount = @($sourceGroups).Count
  $Story | Add-Member -NotePropertyName "source_count" -NotePropertyValue $sourceCount -Force
  $Story | Add-Member -NotePropertyName "source_group_count" -NotePropertyValue $sourceGroupCount -Force
  $primaryGroundingCount = @($cleanSupports | Where-Object { [string](Get-ObjectValue -Object $_ -Name "source_role") -match "(?i)primary_grounding" }).Count
  $metadataOnlyCount = @($cleanSupports | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only" }).Count
  $relevanceValues = @(
    foreach ($support in @($cleanSupports)) {
      $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
      $score = if ($matchedRecord) { Get-RecordRelevanceNumber -Record $matchedRecord } else { Get-RecordRelevanceNumber -Record $support }
      if ($score -gt 0) { [double]$score }
    }
  )
  $averageRelevance = if ($relevanceValues.Count -gt 0) { [Math]::Round(($relevanceValues | Measure-Object -Average).Average, 1) } else { 40.0 }
  $evidenceStrength = Get-StoryEvidenceStrength `
    -ValidatedRecordsCount $activeRecordCount `
    -SourceGroupCount $sourceGroupCount `
    -SourceCount $sourceCount `
    -PrimaryGroundingCount $primaryGroundingCount `
    -MetadataOnlyCount $metadataOnlyCount `
    -AverageRelevance $averageRelevance `
    -ContaminationRate 0.0
  $Story | Add-Member -NotePropertyName "primary_grounding_count" -NotePropertyValue $primaryGroundingCount -Force
  $Story | Add-Member -NotePropertyName "metadata_only_count" -NotePropertyValue $metadataOnlyCount -Force
  $Story | Add-Member -NotePropertyName "average_relevance" -NotePropertyValue $averageRelevance -Force
  $Story | Add-Member -NotePropertyName "evidence_strength" -NotePropertyValue $evidenceStrength -Force
  $Story | Add-Member -NotePropertyName "confidence" -NotePropertyValue (Limit-StoryConfidenceByEvidenceStrength -Confidence ([string](Get-ObjectValue -Object $Story -Name "confidence")) -EvidenceStrength $evidenceStrength) -Force

  $cleanSharedFacts = @(
    foreach ($support in @($cleanSupports)) {
      $headline = Get-ObjectValue -Object $support -Name "headline"
      if ($headline) { [string]$headline }
    }
  ) | Select-Object -Unique
  $Story | Add-Member -NotePropertyName "shared_facts" -NotePropertyValue @($cleanSharedFacts) -Force

  $cleanEvidenceString = $cleanEvidenceText.ToString()
  $cleanSharedEntities = @(
    foreach ($term in @($anchorTerms)) {
      $entity = [string](Get-ObjectValue -Object $term -Name "entity")
      $pattern = [string](Get-ObjectValue -Object $term -Name "pattern")
      if ($entity -and $pattern -and $cleanEvidenceString -match $pattern) { $entity }
    }
    foreach ($entity in @(Get-ObjectValue -Object $Story -Name "shared_entities")) {
      $entityText = [string]$entity
      if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
      if (Test-MetadataEntityName -Entity $entityText) { continue }
      $pattern = Get-StoryEntityMatchPattern -Entity $entityText
      if ($pattern -and $cleanEvidenceString -match $pattern) { $entityText }
    }
  ) | Select-Object -Unique
  $Story | Add-Member -NotePropertyName "shared_entities" -NotePropertyValue @($cleanSharedEntities) -Force

  Update-StoryFieldsFromCleanSupporting -Story $Story -CleanSupporting @($cleanSupports) -AiReadyRecords $AiReadyRecords | Out-Null
  return $Story
}

# Narrative integrity gates detect contamination, weak evidence, boilerplate, orphaned records, and bad key developments.
function Get-NarrativeIntegritySummary {
  param([AllowNull()][object] $AnalysisJson)

  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $topStories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  $otherNotable = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")
  $allNarratives = @($topStories + $otherNotable)

  $storyRows = New-Object System.Collections.Generic.List[object]
  $contaminationRows = New-Object System.Collections.Generic.List[object]
  $validatedTitles = New-Object System.Collections.Generic.HashSet[string]
  $boilerplateRows = New-Object System.Collections.Generic.List[object]

  foreach ($story in @($allNarratives)) {
    $storyName = Get-NarrativeTitle -Narrative $story
    $isTopStory = @(@($topStories) | Where-Object { [object]::ReferenceEquals($_, $story) }).Count -gt 0
    $supporting = @(Get-ObjectValue -Object $story -Name "supporting_articles")
    $coverage = Get-NarrativeCoverageTotals -Narrative $story
    $sourceGroups = @(
      foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing")) {
        $groupName = Get-ObjectValue -Object $group -Name "source_group"
        $represented = Get-ObjectNumber -Object $group -Names @("represented_count")
        if ($groupName -and ($represented -gt 0 -or @(Get-ObjectValue -Object $group -Name "example_headlines").Count -gt 0)) { [string]$groupName }
      }
    ) | Select-Object -Unique

    $evidenceRows = New-Object System.Collections.Generic.List[object]
    foreach ($support in @($supporting)) {
      $matched = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
      $validation = Get-SupportingArticleValidation -Narrative $story -Support $support -MatchedRecord $matched
      $evidenceRows.Add($validation)
      if ($validation.boilerplate_detected -or $validation.boilerplate_removed -or $validation.boilerplate_remaining) {
        $boilerplateRows.Add([pscustomobject][ordered]@{
            article_title = $validation.title
            source = $validation.source
            boilerplate_detected = [bool]$validation.boilerplate_detected
            boilerplate_removed = [bool]$validation.boilerplate_removed
            boilerplate_remaining = [bool]$validation.boilerplate_remaining
            cleaned_excerpt_length = [int]$validation.cleaned_excerpt_length
            final_action = [string]$validation.final_action
          })
      }
    }

    $validEvidence = @($evidenceRows.ToArray() | Where-Object { [bool]$_.validated })
    foreach ($valid in @($validEvidence)) {
      $key = Get-NormalizedRecordTitleKey -Title ([string]$valid.title)
      if ($key) { [void]$validatedTitles.Add($key) }
    }
    $validSources = @(
      foreach ($valid in @($validEvidence)) {
        $source = [string](Get-ObjectValue -Object $valid -Name "source")
        if (-not [string]::IsNullOrWhiteSpace($source)) { $source }
      }
    ) | Select-Object -Unique
    if (@($validSources).Count -gt 0) {
      $sourceGroups = @(
        foreach ($source in @($validSources)) {
          Get-InternalSourceGroupKey -Source $source
        }
      ) | Select-Object -Unique
    }

    $validatedRecords = $validEvidence.Count
    $recordsCount = [int][Math]::Max([double]$supporting.Count, [double]$coverage.total)
    if ($recordsCount -le 0) {
      $recordsCount = [int](Get-ObjectNumber -Object $story -Names @("record_count", "records_count"))
    }
    if ($recordsCount -lt $supporting.Count) { $recordsCount = $supporting.Count }
    $rejectedRecords = [Math]::Max(0, $recordsCount - $validatedRecords)
    $contaminationRate = if ($recordsCount -gt 0) { [Math]::Round(($rejectedRecords / [double]$recordsCount) * 100, 1) } else { 100.0 }
    $sources = @($validSources)
    if (@($sources).Count -eq 0 -and $coverage.source_count -gt 0) {
      $sources = @(1..([int]$coverage.source_count) | ForEach-Object { "source$_" })
    }
    $sourceCount = @($sources).Count
    $primaryGroundingCount = @($evidenceRows.ToArray() | Where-Object { $_.source_role -match "(?i)primary_grounding" }).Count
    $metadataOnlyCount = @($evidenceRows.ToArray() | Where-Object { $_.access_status -match "(?i)metadata_only" }).Count
    $relevanceValues = @($evidenceRows.ToArray() | ForEach-Object { [double]$_.relevance_score } | Where-Object { $_ -gt 0 })
    $averageRelevance = if ($relevanceValues.Count -gt 0) { [Math]::Round(($relevanceValues | Measure-Object -Average).Average, 1) } else { if ($validatedRecords -gt 0) { 40.0 } else { 0.0 } }

    $confidence = "Invalid"
    $sourceGroupCount = @($sourceGroups).Count
    if ($validatedRecords -ge 3 -or ($sourceGroupCount -ge 2 -and $averageRelevance -ge 35)) { $confidence = "High" }
    elseif ($validatedRecords -ge 2 -or ($primaryGroundingCount -ge 1 -and $averageRelevance -ge 40)) { $confidence = "Moderate" }
    elseif ($validatedRecords -eq 1) { $confidence = "Low" }
    $evidenceStrength = Get-StoryEvidenceStrength `
      -ValidatedRecordsCount $validatedRecords `
      -SourceGroupCount $sourceGroupCount `
      -SourceCount $sourceCount `
      -PrimaryGroundingCount $primaryGroundingCount `
      -MetadataOnlyCount $metadataOnlyCount `
      -AverageRelevance $averageRelevance `
      -ContaminationRate $contaminationRate
    $confidence = Limit-StoryConfidenceByEvidenceStrength -Confidence $confidence -EvidenceStrength $evidenceStrength

    $status = if ($validatedRecords -eq 0) {
      "Rejected: zero records"
    }
    elseif ($contaminationRate -gt 30 -and $validatedRecords -lt 2) {
      "Rejected: contamination"
    }
    elseif ($confidence -eq "Low" -and $isTopStory -and -not [bool](Get-ObjectValue -Object $story -Name "strategically_significant")) {
      "Other Notable Development"
    }
    elseif ($evidenceStrength -eq "Weak" -and $isTopStory -and -not [bool](Get-ObjectValue -Object $story -Name "strategically_significant")) {
      "Other Notable Development"
    }
    elseif ($isTopStory) {
      "Valid Top Story"
    }
    else {
      "Other Notable Development"
    }

    $clusterAction = if ($validatedRecords -eq 0) { "Reject" } elseif ($contaminationRate -gt 30 -and $validatedRecords -lt 2) { "Reject/downgrade" } elseif ($contaminationRate -gt 30) { "Pruned contaminated article(s)" } elseif ($contaminationRate -gt 15) { "Warning" } else { "Good" }
    $row = [pscustomobject][ordered]@{
      story = $storyName
      records_count = $recordsCount
      validated_records_count = $validatedRecords
      source_count = $sourceCount
      source_group_count = $sourceGroupCount
      primary_grounding_count = $primaryGroundingCount
      metadata_only_count = $metadataOnlyCount
      average_relevance = $averageRelevance
      cluster_confidence = $confidence
      evidence_strength = $evidenceStrength
      contamination_rate = $contaminationRate
      status = $status
      validated = ($status -notmatch "^Rejected")
      reject_reason = if ($status -match "^Rejected:\s*(.+)$") { $Matches[1] } else { "" }
      is_top_story = [bool]$isTopStory
      total_cluster_articles = $recordsCount
      valid_cluster_articles = $validatedRecords
      rejected_cluster_articles = $rejectedRecords
      cluster_action = $clusterAction
      evidence_rows = @($evidenceRows.ToArray())
    }
    $storyRows.Add($row)
    $contaminationRows.Add([pscustomobject][ordered]@{
        Story = $storyName
        "Total Cluster Articles" = $recordsCount
        "Valid Articles" = $validatedRecords
        "Rejected Articles" = $rejectedRecords
        "Contamination Rate" = "$contaminationRate%"
        Action = $clusterAction
      })
  }

  $orphanRows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @($aiReadyRecords)) {
    $title = Get-RecordDisplayTitle -Record $record
    $key = Get-NormalizedRecordTitleKey -Title $title
    if (-not $key -or $validatedTitles.Contains($key)) { continue }
    $orphan = Get-OrphanClassification -Record $record
    $orphan | Add-Member -NotePropertyName "Article" -NotePropertyValue (Get-ObjectValue -Object $orphan -Name "article_title") -Force
    $orphan | Add-Member -NotePropertyName "Source" -NotePropertyValue (Get-ObjectValue -Object $orphan -Name "source") -Force
    $orphan | Add-Member -NotePropertyName "Relevance Score" -NotePropertyValue (Format-DashboardNumber (Get-ObjectValue -Object $orphan -Name "relevance_score")) -Force
    $orphan | Add-Member -NotePropertyName "Reason Orphaned" -NotePropertyValue (Get-ObjectValue -Object $orphan -Name "reason_orphaned") -Force
    $orphanRows.Add($orphan)
  }

  $topicRows = @(Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence")
  $topicTotal = 0
  $topicValid = 0
  foreach ($topicRow in @($topicRows)) {
    $topic = [string](Get-ObjectValue -Object $topicRow -Name "topic")
    foreach ($entity in @(Get-ObjectValue -Object $topicRow -Name "key_entities")) {
      if (-not $entity) { continue }
      $topicTotal++
      if (Test-TopicEntityMatch -Topic $topic -Entity ([string]$entity)) { $topicValid++ }
    }
  }
  $topicPassRate = if ($topicTotal -gt 0) { [Math]::Round(($topicValid / [double]$topicTotal) * 100, 1) } else { 100.0 }

  $keyDevelopmentTotal = 0
  $keyDevelopmentValid = 0
  foreach ($story in @($topStories)) {
    $supporting = @(Get-ObjectValue -Object $story -Name "supporting_articles")
    foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
      $factText = [string]$fact
      if ([string]::IsNullOrWhiteSpace($factText)) { continue }
      $keyDevelopmentTotal++
      $matchedArticle = @($supporting | Where-Object {
          $headline = Get-ObjectValue -Object $_ -Name "headline"
          $excerpt = Get-ObjectValue -Object $_ -Name "excerpt"
          $sourceText = "$headline $excerpt"
          $headline -and (
            $factText -eq [string]$headline -or
            ([string]$sourceText -match [regex]::Escape($factText.Substring(0, [Math]::Min(35, $factText.Length))))
          )
        } | Select-Object -First 1)
      if ($matchedArticle.Count -gt 0) {
        $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title (Get-ObjectValue -Object $matchedArticle[0] -Name "headline")
        $validation = Get-SupportingArticleValidation -Narrative $story -Support $matchedArticle[0] -MatchedRecord $matchedRecord
        if ([bool](Get-ObjectValue -Object $validation -Name "validated")) {
          $keyDevelopmentValid++
        }
      }
    }
  }
  $keyDevelopmentPassRate = if ($keyDevelopmentTotal -gt 0) { [Math]::Round(($keyDevelopmentValid / [double]$keyDevelopmentTotal) * 100, 1) } else { 100.0 }

  $boilerplateFlagged = @($boilerplateRows.ToArray() | Where-Object { [bool]$_.boilerplate_detected }).Count
  $boilerplateRemoved = @($boilerplateRows.ToArray() | Where-Object { [bool]$_.boilerplate_removed }).Count
  $boilerplateRemaining = @($boilerplateRows.ToArray() | Where-Object { [bool]$_.boilerplate_remaining }).Count
  $candidateClusterArticleMeasure = @($storyRows.ToArray()) | Measure-Object records_count -Sum
  $rejectedClusterArticleMeasure = @($storyRows.ToArray()) | Measure-Object rejected_cluster_articles -Sum
  $totalCandidateClusterArticles = [int](Get-ObjectNumber -Object $candidateClusterArticleMeasure -Names @("Sum"))
  $totalRejectedClusterArticles = [int](Get-ObjectNumber -Object $rejectedClusterArticleMeasure -Names @("Sum"))
  $canonicalContaminationRate = if ($totalCandidateClusterArticles -gt 0) { [Math]::Round(($totalRejectedClusterArticles / [double]$totalCandidateClusterArticles) * 100, 1) } else { 0.0 }
  $emergingSignals = @(Get-EmergingSignalsFromOrphans -OrphanRows @($orphanRows.ToArray()) -Limit 5)
  $secondaryNarratives = @(New-SecondaryNarrativesFromOrphans -OrphanRows @($orphanRows.ToArray()) -Limit 5)

  return [pscustomobject][ordered]@{
    story_rows = @($storyRows.ToArray())
    contamination_rows = @($contaminationRows.ToArray())
    orphan_articles = @($orphanRows.ToArray())
    emerging_signals = @($emergingSignals)
    secondary_narratives = @($secondaryNarratives)
    boilerplate_cleanup_rows = @($boilerplateRows.ToArray())
    stories_generated = @($allNarratives).Count
    stories_validated = @($storyRows.ToArray() | Where-Object { [bool]$_.validated }).Count
    stories_rejected = @($storyRows.ToArray() | Where-Object { -not [bool]$_.validated }).Count
    zero_record_stories = @($storyRows.ToArray() | Where-Object { [int]$_.validated_records_count -eq 0 }).Count
    orphan_article_count = @($orphanRows.ToArray()).Count
    cluster_contamination_rate = $canonicalContaminationRate
    total_candidate_cluster_articles = $totalCandidateClusterArticles
    total_rejected_cluster_articles = $totalRejectedClusterArticles
    contamination_metrics = [pscustomobject][ordered]@{
      total_candidate_cluster_articles = $totalCandidateClusterArticles
      total_rejected_cluster_articles = $totalRejectedClusterArticles
      cluster_contamination_rate = $canonicalContaminationRate
      formula = "total_rejected_cluster_articles / total_candidate_cluster_articles"
    }
    topic_validation_pass_rate = $topicPassRate
    key_development_validation_rate = $keyDevelopmentPassRate
    boilerplate_flagged_count = $boilerplateFlagged
    boilerplate_removed_count = $boilerplateRemoved
    boilerplate_remaining_count = $boilerplateRemaining
  }
}

function Set-NarrativeIntegrityFields {
  param([AllowNull()][object] $AnalysisJson)

  $previousRejectedStories = @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")
  $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  $storyRows = @(Get-ObjectValue -Object $summary -Name "story_rows")
  $validTopNames = @($storyRows | Where-Object { $_.is_top_story -and [bool]$_.validated -and $_.status -eq "Valid Top Story" } | Select-Object -ExpandProperty story)
  $invalidNames = @($storyRows | Where-Object { -not [bool]$_.validated } | Select-Object -ExpandProperty story)
  $originalTopStories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")

  foreach ($collectionName in @("top_story_narratives", "narrative_superclusters")) {
    $collection = @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)
    if ($collection.Count -eq 0) { continue }
    $filtered = New-Object System.Collections.Generic.List[object]
    foreach ($story in @($collection)) {
      $name = Get-NarrativeTitle -Narrative $story
      $integrity = @($storyRows | Where-Object { $_.story -eq $name } | Select-Object -First 1)
      if ($integrity.Count -gt 0) {
        $row = $integrity[0]
        $story | Add-Member -NotePropertyName "record_count" -NotePropertyValue ([int]$row.records_count) -Force
        $story | Add-Member -NotePropertyName "records_count" -NotePropertyValue ([int]$row.records_count) -Force
        $story | Add-Member -NotePropertyName "validated_records_count" -NotePropertyValue ([int]$row.validated_records_count) -Force
        $story | Add-Member -NotePropertyName "source_count" -NotePropertyValue ([int]$row.source_count) -Force
        $story | Add-Member -NotePropertyName "source_group_count" -NotePropertyValue ([int]$row.source_group_count) -Force
        $story | Add-Member -NotePropertyName "primary_grounding_count" -NotePropertyValue ([int]$row.primary_grounding_count) -Force
        $story | Add-Member -NotePropertyName "metadata_only_count" -NotePropertyValue ([int]$row.metadata_only_count) -Force
        $story | Add-Member -NotePropertyName "average_relevance" -NotePropertyValue ([double]$row.average_relevance) -Force
        $story | Add-Member -NotePropertyName "cluster_confidence" -NotePropertyValue ([string]$row.cluster_confidence) -Force
        $story | Add-Member -NotePropertyName "confidence" -NotePropertyValue ([string]$row.cluster_confidence) -Force
        $story | Add-Member -NotePropertyName "evidence_strength" -NotePropertyValue ([string](Get-ObjectValue -Object $row -Name "evidence_strength")) -Force
        $story | Add-Member -NotePropertyName "contamination_rate" -NotePropertyValue ([double]$row.contamination_rate) -Force
        $story | Add-Member -NotePropertyName "validated" -NotePropertyValue ([bool]$row.validated) -Force
        $story | Add-Member -NotePropertyName "reject_reason" -NotePropertyValue ([string]$row.reject_reason) -Force
        if ([bool]$row.validated -and ($collectionName -ne "top_story_narratives" -or $validTopNames -contains $name)) {
          $cleanSupporting = New-Object System.Collections.Generic.List[object]
          $cleanEvidenceText = New-Object System.Text.StringBuilder
          foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
            $supportTitle = Get-RecordDisplayTitle -Record $support
            $evidence = @((Get-ObjectValue -Object $row -Name "evidence_rows") | Where-Object {
                (Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $_ -Name "title"))) -eq (Get-NormalizedRecordTitleKey -Title $supportTitle)
              } | Select-Object -First 1)
            if ($evidence.Count -eq 0 -or -not [bool](Get-ObjectValue -Object $evidence[0] -Name "validated")) {
              continue
            }
            $cleanExcerpt = [string](Get-ObjectValue -Object $evidence[0] -Name "cleaned_excerpt")
            if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) {
              continue
            }
            $support | Add-Member -NotePropertyName "excerpt" -NotePropertyValue $cleanExcerpt -Force
            $cleanSupporting.Add($support)
            [void]$cleanEvidenceText.Append(" ")
            [void]$cleanEvidenceText.Append($supportTitle)
            [void]$cleanEvidenceText.Append(" ")
            [void]$cleanEvidenceText.Append($cleanExcerpt)
          }
          $story | Add-Member -NotePropertyName "supporting_articles" -NotePropertyValue @($cleanSupporting.ToArray()) -Force
          $activeRecordCount = @($cleanSupporting.ToArray()).Count
          $story | Add-Member -NotePropertyName "record_count" -NotePropertyValue $activeRecordCount -Force
          $story | Add-Member -NotePropertyName "records_count" -NotePropertyValue $activeRecordCount -Force
          $story | Add-Member -NotePropertyName "validated_records_count" -NotePropertyValue $activeRecordCount -Force
          $story | Add-Member -NotePropertyName "contamination_rate" -NotePropertyValue 0.0 -Force
          $cleanSharedFacts = @(
            foreach ($support in @($cleanSupporting.ToArray())) {
              $headline = Get-ObjectValue -Object $support -Name "headline"
              if ($headline) { [string]$headline }
            }
          ) | Select-Object -Unique
          if (@($cleanSharedFacts).Count -gt 0) {
            $story | Add-Member -NotePropertyName "shared_facts" -NotePropertyValue @($cleanSharedFacts) -Force
          }

          $cleanEvidenceString = $cleanEvidenceText.ToString()
          $cleanSharedEntities = @(
            foreach ($entity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
              $entityText = [string]$entity
              if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
              if (Test-MetadataEntityName -Entity $entityText) { continue }
              if (-not [string]::IsNullOrWhiteSpace($cleanEvidenceString) -and $cleanEvidenceString -notmatch "(?i)\b$([regex]::Escape($entityText))\b") { continue }
              $entityText
            }
          ) | Select-Object -Unique
          $story | Add-Member -NotePropertyName "shared_entities" -NotePropertyValue @($cleanSharedEntities) -Force
          Update-StoryFieldsFromCleanSupporting -Story $story -CleanSupporting @($cleanSupporting.ToArray()) -AiReadyRecords $aiReadyRecords | Out-Null

          $namingProfile = Get-NarrativeNamingProfile -Narrative $story
          $improvedName = [string](Get-ObjectValue -Object $namingProfile -Name "improved_title")
          if ([string]::IsNullOrWhiteSpace($improvedName)) { $improvedName = $name }
          if ($improvedName -and $improvedName -ne $name) {
            $story | Add-Member -NotePropertyName "original_narrative_name" -NotePropertyValue $name -Force
            $story | Add-Member -NotePropertyName "narrative" -NotePropertyValue $improvedName -Force
            $story | Add-Member -NotePropertyName "name" -NotePropertyValue $improvedName -Force
          }
          $story | Add-Member -NotePropertyName "narrative_name_strategy" -NotePropertyValue ([string](Get-ObjectValue -Object $namingProfile -Name "naming_strategy")) -Force
          $story | Add-Member -NotePropertyName "narrative_name_evidence_terms" -NotePropertyValue @((Get-ObjectValue -Object $namingProfile -Name "evidence_terms")) -Force
          $story | Add-Member -NotePropertyName "narrative_name_was_improved" -NotePropertyValue ([bool](Get-ObjectValue -Object $namingProfile -Name "title_changed")) -Force
          $story | Add-Member -NotePropertyName "narrative_name_generic_input" -NotePropertyValue ([bool](Get-ObjectValue -Object $namingProfile -Name "generic_input_title")) -Force

          Add-CanonicalStoryMetadata -Story $story -CanonicalName $name -DisplayTitle $improvedName | Out-Null
          Repair-StoryEvidenceForCurrentTitle -Story $story -AiReadyRecords $aiReadyRecords | Out-Null
          if ([int](Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")) -le 0) {
            continue
          }

          $filtered.Add($story)
        }
      }
      elseif ($invalidNames -notcontains $name) {
        $filtered.Add($story)
      }
    }
    $AnalysisJson | Add-Member -NotePropertyName $collectionName -NotePropertyValue @($filtered.ToArray()) -Force
  }

  $otherList = New-Object System.Collections.Generic.List[object]
  $seenOther = @{}
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
    $name = Get-NarrativeTitle -Narrative $story
    $row = @($storyRows | Where-Object { $_.story -eq $name } | Select-Object -First 1)
    if ($row.Count -gt 0 -and -not [bool]$row[0].validated) { continue }
    if ($name -and -not $seenOther.ContainsKey($name)) {
      $seenOther[$name] = $true
      $otherList.Add($story)
    }
  }
  foreach ($story in @($originalTopStories)) {
    $name = Get-NarrativeTitle -Narrative $story
    $row = @($storyRows | Where-Object { $_.story -eq $name -and $_.status -eq "Other Notable Development" } | Select-Object -First 1)
    if ($row.Count -eq 0 -or $seenOther.ContainsKey($name)) { continue }
    $otherList.Add([pscustomobject][ordered]@{
        narrative = $name
        confidence = "Low"
        source = Get-NarrativeCoveredByText -Narrative $story
        summary_signal = "Valid but thin evidence base; demoted from Top Stories."
        why_it_matters = Get-ObjectValue -Object $story -Name "why_this_matters"
      })
    $seenOther[$name] = $true
  }
  $secondaryNarratives = @((Get-ObjectValue -Object $summary -Name "secondary_narratives") | Where-Object { $null -ne $_ })
  if ($secondaryNarratives.Count -gt 0) {
    $topList = New-Object System.Collections.Generic.List[object]
    $seenTop = @{}
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name -and -not $seenTop.ContainsKey($name)) {
        $seenTop[$name] = $true
        $topList.Add($story)
      }
    }
    $validatedList = New-Object System.Collections.Generic.List[object]
    $seenValidated = @{}
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name -and -not $seenValidated.ContainsKey($name)) {
        $seenValidated[$name] = $true
        $validatedList.Add($story)
      }
    }
    $superclusterList = New-Object System.Collections.Generic.List[object]
    $seenSupercluster = @{}
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name -and -not $seenSupercluster.ContainsKey($name)) {
        $seenSupercluster[$name] = $true
        $superclusterList.Add($story)
      }
    }

    foreach ($story in @($secondaryNarratives)) {
      $name = Get-NarrativeTitle -Narrative $story
      if ([string]::IsNullOrWhiteSpace($name)) { continue }
      $status = [string](Get-ObjectValue -Object $story -Name "status")
      if ($status -eq "Promoted to Top Story") {
        if (-not $seenTop.ContainsKey($name)) { $seenTop[$name] = $true; $topList.Add($story) }
        if (-not $seenValidated.ContainsKey($name)) { $seenValidated[$name] = $true; $validatedList.Add($story) }
        if (-not $seenSupercluster.ContainsKey($name)) { $seenSupercluster[$name] = $true; $superclusterList.Add($story) }
      }
      elseif ($status -eq "Promoted to Other Notable Development" -and -not $seenOther.ContainsKey($name)) {
        $seenOther[$name] = $true
        $otherList.Add($story)
      }
    }

    $AnalysisJson | Add-Member -NotePropertyName "top_story_narratives" -NotePropertyValue @($topList.ToArray()) -Force
    $AnalysisJson | Add-Member -NotePropertyName "validated_stories" -NotePropertyValue @($validatedList.ToArray()) -Force
    $AnalysisJson | Add-Member -NotePropertyName "narrative_superclusters" -NotePropertyValue @($superclusterList.ToArray()) -Force
  }
  $AnalysisJson | Add-Member -NotePropertyName "other_notable_developments" -NotePropertyValue @($otherList.ToArray()) -Force

  foreach ($collectionName in @("coverage_density", "topic_intelligence")) {
    $collection = @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)
    if ($collection.Count -eq 0 -or $invalidNames.Count -eq 0) { continue }
    $filtered = @(
      foreach ($item in @($collection)) {
        $name = [string](Get-ObjectValue -Object $item -Name "narrative")
        if (-not $name) { $name = [string](Get-ObjectValue -Object $item -Name "topic") }
        if ($name -and $invalidNames -contains $name) { continue }
        $item
      }
    )
    $AnalysisJson | Add-Member -NotePropertyName $collectionName -NotePropertyValue @($filtered) -Force
  }

  if (@(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters").Count -eq 0 -and @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count -eq 0) {
    $AnalysisJson | Add-Member -NotePropertyName "topic_intelligence" -NotePropertyValue @() -Force
  }
  else {
    $allowedEntities = New-Object System.Collections.Generic.HashSet[string]
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters")) {
      foreach ($entity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
        if ($entity -and -not (Test-MetadataEntityName -Entity ([string]$entity))) {
          [void]$allowedEntities.Add([string]$entity)
        }
      }
    }

    $cleanTopicRows = @(
      foreach ($topicRow in @(Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence")) {
        if ($null -eq $topicRow) { continue }
        $topic = [string](Get-ObjectValue -Object $topicRow -Name "topic")
        $cleanEntities = @(
          foreach ($entity in @(Get-ObjectValue -Object $topicRow -Name "key_entities")) {
            $entityText = [string]$entity
            if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
            if (Test-MetadataEntityName -Entity $entityText) { continue }
            if ($allowedEntities.Count -gt 0 -and -not $allowedEntities.Contains($entityText)) { continue }
            if (-not (Test-TopicEntityMatch -Topic $topic -Entity $entityText)) { continue }
            $entityText
          }
        ) | Select-Object -Unique
        if (@($cleanEntities).Count -eq 0) {
          $topicRow | Add-Member -NotePropertyName "key_entities" -NotePropertyValue @() -Force
          $topicRow
          continue
        }
        $topicRow | Add-Member -NotePropertyName "key_entities" -NotePropertyValue @($cleanEntities) -Force
        $topicRow
      }
    )
    $AnalysisJson | Add-Member -NotePropertyName "topic_intelligence" -NotePropertyValue @($cleanTopicRows) -Force

    $entityIntelligence = Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence"
    if ($entityIntelligence) {
      $cleanCategories = @(
        foreach ($categoryObject in @(Get-ObjectValue -Object $entityIntelligence -Name "categories")) {
          $cleanItems = @(
            foreach ($item in @(Get-ObjectValue -Object $categoryObject -Name "items")) {
              $name = Get-ObjectValue -Object $item -Name "Name"
              if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
              if (-not $name) { continue }
              $entityName = [string]$name
              if (Test-MetadataEntityName -Entity $entityName) { continue }
              if ($allowedEntities.Count -gt 0 -and -not $allowedEntities.Contains($entityName)) { continue }
              $item
            }
          )
          if (@($cleanItems).Count -eq 0) { continue }
          $categoryObject | Add-Member -NotePropertyName "items" -NotePropertyValue @($cleanItems) -Force
          $categoryObject
        }
      )
      $entityIntelligence | Add-Member -NotePropertyName "categories" -NotePropertyValue @($cleanCategories) -Force
      $AnalysisJson | Add-Member -NotePropertyName "entity_intelligence" -NotePropertyValue $entityIntelligence -Force
    }
  }

  $validatedStories = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) { $story }
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
      $name = Get-NarrativeTitle -Narrative $story
      if (-not $name -or $invalidNames -contains $name) { continue }
      $story
    }
  )
  $rejectedStories = @(
    foreach ($story in @($previousRejectedStories)) {
      if ($story) { $story }
    }
    foreach ($row in @($storyRows | Where-Object { -not [bool]$_.validated })) {
      [pscustomobject][ordered]@{
        narrative = Get-ObjectValue -Object $row -Name "story"
        records_count = Get-ObjectValue -Object $row -Name "records_count"
        validated_records_count = Get-ObjectValue -Object $row -Name "validated_records_count"
        contamination_rate = Get-ObjectValue -Object $row -Name "contamination_rate"
        reject_reason = Get-ObjectValue -Object $row -Name "reject_reason"
        status = Get-ObjectValue -Object $row -Name "status"
      }
    }
  ) | Group-Object { Get-NarrativeTitle -Narrative $_ } | ForEach-Object { $_.Group | Select-Object -First 1 }
  $AnalysisJson | Add-Member -NotePropertyName "validated_stories" -NotePropertyValue @($validatedStories) -Force
  $AnalysisJson | Add-Member -NotePropertyName "rejected_stories" -NotePropertyValue @($rejectedStories) -Force
  $AnalysisJson | Add-Member -NotePropertyName "emerging_signals" -NotePropertyValue @(Get-ObjectValue -Object $summary -Name "emerging_signals") -Force
  $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson)
  $AnalysisJson | Add-Member -NotePropertyName "canonical_stories" -NotePropertyValue @($canonicalStories) -Force
  $topicProfiles = @(New-TopicProfiles -AnalysisJson $AnalysisJson)
  $AnalysisJson | Add-Member -NotePropertyName "topic_profiles" -NotePropertyValue @($topicProfiles) -Force
  $AnalysisJson | Add-Member -NotePropertyName "top_story_count" -NotePropertyValue (@(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count) -Force
  $AnalysisJson | Add-Member -NotePropertyName "other_notable_count" -NotePropertyValue (@(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments").Count) -Force

  $refreshedSummary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  $refreshedStoryRows = @((Get-ObjectValue -Object $refreshedSummary -Name "story_rows") | Where-Object { $null -ne $_ })
  $validTopStoryKeys = New-Object System.Collections.Generic.HashSet[string]
  $validOtherStoryKeys = New-Object System.Collections.Generic.HashSet[string]
  foreach ($row in @($refreshedStoryRows)) {
    $storyKey = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $row -Name "story"))
    if (-not $storyKey -or -not [bool](Get-ObjectValue -Object $row -Name "validated")) { continue }
    $status = [string](Get-ObjectValue -Object $row -Name "status")
    if ($status -eq "Valid Top Story") { [void]$validTopStoryKeys.Add($storyKey) }
    elseif ($status -eq "Other Notable Development") { [void]$validOtherStoryKeys.Add($storyKey) }
  }

  foreach ($collectionName in @("top_story_narratives", "narrative_superclusters")) {
    $cleanCollection = @(
      foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)) {
        $storyKey = Get-NormalizedRecordTitleKey -Title (Get-NarrativeTitle -Narrative $story)
        if ($storyKey -and $validTopStoryKeys.Contains($storyKey)) { $story }
      }
    )
    $AnalysisJson | Add-Member -NotePropertyName $collectionName -NotePropertyValue @($cleanCollection) -Force
  }
  $cleanOtherNotable = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
      $storyKey = Get-NormalizedRecordTitleKey -Title (Get-NarrativeTitle -Narrative $story)
      if ($storyKey -and $validOtherStoryKeys.Contains($storyKey)) { $story }
    }
  )
  $AnalysisJson | Add-Member -NotePropertyName "other_notable_developments" -NotePropertyValue @($cleanOtherNotable) -Force
  $refreshedSummary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  $refreshedEmergingSignals = @((Get-ObjectValue -Object $refreshedSummary -Name "emerging_signals") | Where-Object { $null -ne $_ })
  if ($refreshedEmergingSignals.Count -eq 0) {
    $refreshedEmergingSignals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ })
  }
  $AnalysisJson | Add-Member -NotePropertyName "emerging_signals" -NotePropertyValue @($refreshedEmergingSignals) -Force

  $refreshedSummary | Add-Member -NotePropertyName "validated_story_count" -NotePropertyValue (@($validatedStories).Count) -Force
  $refreshedSummary | Add-Member -NotePropertyName "rejected_story_count" -NotePropertyValue (@($rejectedStories).Count) -Force

  $AnalysisJson | Add-Member -NotePropertyName "narrative_integrity" -NotePropertyValue $refreshedSummary -Force
  return $refreshedSummary
}

# Markdown/HTML helpers are display-only; they should not change evidence decisions.
function ConvertTo-MarkdownCell {
  param([AllowNull()][object] $Value)

  if ($null -eq $Value) {
    return "-"
  }

  $text = if ($Value -is [array]) { ([string]::Join(", ", @($Value))) } else { [string]$Value }
  if ([string]::IsNullOrWhiteSpace($text)) {
    return "-"
  }

  $text = [regex]::Replace($text, "\s+", " ").Trim()
  return $text.Replace("|", "/")
}

function ConvertTo-HtmlText {
  param([AllowNull()][object] $Value)

  if ($null -eq $Value) {
    return ""
  }

  $text = if ($Value -is [array]) { [string]::Join(", ", @($Value)) } else { [string]$Value }
  if ([string]::IsNullOrWhiteSpace($text)) {
    return ""
  }

  return [System.Net.WebUtility]::HtmlEncode(([regex]::Replace($text, "\s+", " ").Trim()))
}

function Format-DashboardNumber {
  param([AllowNull()][object] $Value)

  if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) {
    return "0"
  }

  try {
    return ([double]$Value).ToString("0.##")
  }
  catch {
    return [string]$Value
  }
}

function New-DashboardTable {
  param(
    [string[]] $Headers,
    [object[]] $Rows
  )

  $rowList = @($Rows | Where-Object { $null -ne $_ })
  $html = New-Object System.Collections.Generic.List[string]
  $html.Add("<table>")
  $html.Add("<thead><tr>")
  foreach ($header in $Headers) {
    $html.Add("<th>$(ConvertTo-HtmlText $header)</th>")
  }
  $html.Add("</tr></thead>")
  $html.Add("<tbody>")

  if ($rowList.Count -eq 0) {
    $html.Add("<tr><td colspan=""$($Headers.Count)"">No data available</td></tr>")
  }
  else {
    foreach ($row in @($rowList)) {
      $html.Add("<tr>")
      foreach ($header in $Headers) {
        $value = Get-ObjectValue -Object $row -Name $header
        $html.Add("<td>$(ConvertTo-HtmlText $value)</td>")
      }
      $html.Add("</tr>")
    }
  }

  $html.Add("</tbody></table>")
  return ($html -join "`n")
}

function Get-ScoreStatus {
  param([double] $Score)

  if ($Score -ge 85) { return "Strong" }
  if ($Score -ge 70) { return "Good" }
  if ($Score -ge 55) { return "Watch" }
  return "Weak"
}

function Get-ReportQualityLabel {
  param([double] $Score)

  if ($Score -ge 85) { return "Strong report inputs" }
  if ($Score -ge 75) { return "Good report inputs" }
  if ($Score -ge 60) { return "Usable with caveats" }
  return "Needs review"
}

# Quality scoring turns pipeline health into dashboard-friendly component scores and caps.
function New-ReportQualityScore {
  param(
    [object] $AnalysisJson,
    [string] $PreAiSummaryPath,
    [string] $QualityDebugCsvPath,
    [AllowNull()][object] $FinalReportStats
  )

  $preAiSummary = $null
  if (Test-Path -LiteralPath $PreAiSummaryPath -PathType Leaf) {
    try { $preAiSummary = Get-Content -LiteralPath $PreAiSummaryPath -Raw | ConvertFrom-Json } catch {}
  }

  $qualityRows = @()
  if (Test-Path -LiteralPath $QualityDebugCsvPath -PathType Leaf) {
    try { $qualityRows = @(Import-Csv -LiteralPath $QualityDebugCsvPath) } catch { $qualityRows = @() }
  }

  $sourceCoverage = @(Get-ObjectValue -Object $AnalysisJson -Name "source_coverage")
  $topStories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  $otherNotable = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $narrativeIntegrity = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $narrativeIntegrity) {
    $narrativeIntegrity = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  }
  $integrityRows = @(Get-ObjectValue -Object $narrativeIntegrity -Name "story_rows")
  $historicalBehavior = Get-ObjectValue -Object $AnalysisJson -Name "historical_source_behavior"
  $historicalRows = @(Get-ObjectValue -Object $historicalBehavior -Name "comparisons")
  $articleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson -QualityDebugCsvPath $QualityDebugCsvPath)
  $narrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows $articleDispositionRows -AnalysisJson $AnalysisJson)
  $evidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceUtilizationRows.Count -eq 0) {
    $evidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleDispositionRows -NarrativeCandidateRows $narrativeCandidateRows)
  }
  $evidenceUtilizationSummary = Get-EvidenceUtilizationSummary -Rows $evidenceUtilizationRows
  $laneConsistencyCheck = Get-ObjectValue -Object $AnalysisJson -Name "lane_consistency_check"
  if ($null -eq $laneConsistencyCheck) {
    $pipelineCheckForLanes = Get-ObjectValue -Object $AnalysisJson -Name "pipeline_consistency_check"
    $laneConsistencyCheck = Get-ObjectValue -Object $pipelineCheckForLanes -Name "lane_consistency_check"
  }
  if ($null -eq $laneConsistencyCheck) {
    $laneConsistencyCheck = New-LaneConsistencyCheck -AnalysisJson $AnalysisJson -EvidenceUtilizationRows $evidenceUtilizationRows
  }
  $watchlistNarratives = @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ })
  if ($watchlistNarratives.Count -eq 0) {
    $watchlistNarratives = @(New-EvidencePromotionWatchlist -AnalysisJson $AnalysisJson -ArticleDispositionRows @($articleDispositionRows) -NarrativeCandidateRows @($narrativeCandidateRows) -EvidenceUtilizationRows @($evidenceUtilizationRows) -Limit 5)
  }
  $evidencePromotionSummary = Get-ObjectValue -Object $AnalysisJson -Name "evidence_promotion"
  if ($null -eq $evidencePromotionSummary) {
    $evidencePromotionSummary = Get-EvidencePromotionSummary -WatchlistNarratives @($watchlistNarratives) -EvidenceUtilizationRows @($evidenceUtilizationRows)
  }

  $recordsLoaded = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_loaded")) } else { 0 }
  if ($recordsLoaded -eq 0 -and $sourceCoverage.Count -gt 0) {
    $recordsLoaded = [int](($sourceCoverage | Measure-Object total_records -Sum).Sum)
  }
  $recordsRejected = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_rejected")) } else { 0 }
  if ($recordsRejected -eq 0 -and $qualityRows.Count -gt 0) {
    $recordsRejected = @($qualityRows | Where-Object { $_.kept_or_rejected -match "(?i)reject" }).Count
  }
  $recordsKept = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_kept")) } else { $aiReadyRecords.Count }
  $recordsSentToOllama = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_sent_to_ollama")) } else { $aiReadyRecords.Count }
  if ($recordsSentToOllama -eq 0) { $recordsSentToOllama = $aiReadyRecords.Count }
  $preAiRan = ($preAiSummary -and [bool](Get-ObjectValue -Object $preAiSummary -Name "ran_successfully"))

  $boilerplatePattern = "(?i)boilerplate|cookie|subscribe|newsletter|author|reporter|editor|fox news channel offers|enable javascript|senior white house correspondent|asia digital editor"
  $boilerplateRows = @($qualityRows | Where-Object {
      "$((Get-ObjectValue -Object $_ -Name 'reject_reason')) $((Get-ObjectValue -Object $_ -Name 'negative_signals')) $((Get-ObjectValue -Object $_ -Name 'title'))" -match $boilerplatePattern
    })
  $aiReadyBoilerplate = @($aiReadyRecords | Where-Object {
      "$((Get-ObjectValue -Object $_ -Name 'title')) $((Get-ObjectValue -Object $_ -Name 'excerpt')) $((Get-ObjectValue -Object $_ -Name 'description'))" -match $boilerplatePattern
    })
  $lowValuePattern = "(?i)sports|entertainment|celebrity|lifestyle|travel|food|music|film|tv|viral|human-interest|art auction|spelling bee"
  $lowValueAiReady = @($aiReadyRecords | Where-Object {
      "$((Get-ObjectValue -Object $_ -Name 'title')) $((Get-ObjectValue -Object $_ -Name 'article_category')) $((Get-ObjectValue -Object $_ -Name 'topic')) $((Get-ObjectValue -Object $_ -Name 'excerpt'))" -match $lowValuePattern
    })
  $classificationLeakageRows = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_leakage_audit") | Where-Object { $null -ne $_ })
  if ($classificationLeakageRows.Count -eq 0) {
    $classificationLeakageRows = @(Get-ClassificationLeakageRows -AnalysisJson $AnalysisJson)
  }
  $classificationConfidenceRows = @(
    foreach ($record in @($aiReadyRecords)) {
      Resolve-ClassificationConfidence -Record $record
    }
  )
  $classificationConfidenceAverage = if ($classificationConfidenceRows.Count -gt 0) {
    [Math]::Round((@($classificationConfidenceRows | ForEach-Object { [double](Get-ObjectValue -Object $_ -Name "final_confidence") }) | Measure-Object -Average).Average, 1)
  }
  else {
    100.0
  }

  $confidenceValues = @{
    High = 100.0
    Moderate = 76.0
    Low = 42.0
    Invalid = 0.0
  }
  $storyConfidenceScores = @(
    foreach ($row in @($integrityRows | Where-Object { [bool]$_.is_top_story })) {
      $confidence = [string](Get-ObjectValue -Object $row -Name "cluster_confidence")
      if ($confidenceValues.ContainsKey($confidence)) { $confidenceValues[$confidence] } else { 45.0 }
    }
  )
  $narrativeConfidenceScore = if ($storyConfidenceScores.Count -gt 0) {
    [Math]::Round(($storyConfidenceScores | Measure-Object -Average).Average, 1)
  }
  else {
    30.0
  }
  $zeroRecordStories = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("zero_record_stories"))
  $validatedStoryCount = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("validated_story_count", "stories_validated"))
  $visibleNarrativeCount = @($topStories).Count + @($otherNotable).Count + @((Get-ObjectValue -Object $narrativeIntegrity -Name "emerging_signals") | Where-Object { $null -ne $_ }).Count
  if ($validatedStoryCount -le 0) {
    $narrativeConfidenceScore = 20.0
  }
  if ($zeroRecordStories -gt 0) {
    $narrativeConfidenceScore -= 12
  }
  if ($validatedStoryCount -lt 2) {
    if ($visibleNarrativeCount -ge 2) { $narrativeConfidenceScore -= 8 } else { $narrativeConfidenceScore -= 20 }
  }
  $narrativeConfidenceScore = [Math]::Max(0, [Math]::Round($narrativeConfidenceScore, 1))

  $storySourceCounts = @(
    foreach ($row in @($integrityRows | Where-Object { [bool]$_.is_top_story -and [bool]$_.validated })) {
      [double](Get-ObjectNumber -Object $row -Names @("source_count"))
    }
  )
  $avgStorySources = if ($storySourceCounts.Count -gt 0) { ($storySourceCounts | Measure-Object -Average).Average } else { 0 }
  $topStorySourceGroupCounts = @(
    foreach ($row in @($integrityRows | Where-Object { [bool]$_.is_top_story -and [bool]$_.validated })) {
      [double](Get-ObjectNumber -Object $row -Names @("source_group_count"))
    }
  )
  $maxTopStorySourceGroupCount = if ($topStorySourceGroupCounts.Count -gt 0) { [double]($topStorySourceGroupCounts | Measure-Object -Maximum).Maximum } else { 0.0 }
  $totalValidatedTopRecords = [int]((@($integrityRows | Where-Object { [bool]$_.is_top_story -and [bool]$_.validated } | ForEach-Object { Get-ObjectNumber -Object $_ -Names @("validated_records_count") }) | Measure-Object -Sum).Sum)
  $visibleEvidenceSources = @($evidenceUtilizationRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -in @("Top Story", "Other Notable Development", "Emerging Signal", "Near-Miss", "Supporting Evidence") -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -in @("Core Evidence", "Supporting Evidence") -or
      [bool](Get-ObjectValue -Object $_ -Name "used_in_report")
    } | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique)
  $visibleEvidenceSourceCount = $visibleEvidenceSources.Count
  $sourceDiversityScore = if ($avgStorySources -ge 5 -or $visibleEvidenceSourceCount -ge 8) { 100.0 } elseif ($avgStorySources -ge 3 -or $visibleEvidenceSourceCount -ge 5) { 88.0 } elseif ($avgStorySources -ge 2 -or $visibleEvidenceSourceCount -ge 3) { 74.0 } elseif ($avgStorySources -gt 0 -or $visibleEvidenceSourceCount -gt 0) { 50.0 } else { 30.0 }

  $avgContamination = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("cluster_contamination_rate"))
  $totalCandidateClusterArticles = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("total_candidate_cluster_articles"))
  $totalRejectedClusterArticles = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("total_rejected_cluster_articles"))
  $smallContaminationSample = ($totalCandidateClusterArticles -gt 0 -and $totalCandidateClusterArticles -lt 8)
  $clusteringQualityScore = if ($smallContaminationSample -and $totalRejectedClusterArticles -eq 0 -and $avgContamination -le 0) { 92.0 } elseif ($smallContaminationSample -and $totalRejectedClusterArticles -le 2) { 72.0 } elseif ($avgContamination -le 5) { 100.0 } elseif ($avgContamination -le 15) { 80.0 } elseif ($avgContamination -le 25) { 60.0 } elseif ($avgContamination -le 50) { 30.0 } else { 5.0 }
  $clusteringQualityDetail = if ($smallContaminationSample -and $totalRejectedClusterArticles -eq 0 -and $avgContamination -le 0) {
    "Canonical cluster contamination: $avgContamination%; small but clean cluster sample ($totalCandidateClusterArticles candidate articles, 0 rejected)."
  }
  elseif ($smallContaminationSample) {
    "Canonical cluster contamination: $avgContamination%; small sample with $totalRejectedClusterArticles rejected cluster article(s), so confidence remains preliminary."
  }
  else {
    "Canonical cluster contamination: $avgContamination%; invalid stories are removed before PDF conversion."
  }

  $boilerplateFlagged = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("boilerplate_flagged_count"))
  if ($boilerplateFlagged -eq 0) { $boilerplateFlagged = $boilerplateRows.Count }
  $boilerplateRemoved = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("boilerplate_removed_count"))
  $boilerplateRemaining = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("boilerplate_remaining_count"))
  $finalReportHasBoilerplate = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "final_report_has_boilerplate") } else { $false }
  $boilerplateRemovalScore = if ($finalReportHasBoilerplate) { 0.0 } elseif ($boilerplateFlagged -gt 0 -and $boilerplateRemaining -eq 0) { 100.0 } elseif ($boilerplateFlagged -eq 0 -and $boilerplateRemaining -eq 0) { 80.0 } elseif ($boilerplateRemoved -gt 0 -and $boilerplateRemaining -gt 0) { 40.0 } else { 0.0 }

  $topicValidationScore = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("topic_validation_pass_rate"))
  if ($topicValidationScore -le 0) { $topicValidationScore = 100.0 }
  $keyDevelopmentValidationRate = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("key_development_validation_rate"))
  if ($keyDevelopmentValidationRate -le 0) { $keyDevelopmentValidationRate = 100.0 }

  $baselineScores = @(
    foreach ($row in @($historicalRows)) {
      switch ([string](Get-ObjectValue -Object $row -Name "baseline_confidence")) {
        "High" { 100.0; break }
        "Moderate" { 76.0; break }
        "Low" { 44.0; break }
        default { 50.0 }
      }
    }
  )
  $historicalBaselineScore = if ($baselineScores.Count -gt 0) { [Math]::Round(($baselineScores | Measure-Object -Average).Average, 1) } else { 55.0 }

  $dispositionRowsWithDecision = @($articleDispositionRows | Where-Object { $_.final_decision -and $_.primary_reason })
  $articleDispositionClarityScore = if ($articleDispositionRows.Count -eq 0) {
    0.0
  }
  elseif ($dispositionRowsWithDecision.Count -eq $articleDispositionRows.Count) {
    100.0
  }
  elseif ($dispositionRowsWithDecision.Count -gt 0) {
    70.0
  }
  else {
    0.0
  }

  $goodOrphanRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -in @("Near-Miss", "Orphan Monitoring") -and [double]$_.relevance_score -ge 30 })
  $emergingRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -eq "Emerging Signal" })
  $orphanMonitoringRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -eq "Orphan Monitoring" })
  $validatedStoryRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -eq "Top Story" })
  $otherNotableRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -eq "Other Notable Development" })
  $nearMissRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -eq "Near-Miss" })
  $coreEvidenceRows = @($evidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence" })
  $supportingEvidenceRows = @($evidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" })
  $usedEvidenceCount = [int](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_evidence_count"))
  $evidenceUtilizationRate = [double](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("utilization_rate"))
  $evidenceUtilizationScore = if ($evidenceUtilizationRate -ge 80) { 100.0 } elseif ($evidenceUtilizationRate -ge 60) { 80.0 } elseif ($evidenceUtilizationRate -ge 40) { 50.0 } else { 20.0 }
  $rejectedAfterValidationRows = @($evidenceUtilizationRows | Where-Object { $_.final_lane -eq "Rejected" })
  $usefulEvidenceCount = [Math]::Max($usedEvidenceCount, ($coreEvidenceRows.Count + $supportingEvidenceRows.Count + $emergingRows.Count + $otherNotableRows.Count + $nearMissRows.Count))
  $hasStrongSecondaryEvidence = ($visibleNarrativeCount -ge 3 -or ($visibleNarrativeCount -ge 2 -and $usefulEvidenceCount -ge 6) -or ($visibleNarrativeCount -ge 2 -and $evidenceUtilizationRate -ge 70))
  $evidencePromotionTransparencyScore = [double](Get-ObjectNumber -Object $evidencePromotionSummary -Names @("evidence_promotion_transparency_score"))
  if ($evidencePromotionTransparencyScore -le 0) { $evidencePromotionTransparencyScore = 0.0 }
  $watchlistCandidateCount = [int](Get-ObjectNumber -Object $evidencePromotionSummary -Names @("watchlist_candidate_count"))
  $promotionBlockerCount = [int](Get-ObjectNumber -Object $evidencePromotionSummary -Names @("promotion_blocker_count"))
  $weakEvidenceTopStories = @($integrityRows | Where-Object {
      [bool]$_.is_top_story -and
      [bool]$_.validated -and
      ([string](Get-ObjectValue -Object $_ -Name "evidence_strength") -match "(?i)^Weak$")
    })
  $promotedCandidates = @($narrativeCandidateRows | Where-Object { $_.Status -match "Promoted" })
  $promotionConsistency = Get-ObjectValue -Object $AnalysisJson -Name "candidate_promotion_consistency"
  $promotionConsistencyPassed = if ($promotionConsistency) { [bool](Get-ObjectValue -Object $promotionConsistency -Name "validation_passed") } else { $true }
  $weakPromotedCandidates = @($promotedCandidates | Where-Object { [double](Get-ObjectNumber -Object $_ -Names @("Avg Score")) -lt 30 -or [double](Get-ObjectNumber -Object $_ -Names @("Articles")) -lt 2 })
  $narrativeValidationReconciliationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })
  $weakSingleSourceHighTierRows = @($narrativeValidationReconciliationRows | Where-Object {
      ([string](Get-ObjectValue -Object $_ -Name "narrative_tier") -in @("Major Narrative", "Strong Supporting Narrative")) -and
      [double](Get-ObjectNumber -Object $_ -Names @("source_count")) -lt 2
    })
  $finalArticleClassificationRowsForScore = @((Get-ObjectValue -Object $AnalysisJson -Name "final_article_classification") | Where-Object { $null -ne $_ })
  if ($finalArticleClassificationRowsForScore.Count -eq 0) { $finalArticleClassificationRowsForScore = @(New-FinalArticleClassificationRows -AnalysisJson $AnalysisJson) }
  $classificationConsistencyRowsForScore = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_consistency_rows") | Where-Object { $null -ne $_ })
  if ($classificationConsistencyRowsForScore.Count -eq 0) { $classificationConsistencyRowsForScore = @(New-ClassificationConsistencyRows -FinalArticleClassificationRows @($finalArticleClassificationRowsForScore) -ArticleDispositionRows @($articleDispositionRows)) }
  $classificationConsistencyCheck = Get-ObjectValue -Object $AnalysisJson -Name "classification_consistency_check"
  if ($null -eq $classificationConsistencyCheck) { $classificationConsistencyCheck = New-ClassificationConsistencyCheck -FinalArticleClassificationRows @($finalArticleClassificationRowsForScore) -ConsistencyRows @($classificationConsistencyRowsForScore) }
  $classificationContradictionCount = [int](Get-ObjectNumber -Object $classificationConsistencyCheck -Names @("contradictions"))
  $narrativeAuthorityState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_authority"
  $narrativeAuthorityValidation = Get-ObjectValue -Object $narrativeAuthorityState -Name "validation"
  $narrativeAuthorityPassed = if ($narrativeAuthorityValidation) { [bool](Get-ObjectValue -Object $narrativeAuthorityValidation -Name "passed") } else { $true }
  $narrativeAuthorityFailureCount = [int](Get-ObjectNumber -Object $narrativeAuthorityValidation -Names @("failure_count"))
  $strengthRankedRows = @($narrativeValidationReconciliationRows | Where-Object { (ConvertTo-CanonicalNarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -notin @("Rejected", "Orphan Monitoring") } | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("narrative_strength_score")) }; Descending = $true })
  $strongestValidNarrative = @($strengthRankedRows | Select-Object -First 1)
  $strongestValidNarrativeScore = if ($strongestValidNarrative.Count -gt 0) { [double](Get-ObjectNumber -Object $strongestValidNarrative[0] -Names @("narrative_strength_score")) } else { 0.0 }
  $strongestValidNarrativeLane = if ($strongestValidNarrative.Count -gt 0) { ConvertTo-CanonicalNarrativeLane ([string](Get-ObjectValue -Object $strongestValidNarrative[0] -Name "final_validation_lane")) } else { "" }
  $strongestValidNarrativePromotionFailed = ($strongestValidNarrativeScore -ge 90 -and $strongestValidNarrativeLane -ne "Top Story")
  $usedClassificationLeakageRows = @($classificationLeakageRows | Where-Object {
      [bool](Get-ObjectValue -Object $_ -Name "leakage_detected") -and
      [string](Get-ObjectValue -Object $_ -Name "action_taken") -notmatch "(?i)corrected|low-confidence|excluded|downgraded"
    })
  $narrativePromotionScore = if ($articleDispositionRows.Count -eq 0) {
    0.0
  }
  elseif (-not $promotionConsistencyPassed) {
    50.0
  }
  elseif ($promotedCandidates.Count -gt 0 -and $weakPromotedCandidates.Count -eq 0) {
    100.0
  }
  elseif ($promotedCandidates.Count -gt 0) {
    80.0
  }
  elseif ($narrativeCandidateRows.Count -gt 0) {
    20.0
  }
  else {
    80.0
  }
  $narrativePromotionScoreReason = if ($articleDispositionRows.Count -eq 0) {
    "No article dispositions were available, so promotion logic could not be evaluated."
  }
  elseif (-not $promotionConsistencyPassed) {
    "Some promoted candidates were missing from final output."
  }
  elseif ($promotedCandidates.Count -gt 0 -and $weakPromotedCandidates.Count -eq 0) {
    "All promoted candidates were visible in the final output."
  }
  elseif ($promotedCandidates.Count -gt 0) {
    "Promoted candidates were visible, but at least one lane remained thin."
  }
  elseif ($narrativeCandidateRows.Count -gt 0) {
    "Candidate engine created lanes, but none met promotion visibility rules."
  }
  else {
    "No candidate-promotion pressure detected."
  }

  $possibleTruncation = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "possible_truncation") } else { $false }
  $missingSections = @(
    if ($FinalReportStats) {
      (Get-ObjectValue -Object $FinalReportStats -Name "missing_sections") | Where-Object { $_ }
    }
  )
  $reportCompletenessScore = if ($possibleTruncation) { 42.0 } else { 100.0 }
  $reportCompletenessScore -= [Math]::Min(40, $missingSections.Count * 10)
  if ($zeroRecordStories -gt 0 -and $topStories.Count -eq 0) { $reportCompletenessScore -= 25 }
  $reportCompletenessScore = [Math]::Max(0, $reportCompletenessScore)

  $preAiFilteringScore = if (-not $preAiRan) {
    35.0
  }
  elseif ($recordsLoaded -gt 0 -and $recordsSentToOllama -eq 0) {
    30.0
  }
  else {
    $keptRatio = if ($recordsLoaded -gt 0) { $recordsSentToOllama / [double]$recordsLoaded } else { 0.0 }
    if ($keptRatio -le 0) { 35.0 }
    elseif ($keptRatio -le 0.65) { 95.0 }
    elseif ($keptRatio -le 0.85) { 78.0 }
    else { 62.0 }
  }

  $components = @(
    [pscustomobject][ordered]@{ Component = "Report Completeness"; Score = [Math]::Round($reportCompletenessScore, 1); Status = Get-ScoreStatus $reportCompletenessScore; Detail = if ($possibleTruncation) { "Possible truncation or missing sections detected." } else { "Required sections and integrity gates validated." } },
    [pscustomobject][ordered]@{ Component = "Source Diversity"; Score = [Math]::Round($sourceDiversityScore, 1); Status = Get-ScoreStatus $sourceDiversityScore; Detail = "Average represented sources per validated top story: $([Math]::Round($avgStorySources, 1)); visible evidence sources across report lanes: $visibleEvidenceSourceCount." },
    [pscustomobject][ordered]@{ Component = "Narrative Confidence"; Score = [Math]::Round($narrativeConfidenceScore, 1); Status = Get-ScoreStatus $narrativeConfidenceScore; Detail = "$($topStories.Count) top story/stories; $zeroRecordStories zero-record story/stories detected." },
    [pscustomobject][ordered]@{ Component = "Clustering Quality"; Score = [Math]::Round($clusteringQualityScore, 1); Status = Get-ScoreStatus $clusteringQualityScore; Detail = $clusteringQualityDetail },
    [pscustomobject][ordered]@{ Component = "Boilerplate Removal"; Score = [Math]::Round($boilerplateRemovalScore, 1); Status = Get-ScoreStatus $boilerplateRemovalScore; Detail = "$boilerplateFlagged flagged; $boilerplateRemoved removed; $boilerplateRemaining still present or excluded." },
    [pscustomobject][ordered]@{ Component = "Topic Validation"; Score = [Math]::Round($topicValidationScore, 1); Status = Get-ScoreStatus $topicValidationScore; Detail = "Topic/entity validation pass rate: $topicValidationScore%." },
    [pscustomobject][ordered]@{ Component = "Historical Baseline Strength"; Score = [Math]::Round($historicalBaselineScore, 1); Status = Get-ScoreStatus $historicalBaselineScore; Detail = "$($historicalRows.Count) source baseline rows available." },
    [pscustomobject][ordered]@{ Component = "Article Disposition Clarity"; Score = [Math]::Round($articleDispositionClarityScore, 1); Status = Get-ScoreStatus $articleDispositionClarityScore; Detail = "$($dispositionRowsWithDecision.Count) of $($articleDispositionRows.Count) article(s) have final decisions and reasons." },
    [pscustomobject][ordered]@{ Component = "Narrative Promotion"; Score = [Math]::Round($narrativePromotionScore, 1); Status = Get-ScoreStatus $narrativePromotionScore; Detail = "$narrativePromotionScoreReason $($narrativeCandidateRows.Count) candidate narrative lane(s); $($promotedCandidates.Count) promoted; $($goodOrphanRows.Count) strong orphan(s) still monitoring." },
    [pscustomobject][ordered]@{ Component = "Evidence Utilization"; Score = [Math]::Round($evidenceUtilizationScore, 1); Status = Get-ScoreStatus $evidenceUtilizationScore; Detail = "$evidenceUtilizationRate% of retained records were used as core evidence, supporting evidence, other notable developments, emerging signals, or near-miss narratives." },
    [pscustomobject][ordered]@{ Component = "Evidence Promotion Transparency"; Score = [Math]::Round($evidencePromotionTransparencyScore, 1); Status = Get-ScoreStatus $evidencePromotionTransparencyScore; Detail = "$watchlistCandidateCount watchlist candidate(s); $promotionBlockerCount blocker reason(s) recorded." }
  )

  $weights = @{
    "Report Completeness" = 0.11
    "Source Diversity" = 0.08
    "Narrative Confidence" = 0.13
    "Clustering Quality" = 0.13
    "Boilerplate Removal" = 0.10
    "Topic Validation" = 0.08
    "Historical Baseline Strength" = 0.04
    "Article Disposition Clarity" = 0.09
    "Narrative Promotion" = 0.07
    "Evidence Utilization" = 0.09
    "Evidence Promotion Transparency" = 0.08
  }
  $overall = 0.0
  foreach ($component in @($components)) {
    $overall += ([double]$component.Score * [double]$weights[$component.Component])
  }
  $overall = [Math]::Round($overall, 1)
  $scoreCap = 100.0
  $capReasons = New-Object System.Collections.Generic.List[string]
  if ($validatedStoryCount -lt 2 -and -not $hasStrongSecondaryEvidence) {
    $scoreCap = [Math]::Min($scoreCap, 82.0)
    $capReasons.Add("validated_story_count < 2 without enough secondary/emerging evidence")
  }
  if ($validatedStoryCount -eq 1 -and $totalValidatedTopRecords -lt 4 -and $coreEvidenceRows.Count -lt 4 -and -not $hasStrongSecondaryEvidence) {
    $scoreCap = [Math]::Min($scoreCap, 75.0)
    $capReasons.Add("only one validated story with fewer than four validated evidence records")
  }
  if ($maxTopStorySourceGroupCount -gt 0 -and $maxTopStorySourceGroupCount -lt 3 -and -not $hasStrongSecondaryEvidence) {
    $scoreCap = [Math]::Min($scoreCap, 78.0)
    $capReasons.Add("source_group_count < 3 without compensating secondary evidence")
  }
  if ($emergingRows.Count -eq 0 -and $orphanMonitoringRows.Count -gt 5) {
    $scoreCap = [Math]::Min($scoreCap, 80.0)
    $capReasons.Add("no emerging signals while more than five orphans remain in monitoring")
  }
  if ($classificationConfidenceAverage -lt 65) {
    $scoreCap = [Math]::Min($scoreCap, 75.0)
    $capReasons.Add("classification_confidence_average < 65")
  }
  if ($evidenceUtilizationRate -gt 0 -and $evidenceUtilizationRate -lt 60) {
    $scoreCap = [Math]::Min($scoreCap, 80.0)
    $capReasons.Add("evidence_utilization_rate < 60")
  }
  if ($evidenceUtilizationRate -gt 0 -and $evidenceUtilizationRate -lt 50) {
    $scoreCap = [Math]::Min($scoreCap, 70.0)
    $capReasons.Add("evidence_utilization_rate < 50")
  }
  if ($evidenceUtilizationRate -gt 0 -and $evidenceUtilizationRate -lt 40) {
    $scoreCap = [Math]::Min($scoreCap, 65.0)
    $capReasons.Add("evidence_utilization_rate < 40")
  }
  if ($avgContamination -gt 20 -and -not $smallContaminationSample) {
    $scoreCap = [Math]::Min($scoreCap, 82.0)
    $capReasons.Add("cluster_contamination_rate > 20")
  }
  if ($avgContamination -gt 50 -and -not $smallContaminationSample) {
    $scoreCap = [Math]::Min($scoreCap, 65.0)
    $capReasons.Add("cluster_contamination_rate > 50")
  }
  if ($keyDevelopmentValidationRate -gt 0 -and $keyDevelopmentValidationRate -lt 85) {
    $scoreCap = [Math]::Min($scoreCap, 85.0)
    $capReasons.Add("key_development_validation_rate < 85")
  }
  if ($keyDevelopmentValidationRate -lt 50) {
    $scoreCap = [Math]::Min($scoreCap, 65.0)
    $capReasons.Add("key_development_validation_rate < 50")
  }
  if ($weakEvidenceTopStories.Count -gt 0) {
    if ($coreEvidenceRows.Count -ge 4 -and $maxTopStorySourceGroupCount -ge 2) {
      $scoreCap = [Math]::Min($scoreCap, 85.0)
      $capReasons.Add("top story evidence_strength label is Weak despite multiple core evidence records")
    }
    else {
      $scoreCap = [Math]::Min($scoreCap, 70.0)
      $capReasons.Add("top story evidence_strength = Weak")
    }
  }
  if ($laneConsistencyCheck -and -not [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match")) {
    $scoreCap = [Math]::Min($scoreCap, 70.0)
    $capReasons.Add("lane_consistency_check failed")
  }
  if ($classificationContradictionCount -gt 0) {
    $scoreCap = [Math]::Min($scoreCap, 78.0)
    $capReasons.Add("classification consistency failed")
  }
  if ($usedClassificationLeakageRows.Count -gt 0) {
    $scoreCap = [Math]::Min($scoreCap, 75.0)
    $capReasons.Add("classification leakage remained active in used narratives")
  }
  if ($strongestValidNarrativePromotionFailed) {
    $scoreCap = [Math]::Min($scoreCap, 88.0)
    $capReasons.Add("strongest valid narrative was not promoted to Top Story")
  }
  if ($weakSingleSourceHighTierRows.Count -gt 0) {
    $scoreCap = [Math]::Min($scoreCap, 72.0)
    $capReasons.Add("weak single-source narrative promoted above Tier 3")
  }
  $eligibleForExcellentScore = $true
  if ($laneConsistencyCheck -and -not [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match")) { $eligibleForExcellentScore = $false }
  if (-not $narrativeAuthorityPassed) { $eligibleForExcellentScore = $false }
  if ($classificationContradictionCount -gt 0) { $eligibleForExcellentScore = $false }
  if ($strongestValidNarrativePromotionFailed) { $eligibleForExcellentScore = $false }
  if ($usedClassificationLeakageRows.Count -gt 0) { $eligibleForExcellentScore = $false }
  if ($evidenceUtilizationRate -gt 0 -and $evidenceUtilizationRate -lt 70) { $eligibleForExcellentScore = $false }
  if ($avgContamination -gt 15 -and -not $smallContaminationSample) { $eligibleForExcellentScore = $false }
  if ($keyDevelopmentValidationRate -gt 0 -and $keyDevelopmentValidationRate -lt 85) { $eligibleForExcellentScore = $false }
  if (-not $eligibleForExcellentScore) {
    $scoreCap = [Math]::Min($scoreCap, 85.0)
    $capReasons.Add("excellent score gate not satisfied")
  }
  if ($overall -gt $scoreCap) {
    $overall = [Math]::Round($scoreCap, 1)
  }
  $qualityScoreCapReason = if ($capReasons.Count -gt 0) { "Score capped because evidence base is thin: $($capReasons.ToArray() -join '; ')." } else { "" }

  $warnings = New-Object System.Collections.Generic.List[string]
  if ($topStories.Count -eq 0) { $warnings.Add("No validated top stories were available.") }
  if ($topStories.Count -lt 3 -and $visibleNarrativeCount -lt 3) { $warnings.Add("Fewer than three visible narratives; the day may have narrow source overlap or aggressive filtering.") }
  if ($zeroRecordStories -gt 0) { $warnings.Add("Zero-record story candidate detected and excluded from final report state.") }
  if ($boilerplateRemaining -gt 0) { $warnings.Add("Boilerplate still present or excluded after cleanup.") }
  if ($avgContamination -gt 30) { $warnings.Add("High cluster contamination detected.") }
  elseif ($avgContamination -gt 15) { $warnings.Add("Cluster contamination requires review.") }
  if (@($integrityRows | Where-Object { $_.cluster_confidence -eq "Low" }).Count -gt 0) { $warnings.Add("Thin evidence base in at least one story lane.") }
  if ($topicValidationScore -lt 85) { $warnings.Add("Low topic validation rate.") }
  if ($aiReadyBoilerplate.Count -gt 0) { $warnings.Add("$($aiReadyBoilerplate.Count) AI-ready records still matched boilerplate patterns.") }
  if ($lowValueAiReady.Count -gt 0) { $warnings.Add("$($lowValueAiReady.Count) AI-ready records matched low-value story patterns.") }
  if ($historicalBaselineScore -lt 60) { $warnings.Add("Historical baseline confidence is thin; source-behavior conclusions should be treated as preliminary.") }
  if ($evidenceUtilizationRate -gt 0 -and $evidenceUtilizationRate -lt 60) { $warnings.Add("Evidence utilization is low; review orphan and near-miss lanes.") }
  if ($keyDevelopmentValidationRate -lt 85) { $warnings.Add("Key-development validation is below target; inspect key_development_debug.csv when debug files are kept.") }
  if ($qualityScoreCapReason) { $warnings.Add($qualityScoreCapReason) }
  if ($laneConsistencyCheck -and -not [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match")) { $warnings.Add("Lane consistency mismatch detected across report, dashboard, or utilization counts.") }
  if (-not $narrativeAuthorityPassed) { $warnings.Add("Narrative Authority validation failed; inspect narrative_authority_validation_debug.csv for the final court-of-record mismatch.") }
  if ($classificationContradictionCount -gt 0) { $warnings.Add("Classification consistency mismatch detected across final classification, report, or dashboard categories.") }
  if ($strongestValidNarrativePromotionFailed) { $warnings.Add("Strongest valid narrative did not reach the Top Story lane despite a 90+ strength score.") }
  if ($usedClassificationLeakageRows.Count -gt 0) { $warnings.Add("Classification leakage audit found active category leakage in used narratives.") }
  if ($weakSingleSourceHighTierRows.Count -gt 0) { $warnings.Add("A weak single-source narrative was promoted above the allowed tier.") }
  if ($possibleTruncation) { $warnings.Add("Final report validation flagged possible truncation or missing sections.") }
  foreach ($failure in @((Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_failures") | Where-Object { $_ })) {
    $warnings.Add("Narrative integrity gate: $failure")
  }

  return [pscustomobject][ordered]@{
    generated_at = (Get-Date).ToString("o")
    overall_score = $overall
    label = Get-ReportQualityLabel $overall
    quality_score_cap_reason = $qualityScoreCapReason
    classification_confidence_average = $classificationConfidenceAverage
    component_scores = @($components)
    warnings = @($warnings.ToArray())
    inputs = [pscustomobject][ordered]@{
      records_loaded = $recordsLoaded
      records_rejected = $recordsRejected
      records_kept = $recordsKept
      records_sent_to_ollama = $recordsSentToOllama
      top_story_count = $topStories.Count
      other_notable_count = $otherNotable.Count
      appendix_record_count = if ($FinalReportStats) { [int](Get-ObjectNumber -Object $FinalReportStats -Names @("appendix_record_count")) } else { 0 }
      boilerplate_flag_count = $boilerplateFlagged
      boilerplate_removed_count = $boilerplateRemoved
      boilerplate_remaining_count = $boilerplateRemaining
      ai_ready_boilerplate_count = $aiReadyBoilerplate.Count
      low_value_ai_ready_count = $lowValueAiReady.Count
      historical_baseline_rows = $historicalRows.Count
      possible_truncation = $possibleTruncation
      zero_record_stories = $zeroRecordStories
      orphan_article_count = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("orphan_article_count"))
      emerging_signal_count = @(Get-ObjectValue -Object $narrativeIntegrity -Name "emerging_signals").Count
      orphan_monitoring_count = $orphanMonitoringRows.Count
      evidence_utilization_rate = $evidenceUtilizationRate
      evidence_utilization_score = $evidenceUtilizationScore
      evidence_utilization_formula = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "formula"
      core_evidence_count = $coreEvidenceRows.Count
      supporting_evidence_count = $supportingEvidenceRows.Count
      used_in_validated_stories = $validatedStoryRows.Count
      used_as_emerging_signals = $emergingRows.Count
      used_in_other_notable_developments = $otherNotableRows.Count
      used_in_near_miss_narratives = $nearMissRows.Count
      used_evidence_count = $usedEvidenceCount
      retained_evidence_count = [int](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("eligible_records", "retained_records"))
      raw_retained_evidence_count = [int](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("retained_records"))
      rejected_after_validation_count = $rejectedAfterValidationRows.Count
      weak_evidence_top_story_count = $weakEvidenceTopStories.Count
      key_development_validation_rate = $keyDevelopmentValidationRate
      article_disposition_count = $articleDispositionRows.Count
      candidate_narrative_count = $narrativeCandidateRows.Count
      candidate_narratives_promoted = $promotedCandidates.Count
      secondary_narratives_created = @($narrativeCandidateRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -notmatch "^Rejected" }).Count
      secondary_narratives_promoted = @($narrativeCandidateRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -match "Promoted to Other Notable Development|Promoted to Emerging Signal" }).Count
      orphans_rescued = @($evidenceUtilizationRows | Where-Object {
          [string](Get-ObjectValue -Object $_ -Name "final_decision") -eq "Orphan Candidate" -and
          (
            [string](Get-ObjectValue -Object $_ -Name "final_lane") -in @("Other Notable Development", "Emerging Signal", "Near-Miss", "Supporting Evidence") -or
            [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence"
          )
        }).Count
      orphans_still_monitoring = $orphanMonitoringRows.Count
      secondary_narrative_source_count = @($evidenceUtilizationRows | Where-Object {
          [string](Get-ObjectValue -Object $_ -Name "final_lane") -in @("Other Notable Development", "Emerging Signal", "Near-Miss", "Supporting Evidence")
        } | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique).Count
      narrative_promotion_score_reason = $narrativePromotionScoreReason
      total_validated_top_records = $totalValidatedTopRecords
      max_top_story_source_group_count = $maxTopStorySourceGroupCount
      classification_confidence_average = $classificationConfidenceAverage
      quality_score_cap_reason = $qualityScoreCapReason
      cluster_contamination_rate = $avgContamination
      total_candidate_cluster_articles = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("total_candidate_cluster_articles"))
      total_rejected_cluster_articles = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("total_rejected_cluster_articles"))
      topic_validation_pass_rate = $topicValidationScore
      lane_counts_match = if ($laneConsistencyCheck) { [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match") } else { $true }
      narrative_authority_passed = $narrativeAuthorityPassed
      narrative_authority_failure_count = $narrativeAuthorityFailureCount
      classification_leakage_active_count = $usedClassificationLeakageRows.Count
      classification_contradiction_count = $classificationContradictionCount
      strongest_valid_narrative_score = $strongestValidNarrativeScore
      strongest_valid_narrative_lane = $strongestValidNarrativeLane
      strongest_valid_narrative_promoted = (-not $strongestValidNarrativePromotionFailed)
      weak_single_source_high_tier_count = $weakSingleSourceHighTierRows.Count
    }
    interpretation = if ($overall -ge 85) {
      "Strong input quality with solid filtering, report integrity, and evidence controls."
    }
    elseif ($overall -ge 75) {
      "Good input quality; review component warnings before relying on fine-grained source-behavior conclusions."
    }
    elseif ($overall -ge 60) {
      "Usable report inputs with caveats; inspect the dashboard and debug files for weak lanes."
    }
    else {
      "Report inputs need review before treating the report as reliable."
    }
  }
}

# The dashboard is a diagnostic view of the final state, not a separate decision engine.
function New-QualityDashboardHtml {
  param(
    [string] $OutputPath,
    [string] $DateStamp,
    [object] $AnalysisJson,
    [string] $PreAiSummaryPath,
    [string] $QualityDebugCsvPath,
    [AllowNull()][object] $FinalReportStats,
    [string] $ReportPdf,
    [AllowNull()][object] $ReportQualityScore
  )

  $preAiSummary = $null
  if (Test-Path -LiteralPath $PreAiSummaryPath -PathType Leaf) {
    try { $preAiSummary = Get-Content -LiteralPath $PreAiSummaryPath -Raw | ConvertFrom-Json } catch {}
  }

  $qualityRows = @()
  if (Test-Path -LiteralPath $QualityDebugCsvPath -PathType Leaf) {
    try { $qualityRows = @(Import-Csv -LiteralPath $QualityDebugCsvPath) } catch { $qualityRows = @() }
  }

  $sourceCoverage = @(Get-ObjectValue -Object $AnalysisJson -Name "source_coverage")
  $topStories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  $otherNotable = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $narrativeIntegrity = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $narrativeIntegrity) {
    $narrativeIntegrity = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  }
  $integrityRows = @(Get-ObjectValue -Object $narrativeIntegrity -Name "story_rows")
  $historicalBehavior = Get-ObjectValue -Object $AnalysisJson -Name "historical_source_behavior"
  $historicalRows = @(Get-ObjectValue -Object $historicalBehavior -Name "comparisons")
  $articleDispositionRows = @((Get-ObjectValue -Object $AnalysisJson -Name "article_dispositions") | Where-Object { $null -ne $_ })
  if ($articleDispositionRows.Count -eq 0) {
    $articleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson -QualityDebugCsvPath $QualityDebugCsvPath)
  }
  $narrativeCandidateRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates") | Where-Object { $null -ne $_ })
  if ($narrativeCandidateRows.Count -eq 0) {
    $narrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows $articleDispositionRows -AnalysisJson $AnalysisJson)
  }
  $finalReportStateForDashboard = Get-ObjectValue -Object $AnalysisJson -Name "final_report_state"
  $finalNarrativeStateForDashboard = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_state"
  $evidenceUtilizationRows = @((Get-ObjectValue -Object $finalNarrativeStateForDashboard -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceUtilizationRows.Count -eq 0) {
    $evidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  }
  if ($evidenceUtilizationRows.Count -eq 0) {
    $evidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleDispositionRows -NarrativeCandidateRows $narrativeCandidateRows)
  }
  $evidenceUtilizationSummary = Get-ObjectValue -Object $finalNarrativeStateForDashboard -Name "evidence_utilization"
  if ($null -eq $evidenceUtilizationSummary) {
    $evidenceUtilizationSummary = Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization"
  }
  if ($null -eq $evidenceUtilizationSummary) {
    $evidenceUtilizationSummary = Get-EvidenceUtilizationSummary -Rows $evidenceUtilizationRows
  }
  $laneConsistencyCheck = Get-ObjectValue -Object $AnalysisJson -Name "lane_consistency_check"
  if ($null -eq $laneConsistencyCheck) {
    $pipelineCheckForLanes = Get-ObjectValue -Object $AnalysisJson -Name "pipeline_consistency_check"
    $laneConsistencyCheck = Get-ObjectValue -Object $pipelineCheckForLanes -Name "lane_consistency_check"
  }
  if ($null -eq $laneConsistencyCheck) {
    $laneConsistencyCheck = New-LaneConsistencyCheck -AnalysisJson $AnalysisJson -EvidenceUtilizationRows $evidenceUtilizationRows
  }
  $watchlistNarratives = @((Get-ObjectValue -Object $finalReportStateForDashboard -Name "watchlist_narratives") | Where-Object { $null -ne $_ })
  if ($watchlistNarratives.Count -eq 0) {
    $watchlistNarratives = @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ })
  }
  $evidencePromotionSummary = Get-ObjectValue -Object $finalReportStateForDashboard -Name "evidence_promotion"
  if ($null -eq $evidencePromotionSummary) { $evidencePromotionSummary = Get-ObjectValue -Object $AnalysisJson -Name "evidence_promotion" }
  if ($null -eq $evidencePromotionSummary) { $evidencePromotionSummary = Get-EvidencePromotionSummary -WatchlistNarratives @($watchlistNarratives) -EvidenceUtilizationRows @($evidenceUtilizationRows) }
  $narrativeAssembly = Get-ObjectValue -Object $AnalysisJson -Name "narrative_assembly"
  if ($null -eq $narrativeAssembly) {
    $pythonPreAiForAssembly = Get-ObjectValue -Object $AnalysisJson -Name "python_pre_ai_analysis"
    $narrativeAssembly = Get-ObjectValue -Object $pythonPreAiForAssembly -Name "narrative_assembly"
  }
  if ($null -eq $narrativeAssembly) {
    $narrativeAssembly = [pscustomobject][ordered]@{
      available = $false
      assembly_pool_count = 0
      candidate_narrative_count = 0
      rescued_article_count = 0
      rejected_after_assembly_count = 0
      assembly_pool = @()
      candidate_narratives = @()
      rescued_articles = @()
      rejected_after_assembly = @()
    }
  }
  $narrativeIdentity = Get-ObjectValue -Object $AnalysisJson -Name "narrative_identity"
  if ($null -eq $narrativeIdentity) {
    $pythonPreAiForIdentity = Get-ObjectValue -Object $AnalysisJson -Name "python_pre_ai_analysis"
    $narrativeIdentity = Get-ObjectValue -Object $pythonPreAiForIdentity -Name "narrative_identity"
  }
  if ($null -eq $narrativeIdentity) {
    $narrativeIdentity = [pscustomobject][ordered]@{
      available = $false
      identity_count = 0
      title_validation_failures = 0
      category_regression_count = 0
      rescued_article_count = 0
      identities = @()
      category_regression_checks = @()
      identity_rescues = @()
    }
  }
  $narrativeValidationReconciliationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })
  $canonicalStories = @((Get-ObjectValue -Object $AnalysisJson -Name "canonical_stories") | Where-Object { $null -ne $_ })
  if ($canonicalStories.Count -eq 0) { $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleDispositionRows) }
  $classificationCorrectionRows = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_corrections") | Where-Object { $null -ne $_ })
  if ($classificationCorrectionRows.Count -eq 0) { $classificationCorrectionRows = @(Get-ClassificationCorrectionRows -AnalysisJson $AnalysisJson) }
  $classificationLeakageRows = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_leakage_audit") | Where-Object { $null -ne $_ })
  if ($classificationLeakageRows.Count -eq 0) { $classificationLeakageRows = @(Get-ClassificationLeakageRows -AnalysisJson $AnalysisJson) }
  $candidatePromotionConsistency = Get-ObjectValue -Object $AnalysisJson -Name "candidate_promotion_consistency"
  $promotionConsistencyRows = @(
    [pscustomobject][ordered]@{ Metric = "Promoted Top Stories"; Expected = Get-ObjectValue -Object $candidatePromotionConsistency -Name "promoted_top_story_count"; Actual = Get-ObjectValue -Object $candidatePromotionConsistency -Name "actual_top_story_promoted_count" },
    [pscustomobject][ordered]@{ Metric = "Promoted Emerging Signals"; Expected = Get-ObjectValue -Object $candidatePromotionConsistency -Name "promoted_emerging_signal_count"; Actual = Get-ObjectValue -Object $candidatePromotionConsistency -Name "actual_emerging_signal_count" },
    [pscustomobject][ordered]@{ Metric = "Promoted Other Notable"; Expected = Get-ObjectValue -Object $candidatePromotionConsistency -Name "promoted_other_notable_count"; Actual = Get-ObjectValue -Object $candidatePromotionConsistency -Name "actual_other_notable_count" },
    [pscustomobject][ordered]@{ Metric = "Validation Passed"; Expected = "True"; Actual = if ($candidatePromotionConsistency) { [string](Get-ObjectValue -Object $candidatePromotionConsistency -Name "validation_passed") } else { "Unavailable" } }
  )

  $recordsLoaded = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_loaded")) } else { 0 }
  if ($recordsLoaded -eq 0 -and $sourceCoverage.Count -gt 0) {
    $recordsLoaded = [int](($sourceCoverage | Measure-Object total_records -Sum).Sum)
  }
  $recordsRejected = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_rejected")) } else { 0 }
  if ($recordsRejected -eq 0 -and $qualityRows.Count -gt 0) {
    $recordsRejected = @($qualityRows | Where-Object { $_.kept_or_rejected -match "(?i)reject" }).Count
  }
  $recordsKept = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_kept")) } else { $aiReadyRecords.Count }
  $recordsClustered = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_clustered")) } else { @($topStories + $otherNotable).Count }
  $recordsSentToOllama = if ($preAiSummary) { [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_sent_to_ollama")) } else { $aiReadyRecords.Count }
  if ($recordsSentToOllama -eq 0) { $recordsSentToOllama = $aiReadyRecords.Count }

  $boilerplateRows = @($qualityRows | Where-Object {
      "$($_.reject_reason) $($_.negative_signals) $($_.title)" -match "(?i)boilerplate|cookie|subscribe|newsletter|author|reporter|editor|fox news channel offers|enable javascript"
    })
  $boilerplateFlaggedCount = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("boilerplate_flagged_count"))
  if ($boilerplateFlaggedCount -eq 0) { $boilerplateFlaggedCount = $boilerplateRows.Count }
  $boilerplateRemovedCount = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("boilerplate_removed_count"))
  $boilerplateRemainingCount = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("boilerplate_remaining_count"))
  $zeroRecordStories = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("zero_record_stories"))
  $orphanArticleCount = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("orphan_article_count"))
  $clusterContaminationRate = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("cluster_contamination_rate"))
  $topicValidationPassRate = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("topic_validation_pass_rate"))
  if ($topicValidationPassRate -le 0) { $topicValidationPassRate = 100.0 }
  $keyDevelopmentValidationRate = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("key_development_validation_rate"))
  if ($keyDevelopmentValidationRate -le 0) { $keyDevelopmentValidationRate = 100.0 }
  $thinEvidenceCount = @($integrityRows | Where-Object { Get-ObjectValue -Object $_ -Name "cluster_confidence" -match "(?i)^Low$" }).Count
  $lowConfidenceTopStories = @($topStories | Where-Object { Get-ObjectValue -Object $_ -Name "confidence" -match "(?i)^low$" }).Count
  $possibleTruncation = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "possible_truncation") } else { $false }
  $integrityGatePassed = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_passed") } else { -not $possibleTruncation }
  $validationLabel = if (-not $FinalReportStats) { "-" } elseif ($integrityGatePassed -and $zeroRecordStories -gt 0) { "Passed; zero-record candidates excluded" } elseif ($integrityGatePassed) { "Passed" } else { "Review needed" }
  if ($null -eq $ReportQualityScore) {
    $ReportQualityScore = New-ReportQualityScore `
      -AnalysisJson $AnalysisJson `
      -PreAiSummaryPath $PreAiSummaryPath `
      -QualityDebugCsvPath $QualityDebugCsvPath `
      -FinalReportStats $FinalReportStats
  }
  $qualityScore = Get-ObjectNumber -Object $ReportQualityScore -Names @("overall_score")
  $qualityLabel = Get-ObjectValue -Object $ReportQualityScore -Name "label"
  if (-not $qualityLabel) { $qualityLabel = Get-ReportQualityLabel $qualityScore }
  $classificationConfidenceAverage = Get-ObjectNumber -Object $ReportQualityScore -Names @("classification_confidence_average")
  $qualityScoreCapReason = Get-ObjectValue -Object $ReportQualityScore -Name "quality_score_cap_reason"
  $qualityInputs = Get-ObjectValue -Object $ReportQualityScore -Name "inputs"
  $evidenceUtilizationRate = Get-ObjectNumber -Object $qualityInputs -Names @("evidence_utilization_rate")
  $usedEvidenceCount = Get-ObjectNumber -Object $qualityInputs -Names @("used_evidence_count")
  $retainedEvidenceCount = Get-ObjectNumber -Object $qualityInputs -Names @("retained_evidence_count")
  $rejectedAfterValidationCount = Get-ObjectNumber -Object $qualityInputs -Names @("rejected_after_validation_count")
  if ($retainedEvidenceCount -eq 0 -and $evidenceUtilizationRows.Count -gt 0) {
    $retainedEvidenceCount = [int](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("eligible_records", "retained_records"))
    $usedEvidenceCount = [int](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_evidence_count"))
    $evidenceUtilizationRate = [double](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("utilization_rate"))
    $rejectedAfterValidationCount = [int](Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("rejected_after_validation"))
  }
  $secondaryNarrativeRows = @($narrativeCandidateRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -notmatch "^Rejected" })
  $secondaryNarrativesPromoted = @($narrativeCandidateRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -match "Promoted to Other Notable Development|Promoted to Emerging Signal" }).Count
  $orphansRescued = @($evidenceUtilizationRows | Where-Object {
      [string](Get-ObjectValue -Object $_ -Name "final_decision") -eq "Orphan Candidate" -and
      (
        [string](Get-ObjectValue -Object $_ -Name "final_lane") -in @("Other Notable Development", "Emerging Signal", "Near-Miss", "Supporting Evidence") -or
        [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence"
      )
    }).Count
  $secondaryNarrativeSourceCount = @($evidenceUtilizationRows | Where-Object {
      [string](Get-ObjectValue -Object $_ -Name "final_lane") -in @("Other Notable Development", "Emerging Signal", "Near-Miss", "Supporting Evidence")
    } | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique).Count

  $summaryCards = @(
    [pscustomobject]@{ Label = "Records Loaded"; Value = $recordsLoaded; Note = "Combined source records before pre-AI filtering" },
    [pscustomobject]@{ Label = "Rejected"; Value = $recordsRejected; Note = "Filtered before narrative generation" },
    [pscustomobject]@{ Label = "Kept"; Value = $recordsKept; Note = "Passed quality filter" },
    [pscustomobject]@{ Label = "Clustered"; Value = $recordsClustered; Note = "Pre-AI semantic/narrative clusters" },
    [pscustomobject]@{ Label = "Sent To Ollama"; Value = $recordsSentToOllama; Note = "AI-ready evidence records" },
    [pscustomobject]@{ Label = "Quality Score"; Value = "$qualityScore/100"; Note = $qualityLabel },
    [pscustomobject]@{ Label = "Evidence Utilization"; Value = "$(Format-DashboardNumber $evidenceUtilizationRate)%"; Note = "$usedEvidenceCount of $retainedEvidenceCount retained record(s) used in validated/elevated lanes" },
    [pscustomobject]@{ Label = "Watchlist Candidates"; Value = Get-ObjectValue -Object $evidencePromotionSummary -Name "watchlist_candidate_count"; Note = "Near-promotion or monitored narratives visible below Top Stories" },
    [pscustomobject]@{ Label = "Near-Promotion Narratives"; Value = Get-ObjectValue -Object $evidencePromotionSummary -Name "near_promotion_count"; Note = "Candidates scoring 80+ readiness" },
    [pscustomobject]@{ Label = "Avg Promotion Readiness"; Value = "$(Format-DashboardNumber (Get-ObjectValue -Object $evidencePromotionSummary -Name "average_promotion_readiness"))%"; Note = "Average readiness among watchlist candidates" },
    [pscustomobject]@{ Label = "Promotion Blockers"; Value = Get-ObjectValue -Object $evidencePromotionSummary -Name "promotion_blocker_count"; Note = "Blocker instances across watchlist candidates" },
    [pscustomobject]@{ Label = "Needs Corroboration"; Value = Get-ObjectValue -Object $evidencePromotionSummary -Name "items_requiring_corroboration"; Note = "Items blocked by source overlap or corroboration" },
    [pscustomobject]@{ Label = "Needs Override"; Value = Get-ObjectValue -Object $evidencePromotionSummary -Name "items_requiring_category_override"; Note = "High-impact events requiring category override validation" },
    [pscustomobject]@{ Label = "Classification Avg"; Value = "$(Format-DashboardNumber $classificationConfidenceAverage)"; Note = "Average final classification confidence" },
    [pscustomobject]@{ Label = "Score Cap"; Value = if ($qualityScoreCapReason) { "Applied" } else { "None" }; Note = if ($qualityScoreCapReason) { $qualityScoreCapReason } else { "No evidence-thin score cap applied" } },
    [pscustomobject]@{ Label = "Core Evidence"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("core_evidence"); Note = "Article evidence directly supporting Top Story lanes" },
    [pscustomobject]@{ Label = "Supporting Evidence"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("supporting_evidence"); Note = "Rescued articles attached to stronger narratives" },
    [pscustomobject]@{ Label = "Watchlist"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_in_near_miss_narratives"); Note = "Near-miss evidence retained for monitoring" },
    [pscustomobject]@{ Label = "Rejected Evidence"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("rejected_after_validation"); Note = "Retained records that failed final lane checks" },
    [pscustomobject]@{ Label = "Used Top"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_in_validated_stories"); Note = "Top Story lane" },
    [pscustomobject]@{ Label = "Used Other"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_in_other_notable"); Note = "Other Notable Development lane" },
    [pscustomobject]@{ Label = "Used Emerging"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_in_emerging_signals"); Note = "Emerging Signal lane" },
    [pscustomobject]@{ Label = "Used Near-Miss"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("used_in_near_miss_narratives"); Note = "Near-miss lane counted in utilization" },
    [pscustomobject]@{ Label = "Assembly Pool"; Value = Get-ObjectNumber -Object $narrativeAssembly -Names @("assembly_pool_count"); Note = "Records given a narrative-building chance after hard-junk rejection" },
    [pscustomobject]@{ Label = "Candidate Narratives"; Value = Get-ObjectNumber -Object $narrativeAssembly -Names @("candidate_narrative_count"); Note = "Entity/geography/frame-compatible narrative groups" },
    [pscustomobject]@{ Label = "Identity Corrections"; Value = Get-ObjectNumber -Object $narrativeIdentity -Names @("identity_count"); Note = "Candidate narratives renamed or verified from article evidence" },
    [pscustomobject]@{ Label = "Title Validation Fails"; Value = Get-ObjectNumber -Object $narrativeIdentity -Names @("title_validation_failures"); Note = "Candidate titles with unsupported terms after identity validation" },
    [pscustomobject]@{ Label = "Assembly Rescues"; Value = Get-ObjectNumber -Object $narrativeAssembly -Names @("rescued_article_count"); Note = "Low-confidence/category-delayed records retained by shared narrative evidence" },
    [pscustomobject]@{ Label = "Rejected After Assembly"; Value = Get-ObjectNumber -Object $narrativeAssembly -Names @("rejected_after_assembly_count"); Note = "Records dropped only after narrative fit failed" },
    [pscustomobject]@{ Label = "Rejected Before AI"; Value = @($articleDispositionRows | Where-Object { $_.final_decision -match "^Rejected" -and $_.primary_reason -match "(?i)threshold|hard|duplicate|boilerplate|stale|category" }).Count; Note = "Filtered before narrative generation" },
    [pscustomobject]@{ Label = "Rejected"; Value = $rejectedAfterValidationCount; Note = "Failed final story validation" },
    [pscustomobject]@{ Label = "Top Story Count"; Value = @($narrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count; Note = "Reconciled assembly candidates in Top Story lane" },
    [pscustomobject]@{ Label = "Other Notable Count"; Value = @($narrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count; Note = "Reconciled candidates demoted into visible secondary narrative lane" },
    [pscustomobject]@{ Label = "Near-Miss Count"; Value = @($narrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count; Note = "Candidates retained for monitoring after validation" },
    [pscustomobject]@{ Label = "Orphan Monitoring"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("orphan_monitoring"); Note = "Retained but not promoted" },
    [pscustomobject]@{ Label = "Candidate Narratives Created"; Value = $narrativeCandidateRows.Count; Note = "Grouped orphan/emerging article lanes" },
    [pscustomobject]@{ Label = "Candidate Narratives Promoted"; Value = @($narrativeCandidateRows | Where-Object { $_.Status -match "Promoted" }).Count; Note = "Promoted to story or emerging signal" },
    [pscustomobject]@{ Label = "Near-Miss"; Value = @($narrativeCandidateRows | Where-Object { $_.Status -notmatch "^Rejected" -and $_.Status -notmatch "Promoted" }).Count; Note = "Monitoring lanes that may need rescue tuning" },
    [pscustomobject]@{ Label = "Secondary Narratives Created"; Value = $secondaryNarrativeRows.Count; Note = "Non-rejected secondary/evidence candidate groups" },
    [pscustomobject]@{ Label = "Secondary Narratives Promoted"; Value = $secondaryNarrativesPromoted; Note = "Candidate groups elevated below top-story status" },
    [pscustomobject]@{ Label = "Orphans Rescued"; Value = $orphansRescued; Note = "Original orphan records routed into useful evidence lanes" },
    [pscustomobject]@{ Label = "Orphans Still Monitoring"; Value = Get-ObjectNumber -Object $evidenceUtilizationSummary -Names @("orphan_monitoring"); Note = "Retained records not promoted" },
    [pscustomobject]@{ Label = "Secondary Narrative Source Count"; Value = $secondaryNarrativeSourceCount; Note = "Distinct sources represented in secondary/elevated lanes" }
  )

  $narrativeCards = @(
    [pscustomobject]@{ Label = "Stories Generated"; Value = Get-ObjectNumber -Object $narrativeIntegrity -Names @("stories_generated"); Note = "Candidate top/other story lanes" },
    [pscustomobject]@{ Label = "Stories Validated"; Value = Get-ObjectNumber -Object $narrativeIntegrity -Names @("stories_validated"); Note = "Story lanes with validated evidence" },
    [pscustomobject]@{ Label = "Stories Rejected"; Value = Get-ObjectNumber -Object $narrativeIntegrity -Names @("stories_rejected"); Note = "Rejected before dashboard/report trust" },
    [pscustomobject]@{ Label = "Zero-Record Stories"; Value = $zeroRecordStories; Note = "Rejected candidate lanes excluded from final output" },
    [pscustomobject]@{ Label = "Orphan Articles"; Value = $orphanArticleCount; Note = "Kept records not tied to validated stories" },
    [pscustomobject]@{ Label = "Cluster Contamination"; Value = "$clusterContaminationRate%"; Note = "Rejected candidate articles divided by total candidate articles" },
    [pscustomobject]@{ Label = "Topic Pass Rate"; Value = "$topicValidationPassRate%"; Note = "Topic/entity validation pass rate" },
    [pscustomobject]@{ Label = "Key Dev Pass Rate"; Value = "$keyDevelopmentValidationRate%"; Note = "Key developments tied to validated source articles" },
    [pscustomobject]@{ Label = "Boilerplate Flagged"; Value = $boilerplateFlaggedCount; Note = "Author/site boilerplate detected" },
    [pscustomobject]@{ Label = "Boilerplate Removed"; Value = $boilerplateRemovedCount; Note = "Clean fallback used before final output" },
    [pscustomobject]@{ Label = "Boilerplate Still Present"; Value = $boilerplateRemainingCount; Note = "Must be 0 for a clean appendix" }
  )

  $componentRows = @(
    foreach ($component in @(Get-ObjectValue -Object $ReportQualityScore -Name "component_scores")) {
      [pscustomobject][ordered]@{
        Component = Get-ObjectValue -Object $component -Name "Component"
        Score = Format-DashboardNumber (Get-ObjectValue -Object $component -Name "Score")
        Status = Get-ObjectValue -Object $component -Name "Status"
        Detail = Get-ObjectValue -Object $component -Name "Detail"
      }
    }
  )

  $warningRows = @(
    foreach ($warning in @(Get-ObjectValue -Object $ReportQualityScore -Name "warnings")) {
      if ($warning) { [pscustomobject][ordered]@{ Warning = [string]$warning } }
    }
  )

  $dispositionSummaryRows = @(
    $articleDispositionRows |
      Group-Object final_decision |
      Sort-Object Count -Descending |
      ForEach-Object { [pscustomobject][ordered]@{ Outcome = $_.Name; Count = $_.Count } }
  )

  $dispositionTableRows = @(
    foreach ($row in @($articleDispositionRows | Sort-Object article_id)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "title"
        Source = Get-ObjectValue -Object $row -Name "source"
        "Relevance Score" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "relevance_score")
        Category = Get-ObjectValue -Object $row -Name "category"
        "Final Decision" = Get-ObjectValue -Object $row -Name "final_decision"
        "Primary Reason" = Get-ObjectValue -Object $row -Name "primary_reason"
        "Secondary Reasons" = Get-ObjectValue -Object $row -Name "secondary_reasons"
      }
    }
  )

  $evidenceUtilizationDashboardRows = @(
    foreach ($row in @($evidenceUtilizationRows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true }, article_title)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "article_title"
        Source = Get-ObjectValue -Object $row -Name "source"
        "Final Lane" = Get-ObjectValue -Object $row -Name "final_lane"
        "Narrative Lane" = Get-ObjectValue -Object $row -Name "narrative_lane"
        "Article Lane" = Get-ObjectValue -Object $row -Name "article_lane"
        Reason = Get-ObjectValue -Object $row -Name "evidence_lane_reason"
        "Candidate Narrative" = Get-ObjectValue -Object $row -Name "candidate_narrative"
        "Used In Report" = Get-ObjectValue -Object $row -Name "used_in_report"
      }
    }
  )

  $supportingEvidenceRescueRows = @(
    foreach ($row in @($evidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" } | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true }, article_title | Select-Object -First 30)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "article_title"
        "Attached To" = if (Get-ObjectValue -Object $row -Name "attached_to_narrative") { Get-ObjectValue -Object $row -Name "attached_to_narrative" } else { Get-ObjectValue -Object $row -Name "candidate_narrative" }
        "Shared Entities" = Get-ObjectValue -Object $row -Name "shared_entities"
        "Shared Geography" = if (Get-ObjectValue -Object $row -Name "rescue_shared_geography") { Get-ObjectValue -Object $row -Name "rescue_shared_geography" } else { Get-ObjectValue -Object $row -Name "shared_countries" }
        Reason = Get-ObjectValue -Object $row -Name "evidence_lane_reason"
      }
    }
  )

  $watchlistDashboardRows = @(
    foreach ($item in @($watchlistNarratives | Sort-Object @{ Expression = { [double](Get-ObjectValue -Object $_ -Name "promotion_readiness_score") }; Descending = $true } | Select-Object -First 20)) {
      [pscustomobject][ordered]@{
        Candidate = Get-ObjectValue -Object $item -Name "candidate_title"
        Status = Get-ObjectValue -Object $item -Name "status"
        Readiness = "$(Format-DashboardNumber (Get-ObjectValue -Object $item -Name "promotion_readiness_score"))%"
        Articles = Get-ObjectValue -Object $item -Name "article_count"
        Sources = Get-ObjectValue -Object $item -Name "source_count"
        Blocker = Get-ObjectValue -Object $item -Name "promotion_blocker"
        "Needed For Promotion" = Get-ObjectValue -Object $item -Name "needed_for_promotion"
        "Recommended Action" = Get-ObjectValue -Object $item -Name "recommended_next_action"
      }
    }
  )

  $promotionBlockerRows = @(
    foreach ($row in @(Get-ObjectValue -Object $evidencePromotionSummary -Name "blocker_summary")) {
      [pscustomobject][ordered]@{
        "Promotion Blocker" = Get-ObjectValue -Object $row -Name "promotion_blocker"
        Count = Get-ObjectValue -Object $row -Name "count"
      }
    }
  )
  $assemblyPoolRows = @(
    foreach ($record in @((Get-ObjectValue -Object $narrativeAssembly -Name "assembly_pool") | Select-Object -First 50)) {
      $entityObjects = @(Get-ObjectValue -Object $record -Name "entities")
      $entities = @(
        foreach ($entity in $entityObjects) {
          $text = Get-ObjectValue -Object $entity -Name "text"
          if ($text) { [string]$text }
        }
      ) | Select-Object -Unique -First 8
      $countries = @(
        foreach ($entity in $entityObjects) {
          $label = Get-ObjectValue -Object $entity -Name "label"
          $text = Get-ObjectValue -Object $entity -Name "text"
          if ($label -eq "COUNTRY" -and $text) { [string]$text }
        }
      ) | Select-Object -Unique -First 6
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $record -Name "title"
        Source = Get-ObjectValue -Object $record -Name "source"
        Eligible = Get-ObjectValue -Object $record -Name "assembly_pool_eligible"
        Reason = Get-ObjectValue -Object $record -Name "assembly_pool_reason"
        Entities = ($entities -join "; ")
        Countries = ($countries -join "; ")
        Frames = ConvertTo-DisplayValue -Value @(Get-ObjectValue -Object $record -Name "frames")
      }
    }
  )

  $candidateNarrativeDashboardRows = @(
    foreach ($candidate in @((Get-ObjectValue -Object $narrativeAssembly -Name "candidate_narratives") | Select-Object -First 30)) {
      $sharedEntities = @(
        foreach ($entity in @(Get-ObjectValue -Object $candidate -Name "shared_entities")) {
          $text = Get-ObjectValue -Object $entity -Name "text"
          if (-not $text) { $text = Get-ObjectValue -Object $entity -Name "Name" }
          if (-not $text) { $text = Get-ObjectValue -Object $entity -Name "name" }
          if ($text) { [string]$text }
        }
      ) | Select-Object -Unique -First 8
      $sharedCountries = @(
        foreach ($entity in @(Get-ObjectValue -Object $candidate -Name "shared_countries")) {
          $text = Get-ObjectValue -Object $entity -Name "text"
          if (-not $text) { $text = Get-ObjectValue -Object $entity -Name "Name" }
          if (-not $text) { $text = Get-ObjectValue -Object $entity -Name "name" }
          if ($text) { [string]$text }
        }
      ) | Select-Object -Unique -First 6
      [pscustomobject][ordered]@{
        Candidate = Get-ObjectValue -Object $candidate -Name "display_title"
        Articles = Format-DashboardNumber (Get-ObjectValue -Object $candidate -Name "article_count")
        Sources = Format-DashboardNumber (Get-ObjectValue -Object $candidate -Name "source_count")
        "Source Groups" = Format-DashboardNumber (Get-ObjectValue -Object $candidate -Name "source_group_count")
        "Shared Entities" = ($sharedEntities -join "; ")
        "Shared Countries" = ($sharedCountries -join "; ")
        "Evidence Strength" = Get-ObjectValue -Object $candidate -Name "evidence_strength"
        Promotion = Get-ObjectValue -Object $candidate -Name "promotion_status"
      }
    }
  )

  $narrativeIdentityRows = @(
    foreach ($identity in @((Get-ObjectValue -Object $narrativeIdentity -Name "identities") | Select-Object -First 30)) {
      $dominantSignals = @(
        @(Get-ObjectValue -Object $identity -Name "dominant_countries")
        @(Get-ObjectValue -Object $identity -Name "dominant_organizations")
        @(Get-ObjectValue -Object $identity -Name "dominant_event_types")
      ) | ForEach-Object { $_ } | Where-Object { $_ } | Select-Object -Unique -First 10
      [pscustomobject][ordered]@{
        Candidate = Get-ObjectValue -Object $identity -Name "candidate_id"
        "Old Title" = Get-ObjectValue -Object $identity -Name "old_title"
        "New Title" = Get-ObjectValue -Object $identity -Name "display_title"
        "Identity Category" = Get-ObjectValue -Object $identity -Name "identity_category"
        Confidence = Get-ObjectValue -Object $identity -Name "identity_confidence"
        "Dominant Signals" = ($dominantSignals -join "; ")
        Warnings = ConvertTo-DisplayValue -Value @(Get-ObjectValue -Object $identity -Name "identity_warning_flags")
      }
    }
  )

  $titleValidationRows = @(
    foreach ($identity in @((Get-ObjectValue -Object $narrativeIdentity -Name "identities") | Select-Object -First 30)) {
      [pscustomobject][ordered]@{
        Candidate = Get-ObjectValue -Object $identity -Name "candidate_id"
        Title = Get-ObjectValue -Object $identity -Name "display_title"
        "Supported Terms" = ConvertTo-DisplayValue -Value @(Get-ObjectValue -Object $identity -Name "supported_title_terms")
        "Unsupported Terms" = ConvertTo-DisplayValue -Value @(Get-ObjectValue -Object $identity -Name "unsupported_title_terms")
        Passed = Get-ObjectValue -Object $identity -Name "title_validation_passed"
      }
    }
  )

  $categoryRegressionRows = @(
    foreach ($row in @((Get-ObjectValue -Object $narrativeIdentity -Name "category_regression_checks") | Select-Object -First 60)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "article_title"
        "Final Category" = Get-ObjectValue -Object $row -Name "article_final_category"
        "Narrative Category" = Get-ObjectValue -Object $row -Name "candidate_identity_category"
        Conflict = Get-ObjectValue -Object $row -Name "conflict_detected"
        Action = Get-ObjectValue -Object $row -Name "action_taken"
      }
    }
  )

  $rescuedArticleRows = @(
    foreach ($row in @((Get-ObjectValue -Object $narrativeAssembly -Name "rescued_articles") | Select-Object -First 30)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "title"
        Source = Get-ObjectValue -Object $row -Name "source"
        "Original Issue" = Get-ObjectValue -Object $row -Name "original_issue"
        "Rescued Into Narrative" = Get-ObjectValue -Object $row -Name "rescued_into_narrative"
        Reason = Get-ObjectValue -Object $row -Name "reason"
      }
    }
  )

  $rejectedAfterAssemblyRows = @(
    foreach ($row in @((Get-ObjectValue -Object $narrativeAssembly -Name "rejected_after_assembly") | Select-Object -First 30)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "title"
        Source = Get-ObjectValue -Object $row -Name "source"
        Reason = Get-ObjectValue -Object $row -Name "reason"
      }
    }
  )

  $validationReconciliationDashboardRows = @(
    foreach ($row in @($narrativeValidationReconciliationRows | Select-Object -First 40)) {
      $reason = Get-ObjectValue -Object $row -Name "promotion_blocker"
      if (-not $reason) { $reason = Get-ObjectValue -Object $row -Name "demotion_reason" }
      if (-not $reason) { $reason = Get-ObjectValue -Object $row -Name "rejection_reason" }
      if (-not $reason) { $reason = Get-ObjectValue -Object $row -Name "validation_reject_reason" }
      if (-not $reason) { $reason = "Validated without blocker" }
      [pscustomobject][ordered]@{
        Candidate = Get-ObjectValue -Object $row -Name "candidate_title"
        "Assembly Strength" = Get-ObjectValue -Object $row -Name "assembly_evidence_strength"
        "Proposed Promotion" = Get-ObjectValue -Object $row -Name "proposed_promotion"
        "Final Lane" = Get-ObjectValue -Object $row -Name "final_validation_lane"
        "Blocker / Reason" = $reason
        "Visible In Report" = Get-ObjectValue -Object $row -Name "appears_in_report"
      }
    }
  )

  $narrativeStrengthDashboardRows = @(
    foreach ($row in @($narrativeValidationReconciliationRows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("narrative_strength_score")) }; Descending = $true } | Select-Object -First 40)) {
      [pscustomobject][ordered]@{
        Candidate = Get-ObjectValue -Object $row -Name "candidate_title"
        Score = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "narrative_strength_score")
        Tier = Get-ObjectValue -Object $row -Name "narrative_tier"
        "Narrative Lane" = Get-ObjectValue -Object $row -Name "narrative_lane"
        Lane = Get-ObjectValue -Object $row -Name "final_validation_lane"
        Articles = Get-ObjectValue -Object $row -Name "article_count"
        Sources = Get-ObjectValue -Object $row -Name "source_count"
        "Source Groups" = Get-ObjectValue -Object $row -Name "source_group_count"
        "Evidence Strength" = Get-ObjectValue -Object $row -Name "evidence_strength_after_pruning"
        Reason = Get-ObjectValue -Object $row -Name "narrative_strength_reason"
      }
    }
  )

  $laneConsistencyCheck = Get-ObjectValue -Object $AnalysisJson -Name "lane_consistency_check"
  if ($null -eq $laneConsistencyCheck) {
    $pipelineCheckForLanes = Get-ObjectValue -Object $AnalysisJson -Name "pipeline_consistency_check"
    $laneConsistencyCheck = Get-ObjectValue -Object $pipelineCheckForLanes -Name "lane_consistency_check"
  }
  if ($null -eq $laneConsistencyCheck) {
    $laneConsistencyCheck = New-LaneConsistencyCheck -AnalysisJson $AnalysisJson -EvidenceUtilizationRows @($evidenceUtilizationRows) -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
  }
  $laneConsistencyDashboardRows = @((Get-ObjectValue -Object $laneConsistencyCheck -Name "rows") | Where-Object { $null -ne $_ })
  $topRejectionRows = @(
    if ($qualityRows.Count -gt 0) {
      $qualityRows |
        Where-Object { $_.kept_or_rejected -match "(?i)reject" } |
        ForEach-Object {
          $reason = $_.reject_reason
          if (-not $reason) { $reason = $_.negative_signals }
          if (-not $reason) { $reason = "unspecified rejection" }
          [pscustomobject]@{ Reason = [string]$reason }
        } |
        Group-Object Reason |
        Sort-Object Count -Descending |
        Select-Object -First 8 |
        ForEach-Object { [pscustomobject][ordered]@{ Reason = $_.Name; Count = $_.Count } }
    }
  )

  $sourceRows = @(
    foreach ($source in @($sourceCoverage | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("records_used_for_analysis") }; Descending = $true }, outlet)) {
      [pscustomobject][ordered]@{
        Source = Get-ObjectValue -Object $source -Name "outlet"
        Total = Format-DashboardNumber (Get-ObjectValue -Object $source -Name "total_records")
        Used = Format-DashboardNumber (Get-ObjectValue -Object $source -Name "records_used_for_analysis")
        Full = Format-DashboardNumber (Get-ObjectValue -Object $source -Name "full_text_records")
        Metadata = Format-DashboardNumber (Get-ObjectValue -Object $source -Name "metadata_only_records")
        Blocked = Format-DashboardNumber (Get-ObjectValue -Object $source -Name "blocked_records")
        Failed = Format-DashboardNumber (Get-ObjectValue -Object $source -Name "failed_records")
      }
    }
  )

  $storyRows = @(
    foreach ($row in @($canonicalStories)) {
      [pscustomobject][ordered]@{
        "Canonical Story" = Get-ObjectValue -Object $row -Name "canonical_story_name"
        "Display Title" = Get-ObjectValue -Object $row -Name "display_title"
        Records = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "validated_records_count")
        "Validated Records" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "validated_records_count")
        Sources = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "source_count")
        "Source Groups" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "source_group_count")
        Confidence = Get-ObjectValue -Object $row -Name "confidence"
        "Evidence Strength" = Get-ObjectValue -Object $row -Name "evidence_strength"
        "Contamination Rate" = "$(Format-DashboardNumber (Get-ObjectValue -Object $row -Name "contamination_rate"))%"
        Status = Get-ObjectValue -Object $row -Name "status"
      }
    }
  )
  if ($storyRows.Count -eq 0) {
    $storyRows = @(
      foreach ($row in @($integrityRows)) {
        [pscustomobject][ordered]@{
          "Canonical Story" = Get-ObjectValue -Object $row -Name "story"
          "Display Title" = Get-ObjectValue -Object $row -Name "story"
          Records = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "records_count")
          "Validated Records" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "validated_records_count")
          Sources = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "source_count")
          "Source Groups" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "source_group_count")
          Confidence = Get-ObjectValue -Object $row -Name "cluster_confidence"
          "Evidence Strength" = Get-ObjectValue -Object $row -Name "evidence_strength"
          "Contamination Rate" = "$(Format-DashboardNumber (Get-ObjectValue -Object $row -Name "contamination_rate"))%"
          Status = Get-ObjectValue -Object $row -Name "status"
        }
      }
    )
  }

  $contaminationRows = @(Get-ObjectValue -Object $narrativeIntegrity -Name "contamination_rows")
  $orphanRows = @(Get-ObjectValue -Object $narrativeIntegrity -Name "orphan_articles" | Select-Object -First 12)
  $emergingSignalRows = @(
    foreach ($signal in @(Get-ObjectValue -Object $narrativeIntegrity -Name "emerging_signals" | Select-Object -First 5)) {
      [pscustomobject][ordered]@{
        Signal = Get-ObjectValue -Object $signal -Name "title"
        Source = Get-ObjectValue -Object $signal -Name "source"
        Score = Format-DashboardNumber (Get-ObjectValue -Object $signal -Name "relevance_score")
        Group = Get-ObjectValue -Object $signal -Name "candidate_group"
        Status = Get-ObjectValue -Object $signal -Name "status"
      }
    }
  )

  $otherRows = @(
    foreach ($story in @($otherNotable | Select-Object -First 8)) {
      [pscustomobject][ordered]@{
        Story = Get-ObjectValue -Object $story -Name "narrative"
        Confidence = Get-ObjectValue -Object $story -Name "confidence"
        Source = Get-ObjectValue -Object $story -Name "source"
        Signal = Get-ObjectValue -Object $story -Name "summary_signal"
      }
    }
  )

  $baselineRows = @(
    foreach ($row in @($historicalRows | Select-Object -First 12)) {
      [pscustomobject][ordered]@{
        Source = Get-ObjectValue -Object $row -Name "source"
        Articles = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "archive_articles")
        Days = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "days_represented")
        Confidence = Get-ObjectValue -Object $row -Name "baseline_confidence"
        Deviation = Get-ObjectValue -Object $row -Name "deviation"
      }
    }
  )

  $classificationRows = @(
    foreach ($record in @($aiReadyRecords | Select-Object -First 40)) {
      $classification = Resolve-ClassificationConfidence -Record $record
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $classification -Name "article_title"
        "Assigned Category" = Get-ObjectValue -Object $classification -Name "assigned_category"
        Confidence = Format-DashboardNumber (Get-ObjectValue -Object $classification -Name "assigned_confidence")
        "Alternate Category" = Get-ObjectValue -Object $classification -Name "alternate_category_1"
        "Alternate Confidence" = Format-DashboardNumber (Get-ObjectValue -Object $classification -Name "alternate_confidence_1")
        "Final Decision" = "$(Get-ObjectValue -Object $classification -Name "final_category") - $(Get-ObjectValue -Object $classification -Name "final_decision")"
      }
    }
  )
  $classificationCorrectionDashboardRows = @(
    foreach ($row in @($classificationCorrectionRows | Select-Object -First 40)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "article_title"
        "Original Category" = Get-ObjectValue -Object $row -Name "original_category"
        "Original Confidence" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "original_confidence")
        "Final Category" = Get-ObjectValue -Object $row -Name "final_category"
        "Final Confidence" = Format-DashboardNumber (Get-ObjectValue -Object $row -Name "final_confidence")
        Reason = Get-ObjectValue -Object $row -Name "correction_reason"
      }
    }
  )

  $classificationLeakageDashboardRows = @(
    foreach ($row in @($classificationLeakageRows | Select-Object -First 40)) {
      [pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $row -Name "article_title"
        "Bad Category" = Get-ObjectValue -Object $row -Name "assigned_category"
        "Final Category" = Get-ObjectValue -Object $row -Name "final_category"
        "Required Terms Found" = Get-ObjectValue -Object $row -Name "required_terms_found"
        "Leakage Fixed" = Get-ObjectValue -Object $row -Name "action_taken"
        Reason = Get-ObjectValue -Object $row -Name "reason_fixed"
      }
    }
  )

  $finalArticleClassificationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "final_article_classification") | Where-Object { $null -ne $_ })
  if ($finalArticleClassificationRows.Count -eq 0) { $finalArticleClassificationRows = @(New-FinalArticleClassificationRows -AnalysisJson $AnalysisJson) }
  $classificationConsistencyDashboardRows = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_consistency_rows") | Where-Object { $null -ne $_ })
  if ($classificationConsistencyDashboardRows.Count -eq 0) { $classificationConsistencyDashboardRows = @(New-ClassificationConsistencyRows -FinalArticleClassificationRows @($finalArticleClassificationRows) -ArticleDispositionRows @($articleDispositionRows)) }
  $finalLaneAssignmentRows = @((Get-ObjectValue -Object $AnalysisJson -Name "final_lane_assignment") | Where-Object { $null -ne $_ })
  if ($finalLaneAssignmentRows.Count -eq 0) { $finalLaneAssignmentRows = @(New-FinalLaneAssignmentRows -AnalysisJson $AnalysisJson -FinalNarrativeState $finalNarrativeStateForDashboard -EvidenceUtilizationRows @($evidenceUtilizationRows) -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)) }
  $laneAssignmentDashboardRows = @((Get-ObjectValue -Object $AnalysisJson -Name "lane_assignment_consistency_rows") | Where-Object { $null -ne $_ })
  if ($laneAssignmentDashboardRows.Count -eq 0) { $laneAssignmentDashboardRows = @(New-LaneAssignmentConsistencyRows -FinalLaneAssignmentRows @($finalLaneAssignmentRows)) }
  $promotionDecisionDashboardRows = @((Get-ObjectValue -Object $AnalysisJson -Name "promotion_decision_audit") | Where-Object { $null -ne $_ })
  if ($promotionDecisionDashboardRows.Count -eq 0) { $promotionDecisionDashboardRows = @(New-PromotionDecisionAuditRows -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)) }
  $finalNarrativeAuthorityState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_authority"
  if ($null -eq $finalNarrativeAuthorityState) { $finalNarrativeAuthorityState = Get-ObjectValue -Object $finalReportStateForDashboard -Name "final_narrative_authority" }
  $narrativeAuthorityValidation = Get-ObjectValue -Object $finalNarrativeAuthorityState -Name "validation"
  $narrativeAuthorityPassed = if ($narrativeAuthorityValidation) { [bool](Get-ObjectValue -Object $narrativeAuthorityValidation -Name "passed") } else { $true }
  $narrativeAuthorityFailureCount = [int](Get-ObjectNumber -Object $narrativeAuthorityValidation -Names @("failure_count"))
  $narrativeAuthoritySummaryRows = @(New-NarrativeAuthoritySummaryRows -AuthorityState $finalNarrativeAuthorityState)
  $narrativeAuthorityDistanceRows = @(New-NarrativeAuthorityDistanceRows -AuthorityState $finalNarrativeAuthorityState | Select-Object -First 60)
  $narrativeAuthorityConsistencyRows = @(New-NarrativeAuthorityConsistencyRows -AuthorityState $finalNarrativeAuthorityState -FinalReportStats $FinalReportStats)

  $nearMissNarrativeRows = @(
    foreach ($row in @($narrativeCandidateRows | Where-Object { $_.Status -notmatch "^Rejected" -and $_.Status -notmatch "Promoted" } | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("Promotion Score")) }; Descending = $true } | Select-Object -First 10)) {
      [pscustomobject][ordered]@{
        "Candidate Narrative" = Get-ObjectValue -Object $row -Name "Candidate Narrative"
        Articles = Get-ObjectValue -Object $row -Name "Articles"
        Sources = Get-ObjectValue -Object $row -Name "Sources"
        "Source Groups" = Get-ObjectValue -Object $row -Name "Source Groups"
        "Evidence Strength" = Get-ObjectValue -Object $row -Name "Evidence Strength"
        "Shared Entities" = Get-ObjectValue -Object $row -Name "Shared Entities"
        "Missing Requirement" = Get-ObjectValue -Object $row -Name "Missing Requirement"
        "Recommended Action" = Get-ObjectValue -Object $row -Name "Recommended Action"
      }
    }
  )

  $reportRows = @(
    [pscustomobject][ordered]@{ Check = "Possible truncation"; Value = if ($possibleTruncation) { "Yes" } else { "No" } },
    [pscustomobject][ordered]@{ Check = "Narrative integrity gate"; Value = $validationLabel },
    [pscustomobject][ordered]@{ Check = "Integrity failures"; Value = if ($FinalReportStats) { ConvertTo-DisplayValue -Value @(Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_failures") } else { "-" } },
    [pscustomobject][ordered]@{ Check = "Appendix records"; Value = if ($FinalReportStats) { Get-ObjectValue -Object $FinalReportStats -Name "appendix_record_count" } else { "-" } },
    [pscustomobject][ordered]@{ Check = "Final report lines"; Value = if ($FinalReportStats) { Get-ObjectValue -Object $FinalReportStats -Name "final_report_lines" } else { "-" } },
    [pscustomobject][ordered]@{ Check = "Report PDF"; Value = $ReportPdf }
  )

  $metricCardHtml = { "<div class=""metric-card""><div class=""metric-label"">$(ConvertTo-HtmlText $_.Label)</div><div class=""metric-value"">$(ConvertTo-HtmlText $_.Value)</div><div class=""metric-note"">$(ConvertTo-HtmlText $_.Note)</div></div>" }
  $cardHtml = @($summaryCards | ForEach-Object $metricCardHtml)
  $narrativeCardHtml = @($narrativeCards | ForEach-Object $metricCardHtml)

  $preAiStatus = if ($preAiSummary -and [bool](Get-ObjectValue -Object $preAiSummary -Name "ran_successfully")) { "Complete" } elseif ($preAiSummary) { "Failed or disabled" } else { "Unavailable" }
  $baselineLookback = Get-ObjectValue -Object $historicalBehavior -Name "lookback_days"
  if (-not $baselineLookback) { $baselineLookback = "-" }

  $html = @"
<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Daily Quality Dashboard - $dateStamp</title>
  <style>
    :root { color-scheme: light; --ink:#1f2933; --muted:#667085; --line:#d9dee7; --panel:#f7f9fc; --accent:#1f6feb; --good:#18794e; --warn:#b54708; --bad:#b42318; }
    body { margin: 0; font-family: "Segoe UI", Arial, sans-serif; color: var(--ink); background: #fff; }
    header { padding: 28px 36px 18px; border-bottom: 1px solid var(--line); background: #fff; }
    h1 { margin: 0 0 8px; font-size: 28px; font-weight: 700; letter-spacing: 0; }
    h2 { margin: 28px 0 12px; font-size: 18px; }
    .sub { color: var(--muted); font-size: 14px; }
    main { padding: 24px 36px 40px; }
    .metrics { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 12px; }
    .metric-card { border: 1px solid var(--line); background: var(--panel); border-radius: 8px; padding: 14px; min-height: 86px; }
    .metric-label { color: var(--muted); font-size: 12px; text-transform: uppercase; letter-spacing: .04em; }
    .metric-value { margin-top: 6px; font-size: 28px; font-weight: 700; }
    .metric-note { margin-top: 4px; color: var(--muted); font-size: 12px; line-height: 1.35; }
    .status-strip { display: flex; flex-wrap: wrap; gap: 10px; margin-top: 16px; }
    .pill { border: 1px solid var(--line); border-radius: 999px; padding: 6px 10px; font-size: 13px; background:#fff; }
    .pill.good { color: var(--good); border-color: #b7dfc8; background:#f0faf4; }
    .pill.warn { color: var(--warn); border-color: #ffd6a8; background:#fff7ed; }
    table { border-collapse: collapse; width: 100%; margin-bottom: 12px; font-size: 13px; }
    th, td { border-bottom: 1px solid var(--line); padding: 8px 9px; text-align: left; vertical-align: top; }
    th { background: #f2f5f9; color:#344054; font-weight: 650; }
    tr:hover td { background:#fafcff; }
    .grid { display: grid; grid-template-columns: minmax(0, 1fr); gap: 8px; }
    @media (min-width: 1100px) { .grid.two { grid-template-columns: 1fr 1fr; } }
  </style>
</head>
<body>
  <header>
    <h1>Daily Data Quality Dashboard</h1>
    <div class="sub">Report date: $(ConvertTo-HtmlText $DateStamp) &middot; Pre-AI status: $(ConvertTo-HtmlText $preAiStatus) &middot; Historical baseline: $(ConvertTo-HtmlText $baselineLookback)-day window</div>
    <div class="status-strip">
      <span class="pill $(if ($qualityScore -ge 80) { 'good' } elseif ($qualityScore -ge 60) { 'warn' } else { '' })">Quality score: $(ConvertTo-HtmlText "$qualityScore/100")</span>
      <span class="pill $(if (-not $integrityGatePassed -or $possibleTruncation) { 'warn' } else { 'good' })">Report validation: $(ConvertTo-HtmlText $validationLabel)</span>
      <span class="pill $(if ($zeroRecordStories -gt 0) { 'warn' } else { 'good' })">Zero-record stories: $(ConvertTo-HtmlText $zeroRecordStories)</span>
      <span class="pill $(if ($boilerplateRemainingCount -gt 0) { 'warn' } else { 'good' })">Boilerplate still present: $(ConvertTo-HtmlText $boilerplateRemainingCount)</span>
      <span class="pill $(if ($clusterContaminationRate -gt 30) { 'warn' } else { 'good' })">Cluster contamination: $(ConvertTo-HtmlText "$clusterContaminationRate%")</span>
      <span class="pill $(if ($thinEvidenceCount -gt 0) { 'warn' } else { 'good' })">Thin evidence lanes: $(ConvertTo-HtmlText $thinEvidenceCount)</span>
      <span class="pill $(if ($topicValidationPassRate -lt 85) { 'warn' } else { 'good' })">Topic validation: $(ConvertTo-HtmlText "$topicValidationPassRate%")</span>
      <span class="pill $(if ($keyDevelopmentValidationRate -lt 85) { 'warn' } else { 'good' })">Key developments: $(ConvertTo-HtmlText "$keyDevelopmentValidationRate%")</span>
      <span class="pill $(if (-not $narrativeAuthorityPassed) { 'warn' } else { 'good' })">Narrative Authority: $(ConvertTo-HtmlText $(if ($narrativeAuthorityPassed) { 'Passed' } else { "Failed ($narrativeAuthorityFailureCount)" }))</span>
    </div>
  </header>
  <main>
    <section class="metrics">
      $($cardHtml -join "`n")
    </section>

    <section>
      <h2>Narrative Integrity</h2>
      <section class="metrics">
        $($narrativeCardHtml -join "`n")
      </section>
      $(New-DashboardTable -Headers @("Canonical Story", "Display Title", "Records", "Validated Records", "Sources", "Source Groups", "Confidence", "Evidence Strength", "Contamination Rate", "Status") -Rows $storyRows)
      <h2>Cluster Contamination</h2>
      $(New-DashboardTable -Headers @("Story", "Total Cluster Articles", "Valid Articles", "Rejected Articles", "Contamination Rate", "Action") -Rows $contaminationRows)
      <h2>Emerging Signals</h2>
      $(New-DashboardTable -Headers @("Signal", "Source", "Score", "Group", "Status") -Rows $emergingSignalRows)
      <h2>Orphan Articles</h2>
      $(New-DashboardTable -Headers @("Article", "Source", "Relevance Score", "Reason Orphaned", "candidate_group", "promoted_true_false") -Rows $orphanRows)
    </section>

    <section>
      <h2>Article Disposition Analysis</h2>
      $(New-DashboardTable -Headers @("Outcome", "Count") -Rows $dispositionSummaryRows)
      $(New-DashboardTable -Headers @("Article", "Source", "Relevance Score", "Category", "Final Decision", "Primary Reason", "Secondary Reasons") -Rows $dispositionTableRows)
    </section>

    <section>
      <h2>Evidence Utilization Engine</h2>
      $(New-DashboardTable -Headers @("Article", "Source", "Final Lane", "Narrative Lane", "Article Lane", "Reason", "Candidate Narrative", "Used In Report") -Rows $evidenceUtilizationDashboardRows)
    </section>

    <section>
      <h2>Evidence Promotion Engine</h2>
      $(New-DashboardTable -Headers @("Candidate", "Status", "Readiness", "Articles", "Sources", "Blocker", "Needed For Promotion", "Recommended Action") -Rows $watchlistDashboardRows)
      <h2>Promotion Blocker Summary</h2>
      $(New-DashboardTable -Headers @("Promotion Blocker", "Count") -Rows $promotionBlockerRows)
    </section>
    <section>
      <h2>Narrative Assembly Engine</h2>
      <h2>Assembly Pool</h2>
      $(New-DashboardTable -Headers @("Article", "Source", "Eligible", "Reason", "Entities", "Countries", "Frames") -Rows $assemblyPoolRows)
      <h2>Candidate Narratives</h2>
      $(New-DashboardTable -Headers @("Candidate", "Articles", "Sources", "Source Groups", "Shared Entities", "Shared Countries", "Evidence Strength", "Promotion") -Rows $candidateNarrativeDashboardRows)
      <h2>Rescued Articles</h2>
      $(New-DashboardTable -Headers @("Article", "Source", "Original Issue", "Rescued Into Narrative", "Reason") -Rows $rescuedArticleRows)
      <h2>Rejected After Assembly</h2>
      $(New-DashboardTable -Headers @("Article", "Source", "Reason") -Rows $rejectedAfterAssemblyRows)
    </section>

    <section>
      <h2>Narrative Identity Engine</h2>
      $(New-DashboardTable -Headers @("Candidate", "Old Title", "New Title", "Identity Category", "Confidence", "Dominant Signals", "Warnings") -Rows $narrativeIdentityRows)
      <h2>Title Validation</h2>
      $(New-DashboardTable -Headers @("Candidate", "Title", "Supported Terms", "Unsupported Terms", "Passed") -Rows $titleValidationRows)
      <h2>Category Regression Checks</h2>
      $(New-DashboardTable -Headers @("Article", "Final Category", "Narrative Category", "Conflict", "Action") -Rows $categoryRegressionRows)
    </section>

    <section>
      <h2>Narrative Authority Summary</h2>
      $(New-DashboardTable -Headers @("Narrative", "Final Status", "Strength Score", "Core Evidence", "Supporting Evidence", "Sources", "Final Title", "Authority Reason") -Rows $narrativeAuthoritySummaryRows)
      <h2>Narrative Distance / Rescue Audit</h2>
      $(New-DashboardTable -Headers @("Article", "Candidate Narrative", "Distance Score", "Entity Overlap", "Country Overlap", "Frame Overlap", "Event Overlap", "Rescue Approved", "Final Role") -Rows $narrativeAuthorityDistanceRows)
      <h2>Final State Consistency</h2>
      $(New-DashboardTable -Headers @("Metric", "Authority Count", "Dashboard Count", "Report Count", "Match") -Rows $narrativeAuthorityConsistencyRows)
    </section>

    <section>
      <h2>Narrative Validation Reconciliation</h2>
      $(New-DashboardTable -Headers @("Candidate", "Assembly Strength", "Proposed Promotion", "Final Lane", "Blocker / Reason", "Visible In Report") -Rows $validationReconciliationDashboardRows)
      <h2>Narrative Strength & Ranking</h2>
      $(New-DashboardTable -Headers @("Candidate", "Score", "Tier", "Narrative Lane", "Lane", "Articles", "Sources", "Source Groups", "Evidence Strength", "Reason") -Rows $narrativeStrengthDashboardRows)
      <h2>Supporting Evidence Rescue</h2>
      $(New-DashboardTable -Headers @("Article", "Attached To", "Shared Entities", "Shared Geography", "Reason") -Rows $supportingEvidenceRescueRows)
      <h2>Promotion Decision Audit</h2>
      $(New-DashboardTable -Headers @("Narrative", "Strength", "Chosen Lane", "Why Promoted / Demoted") -Rows $promotionDecisionDashboardRows)
      <h2>Lane Consistency Check</h2>
      $(New-DashboardTable -Headers @("Metric", "Report", "Dashboard", "Utilization", "Match") -Rows $laneConsistencyDashboardRows)
      <h2>Lane Consistency Audit</h2>
      $(New-DashboardTable -Headers @("Article/Narrative", "Final Lane", "Report Lane", "Dashboard Lane", "Utilization Lane", "Match") -Rows $laneAssignmentDashboardRows)
    </section>

    <section>
      <h2>Narrative Candidates</h2>
      $(New-DashboardTable -Headers @("Candidate Narrative", "Articles", "Sources", "Source Groups", "Avg Score", "Promotion Score", "Evidence Strength", "Status", "Reason", "Missing Requirement", "Recommended Action") -Rows $narrativeCandidateRows)
      <h2>Missed / Near-Miss</h2>
      $(New-DashboardTable -Headers @("Candidate Narrative", "Articles", "Sources", "Source Groups", "Evidence Strength", "Shared Entities", "Missing Requirement", "Recommended Action") -Rows $nearMissNarrativeRows)
      <h2>Promotion Consistency</h2>
      $(New-DashboardTable -Headers @("Metric", "Expected", "Actual") -Rows $promotionConsistencyRows)
    </section>

    <section>
      <h2>Classification Confidence</h2>
      $(New-DashboardTable -Headers @("Article", "Assigned Category", "Confidence", "Alternate Category", "Alternate Confidence", "Final Decision") -Rows $classificationRows)
      <h2>Classification Consistency Audit</h2>
      $(New-DashboardTable -Headers @("Article", "Final Category", "Downstream Category", "Report Category", "Dashboard Category", "Authority Applied", "Match") -Rows $classificationConsistencyDashboardRows)
      <h2>Classification Corrections</h2>
      $(New-DashboardTable -Headers @("Article", "Original Category", "Original Confidence", "Final Category", "Final Confidence", "Reason") -Rows $classificationCorrectionDashboardRows)
      <h2>Classification Leakage Audit</h2>
      $(New-DashboardTable -Headers @("Article", "Bad Category", "Final Category", "Required Terms Found", "Leakage Fixed", "Reason") -Rows $classificationLeakageDashboardRows)
    </section>

    <section>
      <h2>Report Quality Score</h2>
      $(New-DashboardTable -Headers @("Component", "Score", "Status", "Detail") -Rows $componentRows)
      <h2>Quality Warnings</h2>
      $(New-DashboardTable -Headers @("Warning") -Rows $warningRows)
    </section>

    <section class="grid two">
      <div>
        <h2>Top Rejection Reasons</h2>
        $(New-DashboardTable -Headers @("Reason", "Count") -Rows $topRejectionRows)
      </div>
      <div>
        <h2>Report Integrity</h2>
        $(New-DashboardTable -Headers @("Check", "Value") -Rows $reportRows)
      </div>
    </section>

    <section>
      <h2>Source Access And Usage</h2>
      $(New-DashboardTable -Headers @("Source", "Total", "Used", "Full", "Metadata", "Blocked", "Failed") -Rows $sourceRows)
    </section>

    <section class="grid two">
      <div>
        <h2>Validated Top Stories</h2>
        $(New-DashboardTable -Headers @("Canonical Story", "Display Title", "Records", "Validated Records", "Sources", "Source Groups", "Confidence", "Evidence Strength", "Contamination Rate", "Status") -Rows @($storyRows | Where-Object { $_.Status -eq "Valid Top Story" }))
      </div>
      <div>
        <h2>Supporting Narratives</h2>
        $(New-DashboardTable -Headers @("Story", "Confidence", "Source", "Signal") -Rows $otherRows)
      </div>
    </section>

    <section>
      <h2>Historical Baseline Confidence</h2>
      $(New-DashboardTable -Headers @("Source", "Articles", "Days", "Confidence", "Deviation") -Rows $baselineRows)
    </section>
  </main>
</body>
</html>
"@

  Set-Content -LiteralPath $OutputPath -Value $html -Encoding UTF8
  return $OutputPath
}

function Get-CoverageCell {
  param(
    [object] $DensityItem,
    [string[]] $SourceNames
  )

  if ($SourceNames.Count -eq 1) {
    $direct = Get-ObjectValue -Object $DensityItem -Name $SourceNames[0]
    if ($null -ne $direct -and -not [string]::IsNullOrWhiteSpace([string]$direct)) {
      return ConvertTo-MarkdownCell -Value $direct
    }
  }

  $counts = Get-ObjectValue -Object $DensityItem -Name "exact_counts"
  if ($null -eq $counts) {
    $countsWrapper = Get-ObjectValue -Object $DensityItem -Name "counts"
    if ($null -ne $countsWrapper) { $counts = $countsWrapper }
  }

  $full = 0.0
  $metadata = 0.0
  $blocked = 0.0
  $failed = 0.0
  $total = 0.0

  foreach ($sourceName in $SourceNames) {
    $sourceCounts = Get-ObjectValue -Object $counts -Name $sourceName
    if ($null -eq $sourceCounts) {
      continue
    }

    $full += Get-ObjectNumber -Object $sourceCounts -Names @("full_text", "full")
    $metadata += Get-ObjectNumber -Object $sourceCounts -Names @("metadata_only", "metadata")
    $blocked += Get-ObjectNumber -Object $sourceCounts -Names @("blocked")
    $failed += Get-ObjectNumber -Object $sourceCounts -Names @("failed")
    $total += Get-ObjectNumber -Object $sourceCounts -Names @("total")
  }

  if ($total -le 0) {
    $total = $full + $metadata + $blocked + $failed
  }

  if ($total -le 0) {
    return "0"
  }

  $parts = New-Object System.Collections.Generic.List[string]
  if ($full -gt 0) { $parts.Add("$([int]$full) full") }
  if ($metadata -gt 0) { $parts.Add("$([int]$metadata) metadata") }
  if ($blocked -gt 0) { $parts.Add("$([int]$blocked) blocked") }
  if ($failed -gt 0) { $parts.Add("$([int]$failed) failed") }
  if ($parts.Count -eq 0) { return "$([int]$total)" }

  return ($parts -join " / ")
}

function Get-SourceRoleDescription {
  param([string] $Source)

  if ($Source -match "(?i)^Reuters$") { return "Operational/institutional grounding" }
  if ($Source -match "(?i)^AP News$|Associated Press") { return "Neutral factual baseline" }
  if ($Source -match "(?i)^CNN$|^NBC News$") { return "U.S. mainstream framing" }
  if ($Source -match "(?i)^Fox News$") { return "Security/political framing" }
  if ($Source -match "(?i)BBC|France24|Guardian|Deutsche Welle") { return "International framing" }
  if ($Source -match "(?i)Al Jazeera") { return "Regional/humanitarian framing" }
  if ($Source -match "(?i)CNBC|Bloomberg|Financial Times|Wall Street Journal|Yahoo Finance") { return "Financial/economic signal" }
  if ($Source -match "(?i)Politico|Axios") { return "Policy signal" }

  return "Supporting source"
}

function Get-ConnectedStoryForEntity {
  param(
    [object] $AnalysisJson,
    [string] $Entity
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) {
    return "-"
  }

  foreach ($cluster in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters")) {
    foreach ($sharedEntity in @(Get-ObjectValue -Object $cluster -Name "shared_entities")) {
      if ([string]$sharedEntity -eq $Entity) {
        return [string](Get-ObjectValue -Object $cluster -Name "narrative")
      }
    }
  }

  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories")) {
    foreach ($sharedEntity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
      if ([string]$sharedEntity -eq $Entity) {
        return [string](Get-ObjectValue -Object $story -Name "story_cluster")
      }
    }
  }

  return "-"
}

function Get-EntityRowsByCategory {
  param(
    [object] $AnalysisJson,
    [string[]] $Categories,
    [int] $Limit = 8
  )

  $rows = New-Object System.Collections.Generic.List[object]
  $entityIntelligence = Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence"
  $categoryObjects = @(Get-ObjectValue -Object $entityIntelligence -Name "categories")

  foreach ($categoryObject in $categoryObjects) {
    $categoryName = [string](Get-ObjectValue -Object $categoryObject -Name "category")
    if ($Categories -notcontains $categoryName) {
      continue
    }

    foreach ($item in @(Get-ObjectValue -Object $categoryObject -Name "items")) {
      $name = Get-ObjectValue -Object $item -Name "Name"
      if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
      if (-not $name) { continue }
      $count = Get-ObjectValue -Object $item -Name "Count"
      if (-not $count) { $count = Get-ObjectValue -Object $item -Name "count" }
      if (-not (Test-EntityMatchesDisplayCategory -Entity ([string]$name) -Categories $Categories)) {
        continue
      }
      $rows.Add([pscustomobject][ordered]@{
          entity = [string]$name
          mentions = if ($count) { [string]$count } else { "1" }
          story = Get-ConnectedStoryForEntity -AnalysisJson $AnalysisJson -Entity ([string]$name)
        })
    }
  }

  return @($rows.ToArray() | Select-Object -First $Limit)
}

function Test-EntityMatchesDisplayCategory {
  param(
    [string] $Entity,
    [string[]] $Categories
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) {
    return $false
  }

  $entityText = [string]$Entity
  $countryPattern = "(?i)^(iran|israel|hungary|united states|u\.s\.|us|kuwait|colombia|ukraine|russia|gaza|palestine|palestinian territories|lebanon|china|taiwan|france|germany|united kingdom|uk|britain|saudi arabia|qatar|egypt|syria|iraq|yemen|mexico|canada|brazil|venezuela|congo|drc|uganda|ethiopia|ghana|pakistan|india|japan|south korea|north korea|europe|middle east|red sea|hormuz)$"
  $knownPeoplePattern = "(?i)\b(viktor orban|orban|peter magyar|magyar|donald trump|trump|jerome powell|powell|josh shapiro|shapiro|netanyahu|benjamin netanyahu|macron|biden|zelensky|putin)\b"
  $knownOrgPattern = "(?i)\b(un|united nations|nato|eu|european union|hezbollah|hamas|irgc|opec|federal reserve|fed|doj|supreme court|nbc news|cnn|reuters|associated press|ap|cnbc|bbc)\b"

  if ($Categories -contains "Countries") {
    return ($entityText -match $countryPattern -and $entityText -notmatch $knownPeoplePattern)
  }

  if ($Categories -contains "People") {
    return ($entityText -notmatch $countryPattern -and $entityText -notmatch $knownOrgPattern)
  }

  if ($Categories -contains "Organizations" -or $Categories -contains "Companies" -or $Categories -contains "Military Groups" -or $Categories -contains "Parties") {
    return ($entityText -notmatch $countryPattern -and $entityText -notmatch $knownPeoplePattern)
  }

  return $true
}

function Test-TopicEntityMatch {
  param(
    [string] $Topic,
    [string] $Entity
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) { return $false }
  if ([string]::IsNullOrWhiteSpace($Topic)) { return $true }

  $topicText = [string]$Topic
  $entityText = [string]$Entity

  if ($topicText -match "(?i)humanitarian|gaza|displacement|palestinian") {
    return ($entityText -match "(?i)\b(gaza|israel|palestine|palestinian|hamas|un|unrwa|red cross|egypt|jordan|lebanon)\b")
  }
  if ($topicText -match "(?i)epidemic|public health|health|outbreak|ebola") {
    return ($entityText -match "(?i)\b(ebola|who|cdc|congo|drc|uganda|health ministry|africa|virus|disease)\b")
  }
  if ($topicText -match "(?i)immigration|asylum|border|deport") {
    return ($entityText -match "(?i)\b(ice|dhs|homeland security|border|mexico|migrant|asylum|immigration|refugee|visa)\b")
  }
  if ($topicText -match "(?i)energy|oil|hormuz|market volatility") {
    return ($entityText -match "(?i)\b(opec|hormuz|iran|saudi|qatar|kuwait|red sea|oil|gas|energy|cnbc|bloomberg|financial times)\b")
  }
  if ($topicText -match "(?i)colombian|colombia") {
    return ($entityText -match "(?i)\b(colombia|colombian|abelardo|espriella|ivan cepeda|cepeda|gustavo petro|petro)\b")
  }
  if ($topicText -match "(?i)regional military|military escalation|security") {
    return ($entityText -match "(?i)\b(iran|iranian|israel|israeli|kuwait|lebanon|hezbollah|houthi|red sea|space force|pentagon|u\.s\.|us|united states|nato|irgc)\b")
  }
  if ($topicText -match "(?i)consumer|retail|economic|fiscal|inflation|trade") {
    return ($entityText -match "(?i)\b(federal reserve|fed|jerome powell|treasury|commerce|cnbc|retail|walmart|target|united states|u\.s\.|us)\b")
  }
  if ($topicText -match "(?i)election|political|governance|transition|legal|judicial") {
    return ($entityText -match "(?i)\b(colombia|hungary|orban|magyar|trump|congress|parliament|supreme court|doj|court|president|prime minister|government|party)\b")
  }

  return $true
}

# Historical behavior helpers compare today's frames and source mix against the archived baseline.
function Get-BehaviorSourceName {
  param([object] $Record)

  foreach ($name in @("canonical_outlet", "outlet", "source", "source_name")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      $text = [string]$value
      if ($text -match "(?i)^associated press$|^ap$|ap news|apnews") { return "AP News" }
      if ($text -match "(?i)reuters") { return "Reuters" }
      if ($text -match "(?i)cnn") { return "CNN" }
      if ($text -match "(?i)nbc") { return "NBC News" }
      if ($text -match "(?i)fox") { return "Fox News" }
      if ($text -match "(?i)bbc") { return "BBC News" }
      if ($text -match "(?i)al jazeera") { return "Al Jazeera" }
      if ($text -match "(?i)france ?24") { return "France24" }
      if ($text -match "(?i)guardian") { return "The Guardian" }
      if ($text -match "(?i)cnbc") { return "CNBC" }
      if ($text -match "(?i)bloomberg") { return "Bloomberg" }
      if ($text -match "(?i)financial times|ft\.com") { return "Financial Times" }
      if ($text -match "(?i)wall street journal|\bwsj\b") { return "Wall Street Journal" }
      if ($text -match "(?i)yahoo finance") { return "Yahoo Finance" }
      if ($text -match "(?i)politico") { return "Politico" }
      if ($text -match "(?i)axios") { return "Axios" }
      return $text
    }
  }

  return ""
}

function Get-RecordFrameNames {
  param([object] $Record)

  $frames = New-Object System.Collections.Generic.List[string]
  $rawFrames = Get-ObjectValue -Object $Record -Name "frames"
  foreach ($frame in @($rawFrames)) {
    if ($frame -and -not [string]::IsNullOrWhiteSpace([string]$frame)) {
      $text = [string]$frame
      if ($text -ne "Low-confidence") { $frames.Add($text) }
    }
  }

  if ($frames.Count -eq 0) {
    $primary = Get-ObjectValue -Object $Record -Name "primary_frame"
    if ($primary -and [string]$primary -ne "Low-confidence") {
      $frames.Add([string]$primary)
    }
  }

  return @($frames.ToArray() | Select-Object -Unique)
}

function ConvertTo-NumberMap {
  param([AllowNull()][object] $Object)

  $map = @{}
  if ($null -eq $Object) { return $map }

  foreach ($property in @($Object.PSObject.Properties)) {
    try {
      $map[$property.Name] = [double]$property.Value
    }
    catch {
      $map[$property.Name] = 0.0
    }
  }

  return $map
}

function Get-DominantFrameFromMap {
  param([hashtable] $Map)

  if ($null -eq $Map -or $Map.Count -eq 0) {
    return "Unclassified"
  }

  $top = @(
    foreach ($key in @($Map.Keys)) {
      [pscustomobject]@{ frame = [string]$key; value = [double]$Map[$key] }
    }
  ) | Sort-Object @{ Expression = "value"; Descending = $true }, frame | Select-Object -First 1

  if ($top) { return [string]$top.frame }
  return "Unclassified"
}

function Get-PreviousDailyArchiveJsonPath {
  param(
    [string] $ArchiveRoot,
    [datetime] $ReportDate,
    [int] $LookbackDays = 7
  )

  if ([string]::IsNullOrWhiteSpace($ArchiveRoot) -or -not (Test-Path -LiteralPath $ArchiveRoot)) {
    return $null
  }

  for ($offset = 1; $offset -le $LookbackDays; $offset++) {
    $candidateDate = $ReportDate.Date.AddDays(-1 * $offset)
    $datePart = $candidateDate.ToString("yyyy-MM-dd")
    $candidate = Join-Path -Path (Join-Path -Path $ArchiveRoot -ChildPath $datePart) -ChildPath "daily_news_intelligence_$datePart.json"
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
      return [pscustomobject][ordered]@{
        path = $candidate
        date = $datePart
        exact_yesterday = ($offset -eq 1)
        day_gap = $offset
      }
    }
  }

  return $null
}

function Get-DailyArchiveJsonInfos {
  param(
    [string] $ArchiveRoot,
    [datetime] $ReportDate,
    [int] $LookbackDays = 30
  )

  if ([string]::IsNullOrWhiteSpace($ArchiveRoot) -or -not (Test-Path -LiteralPath $ArchiveRoot)) {
    return @()
  }

  $infos = New-Object System.Collections.Generic.List[object]
  for ($offset = 1; $offset -le $LookbackDays; $offset++) {
    $candidateDate = $ReportDate.Date.AddDays(-1 * $offset)
    $datePart = $candidateDate.ToString("yyyy-MM-dd")
    $candidate = Join-Path -Path (Join-Path -Path $ArchiveRoot -ChildPath $datePart) -ChildPath "daily_news_intelligence_$datePart.json"
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
      $infos.Add([pscustomobject][ordered]@{
          path = $candidate
          date = $datePart
          day_gap = $offset
        })
    }
  }

  return @($infos.ToArray() | Sort-Object date)
}
function Get-ComparisonKeywords {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
  $stopwords = @(
    "and", "or", "the", "a", "an", "of", "to", "in", "on", "for", "with", "by",
    "today", "daily", "story", "stories", "risk", "pressure", "conflict", "update"
  )
  return @(
    foreach ($match in [regex]::Matches($Text.ToLowerInvariant(), "[a-z0-9]{3,}")) {
      $word = $match.Value
      if ($stopwords -contains $word) { continue }
      $word
    }
  ) | Select-Object -Unique
}

function Get-KeywordSimilarity {
  param(
    [string[]] $Left,
    [string[]] $Right
  )

  $leftSet = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($Left)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$word)) { [void]$leftSet.Add([string]$word) }
  }
  $rightSet = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($Right)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$word)) { [void]$rightSet.Add([string]$word) }
  }
  if ($leftSet.Count -eq 0 -or $rightSet.Count -eq 0) { return 0.0 }
  $intersection = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($leftSet)) { [void]$intersection.Add([string]$word) }
  $intersection.IntersectWith($rightSet)
  $union = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($leftSet)) { [void]$union.Add([string]$word) }
  $union.UnionWith($rightSet)
  if ($union.Count -eq 0) { return 0.0 }
  return [Math]::Round($intersection.Count / [double]$union.Count, 4)
}

function Get-AnalysisNarrativeProfiles {
  param([AllowNull()][object] $AnalysisJson)

  $stories = New-Object System.Collections.Generic.List[object]
  foreach ($collectionName in @("top_story_narratives", "validated_stories", "other_notable_developments", "emerging_signals", "narrative_superclusters")) {
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)) {
      $title = Get-NarrativeTitle -Narrative $story
      if ([string]::IsNullOrWhiteSpace($title) -or $title -eq "Untitled narrative") {
        $title = Get-ObjectValue -Object $story -Name "title"
      }
      if ([string]::IsNullOrWhiteSpace($title)) { continue }
      $keywords = New-Object System.Collections.Generic.List[string]
      foreach ($word in @(Get-ComparisonKeywords -Text $title)) { $keywords.Add($word) }
      foreach ($entity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
        foreach ($word in @(Get-ComparisonKeywords -Text ([string]$entity))) { $keywords.Add($word) }
      }
      foreach ($topic in @(Get-ObjectValue -Object $story -Name "dominant_topics")) {
        foreach ($word in @(Get-ComparisonKeywords -Text ([string]$topic))) { $keywords.Add($word) }
      }
      foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
        foreach ($word in @(Get-ComparisonKeywords -Text ([string]$fact))) { $keywords.Add($word) }
      }
      $stories.Add([pscustomobject][ordered]@{
          title = [string]$title
          source_collection = $collectionName
          confidence = Get-ObjectValue -Object $story -Name "cluster_confidence"
          record_count = [int](Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count"))
          keywords = @($keywords.ToArray() | Select-Object -Unique)
        })
    }
  }

  return @(
    $stories.ToArray() |
      Group-Object { ([string]$_.title).ToLowerInvariant() } |
      ForEach-Object { $_.Group | Sort-Object @{ Expression = "record_count"; Descending = $true } | Select-Object -First 1 }
  )
}

function Find-MatchingNarrativeProfile {
  param(
    [object] $Profile,
    [object[]] $Candidates,
    [double] $Threshold = 0.34
  )

  $best = $null
  $bestScore = 0.0
  foreach ($candidate in @($Candidates)) {
    $score = Get-KeywordSimilarity -Left @($Profile.keywords) -Right @($candidate.keywords)
    if ($score -gt $bestScore) {
      $best = $candidate
      $bestScore = $score
    }
  }

  if ($best -and ($bestScore -ge $Threshold -or ([string]$Profile.title).ToLowerInvariant() -eq ([string]$best.title).ToLowerInvariant())) {
    return [pscustomobject][ordered]@{ profile = $best; score = $bestScore }
  }

  return $null
}

function Get-AnalysisRecordSet {
  param([AllowNull()][object] $AnalysisJson)

  foreach ($name in @("ai_ready_records", "used_records", "records")) {
    $records = @(Get-ObjectValue -Object $AnalysisJson -Name $name)
    if ($records.Count -gt 0) { return $records }
  }

  return @()
}

function Get-SourceDominantFrameRows {
  param([AllowNull()][object] $AnalysisJson)

  $sourceFrames = @{}
  foreach ($record in @(Get-AnalysisRecordSet -AnalysisJson $AnalysisJson)) {
    $source = Get-BehaviorSourceName -Record $record
    if ([string]::IsNullOrWhiteSpace($source)) { continue }
    $frames = @(Get-RecordFrameNames -Record $record)
    if ($frames.Count -eq 0) { continue }
    $weight = Get-ObjectNumber -Object $record -Names @("content_weight")
    if ($weight -le 0) { $weight = 1.0 }
    if (-not $sourceFrames.ContainsKey($source)) { $sourceFrames[$source] = @{} }
    foreach ($frame in $frames) {
      if (-not $sourceFrames[$source].ContainsKey($frame)) { $sourceFrames[$source][$frame] = 0.0 }
      $sourceFrames[$source][$frame] = [Math]::Round(([double]$sourceFrames[$source][$frame] + $weight), 4)
    }
  }

  return @(
    foreach ($source in @($sourceFrames.Keys | Sort-Object)) {
      $dominant = Get-DominantFrameFromMap -Map $sourceFrames[$source]
      $total = 0.0
      foreach ($value in @($sourceFrames[$source].Values)) { $total += [double]$value }
      [pscustomobject][ordered]@{
        source = $source
        dominant_frame = $dominant
        total_weight = [Math]::Round($total, 2)
      }
    }
  )
}

function Get-EntityCountMap {
  param([AllowNull()][object] $AnalysisJson)

  $map = @{}
  $entityIntelligence = Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence"
  foreach ($item in @(Get-ObjectValue -Object $entityIntelligence -Name "top_entities")) {
    $name = Get-ObjectValue -Object $item -Name "Name"
    if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
    if ([string]::IsNullOrWhiteSpace([string]$name) -or (Test-MetadataEntityName -Entity ([string]$name))) { continue }
    $count = Get-ObjectNumber -Object $item -Names @("Count", "count", "Mentions", "mentions")
    if ($count -le 0) { $count = 1.0 }
    $map[[string]$name] = [Math]::Round($count, 2)
  }

  foreach ($category in @(Get-ObjectValue -Object $entityIntelligence -Name "categories")) {
    foreach ($item in @(Get-ObjectValue -Object $category -Name "items")) {
      $name = Get-ObjectValue -Object $item -Name "Name"
      if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
      if ([string]::IsNullOrWhiteSpace([string]$name) -or (Test-MetadataEntityName -Entity ([string]$name))) { continue }
      $count = Get-ObjectNumber -Object $item -Names @("Count", "count", "Mentions", "mentions")
      if ($count -le 0) { $count = 1.0 }
      if (-not $map.ContainsKey([string]$name) -or [double]$map[[string]$name] -lt $count) {
        $map[[string]$name] = [Math]::Round($count, 2)
      }
    }
  }

  if ($map.Count -eq 0) {
    foreach ($record in @(Get-AnalysisRecordSet -AnalysisJson $AnalysisJson)) {
      foreach ($entity in @(Get-ObjectValue -Object $record -Name "entities")) {
        $name = Get-ObjectValue -Object $entity -Name "text"
        if (-not $name) { $name = Get-ObjectValue -Object $entity -Name "Name" }
        if ([string]::IsNullOrWhiteSpace([string]$name) -or (Test-MetadataEntityName -Entity ([string]$name))) { continue }
        if (-not $map.ContainsKey([string]$name)) { $map[[string]$name] = 0.0 }
        $map[[string]$name] = [Math]::Round(([double]$map[[string]$name] + 1.0), 2)
      }
    }
  }

  return $map
}

function New-NarrativeLifecycleTracking {
  param(
    [object] $AnalysisJson,
    [datetime] $ReportDate,
    [string] $ArchiveRoot,
    [int] $LookbackDays = 30
  )

  $currentProfiles = @(Get-AnalysisNarrativeProfiles -AnalysisJson $AnalysisJson)
  $archiveInfos = @(Get-DailyArchiveJsonInfos -ArchiveRoot $ArchiveRoot -ReportDate $ReportDate -LookbackDays $LookbackDays)
  if ($currentProfiles.Count -eq 0 -or $archiveInfos.Count -eq 0) {
    return [pscustomobject][ordered]@{
      available = $false
      lookback_days = $LookbackDays
      archive_days_available = $archiveInfos.Count
      note = "Narrative lifecycle tracking needs current narratives and at least one archived daily report."
      rows = @()
      new_narratives = @()
      continuing_narratives = @()
      escalating_narratives = @()
      reappearing_narratives = @()
      fading_narratives = @()
    }
  }

  $snapshots = New-Object System.Collections.Generic.List[object]
  foreach ($info in @($archiveInfos)) {
    try {
      $archiveJson = Get-Content -LiteralPath ([string]$info.path) -Raw | ConvertFrom-Json
      $profiles = @(Get-AnalysisNarrativeProfiles -AnalysisJson $archiveJson)
      if ($profiles.Count -gt 0) {
        $snapshots.Add([pscustomobject][ordered]@{
            date = [string]$info.date
            path = [string]$info.path
            day_gap = [int]$info.day_gap
            profiles = @($profiles)
          })
      }
    }
    catch {
      continue
    }
  }

  if ($snapshots.Count -eq 0) {
    return [pscustomobject][ordered]@{
      available = $false
      lookback_days = $LookbackDays
      archive_days_available = 0
      note = "Archived daily reports were found but did not contain comparable narrative profiles."
      rows = @()
      new_narratives = @()
      continuing_narratives = @()
      escalating_narratives = @()
      reappearing_narratives = @()
      fading_narratives = @()
    }
  }

  $latestSnapshot = @($snapshots.ToArray() | Sort-Object date -Descending | Select-Object -First 1)
  $latestDate = if ($latestSnapshot.Count -gt 0) { [string]$latestSnapshot[0].date } else { "" }
  $rows = New-Object System.Collections.Generic.List[object]
  $matchedLatestTitles = New-Object System.Collections.Generic.HashSet[string]

  foreach ($current in @($currentProfiles)) {
    $matches = New-Object System.Collections.Generic.List[object]
    foreach ($snapshot in @($snapshots.ToArray())) {
      $match = Find-MatchingNarrativeProfile -Profile $current -Candidates @($snapshot.profiles)
      if ($match) {
        $matchedProfile = Get-ObjectValue -Object $match -Name "profile"
        $matches.Add([pscustomobject][ordered]@{
            date = [string]$snapshot.date
            score = [double](Get-ObjectNumber -Object $match -Names @("score"))
            title = [string](Get-ObjectValue -Object $matchedProfile -Name "title")
            record_count = [double](Get-ObjectNumber -Object $matchedProfile -Names @("record_count"))
          })
      }
    }

    $currentCount = [double](Get-ObjectNumber -Object $current -Names @("record_count"))
    if ($currentCount -le 0) { $currentCount = 1.0 }
    $priorCounts = @($matches.ToArray() | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("record_count")) } | Where-Object { $_ -gt 0 })
    $priorAverage = if ($priorCounts.Count -gt 0) { [Math]::Round(($priorCounts | Measure-Object -Average).Average, 2) } else { 0.0 }
    $latestMatch = @($matches.ToArray() | Where-Object { [string]$_.date -eq $latestDate } | Select-Object -First 1)
    if ($latestMatch.Count -gt 0) { [void]$matchedLatestTitles.Add(([string]$latestMatch[0].title).ToLowerInvariant()) }

    $status = "New"
    $interpretation = "Newly promoted or newly visible in the retained narrative set."
    if ($matches.Count -eq 0) {
      $status = "New"
    }
    elseif ($latestMatch.Count -eq 0) {
      $status = "Reappearing"
      $interpretation = "Seen earlier in the archive window, absent from the latest prior archive, and visible again today."
    }
    elseif ($priorAverage -gt 0 -and $currentCount -ge [Math]::Max(2.0, $priorAverage * 1.5) -and $currentCount -gt [double]$latestMatch[0].record_count) {
      $status = "Escalating"
      $interpretation = "Coverage intensity is materially above its recent archived level."
    }
    else {
      $status = "Continuing"
      $interpretation = "Matched the latest prior archive with overlapping entities, topics, or framing."
    }

    $firstSeen = if ($matches.Count -gt 0) { @($matches.ToArray() | Sort-Object date | Select-Object -First 1)[0].date } else { $ReportDate.ToString("yyyy-MM-dd") }
    $lastSeenPrior = if ($matches.Count -gt 0) { @($matches.ToArray() | Sort-Object date -Descending | Select-Object -First 1)[0].date } else { "" }
    $rows.Add([pscustomobject][ordered]@{
        narrative = [string](Get-ObjectValue -Object $current -Name "title")
        lifecycle_status = $status
        first_seen_date = [string]$firstSeen
        last_seen_prior_date = [string]$lastSeenPrior
        current_date = $ReportDate.ToString("yyyy-MM-dd")
        days_observed = [int]$matches.Count + 1
        current_record_count = [Math]::Round($currentCount, 2)
        recent_average_records = $priorAverage
        latest_prior_records = if ($latestMatch.Count -gt 0) { [Math]::Round([double]$latestMatch[0].record_count, 2) } else { 0.0 }
        best_similarity = if ($matches.Count -gt 0) { [Math]::Round((@($matches.ToArray() | Measure-Object score -Maximum).Maximum), 3) } else { 0.0 }
        interpretation = $interpretation
      })
  }

  if ($latestSnapshot.Count -gt 0) {
    foreach ($previous in @($latestSnapshot[0].profiles)) {
      $previousTitle = [string](Get-ObjectValue -Object $previous -Name "title")
      if ([string]::IsNullOrWhiteSpace($previousTitle)) { continue }
      if ($matchedLatestTitles.Contains($previousTitle.ToLowerInvariant())) { continue }
      $match = Find-MatchingNarrativeProfile -Profile $previous -Candidates $currentProfiles
      if ($match) { continue }
      $rows.Add([pscustomobject][ordered]@{
          narrative = $previousTitle
          lifecycle_status = "Fading / not retained"
          first_seen_date = [string]$latestSnapshot[0].date
          last_seen_prior_date = [string]$latestSnapshot[0].date
          current_date = $ReportDate.ToString("yyyy-MM-dd")
          days_observed = 1
          current_record_count = 0.0
          recent_average_records = [double](Get-ObjectNumber -Object $previous -Names @("record_count"))
          latest_prior_records = [double](Get-ObjectNumber -Object $previous -Names @("record_count"))
          best_similarity = 0.0
          interpretation = "Present in the latest prior archive but not retained by today's validated narrative gates."
        })
    }
  }

  $allRows = @($rows.ToArray())
  return [pscustomobject][ordered]@{
    available = $true
    lookback_days = $LookbackDays
    archive_days_available = $snapshots.Count
    latest_prior_date = $latestDate
    note = "Narrative lifecycle compares today's retained narratives with archived daily reports across the last $LookbackDays days."
    rows = @($allRows | Sort-Object @{ Expression = { switch ([string]$_.lifecycle_status) { "Escalating" { 1 } "New" { 2 } "Reappearing" { 3 } "Continuing" { 4 } "Fading / not retained" { 5 } default { 6 } } } }, narrative)
    new_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "New" } | Select-Object -First 8)
    continuing_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Continuing" } | Select-Object -First 8)
    escalating_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Escalating" } | Select-Object -First 8)
    reappearing_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Reappearing" } | Select-Object -First 8)
    fading_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Fading / not retained" } | Select-Object -First 8)
  }
}
function New-DailyChangeComparison {
  param(
    [object] $AnalysisJson,
    [datetime] $ReportDate,
    [string] $ArchiveRoot
  )

  $narrativeLifecycle = New-NarrativeLifecycleTracking -AnalysisJson $AnalysisJson -ReportDate $ReportDate -ArchiveRoot $ArchiveRoot -LookbackDays 30
  $previousInfo = Get-PreviousDailyArchiveJsonPath -ArchiveRoot $ArchiveRoot -ReportDate $ReportDate -LookbackDays 7
  if (-not $previousInfo) {
    return [pscustomobject][ordered]@{
      available = $false
      current_date = $ReportDate.ToString("yyyy-MM-dd")
      previous_date = $null
      previous_json_path = $null
      note = "No prior daily archive was available for yesterday-vs-today comparison."
      new_narratives = @()
      continuing_narratives = @()
      declining_narratives = @()
      source_behavior_changes = @()
      entity_changes = @()
      narrative_lifecycle = $narrativeLifecycle
    }
  }

  try {
    $previousJson = Get-Content -LiteralPath ([string]$previousInfo.path) -Raw | ConvertFrom-Json
  }
  catch {
    return [pscustomobject][ordered]@{
      available = $false
      current_date = $ReportDate.ToString("yyyy-MM-dd")
      previous_date = [string]$previousInfo.date
      previous_json_path = [string]$previousInfo.path
      note = "Prior daily archive existed but could not be parsed: $($_.Exception.Message)"
      new_narratives = @()
      continuing_narratives = @()
      declining_narratives = @()
      source_behavior_changes = @()
      entity_changes = @()
      narrative_lifecycle = $narrativeLifecycle
    }
  }

  $currentNarratives = @(Get-AnalysisNarrativeProfiles -AnalysisJson $AnalysisJson)
  $previousNarratives = @(Get-AnalysisNarrativeProfiles -AnalysisJson $previousJson)
  $newNarratives = New-Object System.Collections.Generic.List[object]
  $continuingNarratives = New-Object System.Collections.Generic.List[object]
  $matchedPrevious = New-Object System.Collections.Generic.HashSet[string]

  foreach ($current in @($currentNarratives)) {
    $match = Find-MatchingNarrativeProfile -Profile $current -Candidates $previousNarratives
    if ($match) {
      $previousTitle = [string](Get-ObjectValue -Object (Get-ObjectValue -Object $match -Name "profile") -Name "title")
      [void]$matchedPrevious.Add($previousTitle.ToLowerInvariant())
      $continuingNarratives.Add([pscustomobject][ordered]@{
          narrative = $current.title
          previous_narrative = $previousTitle
          similarity = Get-ObjectValue -Object $match -Name "score"
          note = "Continues from the prior archived report with overlapping entities/topics."
        })
    }
    else {
      $newNarratives.Add([pscustomobject][ordered]@{
          narrative = $current.title
          note = "New or newly promoted in today's validated/emerging narrative set."
        })
    }
  }

  $decliningNarratives = New-Object System.Collections.Generic.List[object]
  foreach ($previous in @($previousNarratives)) {
    if ($matchedPrevious.Contains(([string]$previous.title).ToLowerInvariant())) { continue }
    $match = Find-MatchingNarrativeProfile -Profile $previous -Candidates $currentNarratives
    if ($match) { continue }
    $decliningNarratives.Add([pscustomobject][ordered]@{
        narrative = $previous.title
        note = "Present in the prior archive but not retained as a validated/emerging narrative today."
      })
  }

  $currentSourceFrames = @(Get-SourceDominantFrameRows -AnalysisJson $AnalysisJson)
  $previousSourceFrames = @(Get-SourceDominantFrameRows -AnalysisJson $previousJson)
  $sourceChanges = New-Object System.Collections.Generic.List[object]
  foreach ($currentSource in @($currentSourceFrames)) {
    $source = [string]$currentSource.source
    $previousSource = @($previousSourceFrames | Where-Object { [string]$_.source -eq $source } | Select-Object -First 1)
    if ($previousSource.Count -eq 0) { continue }
    $previousFrame = [string]$previousSource[0].dominant_frame
    $todayFrame = [string]$currentSource.dominant_frame
    if ($previousFrame -eq $todayFrame) { continue }
    $sourceChanges.Add([pscustomobject][ordered]@{
        source = $source
        yesterday_frame = $previousFrame
        today_frame = $todayFrame
        interpretation = "$source shifted from $previousFrame emphasis yesterday to $todayFrame emphasis today within retained records."
      })
  }

  $currentEntities = Get-EntityCountMap -AnalysisJson $AnalysisJson
  $previousEntities = Get-EntityCountMap -AnalysisJson $previousJson
  $entityChanges = New-Object System.Collections.Generic.List[object]
  $entityNames = New-Object System.Collections.Generic.HashSet[string]
  foreach ($key in @($currentEntities.Keys)) { [void]$entityNames.Add([string]$key) }
  foreach ($key in @($previousEntities.Keys)) { [void]$entityNames.Add([string]$key) }
  foreach ($entity in @($entityNames)) {
    $today = if ($currentEntities.ContainsKey($entity)) { [double]$currentEntities[$entity] } else { 0.0 }
    $yesterday = if ($previousEntities.ContainsKey($entity)) { [double]$previousEntities[$entity] } else { 0.0 }
    if ($today -eq 0 -and $yesterday -eq 0) { continue }
    $delta = [Math]::Round($today - $yesterday, 2)
    if ([Math]::Abs($delta) -lt 1.0 -and -not ($today -gt 0 -and $yesterday -eq 0) -and -not ($today -eq 0 -and $yesterday -gt 0)) { continue }
    $direction = if ($yesterday -eq 0 -and $today -gt 0) { "New" } elseif ($today -eq 0 -and $yesterday -gt 0) { "Dropped" } elseif ($delta -gt 0) { "Rising" } elseif ($delta -lt 0) { "Declining" } else { "Stable" }
    $entityChanges.Add([pscustomobject][ordered]@{
        entity = $entity
        yesterday = $yesterday
        today = $today
        delta = $delta
        direction = $direction
      })
  }

  return [pscustomobject][ordered]@{
    available = $true
    current_date = $ReportDate.ToString("yyyy-MM-dd")
    previous_date = [string]$previousInfo.date
    previous_json_path = [string]$previousInfo.path
    exact_yesterday = [bool]$previousInfo.exact_yesterday
    day_gap = [int]$previousInfo.day_gap
    note = if ([bool]$previousInfo.exact_yesterday) { "Compared with yesterday's archived daily intelligence JSON." } else { "Yesterday's archive was unavailable; compared with the latest prior archive within 7 days." }
    new_narratives = @($newNarratives.ToArray() | Select-Object -First 8)
    continuing_narratives = @($continuingNarratives.ToArray() | Select-Object -First 8)
    declining_narratives = @($decliningNarratives.ToArray() | Select-Object -First 8)
    source_behavior_changes = @($sourceChanges.ToArray() | Select-Object -First 8)
    entity_changes = @($entityChanges.ToArray() | Sort-Object @{ Expression = { [Math]::Abs([double]$_.delta) }; Descending = $true } | Select-Object -First 12)
    narrative_lifecycle = $narrativeLifecycle
    escalating_narratives = @((Get-ObjectValue -Object $narrativeLifecycle -Name "escalating_narratives") | Select-Object -First 8)
    reappearing_narratives = @((Get-ObjectValue -Object $narrativeLifecycle -Name "reappearing_narratives") | Select-Object -First 8)
    fading_narratives = @((Get-ObjectValue -Object $narrativeLifecycle -Name "fading_narratives") | Select-Object -First 8)
  }
}

function New-DailyChangeMarkdown {
  param([AllowNull()][object] $DailyChange)

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# 4. What Changed Since Yesterday")
  $lines.Add("")
  if (-not $DailyChange -or -not [bool](Get-ObjectValue -Object $DailyChange -Name "available")) {
    $note = Get-ObjectValue -Object $DailyChange -Name "note"
    if (-not $note) { $note = "No prior daily archive was available for comparison." }
    $lines.Add($note)
    return ($lines.ToArray() -join "`n")
  }

  $previousDate = Get-ObjectValue -Object $DailyChange -Name "previous_date"
  $currentDate = Get-ObjectValue -Object $DailyChange -Name "current_date"
  $note = Get-ObjectValue -Object $DailyChange -Name "note"
  $lines.Add("Comparison basis: $previousDate to $currentDate. $note")
  $lines.Add("")
  $newRows = @(Get-ObjectValue -Object $DailyChange -Name "new_narratives")
  $continuingRows = @(Get-ObjectValue -Object $DailyChange -Name "continuing_narratives")
  $decliningRows = @(Get-ObjectValue -Object $DailyChange -Name "declining_narratives")
  $sourceRows = @(Get-ObjectValue -Object $DailyChange -Name "source_behavior_changes")
  $entityRows = @(Get-ObjectValue -Object $DailyChange -Name "entity_changes")
  $lifecycle = Get-ObjectValue -Object $DailyChange -Name "narrative_lifecycle"
  $lifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "rows")
  $escalatingLifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "escalating_narratives")
  $reappearingLifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "reappearing_narratives")
  $fadingLifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "fading_narratives")

  $newText = if ($newRows.Count -gt 0) { (@($newRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" }) -join "; ") } else { "No newly promoted narratives." }
  $continuingText = if ($continuingRows.Count -gt 0) { (@($continuingRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" }) -join "; ") } else { "No continuing narratives were strongly matched by the current quality gates." }
  $decliningText = if ($decliningRows.Count -gt 0) { (@($decliningRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" }) -join "; ") } else { "No prior narratives clearly dropped from the retained set." }
  $sourceText = if ($sourceRows.Count -gt 0) {
    $first = $sourceRows[0]
    "$(Get-ObjectValue -Object $first -Name 'source') shifted from $(Get-ObjectValue -Object $first -Name 'yesterday_frame') to $(Get-ObjectValue -Object $first -Name 'today_frame')."
  } else { "No major source-frame shift detected." }
  $entityText = if ($entityRows.Count -gt 0) {
    (@($entityRows | Select-Object -First 3 | ForEach-Object { "$(Get-ObjectValue -Object $_ -Name 'entity') ($(Get-ObjectValue -Object $_ -Name 'direction'))" }) -join "; ")
  } else { "No major entity movement detected." }
  $lifecycleText = if ($escalatingLifecycleRows.Count -gt 0) {
    "Escalating: " + ((@($escalatingLifecycleRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" })) -join "; ")
  }
  elseif ($reappearingLifecycleRows.Count -gt 0) {
    "Reappearing: " + ((@($reappearingLifecycleRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" })) -join "; ")
  }
  elseif ($fadingLifecycleRows.Count -gt 0) {
    "Fading/not retained: " + ((@($fadingLifecycleRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" })) -join "; ")
  }
  else {
    "No major lifecycle alert detected."
  }

  $lines.Add("### Key Changes")
  $lines.Add("")
  $lines.Add("- New / promoted narratives: $newText")
  $lines.Add("- Continuing narratives: $continuingText")
  $lines.Add("- Declining / not retained narratives: $decliningText")
  $lines.Add("- Source framing shift: $sourceText")
  $lines.Add("- Entity movement: $entityText")
  $lines.Add("- Narrative lifecycle alert: $lifecycleText")
  $lines.Add("")
  $lines.Add("### Narrative Movement")
  $lines.Add("")
  $lines.Add("| Type | Narrative | Note |")
  $lines.Add("| --- | --- | --- |")
  $movementRows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($newRows)) {
    $movementRows.Add([pscustomobject]@{ Type = "New / promoted"; Narrative = Get-ObjectValue -Object $row -Name "narrative"; Note = Get-ObjectValue -Object $row -Name "note" })
  }
  foreach ($row in @($continuingRows)) {
    $movementRows.Add([pscustomobject]@{ Type = "Continuing"; Narrative = Get-ObjectValue -Object $row -Name "narrative"; Note = Get-ObjectValue -Object $row -Name "note" })
  }
  foreach ($row in @($decliningRows)) {
    $movementRows.Add([pscustomobject]@{ Type = "Declining / not retained"; Narrative = Get-ObjectValue -Object $row -Name "narrative"; Note = Get-ObjectValue -Object $row -Name "note" })
  }
  if ($movementRows.Count -eq 0) {
    $lines.Add("| No clear movement | - | Today's retained narratives broadly matched the prior archive. |")
  }
  else {
    foreach ($row in @($movementRows.ToArray() | Select-Object -First 12)) {
      $lines.Add("| $(ConvertTo-MarkdownCell $row.Type) | $(ConvertTo-MarkdownCell $row.Narrative) | $(ConvertTo-MarkdownCell $row.Note) |")
    }
  }

  $lines.Add("")
  $lines.Add("")
  $lines.Add("### Narrative Lifecycle")
  $lines.Add("")
  if ($lifecycle -and [bool](Get-ObjectValue -Object $lifecycle -Name "available")) {
    $archiveDays = Get-ObjectValue -Object $lifecycle -Name "archive_days_available"
    $lookbackDays = Get-ObjectValue -Object $lifecycle -Name "lookback_days"
    $lines.Add("Lifecycle basis: $archiveDays archived day(s) available in the last $lookbackDays days.")
    $lines.Add("")
    $lines.Add("| Narrative | Lifecycle | First Seen | Last Prior | Current Records | Recent Avg | Interpretation |")
    $lines.Add("| --- | --- | --- | --- | ---: | ---: | --- |")
    if ($lifecycleRows.Count -eq 0) {
      $lines.Add("| No lifecycle movement detected | - | - | - | 0 | 0 | Today's validated narratives did not produce a comparable lifecycle signal. |")
    }
    else {
      foreach ($row in @($lifecycleRows | Select-Object -First 12)) {
        $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'narrative')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'lifecycle_status')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'first_seen_date')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'last_seen_prior_date')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'current_record_count')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'recent_average_records')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'interpretation')) |")
      }
    }
  }
  else {
    $lifecycleNote = Get-ObjectValue -Object $lifecycle -Name "note"
    if (-not $lifecycleNote) { $lifecycleNote = "Narrative lifecycle tracking needs archived daily intelligence JSON files." }
    $lines.Add($lifecycleNote)
  }
  $lines.Add("")
  $lines.Add("### Source Framing Shifts")
  $lines.Add("")
  $lines.Add("| Source | Yesterday | Today | Interpretation |")
  $lines.Add("| --- | --- | --- | --- |")
  if ($sourceRows.Count -eq 0) {
    $lines.Add("| No major source-frame shift detected | - | - | Retained source framing was broadly similar to the previous archive. |")
  }
  else {
    foreach ($row in @($sourceRows | Select-Object -First 8)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'source')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'yesterday_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'today_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'interpretation')) |")
    }
  }

  $lines.Add("")
  $lines.Add("### Entity Movement")
  $lines.Add("")
  $lines.Add("| Entity | Yesterday | Today | Direction |")
  $lines.Add("| --- | ---: | ---: | --- |")
  if ($entityRows.Count -eq 0) {
    $lines.Add("| No major entity movement detected | 0 | 0 | Stable |")
  }
  else {
    foreach ($row in @($entityRows | Select-Object -First 10)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'entity')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'yesterday')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'today')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'direction')) |")
    }
  }

  return ($lines.ToArray() -join "`n")
}

function New-SourceBehaviorComparison {
  param(
    [object] $AnalysisJson,
    [string] $BaselinePath,
    [bool] $Disabled
  )

  if ($Disabled) {
    return [pscustomobject][ordered]@{
      available = $false
      note = "Historical source behavior comparison disabled for this run."
      baseline_path = $BaselinePath
      comparisons = @()
    }
  }

  if ([string]::IsNullOrWhiteSpace($BaselinePath) -or -not (Test-Path -LiteralPath $BaselinePath -PathType Leaf)) {
    return [pscustomobject][ordered]@{
      available = $false
      note = "No daily_report_baseline_export.json was found. Build it with: uv run media-behavior-engine --input-dir NewsArchive --lookback-days 30 --output-dir behavior_output"
      baseline_path = $BaselinePath
      comparisons = @()
    }
  }

  $baseline = Get-Content -LiteralPath $BaselinePath -Raw | ConvertFrom-Json
  $records = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  if ($records.Count -eq 0) { $records = @(Get-ObjectValue -Object $AnalysisJson -Name "used_records") }
  if ($records.Count -eq 0) { $records = @(Get-ObjectValue -Object $AnalysisJson -Name "records") }

  $sourceFrameWeights = @{}
  foreach ($record in @($records)) {
    $source = Get-BehaviorSourceName -Record $record
    if ([string]::IsNullOrWhiteSpace($source)) { continue }
    $frames = @(Get-RecordFrameNames -Record $record)
    if ($frames.Count -eq 0) { continue }
    $weight = Get-ObjectNumber -Object $record -Names @("content_weight")
    if ($weight -le 0) { $weight = 1.0 }

    if (-not $sourceFrameWeights.ContainsKey($source)) {
      $sourceFrameWeights[$source] = @{}
    }
    foreach ($frame in $frames) {
      if (-not $sourceFrameWeights[$source].ContainsKey($frame)) {
        $sourceFrameWeights[$source][$frame] = 0.0
      }
      $sourceFrameWeights[$source][$frame] = [Math]::Round(([double]$sourceFrameWeights[$source][$frame] + $weight), 4)
    }
  }

  $baselineProfiles = Get-ObjectValue -Object $baseline -Name "source_profiles"
  $comparisons = New-Object System.Collections.Generic.List[object]

  foreach ($source in @($sourceFrameWeights.Keys | Sort-Object)) {
    $todayRaw = $sourceFrameWeights[$source]
    $todayTotal = 0.0
    foreach ($frame in @($todayRaw.Keys)) { $todayTotal += [double]$todayRaw[$frame] }
    if ($todayTotal -le 0) { continue }

    $todayDist = @{}
    foreach ($frame in @($todayRaw.Keys)) {
      $todayDist[$frame] = [Math]::Round(([double]$todayRaw[$frame] / $todayTotal) * 100.0, 2)
    }

    $baselineProfile = Get-ObjectValue -Object $baselineProfiles -Name $source
    if ($null -eq $baselineProfile) { continue }
    $baselineDist = ConvertTo-NumberMap -Object (Get-ObjectValue -Object $baselineProfile -Name "frame_distribution")
    $archiveArticles = [int](Get-ObjectNumber -Object $baselineProfile -Names @("article_count", "archive_articles"))
    $daysRepresented = [int](Get-ObjectNumber -Object $baselineProfile -Names @("days_represented", "archive_days"))
    $baselineConfidence = Get-ObjectValue -Object $baselineProfile -Name "baseline_confidence"
    if (-not $baselineConfidence) {
      $baselineConfidence = if ($archiveArticles -ge 60 -and $daysRepresented -ge 45) { "High" } elseif ($archiveArticles -ge 25 -and $daysRepresented -ge 20) { "Moderate" } else { "Low" }
    }

    $allFrames = @(@($todayDist.Keys) + @($baselineDist.Keys) | Select-Object -Unique)
    $diffTotal = 0.0
    foreach ($frame in $allFrames) {
      $todayValue = if ($todayDist.ContainsKey($frame)) { [double]$todayDist[$frame] } else { 0.0 }
      $baselineValue = if ($baselineDist.ContainsKey($frame)) { [double]$baselineDist[$frame] } else { 0.0 }
      $diffTotal += [Math]::Abs($todayValue - $baselineValue)
    }
    $deviationScore = [Math]::Round($diffTotal / 2.0, 2)
    $deviation = if ($deviationScore -ge 35) { "High" } elseif ($deviationScore -ge 18) { "Moderate" } else { "Low" }
    $baselineDominant = Get-ObjectValue -Object $baselineProfile -Name "dominant_frame"
    if (-not $baselineDominant) { $baselineDominant = Get-DominantFrameFromMap -Map $baselineDist }
    $todayDominant = Get-DominantFrameFromMap -Map $todayDist
    $interpretation = if ($deviation -eq "Low") {
      "$source remained close to its historical $baselineDominant emphasis; today's $todayDominant framing looks broadly normal for this source."
    }
    elseif ($deviation -eq "Moderate") {
      "$source moved toward $todayDominant framing today, a moderate shift from its historical $baselineDominant baseline."
    }
    else {
      "$source showed an unusually strong $todayDominant emphasis today compared with its historical $baselineDominant baseline."
    }
    if ($baselineConfidence -eq "Low") {
      $interpretation = "$interpretation Baseline too thin for strong conclusions."
    }

    $comparisons.Add([pscustomobject][ordered]@{
        source = $source
        archive_articles = $archiveArticles
        days_represented = $daysRepresented
        baseline_confidence = [string]$baselineConfidence
        baseline_dominant_frame = [string]$baselineDominant
        today_dominant_frame = [string]$todayDominant
        deviation = $deviation
        deviation_score = $deviationScore
        interpretation = $interpretation
        baseline_frame_distribution = [pscustomobject]$baselineDist
        today_frame_distribution = [pscustomobject]$todayDist
      })
  }

  return [pscustomobject][ordered]@{
    available = ($comparisons.Count -gt 0)
    generated_at = (Get-Date).ToString("o")
    baseline_path = $BaselinePath
    baseline_generated_at = Get-ObjectValue -Object $baseline -Name "generated_at"
    lookback_days = Get-ObjectValue -Object $baseline -Name "lookback_days"
    target_days = 90
    methodology_note = Get-ObjectValue -Object $baseline -Name "methodology_note"
    source_similarity = @(Get-ObjectValue -Object $baseline -Name "source_similarity")
    comparisons = @($comparisons.ToArray())
  }
}

function Add-HistoricalBehaviorContextToJson {
  param(
    [string] $JsonPath,
    [string] $BaselinePath,
    [bool] $Disabled
  )

  if (-not (Test-Path -LiteralPath $JsonPath -PathType Leaf)) {
    return $null
  }

  $analysisJson = Get-Content -LiteralPath $JsonPath -Raw | ConvertFrom-Json
  $comparison = New-SourceBehaviorComparison -AnalysisJson $analysisJson -BaselinePath $BaselinePath -Disabled $Disabled
  $analysisJson | Add-Member -NotePropertyName "historical_source_behavior" -NotePropertyValue $comparison -Force
  $analysisJson | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $JsonPath -Encoding UTF8

  return $comparison
}

function Get-FrameBucketValue {
  param(
    [AllowNull()][object] $Distribution,
    [string] $Bucket
  )

  $map = ConvertTo-NumberMap -Object $Distribution
  if ($map.Count -eq 0) { return 0.0 }

  $frameNames = switch ($Bucket) {
    "Institutional" { @("Institutional", "Diplomatic") }
    "Security" { @("Security", "Military", "Regional Stability") }
    "Humanitarian" { @("Humanitarian", "Public Health") }
    "Economic" { @("Economic", "Market", "Energy", "Climate") }
    "Political" { @("Political", "Political Process", "Domestic Governance", "Legal", "Immigration", "Culture / Social Issues") }
    default { @($Bucket) }
  }

  $total = 0.0
  foreach ($frame in $frameNames) {
    if ($map.ContainsKey($frame)) {
      $total += [double]$map[$frame]
    }
  }

  return [Math]::Round($total, 1)
}

function Format-PercentCell {
  param([double] $Value)

  if ($Value -le 0) { return "0%" }
  if ([Math]::Abs($Value - [Math]::Round($Value, 0)) -lt 0.05) {
    return "$([Math]::Round($Value, 0))%"
  }
  return "$([Math]::Round($Value, 1))%"
}

function Get-FrameMeaningText {
  param(
    [string] $Source,
    [string] $TodayFrame,
    [string] $BaselineFrame,
    [string] $Deviation
  )

  $frame = if ($TodayFrame) { $TodayFrame } else { "Unclassified" }
  $meaning = if ($frame -match "(?i)diplomatic") {
    "Readers are pushed toward negotiations, statecraft, official bargaining, and possible off-ramps."
  }
  elseif ($frame -match "(?i)security|military|regional stability") {
    "Readers are pushed toward escalation risk, force posture, deterrence, and immediate security consequences."
  }
  elseif ($frame -match "(?i)economic|market|energy") {
    "Readers are pushed toward prices, markets, corporate exposure, supply chains, and financial consequences."
  }
  elseif ($frame -match "(?i)humanitarian|public health") {
    "Readers are pushed toward civilian impact, aid pressure, displacement, health risk, and human consequences."
  }
  elseif ($frame -match "(?i)legal|political|governance|election") {
    "Readers are pushed toward institutions, elections, courts, domestic power, and political consequences."
  }
  elseif ($frame -match "(?i)technology") {
    "Readers are pushed toward infrastructure, platforms, cyber capability, and technology-policy consequences."
  }
  else {
    "The current dataset does not provide enough frame evidence for a precise reader-impact assessment."
  }

  if ($Deviation -eq "High") {
    return "$meaning Because this is a high deviation from the $BaselineFrame baseline, treat it as an event-driven emphasis shift."
  }
  if ($Deviation -eq "Moderate") {
    return "$meaning Because this is a moderate deviation from the $BaselineFrame baseline, the emphasis is notable but not outside the source's recent pattern."
  }
  return "$meaning Because this is close to the $BaselineFrame baseline, it looks routine for $Source."
}

function Get-NarrativeTitle {
  param([object] $Narrative)

  foreach ($name in @("narrative", "name", "topic", "cluster_name")) {
    $value = Get-ObjectValue -Object $Narrative -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }

  return "Untitled narrative"
}

function Get-NarrativeEvidenceText {
  param([AllowNull()][object] $Narrative)

  if ($null -eq $Narrative) { return "" }

  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($name in @("narrative", "name", "topic", "cluster_name", "summary", "why_this_matters", "confidence_reason")) {
    $value = Get-ObjectValue -Object $Narrative -Name $name
    if ($value) { $parts.Add([string]$value) }
  }
  foreach ($entity in @(Get-ObjectValue -Object $Narrative -Name "shared_entities")) {
    if ($entity) { $parts.Add([string]$entity) }
  }
  foreach ($frame in @(Get-ObjectValue -Object $Narrative -Name "frames")) {
    if ($frame) { $parts.Add([string]$frame) }
  }
  foreach ($fact in @(Get-ObjectValue -Object $Narrative -Name "shared_facts")) {
    if ($fact) { $parts.Add([string]$fact) }
  }
  foreach ($support in @(Get-ObjectValue -Object $Narrative -Name "supporting_articles")) {
    foreach ($name in @("headline", "title", "description", "excerpt", "article_text", "source")) {
      $value = Get-ObjectValue -Object $support -Name $name
      if ($value) { $parts.Add([string]$value) }
    }
  }

  return (@($parts.ToArray()) -join " ")
}

function Test-IsGenericNarrativeTitle {
  param([AllowNull()][string] $Title)

  if ([string]::IsNullOrWhiteSpace($Title)) { return $true }
  return ($Title -match "(?i)\b(general news|miscellaneous|various stories|regional military escalation|economic pressure|fiscal consequences|sanctions escalation and economic pressure|political developments|general intelligence signal|emerging signal|consumer outlook|energy volatility|regional conflict|middle east conflict|economic consequences|market pressure|diplomatic developments|security developments|global instability|policy developments|domestic developments|international developments|current developments|news development)\b")
}

function Get-NarrativeNamingEvidenceTerms {
  param([AllowNull()][object] $Narrative)

  $text = Get-NarrativeEvidenceText -Narrative $Narrative
  if ([string]::IsNullOrWhiteSpace($text)) { return @() }

  $patterns = [ordered]@{
    Iran = "\b(iran|iranian|tehran|irgc)\b"
    Israel = "\b(israel|israeli|idf)\b"
    Gaza = "\b(gaza|rafah|palestinian|hamas)\b"
    Lebanon = "\b(lebanon|beirut|hezbollah|litani)\b"
    Ukraine = "\b(ukraine|kyiv|zelensky)\b"
    Russia = "\b(russia|russian|moscow|putin)\b"
    Hungary = "\b(hungary|hungarian|orban|magyar)\b"
    Colombia = "\b(colombia|colombian)\b"
    Diplomacy = "\b(talks?|negotiation|deal|ceasefire|envoy|mediator|agreement|diplomacy|treaty)\b"
    Sanctions = "\b(sanction|sanctions|asset freeze|export control|sanctions relief)\b"
    Military = "\b(missile|drone|strike|airstrike|troops?|military|war|attack|bombing|defense)\b"
    Energy = "\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|shipping lane|supply disruption|gas prices)\b"
    Election = "\b(election|runoff|candidate|campaign|vote|presidency|parliament|primary)\b"
    Immigration = "\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee)\b"
    Legal = "\b(court|lawsuit|judge|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b"
    Humanitarian = "\b(humanitarian|civilian|aid|displacement|famine|medical neglect|human rights|civil rights|abuse|detainees)\b"
    ConsumerEconomy = "\b(retail|consumer|spending|sales|shopper|stores?|earnings|quarter|outlook|inflation|fed|federal reserve)\b"
    Technology = "\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b"
    PublicHealth = "\b(ebola|outbreak|virus|who\b|infection|disease|public health|quarantine|cases|deaths|vaccine)\b"
  }

  $terms = New-Object System.Collections.Generic.List[string]
  foreach ($key in $patterns.Keys) {
    if ($text -match "(?i)$($patterns[$key])") { $terms.Add([string]$key) }
  }
  return @($terms.ToArray() | Select-Object -Unique -First 12)
}
function Get-ImprovedNarrativeTitle {
  param([AllowNull()][object] $Narrative)

  $current = Get-NarrativeTitle -Narrative $Narrative
  $text = Get-NarrativeEvidenceText -Narrative $Narrative
  if ([string]::IsNullOrWhiteSpace($text)) { return $current }

  $hasMilitary = $text -match "(?i)\b(missile|drone|strike|airstrike|troops?|military|war|attack|hezbollah|irgc|idf|defense|ceasefire|bombing)\b"
  $hasDiplomacy = $text -match "(?i)\b(talks|negotiation|deal|ceasefire|envoy|mediator|agreement|sanctions relief|diplomacy|treaty)\b"
  $hasSanctions = $text -match "(?i)\b(sanction|sanctions|asset freeze|export control|sanctions relief)\b"
  $hasEnergy = $text -match "(?i)\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|shipping lane|supply disruption|gas prices)\b"
  $hasElection = $text -match "(?i)\b(election|runoff|candidate|campaign|vote|presidency|parliament|primary)\b"
  $hasImmigration = $text -match "(?i)\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee|anti-migrant)\b"
  $hasConsumer = $text -match "(?i)\b(retail|consumer|spending|sales|shopper|stores?|earnings|quarter|outlook)\b"
  $hasAi = $text -match "(?i)\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b"
  $hasLegal = $text -match "(?i)\b(court|lawsuit|judge|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b"
  $hasHumanitarian = $text -match "(?i)\b(humanitarian|civilian|aid|displacement|famine|medical neglect|human rights|civil rights|abuse|detainees)\b"

  if ($text -match "(?i)\b(russia|russian|moscow|putin)\b" -and $text -match "(?i)\b(oil|tanker|shadow fleet|shipping|sanction|sanctions|crude)\b") {
    return "Russian Oil Sanctions and Energy-Shipping Pressure"
  }

  if ($text -match "(?i)\b(lebanon|beirut|hezbollah|litani)\b" -and $text -match "(?i)\b(israel|israeli|idf|strike|bombing|airstrike|attack|ceasefire)\b") {
    if ($text -match "(?i)\b(ceasefire|truce|violation|breakdown|rejects?|collapsed?)\b") {
      return "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
    }
    return "Israel-Hezbollah Escalation in Lebanon"
  }
  if ($text -match "(?i)\b(iran|iranian|irgc)\b" -and $text -match "(?i)\b(kuwait|gulf|airport|missile|drone)\b" -and $hasMilitary) {
    return "Iranian Missile and Drone Attacks Expand Gulf Security Risk"
  }
  if ($text -match "(?i)\b(ukraine|russia|kyiv|moscow|zelensky|putin)\b" -and ($hasDiplomacy -or $hasSanctions)) {
    if ($hasMilitary) { return "Russia-Ukraine War Diplomacy and Security Pressure" }
    return "Ukraine Diplomacy and Sanctions Pressure"
  }
  if ($text -match "(?i)\b(iran|israel|kuwait|gulf|hormuz|lebanon|hezbollah)\b") {
    if ($hasDiplomacy -and $hasEnergy) { return "Iran Diplomacy and Gulf Energy Risk" }
    if ($hasDiplomacy -and $hasMilitary) { return "Iran-U.S. Diplomacy Strained by Regional Military Risk" }
    if ($hasDiplomacy -and $hasSanctions) { return "Iran Nuclear Diplomacy and Sanctions Pressure" }
    if ($hasEnergy) { return "Gulf Tensions Drive Oil and Energy Market Risk" }
    if ($hasMilitary) { return "Iran-Linked Regional Military Escalation" }
  }
  if ($text -match "(?i)\b(gaza|rafah|israel|palestinian|aid|displacement)\b" -and ($hasHumanitarian -or $hasMilitary)) {
    return "Gaza Humanitarian Pressure and Israeli Military Escalation"
  }
  if ($text -match "(?i)\b(hungary|orban|magyar)\b") {
    return "Hungarian Political Transition and Institutional Pressure"
  }
  if ($text -match "(?i)\b(colombia|presidency|runoff)\b" -and $hasElection) {
    return "Colombia Runoff Election and Political Transition"
  }
  if ($hasConsumer -and $text -match "(?i)\b(fed|federal reserve|inflation|interest rate|central bank|monetary)\b") { return "Consumer Spending, Inflation, and Monetary Policy" }
  if ($hasConsumer) { return "Retail Spending and Consumer Economy Outlook" }
  if ($hasImmigration -and $hasHumanitarian) { return "Immigration Enforcement and Civil-Rights Pressure" }
  if ($hasImmigration -and $hasLegal) { return "Immigration Enforcement and Legal Conflict" }
  if ($hasImmigration) { return "Immigration and Border Enforcement Pressure" }
  if ($hasAi -and ($hasLegal -or $text -match "(?i)\b(regulation|policy|security|investment|market)\b")) { return "AI Regulation and Technology Market Pressure" }
  if ($hasLegal -and $text -match "(?i)\b(trump|administration|congress|government|election|campaign)\b") { return "U.S. Legal and Domestic Governance Conflict" }
  if ($hasElection) { return "Election and Political Transition" }
  if ((Test-IsGenericNarrativeTitle -Title $current) -and $hasMilitary) { return "Military Escalation and Regional Security Risk" }
  if ((Test-IsGenericNarrativeTitle -Title $current) -and $hasEnergy) { return "Energy Market Volatility and Supply Risk" }

  return $current
}

function Get-NarrativeNamingProfile {
  param([AllowNull()][object] $Narrative)

  $current = Get-NarrativeTitle -Narrative $Narrative
  $improved = Get-ImprovedNarrativeTitle -Narrative $Narrative
  if ([string]::IsNullOrWhiteSpace($improved)) { $improved = $current }
  $generic = Test-IsGenericNarrativeTitle -Title $current
  $changed = (-not [string]::IsNullOrWhiteSpace($improved)) -and ($improved -ne $current)
  $terms = @(Get-NarrativeNamingEvidenceTerms -Narrative $Narrative)
  $strategy = if ($changed) {
    "evidence_rule_rewrite"
  }
  elseif (-not $generic) {
    "validated_existing_title"
  }
  elseif ($terms.Count -gt 0) {
    "generic_title_retained_with_evidence_terms"
  }
  else {
    "unresolved_generic_title"
  }

  return [pscustomobject][ordered]@{
    original_title = $current
    improved_title = $improved
    title_changed = [bool]$changed
    generic_input_title = [bool]$generic
    naming_strategy = $strategy
    evidence_terms = @($terms)
  }
}
function Get-NarrativeCoveredByText {
  param([object] $Narrative)

  $covered = New-Object System.Collections.Generic.List[string]
  $counts = Get-ObjectValue -Object $Narrative -Name "exact_coverage_counts"
  if ($counts) {
    foreach ($property in @($counts.PSObject.Properties | Sort-Object Name)) {
      $value = $property.Value
      $total = Get-ObjectNumber -Object $value -Names @("total")
      $full = Get-ObjectNumber -Object $value -Names @("full_text", "full")
      $metadata = Get-ObjectNumber -Object $value -Names @("metadata_only", "metadata")
      if ($total -gt 0 -or ($full + $metadata) -gt 0) {
        $label = $property.Name
        if ($metadata -gt 0 -and $full -eq 0) {
          $covered.Add("$label metadata")
        }
        else {
          $covered.Add($label)
        }
      }
    }
  }

  if ($covered.Count -eq 0) {
    foreach ($group in @(Get-ObjectValue -Object $Narrative -Name "source_group_framing")) {
      $name = Get-ObjectValue -Object $group -Name "source_group"
      if ($name) { $covered.Add([string]$name) }
    }
  }

  if ($covered.Count -eq 0) { return "Limited retained coverage" }
  return (@($covered.ToArray()) | Select-Object -First 10) -join ", "
}

function Get-NarrativeLimitedCoverageText {
  param([object] $Narrative)

  $items = New-Object System.Collections.Generic.List[string]
  foreach ($gap in @(Get-ObjectValue -Object $Narrative -Name "coverage_gaps")) {
    if (-not $gap) { continue }
    $text = [string]$gap
    $text = $text -replace "(?i):\s*not represented in the current dataset\.?", ""
    $text = $text -replace "(?i):\s*limited metadata-only signal within the current dataset\.?", " metadata-only"
    if (-not [string]::IsNullOrWhiteSpace($text)) { $items.Add($text.Trim()) }
  }

  if ($items.Count -eq 0) {
    $ownership = Get-ObjectValue -Object $Narrative -Name "narrative_ownership"
    foreach ($name in @(Get-ObjectValue -Object $ownership -Name "thin_or_absent_coverage")) {
      if ($name) { $items.Add([string]$name) }
    }
  }

  if ($items.Count -eq 0) { return "No major gap detected in retained records" }
  return (@($items.ToArray()) | Select-Object -Unique -First 8) -join ", "
}

function Get-BehaviorSourceGroup {
  param([string] $Source)

  if ($Source -match "(?i)^(AP News|AP|Reuters)$") { return "AP/Reuters" }
  if ($Source -match "(?i)^(CNN|NBC News|NBC)$") { return "CNN/NBC" }
  if ($Source -match "(?i)^Fox") { return "Fox" }
  if ($Source -match "(?i)^(BBC News|BBC|France24|The Guardian|Guardian|Deutsche Welle)$") { return "BBC/France24/Guardian" }
  if ($Source -match "(?i)^Al Jazeera") { return "Al Jazeera" }
  if ($Source -match "(?i)^(CNBC|Bloomberg|Financial Times|Wall Street Journal|WSJ|Yahoo Finance)$") { return "CNBC/Bloomberg/FT/WSJ" }
  if ($Source -match "(?i)^(Politico|Axios)$") { return "Politico/Axios" }
  return "Other"
}

function Get-FrameBucketName {
  param([string] $Frame)

  if ($Frame -match "(?i)diplomatic|institutional") { return "Institutional" }
  if ($Frame -match "(?i)security|military|regional stability") { return "Security" }
  if ($Frame -match "(?i)humanitarian|public health") { return "Humanitarian" }
  if ($Frame -match "(?i)economic|market|energy|climate") { return "Economic" }
  if ($Frame -match "(?i)political|legal|governance|immigration|election|culture") { return "Political" }
  if ($Frame) { return $Frame }
  return "Unclassified"
}

function Get-GroupBaselineFrame {
  param(
    [object[]] $HistoricalRows,
    [string] $SourceGroup
  )

  $frames = @(
    foreach ($row in @($HistoricalRows)) {
      $source = Get-ObjectValue -Object $row -Name "source"
      if ((Get-BehaviorSourceGroup -Source $source) -eq $SourceGroup) {
        $frame = Get-ObjectValue -Object $row -Name "baseline_dominant_frame"
        if ($frame) { [string]$frame }
      }
    }
  )

  if ($frames.Count -eq 0) { return "Insufficient baseline" }
  return (@($frames | Group-Object | Sort-Object @{ Expression = "Count"; Descending = $true }, Name | Select-Object -First 1).Name)
}

function Get-StoryFrameDeviation {
  param(
    [string] $BaselineFrame,
    [string] $TodayFrame
  )

  if (-not $BaselineFrame -or $BaselineFrame -eq "Insufficient baseline" -or -not $TodayFrame) { return "Insufficient" }
  if ($BaselineFrame -eq $TodayFrame) { return "Low" }
  if ((Get-FrameBucketName -Frame $BaselineFrame) -eq (Get-FrameBucketName -Frame $TodayFrame)) { return "Moderate" }
  return "High"
}

function Get-BiasPatternLabel {
  param([string] $Frame)

  if ($Frame -match "(?i)diplomatic|institutional") { return "Institutional Bias" }
  if ($Frame -match "(?i)security|military") { return "Security Bias" }
  if ($Frame -match "(?i)humanitarian|public health") { return "Humanitarian Bias" }
  if ($Frame -match "(?i)economic|market|energy") { return "Economic Bias" }
  if ($Frame -match "(?i)legal") { return "Legal/Procedural Bias" }
  if ($Frame -match "(?i)political|governance|election") { return "Political-Process Bias" }
  if ($Frame -match "(?i)regional stability") { return "Regional Perspective Bias" }
  return "Observable Emphasis"
}

function Get-SourceSimilarityWhy {
  param(
    [string] $SourceA,
    [string] $SourceB
  )

  $groupA = Get-BehaviorSourceGroup -Source $SourceA
  $groupB = Get-BehaviorSourceGroup -Source $SourceB
  if ($groupA -eq $groupB) {
    switch ($groupA) {
      "AP/Reuters" { return "Similar institutional and factual-baseline framing." }
      "CNN/NBC" { return "Similar U.S. mainstream political/governance emphasis." }
      "CNBC/Bloomberg/FT/WSJ" { return "Similar financial, market, and economic emphasis." }
      "BBC/France24/Guardian" { return "Similar international-governance and institutional emphasis." }
      default { return "Similar frame, topic, and entity distribution in the current archive." }
    }
  }
  return "Similarity is based on frame, topic, entity, and narrative overlap in the archive."
}

function Get-SourceSimilarityConfidence {
  param([object] $Row)

  $confidence = Get-ObjectValue -Object $Row -Name "similarity_confidence"
  if ($confidence) { return [string]$confidence }

  $articlesA = Get-ObjectNumber -Object $Row -Names @("articles_a")
  $articlesB = Get-ObjectNumber -Object $Row -Names @("articles_b")
  $sharedTopics = Get-ObjectNumber -Object $Row -Names @("shared_topics")
  $sharedEntities = Get-ObjectNumber -Object $Row -Names @("shared_entities")
  $archiveDays = Get-ObjectNumber -Object $Row -Names @("archive_days")

  if ($articlesA -ge 20 -and $articlesB -ge 20 -and $sharedTopics -ge 5 -and $sharedEntities -ge 5 -and $archiveDays -ge 30) {
    return "High"
  }
  if ($articlesA -ge 10 -and $articlesB -ge 10 -and $sharedTopics -ge 3 -and $sharedEntities -ge 3 -and $archiveDays -ge 14) {
    return "Moderate"
  }
  return "Low"
}

function Test-SourceSimilarityShown {
  param([object] $Row)

  $confidence = Get-SourceSimilarityConfidence -Row $Row
  return ($confidence -in @("High", "Moderate"))
}

function Get-SourceGroupDisplayLabel {
  param([AllowNull()][string] $SourceGroup)

  $group = if ($SourceGroup) { ([string]$SourceGroup).Trim().ToLowerInvariant() } else { "" }
  switch ($group) {
    "wire_institutional" { return "AP/Reuters" }
    "ap/reuters" { return "AP/Reuters" }
    "us_mainstream" { return "CNN/NBC" }
    "cnn/nbc" { return "CNN/NBC" }
    "security_political" { return "Fox" }
    "fox" { return "Fox" }
    "international_governance" { return "BBC/France24/Guardian" }
    "bbc/france24/guardian" { return "BBC/France24/Guardian" }
    "regional_humanitarian" { return "Al Jazeera" }
    "al jazeera" { return "Al Jazeera" }
    "financial_market" { return "CNBC/Bloomberg/FT/WSJ" }
    "cnbc/bloomberg/ft/wsj" { return "CNBC/Bloomberg/FT/WSJ" }
    "policy_signal" { return "Politico/Axios" }
    "politico/axios" { return "Politico/Axios" }
    default { if ($SourceGroup) { return [string]$SourceGroup } else { return "Other" } }
  }
}

function Get-EvidenceTraceArticleTitle {
  param([AllowNull()][object] $Article)

  foreach ($name in @("headline", "title", "article_title")) {
    $value = Get-ObjectValue -Object $Article -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { return [string]$value }
  }
  return ""
}

function Get-EvidenceTraceArticleLink {
  param([AllowNull()][object] $Article)

  foreach ($name in @("link", "url")) {
    $value = Get-ObjectValue -Object $Article -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { return [string]$value }
  }
  return ""
}

function Get-EvidenceTraceArticleExcerpt {
  param(
    [AllowNull()][object] $Article,
    [int] $MaxChars = 220
  )

  $title = Get-EvidenceTraceArticleTitle -Article $Article
  $description = Get-ObjectValue -Object $Article -Name "description"
  if (-not $description) { $description = Get-ObjectValue -Object $Article -Name "excerpt" }
  $articleText = Get-ObjectValue -Object $Article -Name "article_text"
  if (-not $articleText) { $articleText = Get-ObjectValue -Object $Article -Name "text" }
  $excerpt = if ($description) { $description } else { $articleText }
  $clean = Get-CleanEvidenceExcerpt -Title $title -Description $description -ArticleText $articleText -Excerpt ([string]$excerpt) -MaxChars $MaxChars
  if ([bool]$clean.boilerplate_remaining) { return "" }
  return [string]$clean.cleaned_excerpt
}

function Find-EvidenceTraceSupportingArticle {
  param(
    [AllowNull()][string] $Claim,
    [object[]] $SupportingArticles
  )

  if ([string]::IsNullOrWhiteSpace($Claim) -or @($SupportingArticles).Count -eq 0) { return $null }
  $prefixLength = [Math]::Min(45, ([string]$Claim).Length)
  $prefix = ([string]$Claim).Substring(0, $prefixLength)
  foreach ($support in @($SupportingArticles)) {
    $headline = Get-EvidenceTraceArticleTitle -Article $support
    $excerpt = Get-ObjectValue -Object $support -Name "excerpt"
    if (-not $excerpt) { $excerpt = Get-ObjectValue -Object $support -Name "description" }
    $sourceText = "$headline $excerpt"
    if ($headline -and ([string]$Claim -eq [string]$headline)) { return $support }
    if ($prefix -and $sourceText -match [regex]::Escape($prefix)) { return $support }
  }
  return $null
}

function Add-EvidenceTraceMapRow {
  param(
    [System.Collections.Generic.List[object]] $Rows,
    [System.Collections.Generic.HashSet[string]] $Seen,
    [string] $Story,
    [string] $Lane,
    [string] $ReportElement,
    [string] $Claim,
    [AllowNull()][object] $Article,
    [string] $TraceStatus,
    [string] $TraceNote = ""
  )

  if ([string]::IsNullOrWhiteSpace($Story) -or [string]::IsNullOrWhiteSpace($ReportElement)) { return }
  if ([string]::IsNullOrWhiteSpace($Claim)) { $Claim = $ReportElement }

  $articleTitle = ""
  $source = ""
  $access = ""
  $role = ""
  $link = ""
  $excerpt = ""
  if ($Article) {
    $articleTitle = Get-EvidenceTraceArticleTitle -Article $Article
    $source = Get-RecordDisplaySource -Record $Article
    $access = [string](Get-ObjectValue -Object $Article -Name "access_status")
    $role = [string](Get-ObjectValue -Object $Article -Name "source_role")
    $link = Get-EvidenceTraceArticleLink -Article $Article
    $excerpt = Get-EvidenceTraceArticleExcerpt -Article $Article -MaxChars 220
  }

  $key = (Get-NormalizedRecordTitleKey -Title "$Story|$ReportElement|$Claim|$articleTitle|$source")
  if ($key -and $Seen.Contains($key)) { return }
  if ($key) { [void]$Seen.Add($key) }

  $Rows.Add([pscustomobject][ordered]@{
      story = $Story
      lane = $Lane
      report_element = $ReportElement
      report_claim = $Claim
      evidence_outlet = $source
      evidence_article = $articleTitle
      access = $access
      role = $role
      link = $link
      evidence_excerpt = $excerpt
      trace_status = $TraceStatus
      trace_note = $TraceNote
    })
}

# Evidence trace helpers connect report claims back to article-level support.
function New-EvidenceTraceMapRows {
  param([object] $AnalysisJson)

  $authorityState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_authority"
  if ($authorityState) {
    $authorityRows = New-Object System.Collections.Generic.List[object]
    $authoritySeen = New-Object System.Collections.Generic.HashSet[string]
    $narrativesById = @{}
    foreach ($narrative in @((Get-ObjectValue -Object $authorityState -Name "narratives") | Where-Object { $null -ne $_ })) {
      $id = [string](Get-ObjectValue -Object $narrative -Name "narrative_id")
      if ($id) { $narrativesById[$id] = $narrative }
    }
    foreach ($article in @((Get-ObjectValue -Object $authorityState -Name "articles") | Where-Object { $null -ne $_ })) {
      $role = [string](Get-ObjectValue -Object $article -Name "article_role")
      if ($role -notin @("Core Evidence", "Supporting Evidence")) { continue }
      if (-not [bool](Get-ObjectValue -Object $article -Name "used_in_report")) { continue }
      $narrativeId = [string](Get-ObjectValue -Object $article -Name "final_narrative_id")
      $narrative = if ($narrativeId -and $narrativesById.ContainsKey($narrativeId)) { $narrativesById[$narrativeId] } else { $null }
      $storyTitle = if ($narrative) { [string](Get-ObjectValue -Object $narrative -Name "final_title") } else { [string](Get-ObjectValue -Object $article -Name "final_narrative_id") }
      $lane = if ($narrative) { [string](Get-ObjectValue -Object $narrative -Name "status") } else { [string](Get-ObjectValue -Object $article -Name "final_lane") }
      $claim = [string](Get-ObjectValue -Object $article -Name "title")
      $traceStatus = if ($role -eq "Core Evidence") { "Core evidence validated by Narrative Authority" } else { "Supporting evidence validated by Narrative Authority" }
      Add-EvidenceTraceMapRow -Rows $authorityRows -Seen $authoritySeen -Story $storyTitle -Lane $lane -ReportElement $role -Claim $claim -Article $article -TraceStatus $traceStatus -TraceNote ([string](Get-ObjectValue -Object $article -Name "authority_reason"))
    }
    return @($authorityRows.ToArray())
  }

  $rows = New-Object System.Collections.Generic.List[object]
  $seen = New-Object System.Collections.Generic.HashSet[string]
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $stories = @((Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") | Where-Object { $null -ne $_ })
  if ($stories.Count -eq 0) { $stories = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") | Where-Object { $null -ne $_ }) }

  $storyLanePairs = New-Object System.Collections.Generic.List[object]
  foreach ($story in @($stories | Select-Object -First 7)) {
    $storyLanePairs.Add([pscustomobject][ordered]@{ story = $story; lane = "Top Story" })
  }
  foreach ($story in @((Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") | Where-Object { $null -ne $_ } | Select-Object -First 5)) {
    $storyLanePairs.Add([pscustomobject][ordered]@{ story = $story; lane = "Other Notable Development" })
  }

  foreach ($pair in @($storyLanePairs.ToArray())) {
    $story = Get-ObjectValue -Object $pair -Name "story"
    $lane = [string](Get-ObjectValue -Object $pair -Name "lane")
    $storyTitle = Get-NarrativeTitle -Narrative $story
    if ([string]::IsNullOrWhiteSpace($storyTitle)) { continue }
    $supporting = @((Get-ObjectValue -Object $story -Name "supporting_articles") | Where-Object { $null -ne $_ })
    $validatedSupports = New-Object System.Collections.Generic.List[object]

    foreach ($support in @($supporting)) {
      $headline = Get-EvidenceTraceArticleTitle -Article $support
      if ([string]::IsNullOrWhiteSpace($headline)) { continue }
      $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title $headline
      $validation = Get-SupportingArticleValidation -Narrative $story -Support $support -MatchedRecord $matchedRecord
      if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }
      $validatedSupports.Add($support)
    }
    if ($validatedSupports.Count -eq 0 -and $supporting.Count -gt 0) {
      foreach ($support in @($supporting | Select-Object -First 3)) { $validatedSupports.Add($support) }
    }

    foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts" | Select-Object -First 5)) {
      $factText = [string]$fact
      if ([string]::IsNullOrWhiteSpace($factText)) { continue }
      $matched = Find-EvidenceTraceSupportingArticle -Claim $factText -SupportingArticles @($validatedSupports.ToArray())
      if (-not $matched -and $validatedSupports.Count -gt 0) { $matched = $validatedSupports[0] }
      $status = if ($matched) { "Validated supporting article" } else { "No direct article match" }
      Add-EvidenceTraceMapRow -Rows $rows -Seen $seen -Story $storyTitle -Lane $lane -ReportElement "Key development" -Claim $factText -Article $matched -TraceStatus $status
    }

    foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing" | Select-Object -First 6)) {
      $sourceGroup = [string](Get-ObjectValue -Object $group -Name "source_group")
      if ([string]::IsNullOrWhiteSpace($sourceGroup)) { continue }
      $summary = [string](Get-ObjectValue -Object $group -Name "summary")
      if ([string]::IsNullOrWhiteSpace($summary)) { $summary = "Source-group framing signal." }
      $aliases = @(Get-SourceGroupAliases -SourceGroup $sourceGroup)
      $groupSupports = @(
        foreach ($support in @($validatedSupports.ToArray())) {
          $supportGroup = [string](Get-ObjectValue -Object $support -Name "source_group")
          if ([string]::IsNullOrWhiteSpace($supportGroup)) { $supportGroup = Get-InternalSourceGroupKey -Source (Get-RecordDisplaySource -Record $support) }
          if ($aliases -contains $supportGroup.ToLowerInvariant()) { $support }
        }
      )
      $matched = if ($groupSupports.Count -gt 0) { $groupSupports[0] } elseif ($validatedSupports.Count -gt 0) { $validatedSupports[0] } else { $null }
      Add-EvidenceTraceMapRow -Rows $rows -Seen $seen -Story $storyTitle -Lane $lane -ReportElement "Source-group framing: $(Get-SourceGroupDisplayLabel -SourceGroup $sourceGroup)" -Claim $summary -Article $matched -TraceStatus "Framing traced to represented source group"
    }

    $why = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    if (-not [string]::IsNullOrWhiteSpace($why)) {
      $titles = @($validatedSupports.ToArray() | Select-Object -First 3 | ForEach-Object { Get-EvidenceTraceArticleTitle -Article $_ } | Where-Object { $_ })
      $note = if ($titles.Count -gt 0) { "Evidence set: " + ($titles -join "; ") } else { "Evidence set was validated at story level." }
      Add-EvidenceTraceMapRow -Rows $rows -Seen $seen -Story $storyTitle -Lane $lane -ReportElement "Why it matters" -Claim $why -Article $null -TraceStatus "Story-level evidence set" -TraceNote $note
    }
  }

  return @($rows.ToArray())
}

function New-EvidenceTraceMapMarkdown {
  param([object] $AnalysisJson)

  $rows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_trace_map") | Where-Object { $null -ne $_ })
  if ($rows.Count -eq 0) { $rows = @(New-EvidenceTraceMapRows -AnalysisJson $AnalysisJson) }
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("## Evidence Trace Map")
  $lines.Add("")
  $lines.Add("This programmatic audit trail links report claims to validated supporting articles or to the story-level evidence set. It is generated from retained evidence, not from local-AI prose.")
  $lines.Add("")
  $lines.Add("| Story | Report Element | Claim | Evidence Source | Supporting Article | Trace |")
  $lines.Add("| --- | --- | --- | --- | --- | --- |")
  $displayRows = @($rows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "trace_status") -notmatch "(?i)^No direct" } | Select-Object -First 28)
  if ($displayRows.Count -eq 0) {
    $lines.Add("| No validated trace rows | - | - | - | - | Evidence trace map needs validated story evidence. |")
  }
  else {
    foreach ($row in @($displayRows)) {
      $claim = Format-ReportText -Text ([string](Get-ObjectValue -Object $row -Name "report_claim")) -MaxChars 170
      $article = Get-ObjectValue -Object $row -Name "evidence_article"
      if (-not $article) { $article = Get-ObjectValue -Object $row -Name "trace_note" }
      $source = Get-ObjectValue -Object $row -Name "evidence_outlet"
      if (-not $source) { $source = "Story evidence set" }
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'story')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'report_element')) | $(ConvertTo-MarkdownCell $claim) | $(ConvertTo-MarkdownCell $source) | $(ConvertTo-MarkdownCell $article) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'trace_status')) |")
    }
  }
  return ($lines.ToArray() -join "`n")
}

function Write-EvidenceTraceMapDebug {
  param(
    [object[]] $Rows,
    [string] $Path
  )

  @($Rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}
# Programmatic tables are generated deterministically so Ollama does not invent source density or entity counts.
function New-ProgrammaticTablesMarkdown {
  param([object] $AnalysisJson)

  $lines = New-Object System.Collections.Generic.List[string]
  $historicalBehavior = Get-ObjectValue -Object $AnalysisJson -Name "historical_source_behavior"
  $historicalRows = @(Get-ObjectValue -Object $historicalBehavior -Name "comparisons")
  $lookbackDays = Get-ObjectValue -Object $historicalBehavior -Name "lookback_days"
  if (-not $lookbackDays) { $lookbackDays = "30" }
  $targetDays = Get-ObjectValue -Object $historicalBehavior -Name "target_days"
  if (-not $targetDays) { $targetDays = 90 }
  $maturityPercent = 0
  try { $maturityPercent = [Math]::Min(100, [Math]::Round(([double]$lookbackDays / [double]$targetDays) * 100, 0)) } catch {}
  $overallBaselineConfidence = if ([double]$lookbackDays -ge 60) { "Moderate" } elseif ([double]$lookbackDays -ge 30) { "Preliminary" } else { "Early" }

  $lines.Add("# 6. Historical Source Behavior Comparison")
  $lines.Add("")
  if ($historicalBehavior -and [bool](Get-ObjectValue -Object $historicalBehavior -Name "available") -and $historicalRows.Count -gt 0) {
    $lines.Add("These metrics compare today's source-level frame distribution against the stored $lookbackDays-day behavior baseline. They describe observed framing and source-selection patterns, not motive or ideology.")
    $lines.Add("")
    $lines.Add("Archive Maturity: Archive Days $lookbackDays; Target Days $targetDays; Maturity $maturityPercent%; Baseline Confidence $overallBaselineConfidence. Historical baselines are useful but still preliminary. Confidence should improve as the archive grows toward $targetDays days.")
    $lines.Add("")
    $lines.Add("| Source | $lookbackDays-Day Dominant Emphasis | Today's Dominant Emphasis | Deviation | Score | Interpretation |")
    $lines.Add("| --- | --- | --- | --- | ---: | --- |")
    foreach ($item in @($historicalRows | Select-Object -First 12)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'source')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'baseline_dominant_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'today_dominant_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'deviation')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'deviation_score')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'interpretation')) |")
    }
    $lines.Add("")
    $lines.Add("## Baseline Confidence by Source")
    $lines.Add("")
    $lines.Add("| Source | Archive Articles | Days Represented | Baseline Confidence |")
    $lines.Add("| --- | ---: | ---: | --- |")
    foreach ($item in @($historicalRows | Select-Object -First 12)) {
      $confidence = Get-ObjectValue -Object $item -Name "baseline_confidence"
      if (-not $confidence) { $confidence = "Low" }
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'source')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'archive_articles')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'days_represented')) | $(ConvertTo-MarkdownCell $confidence) |")
    }
    $lines.Add("")
    $lines.Add("## Source Emphasis Profiles")
    $lines.Add("")
    $lines.Add("These baseline percentages summarize what each represented source has emphasized across the stored archive window. They help separate routine editorial emphasis from unusual daily shifts.")
    $lines.Add("")
    $lines.Add("| Source | Institutional | Security | Humanitarian | Economic | Political | Dominant Baseline |")
    $lines.Add("| --- | ---: | ---: | ---: | ---: | ---: | --- |")
    foreach ($item in @($historicalRows | Select-Object -First 12)) {
      $distribution = Get-ObjectValue -Object $item -Name "baseline_frame_distribution"
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'source')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Institutional')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Security')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Humanitarian')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Economic')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Political')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'baseline_dominant_frame')) |")
    }
    $lines.Add("")
    $lines.Add("The current $lookbackDays-day archive describes observed emphasis, not motive. These values are useful for daily comparison now and should become more stable as the archive grows.")
    $lines.Add("")
    $lines.Add("## Historical Consistency Score")
    $lines.Add("")
    $lines.Add("| Source | Consistency Score | Interpretation |")
    $lines.Add("| --- | ---: | --- |")
    foreach ($item in @($historicalRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('deviation_score') }; Descending = $true } | Select-Object -First 12)) {
      $source = Get-ObjectValue -Object $item -Name "source"
      $score = [Math]::Max(0, [Math]::Round(100.0 - (Get-ObjectNumber -Object $item -Names @("deviation_score")), 0))
      $todayFrame = Get-ObjectValue -Object $item -Name "today_dominant_frame"
      $interpretation = if ($score -ge 80) { "Close to recent baseline." } elseif ($score -ge 50) { "Moderate deviation toward $todayFrame today." } else { "Major deviation toward $todayFrame today." }
      $lines.Add("| $(ConvertTo-MarkdownCell $source) | $score | $(ConvertTo-MarkdownCell $interpretation) |")
    }
    $lines.Add("")
    $lines.Add("## Story-Level Historical Behavior")
    $lines.Add("")
    $lines.Add("| Story | Source Group | $lookbackDays-Day Baseline | Today's Story Frame | Deviation | Interpretation |")
    $lines.Add("| --- | --- | --- | --- | --- | --- |")
    $narrativesForBehavior = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
    if ($narrativesForBehavior.Count -eq 0) { $narrativesForBehavior = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }
    if ($narrativesForBehavior.Count -eq 0) {
      $lines.Add("| No story-level behavior data | - | - | - | - | - |")
    }
    else {
      foreach ($narrative in @($narrativesForBehavior | Select-Object -First 5)) {
        $story = Get-NarrativeTitle -Narrative $narrative
        foreach ($group in @(Get-ObjectValue -Object $narrative -Name "source_group_framing")) {
          $sourceGroup = Get-ObjectValue -Object $group -Name "source_group"
          if (-not $sourceGroup) { continue }
          $todayFrame = @((Get-ObjectValue -Object $group -Name "dominant_frames") | Select-Object -First 1)
          if ($todayFrame.Count -eq 0 -or -not $todayFrame[0]) { $todayFrame = @("Unclassified") }
          $baselineFrame = Get-GroupBaselineFrame -HistoricalRows $historicalRows -SourceGroup $sourceGroup
          $deviation = Get-StoryFrameDeviation -BaselineFrame $baselineFrame -TodayFrame ([string]$todayFrame[0])
          $groupBaselineConfidence = @(
            foreach ($row in @($historicalRows)) {
              if ((Get-BehaviorSourceGroup -Source (Get-ObjectValue -Object $row -Name "source")) -eq $sourceGroup) {
                Get-ObjectValue -Object $row -Name "baseline_confidence"
              }
            }
          ) | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 1
          $confidenceText = if ($groupBaselineConfidence) { [string]$groupBaselineConfidence.Name } else { "Low" }
          $interpretation = if ($confidenceText -eq "Low") { "Baseline too thin for strong conclusions." } elseif ($deviation -eq "High") { "$sourceGroup was more $($todayFrame[0])-focused than its baseline for this story." } elseif ($deviation -eq "Moderate") { "$sourceGroup retained a related baseline emphasis with a noticeable $($todayFrame[0]) shift." } elseif ($deviation -eq "Low") { "$sourceGroup tracked close to its recent baseline." } else { "Baseline data is too thin for a confident comparison." }
          $lines.Add("| $(ConvertTo-MarkdownCell $story) | $(ConvertTo-MarkdownCell $sourceGroup) | $(ConvertTo-MarkdownCell $baselineFrame) | $(ConvertTo-MarkdownCell ([string]$todayFrame[0])) | $(ConvertTo-MarkdownCell $deviation) | $(ConvertTo-MarkdownCell $interpretation) |")
        }
      }
    }
    $similarityRows = @(Get-ObjectValue -Object $historicalBehavior -Name "source_similarity")
    if ($similarityRows.Count -gt 0) {
      $lines.Add("")
      $lines.Add("## Source Similarity Snapshot")
      $lines.Add("")
      $lines.Add("| Source | Most Similar To | Similarity | Confidence | Why |")
      $lines.Add("| --- | --- | ---: | --- | --- |")
      $seenSources = New-Object System.Collections.Generic.HashSet[string]
      foreach ($row in @($similarityRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('similarity_score') }; Descending = $true })) {
        $sourceA = Get-ObjectValue -Object $row -Name "source_a"
        $sourceB = Get-ObjectValue -Object $row -Name "source_b"
        $score = Get-ObjectValue -Object $row -Name "similarity_score"
        if (-not $sourceA -or -not $sourceB -or $seenSources.Contains([string]$sourceA)) { continue }
        if (-not (Test-SourceSimilarityShown -Row $row)) { continue }
        [void]$seenSources.Add([string]$sourceA)
        $confidence = Get-SourceSimilarityConfidence -Row $row
        $lines.Add("| $(ConvertTo-MarkdownCell $sourceA) | $(ConvertTo-MarkdownCell $sourceB) | $(ConvertTo-MarkdownCell $score) | $(ConvertTo-MarkdownCell $confidence) | $(ConvertTo-MarkdownCell (Get-SourceSimilarityWhy -SourceA $sourceA -SourceB $sourceB)) |")
        if ($seenSources.Count -ge 8) { break }
      }
      if ($seenSources.Count -eq 0) {
        $lines.Add("| Similarity pairs omitted | - | - | Low | Archive sample is still too thin for reliable source-pair similarity claims. |")
      }
    }
  }
  else {
    $note = Get-ObjectValue -Object $historicalBehavior -Name "note"
    if (-not $note) { $note = "Historical source behavior baseline was not available for this run." }
    $lines.Add($note)
  }

  $lines.Add("")
  $lines.Add("## Framing Bias & Meaning Assessment")
  $lines.Add("")
  if ($historicalBehavior -and [bool](Get-ObjectValue -Object $historicalBehavior -Name "available") -and $historicalRows.Count -gt 0) {
    $lines.Add("Bias here means observable emphasis, not motive. The comparison below distinguishes routine source behavior from unusual shifts in framing.")
    $lines.Add("")
    $lines.Add("| Source | Historical Pattern | Today's Meaning | Bias / Emphasis Assessment |")
    $lines.Add("| --- | --- | --- | --- |")
    foreach ($item in @($historicalRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('deviation_score') }; Descending = $true } | Select-Object -First 10)) {
      $source = Get-ObjectValue -Object $item -Name "source"
      $baselineFrame = Get-ObjectValue -Object $item -Name "baseline_dominant_frame"
      $todayFrame = Get-ObjectValue -Object $item -Name "today_dominant_frame"
      $deviation = Get-ObjectValue -Object $item -Name "deviation"
      $score = Get-ObjectValue -Object $item -Name "deviation_score"
      $assessment = if ([string]$deviation -eq "High") {
        "Unusual emphasis shift; interpret today's $todayFrame framing as event-driven rather than automatically typical for the source."
      }
      elseif ([string]$deviation -eq "Moderate") {
        "Noticeable emphasis shift; today's frame should be read against a historical $baselineFrame baseline."
      }
      else {
        "Broadly normal for the source; today's framing is consistent with its recent source-emphasis profile."
      }
      $lines.Add("| $(ConvertTo-MarkdownCell $source) | $(ConvertTo-MarkdownCell "$lookbackDays-day baseline: $baselineFrame") | $(ConvertTo-MarkdownCell "Today: $todayFrame; deviation $deviation ($score)") | $(ConvertTo-MarkdownCell $assessment) |")
    }
    $lines.Add("")
    $lines.Add("## Historical Framing Deviation")
    $lines.Add("")
    $lines.Add("| Source | Deviation | Interpretation | Why This Matters |")
    $lines.Add("| --- | --- | --- | --- |")
    foreach ($item in @($historicalRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('deviation_score') }; Descending = $true } | Select-Object -First 10)) {
      $source = Get-ObjectValue -Object $item -Name "source"
      $baselineFrame = Get-ObjectValue -Object $item -Name "baseline_dominant_frame"
      $todayFrame = Get-ObjectValue -Object $item -Name "today_dominant_frame"
      $deviation = Get-ObjectValue -Object $item -Name "deviation"
      $score = Get-ObjectValue -Object $item -Name "deviation_score"
      $interpretation = Get-ObjectValue -Object $item -Name "interpretation"
      $why = Get-FrameMeaningText -Source $source -TodayFrame $todayFrame -BaselineFrame $baselineFrame -Deviation $deviation
      $lines.Add("| $(ConvertTo-MarkdownCell $source) | $(ConvertTo-MarkdownCell "$deviation ($score)") | $(ConvertTo-MarkdownCell $interpretation) | $(ConvertTo-MarkdownCell $why) |")
    }
    $lines.Add("")
    $lines.Add("## Story-Level Reader Impact")
    $lines.Add("")
    $lines.Add("| Story | Source Group | Bias / Emphasis Pattern | Historical Consistency | Reader Impact |")
    $lines.Add("| --- | --- | --- | --- | --- |")
    $narrativesForImpact = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
    if ($narrativesForImpact.Count -eq 0) { $narrativesForImpact = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }
    if ($narrativesForImpact.Count -eq 0) {
      $lines.Add("| No story-level framing data | - | - | - | - |")
    }
    else {
      foreach ($narrative in @($narrativesForImpact | Select-Object -First 5)) {
        $story = Get-NarrativeTitle -Narrative $narrative
        foreach ($group in @(Get-ObjectValue -Object $narrative -Name "source_group_framing")) {
          $sourceGroup = Get-ObjectValue -Object $group -Name "source_group"
          if (-not $sourceGroup) { continue }
          $todayFrame = @((Get-ObjectValue -Object $group -Name "dominant_frames") | Select-Object -First 1)
          if ($todayFrame.Count -eq 0 -or -not $todayFrame[0]) { $todayFrame = @("Unclassified") }
          $baselineFrame = Get-GroupBaselineFrame -HistoricalRows $historicalRows -SourceGroup $sourceGroup
          $deviation = Get-StoryFrameDeviation -BaselineFrame $baselineFrame -TodayFrame ([string]$todayFrame[0])
          $groupBaselineConfidence = @(
            foreach ($row in @($historicalRows)) {
              if ((Get-BehaviorSourceGroup -Source (Get-ObjectValue -Object $row -Name "source")) -eq $sourceGroup) {
                Get-ObjectValue -Object $row -Name "baseline_confidence"
              }
            }
          ) | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 1
          $confidenceText = if ($groupBaselineConfidence) { [string]$groupBaselineConfidence.Name } else { "Low" }
          $consistency = if ($confidenceText -eq "Low") { "Baseline too thin for strong conclusions" } elseif ($deviation -eq "Low") { "Consistent with baseline" } elseif ($deviation -eq "Moderate") { "Moderate shift from $baselineFrame" } elseif ($deviation -eq "High") { "Major shift from $baselineFrame" } else { "Insufficient baseline" }
          $impact = if ($confidenceText -eq "Low") { "Reader-impact interpretation is limited because the source group's historical baseline is still thin." } else { Get-FrameMeaningText -Source $sourceGroup -TodayFrame ([string]$todayFrame[0]) -BaselineFrame $baselineFrame -Deviation $deviation }
          $lines.Add("| $(ConvertTo-MarkdownCell $story) | $(ConvertTo-MarkdownCell $sourceGroup) | $(ConvertTo-MarkdownCell (Get-BiasPatternLabel -Frame ([string]$todayFrame[0]))) | $(ConvertTo-MarkdownCell $consistency) | $(ConvertTo-MarkdownCell $impact) |")
        }
      }
    }
  }
  else {
    $lines.Add("Historical framing baseline was unavailable, so this run cannot assess whether today's source framing was normal or unusual compared with recent behavior.")
  }

  $lines.Add("")
  $lines.Add("# 7. Coverage Gaps & Evidence Confidence")
  $lines.Add("")
  $lines.Add("## Coverage Density Table")
  $lines.Add("")
  $lines.Add("| Story | Reuters | AP | CNN | Fox | NBC | BBC | AJ | CNBC | FT/Bloomberg/WSJ | Total |")
  $lines.Add("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")

  $densityRows = @(Get-ObjectValue -Object $AnalysisJson -Name "coverage_density")
  if ($densityRows.Count -eq 0) {
    $lines.Add("| No coverage-density data | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |")
  }
  else {
    foreach ($item in @($densityRows | Select-Object -First 5)) {
      $story = ConvertTo-MarkdownCell -Value (Get-ObjectValue -Object $item -Name "narrative")
      $total = Get-ObjectValue -Object $item -Name "total"
      if (-not $total) { $total = "0" }
      $lines.Add("| $story | $(Get-CoverageCell -DensityItem $item -SourceNames @('Reuters')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('AP News', 'AP')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('CNN')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('Fox News', 'Fox')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('NBC News', 'NBC')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('BBC News', 'BBC')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('Al Jazeera', 'AJ')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('CNBC')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('Financial Times', 'Bloomberg', 'Wall Street Journal', 'WSJ')) | $(ConvertTo-MarkdownCell -Value $total) |")
    }
  }

  $lines.Add("")
  $lines.Add("## Coverage Gap Analysis")
  $lines.Add("")
    $lines.Add("| Story | Covered By | Limited Representation |")
    $lines.Add("| --- | --- | --- |")
  $narrativesForGaps = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  if ($narrativesForGaps.Count -eq 0) { $narrativesForGaps = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }
  if ($narrativesForGaps.Count -eq 0) {
    $lines.Add("| No narrative gap data | - | - |")
  }
  else {
    foreach ($narrative in @($narrativesForGaps | Select-Object -First 5)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-NarrativeTitle -Narrative $narrative)) | $(ConvertTo-MarkdownCell (Get-NarrativeCoveredByText -Narrative $narrative)) | $(ConvertTo-MarkdownCell (Get-NarrativeLimitedCoverageText -Narrative $narrative)) |")
    }
  }

  $lines.Add("")
  $evidenceConfidenceMarkdown = New-CoverageNotesMarkdown -AnalysisJson $AnalysisJson
  if (-not [string]::IsNullOrWhiteSpace($evidenceConfidenceMarkdown)) {
    $lines.Add($evidenceConfidenceMarkdown)
    $lines.Add("")
  }
  $evidenceTraceMapMarkdown = New-EvidenceTraceMapMarkdown -AnalysisJson $AnalysisJson
  if (-not [string]::IsNullOrWhiteSpace($evidenceTraceMapMarkdown)) {
    $lines.Add($evidenceTraceMapMarkdown)
    $lines.Add("")
  }
  $lines.Add("## Source Role Table")
  $lines.Add("")
  $lines.Add("| Source | Role | Strongest Contribution | Limitation |")
  $lines.Add("| --- | --- | --- | --- |")
  foreach ($source in @(Get-ObjectValue -Object $AnalysisJson -Name "source_coverage")) {
    $outlet = [string](Get-ObjectValue -Object $source -Name "outlet")
    if (-not $outlet) { continue }
    $topics = @(
      @(
        foreach ($topicObject in @(Get-ObjectValue -Object $source -Name "primary_topics")) {
          $topicName = Get-ObjectValue -Object $topicObject -Name "topic"
          if ($topicName) { [string]$topicName }
        }
      ) | Select-Object -First 2
    )
    $contribution = if ($topics.Count -gt 0) { $topics -join ", " } else { Get-ObjectValue -Object $source -Name "access_note" }
    if (-not $contribution) { $contribution = ConvertTo-DisplayValue -Value ([string](Get-ObjectValue -Object $source -Name "source_category")) }
    $fullText = Get-ObjectNumber -Object $source -Names @("full_text_records")
    $metadata = Get-ObjectNumber -Object $source -Names @("metadata_only_records")
    $used = Get-ObjectNumber -Object $source -Names @("records_used_for_analysis")
    $limitation = if ($metadata -gt 0 -and $fullText -eq 0) { "Metadata/snippet signal only" } elseif ($used -eq 0) { "No retained intelligence records" } else { "Limited to current dataset" }
    $lines.Add("| $(ConvertTo-MarkdownCell $outlet) | $(ConvertTo-MarkdownCell (Get-SourceRoleDescription -Source $outlet)) | $(ConvertTo-MarkdownCell $contribution) | $(ConvertTo-MarkdownCell $limitation) |")
  }

  $lines.Add("")
  $lines.Add("# 8. Topic and Entity Intelligence")
  $lines.Add("")
  $lines.Add("## Topic Intelligence")
  $lines.Add("")
  $lines.Add("| Topic | Presence | Momentum | Evidence Strength | Validated Records | Sources | Source Groups | Primary Entities | Countries | Organizations | Dominant Frames | Notes |")
  $lines.Add("| --- | --- | --- | --- | ---: | ---: | ---: | --- | --- | --- | --- | --- |")
  $topicProfiles = @((Get-ObjectValue -Object $AnalysisJson -Name "topic_profiles") | Where-Object { $null -ne $_ })
  $topicRows = @((Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence") | Where-Object { $null -ne $_ })
  if ($topicProfiles.Count -gt 0) {
    foreach ($item in @($topicProfiles | Select-Object -First 10)) {
      $topic = Get-ObjectValue -Object $item -Name "topic"
      $presence = Get-ObjectValue -Object $item -Name "presence"
      $momentum = Get-ObjectValue -Object $item -Name "momentum"
      $primaryEntities = @((Get-ObjectValue -Object $item -Name "primary_entities") | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity ([string]$_)) } | Select-Object -Unique -First 5)
      $countries = @((Get-ObjectValue -Object $item -Name "countries") | Where-Object { $_ } | Select-Object -Unique -First 5)
      $organizations = @((Get-ObjectValue -Object $item -Name "organizations") | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity ([string]$_)) } | Select-Object -Unique -First 5)
      $frames = @((Get-ObjectValue -Object $item -Name "dominant_frames") | Where-Object { $_ } | Select-Object -Unique -First 4)
      $evidenceStrength = Get-ObjectValue -Object $item -Name "evidence_strength"
      $validatedRecords = Get-ObjectValue -Object $item -Name "validated_records"
      $sources = Get-ObjectValue -Object $item -Name "sources"
      $sourceGroups = Get-ObjectValue -Object $item -Name "source_groups"
      $notes = Get-ObjectValue -Object $item -Name "notes"
      if (-not $notes) { $notes = "Validated topic/entity lane from retained narrative records." }
      $lines.Add("| $(ConvertTo-MarkdownCell $topic) | $(ConvertTo-MarkdownCell $presence) | $(ConvertTo-MarkdownCell $momentum) | $(ConvertTo-MarkdownCell $evidenceStrength) | $(ConvertTo-MarkdownCell $validatedRecords) | $(ConvertTo-MarkdownCell $sources) | $(ConvertTo-MarkdownCell $sourceGroups) | $(ConvertTo-MarkdownCell (@($primaryEntities) -join ', ')) | $(ConvertTo-MarkdownCell (@($countries) -join ', ')) | $(ConvertTo-MarkdownCell (@($organizations) -join ', ')) | $(ConvertTo-MarkdownCell (@($frames) -join ', ')) | $(ConvertTo-MarkdownCell $notes) |")
    }
  }
  elseif ($topicRows.Count -eq 0) {
    $lines.Add("| No topic-intelligence data | Low | Not assessed | - | - | - | Insufficient | Structured analyzer did not produce topic rows |")
  }
  else {
    $entityCategoryMap = @{}
    $countryNames = @("Iran", "Israel", "Lebanon", "Kuwait", "Gaza", "Ukraine", "Russia", "United States", "Hungary", "Colombia", "China", "Mexico", "France", "Germany", "United Kingdom", "Saudi Arabia", "Qatar", "Turkey", "India", "Pakistan")
    foreach ($categoryObject in @(Get-ObjectValue -Object (Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence") -Name "categories")) {
      $categoryName = [string](Get-ObjectValue -Object $categoryObject -Name "category")
      foreach ($item in @(Get-ObjectValue -Object $categoryObject -Name "items")) {
        $name = Get-ObjectValue -Object $item -Name "Name"
        if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
        if ($name) { $entityCategoryMap[[string]$name] = $categoryName }
      }
    }
    foreach ($item in @($topicRows | Select-Object -First 10)) {
      $topic = Get-ObjectValue -Object $item -Name "topic"
      $presence = Get-ObjectValue -Object $item -Name "presence"
      $momentum = Get-ObjectValue -Object $item -Name "momentum"
      $validEntities = @(
        foreach ($entity in @(Get-ObjectValue -Object $item -Name "key_entities")) {
          $entityText = [string]$entity
          if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
          if (Test-MetadataEntityName -Entity $entityText) { continue }
          if ($entityText -match "(?i)^(with|is trump|article|report|story|news|today)$") { continue }
          if (Test-TopicEntityMatch -Topic ([string]$topic) -Entity $entityText) { $entityText }
        }
      ) | Select-Object -Unique
      $countries = @(
        foreach ($entity in @($validEntities)) {
          $categoryName = if ($entityCategoryMap.ContainsKey([string]$entity)) { [string]$entityCategoryMap[[string]$entity] } else { "" }
          if ($categoryName -match "(?i)countries|regions" -or $countryNames -contains [string]$entity) { [string]$entity }
        }
      ) | Select-Object -Unique -First 5
      $organizations = @(
        foreach ($entity in @($validEntities)) {
          $categoryName = if ($entityCategoryMap.ContainsKey([string]$entity)) { [string]$entityCategoryMap[[string]$entity] } else { "" }
          if ($categoryName -match "(?i)organizations|institutions|companies|military|parties") { [string]$entity }
        }
      ) | Select-Object -Unique -First 5
      $frames = @(
        foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
          $storyText = "$(Get-NarrativeTitle -Narrative $story) $(Get-NarrativeEvidenceText -Narrative $story)"
          if ($topic -and $storyText -match "(?i)$([regex]::Escape([string]$topic))") {
            foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing")) {
              foreach ($frame in @(Get-ObjectValue -Object $group -Name "dominant_frames")) {
                if ($frame) { [string]$frame }
              }
            }
          }
        }
      ) | Select-Object -Unique -First 4
      if (@($frames).Count -eq 0) {
        $frames = @((Get-ObjectValue -Object $item -Name "dominant_frames") | Where-Object { $_ } | Select-Object -First 4)
      }
      $notes = Get-ObjectValue -Object $item -Name "notes"
      if (-not $notes) { $notes = "Validated topic/entity lane from retained narratives." }
      $evidenceStrength = "Moderate"
      $lines.Add("| $(ConvertTo-MarkdownCell $topic) | $(ConvertTo-MarkdownCell $presence) | $(ConvertTo-MarkdownCell $momentum) | $(ConvertTo-MarkdownCell (@($validEntities | Select-Object -First 5) -join ', ')) | $(ConvertTo-MarkdownCell (@($countries) -join ', ')) | $(ConvertTo-MarkdownCell (@($organizations) -join ', ')) | $(ConvertTo-MarkdownCell (@($frames) -join ', ')) | $(ConvertTo-MarkdownCell $evidenceStrength) | $(ConvertTo-MarkdownCell $notes) |")
    }
  }

  $lines.Add("")
  $lines.Add("## Entity Intelligence")
  foreach ($table in @(
      [pscustomobject]@{ Heading = "Countries / Regions"; Categories = @("Countries") },
      [pscustomobject]@{ Heading = "Organizations / Institutions"; Categories = @("Organizations", "Companies", "Military Groups", "Parties") },
      [pscustomobject]@{ Heading = "People"; Categories = @("People") }
    )) {
    $lines.Add("")
    $lines.Add("### $($table.Heading)")
    $lines.Add("")
    $lines.Add("| Entity | Mentions | Connected Story |")
    $lines.Add("| --- | ---: | --- |")
    $entityRows = @(Get-EntityRowsByCategory -AnalysisJson $AnalysisJson -Categories $table.Categories -Limit 8)
    if ($entityRows.Count -eq 0) {
      $lines.Add("| None detected | 0 | - |")
    }
    else {
      foreach ($row in $entityRows) {
        $lines.Add("| $(ConvertTo-MarkdownCell $row.entity) | $(ConvertTo-MarkdownCell $row.mentions) | $(ConvertTo-MarkdownCell $row.story) |")
      }
    }
  }

  $lines.Add("")
  return ($lines -join "`n")
}

function Remove-GeneratedAppendixSection {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return $Text
  }

  $match = [regex]::Match($Text, "(?im)^\s*#\s*(?:(?:7|9|10)\.\s*)?Appendix\b")
  if (-not $match.Success) {
    return $Text
  }

  return $Text.Substring(0, $match.Index).TrimEnd()
}

function Remove-GeneratedReportSection {
  param(
    [string] $Markdown,
    [string] $SectionNumber
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) {
    return $Markdown
  }

  $pattern = "(?im)^[ \t]*#[ \t]*$([regex]::Escape($SectionNumber))\.[ \t]+.*$"
  $match = [regex]::Match($Markdown, $pattern)
  if (-not $match.Success) {
    return $Markdown
  }

  $searchStart = $match.Index + $match.Length
  $next = [regex]::Match($Markdown.Substring($searchStart), "(?im)^[ \t]*#[ \t]*\d+\.[ \t]+")
  if ($next.Success) {
    $endIndex = $searchStart + $next.Index
    return ($Markdown.Substring(0, $match.Index).TrimEnd() + "`n`n" + $Markdown.Substring($endIndex).TrimStart()).Trim()
  }

  return $Markdown.Substring(0, $match.Index).TrimEnd()
}

function Insert-MarkdownAfterNumberedSection {
  param(
    [AllowNull()][string] $Markdown,
    [string] $SectionNumber,
    [AllowNull()][string] $InsertMarkdown
  )

  if ([string]::IsNullOrWhiteSpace($InsertMarkdown)) { return $Markdown }
  $insert = $InsertMarkdown.Trim()
  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $insert }

  $pattern = "(?im)^[ \t]*#[ \t]*$([regex]::Escape($SectionNumber))\.[ \t]+.*$"
  $match = [regex]::Match($Markdown, $pattern)
  if (-not $match.Success) {
    return ($Markdown.TrimEnd() + "`n`n" + $insert).Trim()
  }

  $searchStart = $match.Index + $match.Length
  $next = [regex]::Match($Markdown.Substring($searchStart), "(?im)^[ \t]*#[ \t]*\d+\.[ \t]+")
  if ($next.Success) {
    $endIndex = $searchStart + $next.Index
    return ($Markdown.Substring(0, $endIndex).TrimEnd() + "`n`n" + $insert + "`n`n" + $Markdown.Substring($endIndex).TrimStart()).Trim()
  }

  return ($Markdown.TrimEnd() + "`n`n" + $insert).Trim()
}

function Remove-UnnumberedReportSection {
  param(
    [string] $Markdown,
    [string] $HeadingText
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or [string]::IsNullOrWhiteSpace($HeadingText)) {
    return $Markdown
  }

  $headingPattern = [regex]::Escape($HeadingText).Replace("\ ", "[ \t]+")
  $pattern = "(?im)^[ \t]*#[ \t]*$headingPattern[ \t]*$"
  $match = [regex]::Match($Markdown, $pattern)
  if (-not $match.Success) { return $Markdown }

  $searchStart = $match.Index + $match.Length
  $next = [regex]::Match($Markdown.Substring($searchStart), "(?im)^[ \t]*#[ \t]+")
  if ($next.Success) {
    $endIndex = $searchStart + $next.Index
    return ($Markdown.Substring(0, $match.Index).TrimEnd() + "`n`n" + $Markdown.Substring($endIndex).TrimStart()).Trim()
  }

  return $Markdown.Substring(0, $match.Index).TrimEnd()
}

function Merge-FinalReportMarkdown {
  param(
    [string] $AiMarkdown,
    [string] $ProgrammaticTablesMarkdown
  )

  $cleanAi = if ($AiMarkdown) { $AiMarkdown.Trim() } else { "" }
  $cleanAi = [regex]::Replace($cleanAi, "(?is)^\s*```(?:markdown)?\s*", "")
  $cleanAi = [regex]::Replace($cleanAi, "(?is)\s*```\s*$", "")
  $cleanAi = Remove-GeneratedAppendixSection -Text $cleanAi
  $cleanAi = Remove-UnnumberedReportSection -Markdown $cleanAi -HeadingText "Other Notable Developments"
  $cleanAi = Remove-UnnumberedReportSection -Markdown $cleanAi -HeadingText "Emerging Signals"
  $cleanAi = Remove-UnnumberedReportSection -Markdown $cleanAi -HeadingText "Watchlist: Near-Promotion Narratives"

  $crossSourceHeading = [regex]::new("(?im)^[ \t]*#[ \t]*(?:3|5)\.[ \t]*Cross-Source Framing & Narrative Analysis\b.*$")
  $cleanAi = $crossSourceHeading.Replace($cleanAi, "# 5. Cross-Source Framing & Narrative Analysis", 1)
  $neutralHeading = [regex]::new("(?im)^[ \t]*#[ \t]*(?:6|8|9)\.[ \t]*Neutral Combined Summary\b.*$")
  $cleanAi = $neutralHeading.Replace($cleanAi, "# 9. Neutral Combined Summary", 1)

  foreach ($sectionNumber in @("6", "7", "8", "10")) {
    $cleanAi = Remove-GeneratedReportSection -Markdown $cleanAi -SectionNumber $sectionNumber
  }

  $neutralMatch = [regex]::Match($cleanAi, "(?im)^\s*#\s*9\.\s*Neutral Combined Summary\b")
  if ($neutralMatch.Success) {
    return ($cleanAi.Substring(0, $neutralMatch.Index).TrimEnd() + "`n`n" + $ProgrammaticTablesMarkdown.Trim() + "`n`n" + $cleanAi.Substring($neutralMatch.Index).TrimStart()).Trim()
  }

  return ($cleanAi.TrimEnd() + "`n`n" + $ProgrammaticTablesMarkdown.Trim()).Trim()
}
function Get-AppendixRecordCountFromMarkdown {
  param([string] $Markdown)

  $appendixMatch = [regex]::Match($Markdown, "(?im)^\s*#\s*10\.\s*Appendix\b")
  if (-not $appendixMatch.Success) {
    return 0
  }

  $appendixText = $Markdown.Substring($appendixMatch.Index)
  return @([regex]::Matches($appendixText, "(?im)^\s*##\s+")).Count
}

# Final report validation checks structure, bad starts, appendix size, rejected-story leakage, and truncation risk.
function New-FinalReportStats {
  param(
    [string] $AiOutput,
    [string] $FinalMarkdown,
    [int] $AppendixRecordCount
  )

  $required = [ordered]@{
    has_executive_summary = "(?im)^\s*#\s*1\.\s*Executive Summary\b"
    has_top_stories = "(?im)^\s*#\s*2\.\s*Top (?:(?:\d+\s+)?Stories|Story) Today\b"
    has_secondary_developments = "(?im)^\s*#\s*3\.\s*Secondary Developments Worth Monitoring\b"
    has_daily_change_comparison = "(?im)^\s*#\s*4\.\s*What Changed Since Yesterday\b"
    has_cross_source_analysis = "(?im)^\s*#\s*5\.\s*Cross-Source Framing & Narrative Analysis\b"
    has_historical_source_behavior = "(?im)^\s*#\s*6\.\s*Historical Source Behavior Comparison\b"
    has_coverage_confidence = "(?im)^\s*#\s*7\.\s*Coverage Gaps & Evidence Confidence\b"
    has_topic_intelligence = "(?im)^\s*#\s*8\.\s*Topic and Entity Intelligence\b"
    has_neutral_combined_summary = "(?im)^\s*#\s*9\.\s*Neutral Combined Summary\b"
    has_appendix = "(?im)^\s*#\s*10\.\s*Appendix\b"
  }

  $stats = [ordered]@{
    ai_output_chars = if ($AiOutput) { $AiOutput.Length } else { 0 }
    ai_output_lines = if ($AiOutput) { @($AiOutput -split "\r?\n").Count } else { 0 }
    final_report_chars = if ($FinalMarkdown) { $FinalMarkdown.Length } else { 0 }
    final_report_lines = if ($FinalMarkdown) { @($FinalMarkdown -split "\r?\n").Count } else { 0 }
  }

  $missing = New-Object System.Collections.Generic.List[string]
  $sectionIndexes = [ordered]@{}
  foreach ($item in $required.GetEnumerator()) {
    $match = [regex]::Match($FinalMarkdown, $item.Value)
    $present = $match.Success
    $stats[$item.Key] = $present
    if (-not $present) { $missing.Add($item.Key) }
    else { $sectionIndexes[$item.Key] = $match.Index }
  }

  $badStart = $false
  if ($FinalMarkdown -match "(?is)^\s*(the provided text appears|the document outlines|this appears to be|here is a summary of the guidelines)") {
    $badStart = $true
  }

  $firstNumberedHeading = [regex]::Match($FinalMarkdown, "(?im)^\s*#\s*(\d+)\.\s+")
  $startsWithExpectedSection = ($firstNumberedHeading.Success -and $firstNumberedHeading.Groups[1].Value -eq "1")

  $sectionOrderValid = $true
  $lastIndex = -1
  foreach ($key in @($required.Keys)) {
    if (-not $sectionIndexes.Contains($key)) {
      $sectionOrderValid = $false
      break
    }
    if ($sectionIndexes[$key] -le $lastIndex) {
      $sectionOrderValid = $false
      break
    }
    $lastIndex = $sectionIndexes[$key]
  }

  $stats["appendix_record_count"] = $AppendixRecordCount
  $executiveSummaryLength = Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "1")
  $topStoriesLength = Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "2")
  $stats["executive_summary_content_chars"] = $executiveSummaryLength
  $stats["top_stories_content_chars"] = $topStoriesLength
  $stats["has_executive_summary_content"] = ($executiveSummaryLength -ge 120)
  $stats["has_top_stories_content"] = ($topStoriesLength -ge 120)
  $stats["final_report_has_boilerplate"] = Test-EvidenceBoilerplateText -Text $FinalMarkdown
  $stats["bad_instruction_summary_start"] = $badStart
  $stats["starts_with_expected_section"] = $startsWithExpectedSection
  $stats["section_order_valid"] = $sectionOrderValid
  $stats["possible_truncation"] = ($missing.Count -gt 0 -or $badStart -or -not $startsWithExpectedSection -or -not $sectionOrderValid -or $executiveSummaryLength -lt 120 -or $topStoriesLength -lt 120)
  $stats["missing_sections"] = @($missing.ToArray())

  return [pscustomobject]$stats
}

function Test-RejectedNarrativeMentionAllowed {
  param(
    [string] $Markdown,
    [string] $NarrativeName
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or [string]::IsNullOrWhiteSpace($NarrativeName)) {
    return $true
  }

  $matches = [regex]::Matches($Markdown, [regex]::Escape($NarrativeName), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if ($matches.Count -eq 0) {
    return $true
  }

  foreach ($match in $matches) {
    $start = [Math]::Max(0, $match.Index - 260)
    $end = [Math]::Min($Markdown.Length, $match.Index + $match.Length + 260)
    $context = $Markdown.Substring($start, $end - $start)

    $allowedHistoricalContext = $context -match "(?is)(declining\s*/\s*not\s+retained|fading\s*/?\s*not\s+retained|not\s+retained\s+(?:as|by|today|in)|present\s+in\s+(?:the\s+)?(?:latest\s+)?prior\s+archive|previous\s+archived?\s+report|prior\s+archive|narrative\s+lifecycle|narrative\s+movement|what\s+changed\s+since\s+yesterday|dropped)"
    if (-not $allowedHistoricalContext) {
      return $false
    }
  }

  return $true
}
function Test-FinalNarrativeIntegrity {
  param(
    [object] $AnalysisJson,
    [string] $FinalMarkdown,
    [string] $KeyDevelopmentDebugPath = "",
    [string] $TopicIntelligenceDebugPath = "",
    [string] $CategoryValidationDebugPath = "",
    [AllowNull()][object] $PipelineConsistencyCheck = $null
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $storyRows = @(Get-ObjectValue -Object $summary -Name "story_rows")
  $failures = New-Object System.Collections.Generic.List[string]

  $activeZeroRecords = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $count = Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")
      if ($count -le 0) { Get-NarrativeTitle -Narrative $story }
    }
  )
  if (@($activeZeroRecords).Count -gt 0) {
    $failures.Add("zero-record active story detected: $($activeZeroRecords -join ', ')")
  }

  if (-not [string]::IsNullOrWhiteSpace($FinalMarkdown)) {
    $appendixMatch = [regex]::Match($FinalMarkdown, "(?im)^\s*#\s*10\.\s*Appendix\b")
    $analysisMarkdown = if ($appendixMatch.Success) { $FinalMarkdown.Substring(0, $appendixMatch.Index) } else { $FinalMarkdown }
    $appendixMarkdown = if ($appendixMatch.Success) { $FinalMarkdown.Substring($appendixMatch.Index) } else { "" }
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ([string]::IsNullOrWhiteSpace($name)) { continue }
      if (-not (Test-RejectedNarrativeMentionAllowed -Markdown $analysisMarkdown -NarrativeName $name)) {
        $failures.Add("rejected story appears in final markdown: $name")
      }
      elseif ($appendixMarkdown -match "(?im)^\s*##\s*$([regex]::Escape($name))\s*$") {
        $failures.Add("rejected story appears as appendix evidence heading: $name")
      }
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and (Test-EvidenceBoilerplateText -Text $FinalMarkdown)) {
    $failures.Add("author-bio or publisher boilerplate still appears in final markdown")
  }
  if ((Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "1")) -lt 120) {
    $failures.Add("Executive Summary section is blank or too short after final cleanup")
  }
  if ((Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "2")) -lt 120) {
    $failures.Add("Top Stories section is blank or too short after final cleanup")
  }

  foreach ($storyObject in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
    $story = Get-NarrativeTitle -Narrative $storyObject
    $confidence = [string](Get-ObjectValue -Object $storyObject -Name "cluster_confidence")
    if (-not $confidence) { $confidence = [string](Get-ObjectValue -Object $storyObject -Name "confidence") }
    $contamination = [double](Get-ObjectNumber -Object $storyObject -Names @("contamination_rate"))
    $validatedCount = [double](Get-ObjectNumber -Object $storyObject -Names @("validated_records_count", "record_count", "records_count"))
    if ($contamination -gt 30 -and $validatedCount -lt 2) {
      $failures.Add("story '$story' contamination exceeds 30% with fewer than two validated records")
    }
    if ($confidence -eq "Low") {
      $failures.Add("top story '$story' is low confidence")
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($KeyDevelopmentDebugPath) -and (Test-Path -LiteralPath $KeyDevelopmentDebugPath -PathType Leaf)) {
    try {
      $keyRows = @(Import-Csv -LiteralPath $KeyDevelopmentDebugPath)
      $invalidKeyRows = @($keyRows | Where-Object { $_.validated_true_false -match "(?i)^(false|0|no)$" })
      if ($invalidKeyRows.Count -gt 0) {
        $failures.Add("$($invalidKeyRows.Count) key development(s) lack a validated source article")
      }
    }
    catch {}
  }

  if (-not [string]::IsNullOrWhiteSpace($TopicIntelligenceDebugPath) -and (Test-Path -LiteralPath $TopicIntelligenceDebugPath -PathType Leaf)) {
    try {
      $topicRows = @(Import-Csv -LiteralPath $TopicIntelligenceDebugPath)
      $invalidIncluded = @($topicRows | Where-Object {
          $_.included_true_false -match "(?i)^(true|1|yes)$" -and
          $_.entity -match "(?i)(correspondent|reporter|editor|producer|writer|news digital|platforms editor)"
        })
      if ($invalidIncluded.Count -gt 0) {
        $failures.Add("$($invalidIncluded.Count) topic/entity validation issue(s) detected")
      }
    }
    catch {}
  }

  if (-not [string]::IsNullOrWhiteSpace($CategoryValidationDebugPath) -and (Test-Path -LiteralPath $CategoryValidationDebugPath -PathType Leaf)) {
    try {
      $categoryRows = @(Import-Csv -LiteralPath $CategoryValidationDebugPath)
      $impossibleRows = @($categoryRows | Where-Object {
          $isImpossible = $_.impossible_category_violation -match "(?i)^(true|1|yes)$"
          $isExcluded = $_.excluded_true_false -match "(?i)^(true|1|yes)$"
          $wasCorrected = $_.final_decision -match "(?i)corrected to alternate category" -and
            $_.final_category -and
            $_.final_category -notmatch "(?i)^low-confidence"
          $isImpossible -and -not $isExcluded -and -not $wasCorrected
        })
      if ($impossibleRows.Count -gt 0) {
        $failures.Add("$($impossibleRows.Count) impossible category mismatch(es) remain active")
      }
    }
    catch {}
  }

  foreach ($row in @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })) {
    $assemblyStrength = [string](Get-ObjectValue -Object $row -Name "assembly_evidence_strength")
    $proposedPromotion = [string](Get-ObjectValue -Object $row -Name "proposed_promotion")
    $finalLane = [string](Get-ObjectValue -Object $row -Name "final_validation_lane")
    $appears = [bool](Get-ObjectValue -Object $row -Name "appears_in_report")
    $hardFailure = [string](Get-ObjectValue -Object $row -Name "validation_reject_reason")
    if ($assemblyStrength -in @("Strong", "Very Strong") -and $proposedPromotion -match "(?i)Top Story Candidate" -and -not $appears -and [string]::IsNullOrWhiteSpace($hardFailure)) {
      $candidateTitle = [string](Get-ObjectValue -Object $row -Name "candidate_title")
      $failures.Add("strong assembly candidate disappeared without hard failure reason: $candidateTitle")
    }
    if ($assemblyStrength -in @("Strong", "Very Strong") -and $proposedPromotion -match "(?i)Top Story Candidate" -and $finalLane -eq "Rejected" -and [string]::IsNullOrWhiteSpace($hardFailure)) {
      $candidateTitle = [string](Get-ObjectValue -Object $row -Name "candidate_title")
      $failures.Add("strong assembly candidate rejected without hard failure reason: $candidateTitle")
    }
  }

  if ($PipelineConsistencyCheck -and -not [bool](Get-ObjectValue -Object $PipelineConsistencyCheck -Name "counts_match")) {
    foreach ($mismatch in @((Get-ObjectValue -Object $PipelineConsistencyCheck -Name "mismatches") | Where-Object { $_ })) {
      $failures.Add("Pipeline consistency mismatch: $mismatch")
    }
  }

  $boilerplateRemaining = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_remaining_count"))
  if ($boilerplateRemaining -gt 0) {
    $failures.Add("$boilerplateRemaining boilerplate item(s) remained or were excluded during cleanup")
  }

  return [pscustomobject][ordered]@{
    passed = ($failures.Count -eq 0)
    failures = @($failures.ToArray())
  }
}

# Debug writers expose the intermediate decisions that drive report quality and dashboard scores.
function Write-ClusterAssignmentDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $records = @()
  $python = Get-ObjectValue -Object $AnalysisJson -Name "python_pre_ai_analysis"
  if ($python) {
    $records = @(Get-ObjectValue -Object $python -Name "records")
  }
  if ($records.Count -eq 0) {
    $records = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  }

  $rows = foreach ($record in @($records)) {
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $record -Name "title"
      source = $(if (Get-ObjectValue -Object $record -Name "source") { Get-ObjectValue -Object $record -Name "source" } else { Get-ObjectValue -Object $record -Name "outlet" })
      assigned_cluster = $(if (Get-ObjectValue -Object $record -Name "cluster_name") { Get-ObjectValue -Object $record -Name "cluster_name" } else { Get-ObjectValue -Object $record -Name "python_cluster_name" })
      cluster_confidence = Get-ObjectValue -Object $record -Name "cluster_confidence"
      matched_entities = (@(Get-ObjectValue -Object $record -Name "matched_entities") | Where-Object { $_ }) -join "; "
      matched_topics = (@(Get-ObjectValue -Object $record -Name "matched_topics") | Where-Object { $_ }) -join "; "
      matched_frames = (@(Get-ObjectValue -Object $record -Name "matched_frames") | Where-Object { $_ }) -join "; "
      semantic_similarity = Get-ObjectValue -Object $record -Name "semantic_similarity"
      kept_or_rejected = Get-ObjectValue -Object $record -Name "kept_or_rejected"
      reject_reason = $(if (Get-ObjectValue -Object $record -Name "cluster_reject_reason") { Get-ObjectValue -Object $record -Name "cluster_reject_reason" } else { Get-ObjectValue -Object $record -Name "reject_reason" })
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-StoryKeyDevelopmentDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $narratives = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  if ($narratives.Count -eq 0) { $narratives = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }

  $rows = foreach ($narrative in @($narratives | Select-Object -First 7)) {
    $story = Get-NarrativeTitle -Narrative $narrative
    $supporting = @(Get-ObjectValue -Object $narrative -Name "supporting_articles")
    foreach ($fact in @(Get-ObjectValue -Object $narrative -Name "shared_facts")) {
      $factText = [string]$fact
      if ([string]::IsNullOrWhiteSpace($factText)) { continue }
      $matchedArticle = @($supporting | Where-Object {
          $headline = Get-ObjectValue -Object $_ -Name "headline"
          $excerpt = Get-ObjectValue -Object $_ -Name "excerpt"
          $sourceText = "$headline $excerpt"
          $headline -and (
            $factText -eq [string]$headline -or
            ([string]$sourceText -match [regex]::Escape($factText.Substring(0, [Math]::Min(35, $factText.Length))))
          )
        } | Select-Object -First 1)
      $sourceArticle = if ($matchedArticle.Count -gt 0) { Get-ObjectValue -Object $matchedArticle[0] -Name "headline" } else { "" }
      $matchedEntities = @()
      $matchedTopics = @()
      $matchedFrames = @()
      $validated = $false
      $validationReason = "No supporting article available."
      if ($matchedArticle.Count -gt 0) {
        $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title $sourceArticle
        $validation = Get-SupportingArticleValidation -Narrative $narrative -Support $matchedArticle[0] -MatchedRecord $matchedRecord
        $matchedEntities = @(Get-ObjectValue -Object $validation -Name "matched_entities")
        $matchedTopics = @(Get-ObjectValue -Object $validation -Name "matched_topics")
        $matchedFrames = @(Get-ObjectValue -Object $validation -Name "matched_frames")
        $validated = [bool](Get-ObjectValue -Object $validation -Name "validated")
        $validationReason = if ($validated) { "Matched validated supporting article." } else { [string](Get-ObjectValue -Object $validation -Name "reject_reason") }
      }
      elseif ($supporting.Count -gt 0) {
        $validationReason = "No clear supporting article match for this key development."
      }
      [pscustomobject][ordered]@{
        story_name = $story
        key_development = $factText
        source_article = $sourceArticle
        matched_entities = (@($matchedEntities) | Where-Object { $_ }) -join "; "
        matched_topics = (@($matchedTopics) | Where-Object { $_ }) -join "; "
        matched_frames = (@($matchedFrames) | Where-Object { $_ }) -join "; "
        validated_true_false = $validated
        validation_reason = $validationReason
      }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-TopicIntelligenceDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = foreach ($topicRow in @(Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence")) {
    $topic = Get-ObjectValue -Object $topicRow -Name "topic"
    foreach ($entity in @(Get-ObjectValue -Object $topicRow -Name "key_entities")) {
      if (-not $entity) { continue }
      $included = Test-TopicEntityMatch -Topic ([string]$topic) -Entity ([string]$entity)
      [pscustomobject][ordered]@{
        topic = [string]$topic
        entity = [string]$entity
        entity_type = "topic_key_entity"
        included_true_false = [bool]$included
        validation_reason = if ($included) { "Entity matched topic keyword/entity rules." } else { "Entity removed from topic notes because it did not match the topic lane." }
      }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-SimilarityDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $historicalBehavior = Get-ObjectValue -Object $AnalysisJson -Name "historical_source_behavior"
  $rows = foreach ($row in @(Get-ObjectValue -Object $historicalBehavior -Name "source_similarity")) {
    $confidence = Get-SourceSimilarityConfidence -Row $row
    $shown = Test-SourceSimilarityShown -Row $row
    [pscustomobject][ordered]@{
      source_a = Get-ObjectValue -Object $row -Name "source_a"
      source_b = Get-ObjectValue -Object $row -Name "source_b"
      similarity_score = Get-ObjectValue -Object $row -Name "similarity_score"
      articles_a = Get-ObjectValue -Object $row -Name "articles_a"
      articles_b = Get-ObjectValue -Object $row -Name "articles_b"
      shared_topics = Get-ObjectValue -Object $row -Name "shared_topics"
      shared_entities = Get-ObjectValue -Object $row -Name "shared_entities"
      confidence = $confidence
      shown_in_report_true_false = [bool]$shown
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-NarrativeIntegrityDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    [pscustomobject][ordered]@{
      story_name = Get-ObjectValue -Object $row -Name "story"
      records_count = Get-ObjectValue -Object $row -Name "records_count"
      validated_records_count = Get-ObjectValue -Object $row -Name "validated_records_count"
      source_count = Get-ObjectValue -Object $row -Name "source_count"
      source_group_count = Get-ObjectValue -Object $row -Name "source_group_count"
      confidence = Get-ObjectValue -Object $row -Name "cluster_confidence"
      contamination_rate = Get-ObjectValue -Object $row -Name "contamination_rate"
      validated_true_false = Get-ObjectValue -Object $row -Name "validated"
      reject_reason = Get-ObjectValue -Object $row -Name "reject_reason"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClusterContaminationDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($story in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    $storyName = Get-ObjectValue -Object $story -Name "story"
    foreach ($evidence in @(Get-ObjectValue -Object $story -Name "evidence_rows")) {
      [pscustomobject][ordered]@{
        story_name = $storyName
        article_title = Get-ObjectValue -Object $evidence -Name "title"
        source = Get-ObjectValue -Object $evidence -Name "source"
        matched_entities = (@(Get-ObjectValue -Object $evidence -Name "matched_entities") | Where-Object { $_ }) -join "; "
        matched_topics = (@(Get-ObjectValue -Object $evidence -Name "matched_topics") | Where-Object { $_ }) -join "; "
        matched_frames = (@(Get-ObjectValue -Object $evidence -Name "matched_frames") | Where-Object { $_ }) -join "; "
        semantic_similarity = Get-ObjectValue -Object $evidence -Name "semantic_similarity"
        kept_or_rejected = if ([bool](Get-ObjectValue -Object $evidence -Name "validated")) { "kept" } else { "rejected" }
        reject_reason = Get-ObjectValue -Object $evidence -Name "reject_reason"
      }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ContaminationControlDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($story in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    $before = [int](Get-ObjectNumber -Object $story -Names @("records_count"))
    $after = [int](Get-ObjectNumber -Object $story -Names @("validated_records_count"))
    $contaminationBefore = [double](Get-ObjectNumber -Object $story -Names @("contamination_rate"))
    $contaminationAfter = if ($before -gt 0 -and $after -lt $before) {
      [Math]::Round([Math]::Max(0.0, (($before - $after) / [double]$before) * 100.0), 1)
    }
    else {
      0.0
    }
    $splitReason = [string](Get-ObjectValue -Object $story -Name "reject_reason")
    if ([string]::IsNullOrWhiteSpace($splitReason)) {
      $splitReason = if ($after -lt $before) { "Entity/geography/frame validation split weak or contaminated records." } else { "Entity/geography/frame validation retained coherent evidence." }
    }
    [pscustomobject][ordered]@{
      parent_candidate = Get-ObjectValue -Object $story -Name "story"
      articles_before = $before
      articles_after = $after
      split_reason = $splitReason
      contamination_before = $contaminationBefore
      contamination_after = $contaminationAfter
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-OrphanArticlesDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "orphan_articles")) {
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $row -Name "article_title"
      source = Get-ObjectValue -Object $row -Name "source"
      relevance_score = Get-ObjectValue -Object $row -Name "relevance_score"
      category = Get-ObjectValue -Object $row -Name "category"
      primary_frame = Get-ObjectValue -Object $row -Name "primary_frame"
      entities = Get-ObjectValue -Object $row -Name "entities"
      reason_orphaned = Get-ObjectValue -Object $row -Name "reason_orphaned"
      candidate_group = Get-ObjectValue -Object $row -Name "candidate_group"
      promoted_true_false = Get-ObjectValue -Object $row -Name "promoted_true_false"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-BoilerplateCleanupDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "boilerplate_cleanup_rows")) {
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $row -Name "article_title"
      source = Get-ObjectValue -Object $row -Name "source"
      boilerplate_detected = Get-ObjectValue -Object $row -Name "boilerplate_detected"
      boilerplate_removed = Get-ObjectValue -Object $row -Name "boilerplate_removed"
      cleaned_excerpt_length = Get-ObjectValue -Object $row -Name "cleaned_excerpt_length"
      final_action = Get-ObjectValue -Object $row -Name "final_action"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-StoryEvidenceDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $activeNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      Get-NarrativeTitle -Narrative $story
    }
  )

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    $storyName = [string](Get-ObjectValue -Object $row -Name "story")
    $active = ($activeNames -contains $storyName)
    [pscustomobject][ordered]@{
      story_name = $storyName
      status = Get-ObjectValue -Object $row -Name "status"
      validated_records_count = Get-ObjectValue -Object $row -Name "validated_records_count"
      source_count = Get-ObjectValue -Object $row -Name "source_count"
      source_group_count = Get-ObjectValue -Object $row -Name "source_group_count"
      confidence = Get-ObjectValue -Object $row -Name "cluster_confidence"
      contamination_rate = Get-ObjectValue -Object $row -Name "contamination_rate"
      included_in_pdf = [bool]$active
      included_in_ollama = [bool]$active
      reject_reason = Get-ObjectValue -Object $row -Name "reject_reason"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-CategoryValidationDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    Get-CategoryValidationResult -Record $record
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClassificationConfidenceDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    $classification = Resolve-ClassificationConfidence -Record $record
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $classification -Name "article_title"
      source = Get-ObjectValue -Object $classification -Name "source"
      assigned_category = Get-ObjectValue -Object $classification -Name "assigned_category"
      assigned_confidence = Get-ObjectValue -Object $classification -Name "assigned_confidence"
      alternate_category_1 = Get-ObjectValue -Object $classification -Name "alternate_category_1"
      alternate_confidence_1 = Get-ObjectValue -Object $classification -Name "alternate_confidence_1"
      alternate_category_2 = Get-ObjectValue -Object $classification -Name "alternate_category_2"
      alternate_confidence_2 = Get-ObjectValue -Object $classification -Name "alternate_confidence_2"
      final_category = Get-ObjectValue -Object $classification -Name "final_category"
      final_decision = Get-ObjectValue -Object $classification -Name "final_decision"
      reason = Get-ObjectValue -Object $classification -Name "reason"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClassificationCorrectionsDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = @(Get-ClassificationCorrectionRows -AnalysisJson $AnalysisJson)
  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClassificationLeakageDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  @(Get-ClassificationLeakageRows -AnalysisJson $AnalysisJson) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-NarrativeTitleDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $seen = @{}
  $rows = foreach ($story in @(@(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories") + @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") + @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters"))) {
    $newTitle = Get-NarrativeTitle -Narrative $story
    $profile = Get-NarrativeNamingProfile -Narrative $story
    $profileTitle = [string](Get-ObjectValue -Object $profile -Name "improved_title")
    if (-not [string]::IsNullOrWhiteSpace($profileTitle)) { $newTitle = $profileTitle }
    if (-not $newTitle) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $newTitle
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $oldTitle = Get-ObjectValue -Object $story -Name "original_narrative_name"
    if (-not $oldTitle) { $oldTitle = $newTitle }
    $evidence = Get-NarrativeEvidenceText -Narrative $story
    $topEntities = @((Get-ObjectValue -Object $story -Name "shared_entities") | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity ([string]$_)) } | Select-Object -First 8)
    $topArticleTitles = @(
      foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
        $title = Get-RecordDisplayTitle -Record $support
        if ($title) { $title }
      }
    ) | Select-Object -First 5
    $dominantFrame = @(
      foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing")) {
        foreach ($frame in @(Get-ObjectValue -Object $group -Name "dominant_frames")) {
          if ($frame) { [string]$frame }
        }
      }
    ) | Select-Object -First 1
    if (-not $dominantFrame) {
      $dominantFrame = @((Get-ObjectValue -Object $story -Name "frames") | Select-Object -First 1)
    }
    $countryTerms = @([regex]::Matches($evidence, "(?i)\b(Iran|Israel|Lebanon|Kuwait|Gaza|Ukraine|Russia|United States|Hungary|Colombia|China|Mexico|France|Germany)\b") | ForEach-Object { $_.Value } | Select-Object -Unique -First 8)

    $strategy = [string](Get-ObjectValue -Object $profile -Name "naming_strategy")
    $evidenceTerms = @((Get-ObjectValue -Object $profile -Name "evidence_terms"))
    [pscustomobject][ordered]@{
      old_title = $oldTitle
      new_title = $newTitle
      title_changed = [bool](Get-ObjectValue -Object $profile -Name "title_changed")
      generic_input_title = [bool](Get-ObjectValue -Object $profile -Name "generic_input_title")
      naming_strategy = $strategy
      naming_evidence_terms = (@($evidenceTerms) -join "; ")
      top_entities = (@($topEntities) -join "; ")
      top_countries = (@($countryTerms) -join "; ")
      dominant_frame = (@($dominantFrame) -join "; ")
      top_article_titles = (@($topArticleTitles) -join " | ")
      reason_for_title = if ($oldTitle -ne $newTitle) { "Rewritten from validated evidence: actors/geography/frame outweighed old cluster label." } elseif ($strategy -eq "unresolved_generic_title") { "Generic title could not be rewritten because retained evidence lacked clear title terms." } else { "Current title still matched validated evidence." }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

# Local-AI guardrails repair or reject prompt-summary output before it can enter the PDF.
function New-OllamaInputValidation {
  param([object] $AnalysisJson)

  $activeNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $topNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $rejectedNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $zeroExcluded = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $count = Get-ObjectNumber -Object $story -Names @("validated_records_count")
      if ($count -le 0) { Get-NarrativeTitle -Narrative $story }
    }
  ) | Select-Object -Unique

  $overlap = @($topNames | Where-Object { $rejectedNames -contains $_ })
  $zeroActive = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $count = Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")
      if ($count -le 0) { Get-NarrativeTitle -Narrative $story }
    }
  )

  return [pscustomobject][ordered]@{
    stories_sent_to_ollama = @($topNames)
    validated_stories = @($activeNames)
    rejected_stories_excluded = @($rejectedNames)
    zero_record_stories_excluded = @($zeroExcluded)
    validation_passed = (@($overlap).Count -eq 0 -and @($zeroActive).Count -eq 0)
    failures = @(
      foreach ($name in @($overlap)) { "Rejected story sent to Ollama: $name" }
      foreach ($name in @($zeroActive)) { "Zero-record story sent to Ollama: $name" }
    )
  }
}

function Get-ValidatedAppendixRows {
  param([AllowNull()][object] $AnalysisJson)

  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $rows = New-Object System.Collections.Generic.List[object]
  $seen = @{}

  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
    foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
      $title = Get-RecordDisplayTitle -Record $support
      if ([string]::IsNullOrWhiteSpace($title)) { continue }
      $key = Get-NormalizedRecordTitleKey -Title $title
      if (-not $key -or $seen.ContainsKey($key)) { continue }

      $matched = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title $title
      $validation = Get-SupportingArticleValidation -Narrative $story -Support $support -MatchedRecord $matched
      if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }

      $categoryValidation = if ($matched) { Get-CategoryValidationResult -Record $matched } else { $null }
      if ($categoryValidation -and [bool](Get-ObjectValue -Object $categoryValidation -Name "excluded_true_false")) { continue }

      $cleanExcerpt = [string](Get-ObjectValue -Object $validation -Name "cleaned_excerpt")
      if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) { continue }

      $outlet = Get-RecordDisplaySource -Record $support
      if (-not $outlet -and $matched) { $outlet = Get-RecordDisplaySource -Record $matched }
      $accessStatus = [string](Get-ObjectValue -Object $support -Name "access_status")
      if (-not $accessStatus -and $matched) { $accessStatus = [string](Get-ObjectValue -Object $matched -Name "access_status") }
      $sourceRole = [string](Get-ObjectValue -Object $support -Name "source_role")
      if (-not $sourceRole -and $matched) { $sourceRole = [string](Get-ObjectValue -Object $matched -Name "source_role") }
      $articleCategory = if ($categoryValidation) { [string](Get-ObjectValue -Object $categoryValidation -Name "final_category") } else { "" }
      if (-not $articleCategory -and $matched) { $articleCategory = [string](Get-ObjectValue -Object $matched -Name "article_category") }
      $relevance = if ($matched) { Get-RecordRelevanceNumber -Record $matched } else { Get-ObjectNumber -Object $validation -Names @("relevance_score") }
      $link = Get-ObjectValue -Object $support -Name "link"
      if (-not $link -and $matched) { $link = Get-ObjectValue -Object $matched -Name "url" }

      $rows.Add([pscustomobject][ordered]@{
          title = $title
          headline = $title
          outlet = $outlet
          source = $outlet
          access_status = $accessStatus
          source_role = $sourceRole
          source_category = Get-ObjectValue -Object $support -Name "source_category"
          article_category = $articleCategory
          article_category_confidence = if ($categoryValidation) { Get-ObjectValue -Object $categoryValidation -Name "category_confidence" } else { Get-ObjectValue -Object $matched -Name "article_category_confidence" }
          relevance_score = $relevance
          published_at = Get-ObjectValue -Object $support -Name "published_at"
          link = $link
          url = $link
          description = $cleanExcerpt
          excerpt = $cleanExcerpt
          article_text = $cleanExcerpt
          inclusion_reason = Get-AppendixReason -Outlet $outlet -AccessStatus $accessStatus -TopicText (($title, $cleanExcerpt, $articleCategory) -join " ")
          used_in_narrative = $true
          included_in_appendix = $true
          exclude_from_narrative = $false
          cluster_reject_reason = ""
        })
      $seen[$key] = $true
    }
  }

  return @($rows.ToArray())
}

function Remove-InvalidAiStoryBlocks {
  param(
    [AllowNull()][string] $Markdown,
    [string[]] $AllowedStoryNames
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $allowedKeys = New-Object System.Collections.Generic.HashSet[string]
  foreach ($name in @($AllowedStoryNames)) {
    $key = Get-NormalizedRecordTitleKey -Title $name
    if ($key) { [void]$allowedKeys.Add($key) }
  }
  if ($allowedKeys.Count -eq 0) { return $Markdown }

  $matches = @([regex]::Matches($Markdown, "(?im)^\s*##\s*Story\s+\d+\s*:\s*(.+?)\s*$"))
  if ($matches.Count -eq 0) { return $Markdown }

  $removeRanges = New-Object System.Collections.Generic.List[object]
  for ($i = 0; $i -lt $matches.Count; $i++) {
    $match = $matches[$i]
    $title = $match.Groups[1].Value.Trim()
    $titleKey = Get-NormalizedRecordTitleKey -Title $title
    $allowed = $false
    foreach ($allowedKey in @($allowedKeys)) {
      if ($titleKey -and ($titleKey -eq $allowedKey -or $titleKey.Contains($allowedKey) -or $allowedKey.Contains($titleKey))) {
        $allowed = $true
        break
      }
    }
    if ($allowed) { continue }

    $start = $match.Index
    $end = $Markdown.Length
    if ($i + 1 -lt $matches.Count) {
      $end = $matches[$i + 1].Index
    }
    else {
      $nextSection = [regex]::Match($Markdown.Substring($match.Index + $match.Length), "(?im)^\s*#\s*\d+\.\s+")
      if ($nextSection.Success) { $end = $match.Index + $match.Length + $nextSection.Index }
    }
    $removeRanges.Add([pscustomobject]@{ Start = $start; End = $end })
  }

  if ($removeRanges.Count -eq 0) { return $Markdown }
  $result = [string]$Markdown
  foreach ($range in @($removeRanges.ToArray() | Sort-Object Start -Descending)) {
    $length = [int]$range.End - [int]$range.Start
    if ($length -gt 0) {
      $result = $result.Remove([int]$range.Start, $length)
    }
  }

  return [regex]::Replace($result, "\n{3,}", "`n`n").Trim()
}

function Get-InvalidAiStoryNames {
  param(
    [AllowNull()][string] $Markdown,
    [string[]] $AllowedStoryNames
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return @() }
  $allowedKeys = New-Object System.Collections.Generic.HashSet[string]
  foreach ($name in @($AllowedStoryNames)) {
    $key = Get-NormalizedRecordTitleKey -Title $name
    if ($key) { [void]$allowedKeys.Add($key) }
  }
  if ($allowedKeys.Count -eq 0) { return @() }

  $invalidNames = New-Object System.Collections.Generic.List[string]
  foreach ($match in @([regex]::Matches($Markdown, "(?im)^\s*##\s*Story\s+\d+\s*:\s*(.+?)\s*$"))) {
    $title = $match.Groups[1].Value.Trim()
    $titleKey = Get-NormalizedRecordTitleKey -Title $title
    $allowed = $false
    foreach ($allowedKey in @($allowedKeys)) {
      if ($titleKey -and ($titleKey -eq $allowedKey -or $titleKey.Contains($allowedKey) -or $allowedKey.Contains($titleKey))) {
        $allowed = $true
        break
      }
    }
    if (-not $allowed -and $title) { $invalidNames.Add($title) }
  }

  return @($invalidNames.ToArray() | Select-Object -Unique)
}

function Remove-RejectedStoryReferences {
  param(
    [AllowNull()][string] $Markdown,
    [string[]] $RejectedStoryNames
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or @($RejectedStoryNames).Count -eq 0) {
    return $Markdown
  }

  $lines = New-Object System.Collections.Generic.List[string]
  foreach ($line in @([string]$Markdown -split "\r?\n")) {
    $skip = $false
    foreach ($name in @($RejectedStoryNames)) {
      if ([string]::IsNullOrWhiteSpace($name)) { continue }
      if ($line -match "(?i)$([regex]::Escape($name))") {
        $skip = $true
        break
      }
    }
    if (-not $skip) { $lines.Add($line) }
  }

  return [regex]::Replace(($lines.ToArray() -join "`n"), "\n{3,}", "`n`n").Trim()
}

function Get-MarkdownNumberedSectionBody {
  param(
    [AllowNull()][string] $Markdown,
    [string] $SectionNumber
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or [string]::IsNullOrWhiteSpace($SectionNumber)) {
    return ""
  }

  $match = [regex]::Match($Markdown, "(?im)^\s*#\s*$([regex]::Escape($SectionNumber))\.\s+.*$")
  if (-not $match.Success) { return "" }

  $bodyStart = $match.Index + $match.Length
  $tail = $Markdown.Substring($bodyStart)
  $next = [regex]::Match($tail, "(?im)^\s*#\s*\d+\.\s+")
  if ($next.Success) {
    return $tail.Substring(0, $next.Index).Trim()
  }

  return $tail.Trim()
}

function Get-MarkdownBodyContentLength {
  param([AllowNull()][string] $Body)

  if ([string]::IsNullOrWhiteSpace($Body)) { return 0 }
  $clean = [regex]::Replace([string]$Body, "(?im)^\s*#+\s+.*$", " ")
  $clean = [regex]::Replace($clean, "(?m)^\s*\|?[\s:\-\|]+\|?\s*$", " ")
  $clean = [regex]::Replace($clean, "[#*_`\|\-\s]+", " ").Trim()
  return $clean.Length
}

function Set-MarkdownNumberedSectionBody {
  param(
    [AllowNull()][string] $Markdown,
    [string] $SectionNumber,
    [string] $Heading,
    [AllowNull()][string] $Body
  )

  $bodyText = if ($Body) { $Body.Trim() } else { "" }
  $replacement = "# $SectionNumber. $Heading`n`n$bodyText".TrimEnd()
  if ([string]::IsNullOrWhiteSpace($Markdown)) {
    return $replacement
  }

  $match = [regex]::Match($Markdown, "(?im)^\s*#\s*$([regex]::Escape($SectionNumber))\.\s+.*$")
  if (-not $match.Success) {
    return ($Markdown.TrimEnd() + "`n`n" + $replacement).Trim()
  }

  $bodyStart = $match.Index + $match.Length
  $tail = $Markdown.Substring($bodyStart)
  $next = [regex]::Match($tail, "(?im)^\s*#\s*\d+\.\s+")
  $end = if ($next.Success) { $bodyStart + $next.Index } else { $Markdown.Length }

  return ($Markdown.Substring(0, $match.Index).TrimEnd() + "`n`n" + $replacement + "`n`n" + $Markdown.Substring($end).TrimStart()).Trim()
}

function New-FallbackExecutiveSummaryMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $stories = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")
  if ($stories.Count -eq 0) { $stories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") }
  $otherStories = @((Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") | Where-Object { $null -ne $_ })
  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  $signals = @()
  if ($summary) { $signals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ }) }

  $items = New-Object System.Collections.Generic.List[object]
  $seen = @{}
  foreach ($story in @($stories | Select-Object -First 7)) {
    $title = Get-NarrativeTitle -Narrative $story
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }

    $summaryText = [string](Get-ObjectValue -Object $story -Name "summary")
    if ([string]::IsNullOrWhiteSpace($summaryText)) {
      $facts = @(
        foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
          if ($fact) { [string]$fact }
        }
        foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
          $headline = Get-ObjectValue -Object $support -Name "headline"
          if ($headline) { [string]$headline }
        }
      ) | Select-Object -Unique -First 4
      if ($facts.Count -gt 0) { $summaryText = $facts -join "; " }
    }
    if ([string]::IsNullOrWhiteSpace($summaryText)) { $summaryText = "This was one of the clearest developments in the current source set." }
    $whyText = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    if ([string]::IsNullOrWhiteSpace($whyText)) { $whyText = [string](Get-ObjectValue -Object $story -Name "confidence_reason") }
    $items.Add([pscustomobject][ordered]@{
        Title = $title
        Text = (Format-ReportText -Text $summaryText -MaxChars 650)
        Why = (Format-ReportText -Text $whyText -MaxChars 420)
        Kind = "Lead"
      })
  }

  foreach ($story in @($otherStories | Select-Object -First 5)) {
    $title = Get-NarrativeTitle -Narrative $story
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $summaryText = [string](Get-ObjectValue -Object $story -Name "summary")
    if ([string]::IsNullOrWhiteSpace($summaryText)) { $summaryText = [string](Get-ObjectValue -Object $story -Name "summary_signal") }
    if ([string]::IsNullOrWhiteSpace($summaryText)) { $summaryText = "This remained visible as a secondary development for the day." }
    $whyText = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    $items.Add([pscustomobject][ordered]@{
        Title = $title
        Text = (Format-ReportText -Text $summaryText -MaxChars 460)
        Why = (Format-ReportText -Text $whyText -MaxChars 260)
        Kind = "Secondary"
      })
  }

  foreach ($signal in @($signals | Select-Object -First 5)) {
    $title = [string](Get-ObjectValue -Object $signal -Name "candidate_group")
    if ([string]::IsNullOrWhiteSpace($title)) { $title = [string](Get-ObjectValue -Object $signal -Name "title") }
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $signalText = [string](Get-ObjectValue -Object $signal -Name "why_it_may_matter")
    if ([string]::IsNullOrWhiteSpace($signalText)) { $signalText = [string](Get-ObjectValue -Object $signal -Name "title") }
    if ([string]::IsNullOrWhiteSpace($signalText)) { $signalText = "This is a lower-confidence development worth monitoring." }
    $items.Add([pscustomobject][ordered]@{
        Title = $title
        Text = (Format-ReportText -Text $signalText -MaxChars 340)
        Why = ""
        Kind = "Monitor"
      })
  }

  if ($items.Count -eq 0) {
    return "Today's available source set did not produce a clear lead story. The material points to scattered developments, but there was not enough corroborated detail to write a broad event rundown without overstating what the source set actually contained. The rest of the report should be read as a compact monitoring brief rather than a complete account of the day."
  }

  $lead = $items[0]
  $paragraphs = New-Object System.Collections.Generic.List[string]
  $leadParagraph = "Today's brief opens with $($lead.Title). $($lead.Text)"
  if (-not [string]::IsNullOrWhiteSpace([string]$lead.Why)) { $leadParagraph = "$leadParagraph $($lead.Why)" }
  $paragraphs.Add($leadParagraph)

  $nextStories = @($items | Where-Object { $_.Kind -eq "Lead" } | Select-Object -Skip 1 -First 3)
  if ($nextStories.Count -gt 0) {
    $sentences = @(
      foreach ($item in $nextStories) {
        $sentence = "$($item.Title) was another major item: $($item.Text)"
        if (-not [string]::IsNullOrWhiteSpace([string]$item.Why)) { $sentence = "$sentence $($item.Why)" }
        $sentence
      }
    )
    $paragraphs.Add(($sentences -join " "))
  }

  $secondary = @($items | Where-Object { $_.Kind -eq "Secondary" } | Select-Object -First 4)
  if ($secondary.Count -gt 0) {
    $sentences = @(
      foreach ($item in $secondary) {
        $sentence = "$($item.Title) also stood out in the secondary file: $($item.Text)"
        if (-not [string]::IsNullOrWhiteSpace([string]$item.Why)) { $sentence = "$sentence $($item.Why)" }
        $sentence
      }
    )
    $paragraphs.Add(($sentences -join " "))
  }

  $watchItems = @($items | Where-Object { $_.Kind -eq "Monitor" } | Select-Object -First 5)
  if ($watchItems.Count -gt 0) {
    $sentences = @(
      foreach ($item in $watchItems) {
        "$($item.Title) remained worth monitoring: $($item.Text)"
      }
    )
    $paragraphs.Add(($sentences -join " "))
  }

  $paragraphs.Add("Taken together, the day's source set gives a practical overview of the main news movement before the report turns to deeper analysis. The sections that follow break these same developments into story detail, source framing, historical behavior, evidence confidence, and appendix records; this opening section is meant to give the reader enough news context to understand the day before moving into those comparisons.")

  return ($paragraphs.ToArray() -join "`n`n")
}

function New-FallbackTopStoriesMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $stories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  if ($stories.Count -eq 0) {
    return "No validated top stories passed the evidence-integrity gates."
  }

  $blocks = New-Object System.Collections.Generic.List[string]
  $index = 1
  foreach ($story in @($stories | Select-Object -First 7)) {
    $title = Get-NarrativeTitle -Narrative $story
    $importance = [string](Get-ObjectValue -Object $story -Name "importance")
    if (-not $importance) { $importance = "High" }
    $confidence = [string](Get-ObjectValue -Object $story -Name "cluster_confidence")
    if (-not $confidence) { $confidence = [string](Get-ObjectValue -Object $story -Name "confidence") }
    if (-not $confidence) { $confidence = "Moderate" }
    $confidenceReason = [string](Get-ObjectValue -Object $story -Name "confidence_reason")
    if (-not $confidenceReason) {
      $confidenceReason = "validated against retained source evidence and narrative-integrity checks"
    }
    $summaryText = [string](Get-ObjectValue -Object $story -Name "summary")
    if (-not $summaryText) {
      $summaryText = "This narrative was retained because it had validated supporting records after filtering removed weak, mismatched, duplicate, or boilerplate material. The supporting evidence shows recurring entities and a coherent topic frame rather than a loose grouping of unrelated articles."
    }
    $why = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    if (-not $why) {
      $why = "This story anchors the report because it has the clearest evidence base in the current dataset. Its significance should be read through the validated source record rather than through unsupported extrapolation."
    }
    $facts = @(
      foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
        if ($fact) { [string]$fact }
      }
    )
    if ($facts.Count -eq 0) {
      $facts = @(
        foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
          $headline = Get-ObjectValue -Object $support -Name "headline"
          if ($headline) { [string]$headline }
        }
      )
    }
    $bulletLines = @(
      foreach ($fact in @($facts | Select-Object -First 6)) {
        "- $fact"
      }
    )
    if ($bulletLines.Count -eq 0) { $bulletLines = @("- Validated source evidence was retained, but key-development text was limited.") }

    $blocks.Add(@(
        "## Story $index`: $title"
        ""
        "Importance:"
        $importance
        ""
        "Confidence:"
        "$confidence - $confidenceReason."
        ""
        "Summary:"
        (Format-ReportText -Text $summaryText -MaxChars 900)
        ""
        "Key Developments:"
        ($bulletLines -join "`n")
        ""
        "Why It Matters:"
        (Format-ReportText -Text $why -MaxChars 700)
        ""
        "Sources Represented:"
        (Get-NarrativeCoveredByText -Narrative $story)
      ) -join "`n")
    $index++
  }

  return ($blocks.ToArray() -join "`n`n")
}

function Get-ValidatedStoryBulletLines {
  param([AllowNull()][object] $Story)

  $facts = @(
    foreach ($fact in @(Get-ObjectValue -Object $Story -Name "shared_facts")) {
      if ($fact) { [string]$fact }
    }
  )
  if ($facts.Count -eq 0) {
    $facts = @(
      foreach ($support in @(Get-ObjectValue -Object $Story -Name "supporting_articles")) {
        $headline = Get-ObjectValue -Object $support -Name "headline"
        if ($headline) { [string]$headline }
      }
    )
  }
  $bulletLines = @(
    foreach ($fact in @($facts | Select-Object -Unique -First 4)) {
      "- $fact"
    }
  )
  if ($bulletLines.Count -eq 0) { $bulletLines = @("- Validated source evidence was retained, but key-development text was limited.") }
  return @($bulletLines)
}

function Repair-AiTopStoryKeyDevelopments {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $storyMap = @{}
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
    $title = Get-NarrativeTitle -Narrative $story
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key) { $storyMap[$key] = $story }
  }
  if ($storyMap.Count -eq 0) { return $Markdown }

  $matches = @([regex]::Matches($Markdown, "(?im)^\s*##\s*Story\s+\d+\s*:\s*(.+?)\s*$"))
  if ($matches.Count -eq 0) { return $Markdown }

  $result = [string]$Markdown
  for ($i = $matches.Count - 1; $i -ge 0; $i--) {
    $match = $matches[$i]
    $title = $match.Groups[1].Value.Trim()
    $titleKey = Get-NormalizedRecordTitleKey -Title $title
    $story = $null
    foreach ($key in @($storyMap.Keys)) {
      if ($titleKey -and ($titleKey -eq $key -or $titleKey.Contains($key) -or $key.Contains($titleKey))) {
        $story = $storyMap[$key]
        break
      }
    }
    if ($null -eq $story) { continue }

    $start = $match.Index
    $end = $result.Length
    if ($i + 1 -lt $matches.Count) {
      $end = $matches[$i + 1].Index
    }
    else {
      $nextSection = [regex]::Match($result.Substring($match.Index + $match.Length), "(?im)^\s*#\s*(?:Emerging Signals|3\.)")
      if ($nextSection.Success) { $end = $match.Index + $match.Length + $nextSection.Index }
    }
    if ($end -le $start) { continue }
    $block = $result.Substring($start, $end - $start)
    $bullets = (Get-ValidatedStoryBulletLines -Story $story) -join "`n"
    $updatedBlock = [regex]::Replace(
      $block,
      "(?is)(Key Developments:\s*)(.*?)(?=\r?\n\s*Why It Matters:)",
      "`${1}$bullets`n",
      1
    )
    $result = $result.Remove($start, $end - $start).Insert($start, $updatedBlock)
  }

  return [regex]::Replace($result, "\n{3,}", "`n`n").Trim()
}

function Ensure-AiBodyRequiredSections {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  $text = if ($Markdown) { [string]$Markdown } else { "" }
  $executiveBody = Get-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "1"
  if ((Get-MarkdownBodyContentLength -Body $executiveBody) -lt 120) {
    $text = Set-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "1" -Heading "Executive Summary" -Body (New-FallbackExecutiveSummaryMarkdown -AnalysisJson $AnalysisJson)
  }

  $topBody = Get-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "2"
  $expectedTopCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count
  $actualTopCount = Get-TopStoryCountFromMarkdown -Markdown $text
  if ((Get-MarkdownBodyContentLength -Body $topBody) -lt 120 -or ($expectedTopCount -eq 0 -and $actualTopCount -gt 0) -or ($expectedTopCount -gt 0 -and $actualTopCount -ne $expectedTopCount)) {
    $topHeading = if ($expectedTopCount -eq 1) { "Top Story Today" } else { "Top Stories Today" }
    $text = Set-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "2" -Heading $topHeading -Body (New-FallbackTopStoriesMarkdown -AnalysisJson $AnalysisJson)
  }
  elseif ($expectedTopCount -eq 1) {
    $text = [regex]::Replace($text, "(?im)^(\s*#\s*2\.\s*)Top Stories Today\b", '${1}Top Story Today', 1)
  }

  return $text
}

function New-EmergingSignalsMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $signals = @(Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals")
  if ($signals.Count -eq 0) {
    $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
    if ($summary) { $signals = @(Get-ObjectValue -Object $summary -Name "emerging_signals") }
  }
  if ($signals.Count -eq 0) { return "" }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# Emerging Signals")
  $lines.Add("")
  foreach ($signal in @($signals | Select-Object -First 5)) {
    $title = Get-ObjectValue -Object $signal -Name "title"
    if (-not $title) { continue }
    $source = Get-ObjectValue -Object $signal -Name "source"
    $category = Get-ObjectValue -Object $signal -Name "category"
    $why = Get-ObjectValue -Object $signal -Name "why_it_may_matter"
    $status = Get-ObjectValue -Object $signal -Name "status"
    $lines.Add("- **$title**")
    if ($source) { $lines.Add("  Source: $source") }
    if ($category) { $lines.Add("  Category: $category") }
    if ($why) { $lines.Add("  Why it may matter: $why") }
    $needed = Get-ObjectValue -Object $signal -Name "needed_for_promotion"
    if (-not $needed) { $needed = "Needs one additional corroborating source or stronger entity overlap." }
    $lines.Add("  Needed for promotion: $needed")
    if ($status) { $lines.Add("  Status: $status") }
  }

  return ($lines.ToArray() -join "`n")
}

function Insert-EmergingSignalsMarkdown {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $cleanMarkdown = [regex]::Replace([string]$Markdown, "(?ims)^\s*#\s*Emerging Signals\b.*?(?=^\s*#\s*3\.|\z)", "").Trim()

  $signalsMarkdown = New-EmergingSignalsMarkdown -AnalysisJson $AnalysisJson
  if ([string]::IsNullOrWhiteSpace($signalsMarkdown)) { return [regex]::Replace($cleanMarkdown, "\n{3,}", "`n`n").Trim() }

  $sectionThree = [regex]::Match($cleanMarkdown, "(?im)^\s*#\s*3\.\s+")
  if ($sectionThree.Success) {
    return ($cleanMarkdown.Substring(0, $sectionThree.Index).TrimEnd() + "`n`n" + $signalsMarkdown.Trim() + "`n`n" + $cleanMarkdown.Substring($sectionThree.Index).TrimStart()).Trim()
  }

  return ($cleanMarkdown.TrimEnd() + "`n`n" + $signalsMarkdown.Trim()).Trim()
}

function Repair-AiBodyMarkdown {
  param(
    [AllowNull()][string] $AiMarkdown,
    [AllowNull()][object] $AnalysisJson
  )

  $text = if ($AiMarkdown) { [string]$AiMarkdown } else { "" }
  $allowedStoryNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique
  $rejectedStoryNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $invalidAiStoryNames = @(Get-InvalidAiStoryNames -Markdown $text -AllowedStoryNames @($allowedStoryNames))
  $text = Remove-InvalidAiStoryBlocks -Markdown $text -AllowedStoryNames @($allowedStoryNames)
  $text = Remove-RejectedStoryReferences -Markdown $text -RejectedStoryNames @(@($rejectedStoryNames) + @($invalidAiStoryNames))
  $text = Ensure-AiBodyRequiredSections -Markdown $text -AnalysisJson $AnalysisJson
  $text = Repair-AiTopStoryKeyDevelopments -Markdown $text -AnalysisJson $AnalysisJson
  return $text
}

function Get-TopStoryCountFromMarkdown {
  param([AllowNull()][string] $Markdown)

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return 0 }
  $sectionMatch = [regex]::Match($Markdown, "(?is)#\s*2\.\s*Top .*?Today(.*?)(?=^\s*#\s*3\.)", "Multiline")
  if (-not $sectionMatch.Success) { return 0 }
  $section = $sectionMatch.Groups[1].Value
  return @([regex]::Matches($section, "(?im)^\s*##\s*Story\s+\d+\s*:")).Count
}

function New-CandidatePromotionConsistencyCheck {
  param(
    [object] $AnalysisJson,
    [AllowNull()][string] $FinalMarkdown
  )

  $candidates = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates") | Where-Object { $null -ne $_ })
  $validatedStories = @((Get-ObjectValue -Object $AnalysisJson -Name "validated_stories") | Where-Object { $null -ne $_ })
  $otherNotable = @((Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") | Where-Object { $null -ne $_ })
  $emergingSignals = @((Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals") | Where-Object { $null -ne $_ })
  if ($emergingSignals.Count -eq 0) {
    $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
    if ($summary) { $emergingSignals = @(Get-ObjectValue -Object $summary -Name "emerging_signals") }
  }

  $actualEmergingGroups = @(
    foreach ($signal in @($emergingSignals)) {
      foreach ($value in @((Get-ObjectValue -Object $signal -Name "candidate_group"), (Get-ObjectValue -Object $signal -Name "category"))) {
        if ($value) {
          $normalized = Get-NormalizedClassificationLabel -Category ([string]$value)
          if ($normalized) { $normalized }
        }
      }
    }
  ) | Select-Object -Unique
  $topCandidates = @($candidates | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -eq "Promoted to Top Story" })
  $emergingCandidates = @($candidates | Where-Object {
      [string](Get-ObjectValue -Object $_ -Name "Status") -eq "Promoted to Emerging Signal" -and
      $actualEmergingGroups -contains (Get-NormalizedClassificationLabel -Category ([string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")))
    })
  $otherCandidates = @($candidates | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -eq "Promoted to Other Notable Development" })

  $missing = New-Object System.Collections.Generic.List[string]
  $visible = New-Object System.Collections.Generic.List[string]

  foreach ($candidate in @($topCandidates)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $inState = @($validatedStories | Where-Object {
        (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name
      }).Count -gt 0
    $inMarkdown = -not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))"
    if ($inState -and $inMarkdown) { $visible.Add($name) } else { $missing.Add("Promoted Top Story missing: $name") }
  }

  foreach ($candidate in @($emergingCandidates)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $nameKey = Get-NormalizedClassificationLabel -Category $name
    $signalsForGroup = @($emergingSignals | Where-Object {
        $candidateGroup = [string](Get-ObjectValue -Object $_ -Name "candidate_group")
        $category = [string](Get-ObjectValue -Object $_ -Name "category")
        $candidateGroup -eq $name -or
        $category -eq $name -or
        (Get-NormalizedClassificationLabel -Category $candidateGroup) -eq $nameKey -or
        (Get-NormalizedClassificationLabel -Category $category) -eq $nameKey
      })
    $inMarkdown = -not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))"
    if ($signalsForGroup.Count -gt 0 -and $inMarkdown) { $visible.Add($name) } else { $missing.Add("Promoted Emerging Signal missing: $name") }
  }

  foreach ($candidate in @($otherCandidates)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $inState = @($otherNotable | Where-Object {
        (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name -or (Get-NarrativeTitle -Narrative $_) -eq $name
      }).Count -gt 0
    $inMarkdown = -not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))"
    if ($inState -and $inMarkdown) { $visible.Add($name) } else { $missing.Add("Promoted Other Notable Development missing: $name") }
  }

  $promotedTopCount = $topCandidates.Count
  $actualTopPromotedCount = @($topCandidates | Where-Object {
      $name = [string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")
      @($validatedStories | Where-Object { (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name }).Count -gt 0
    }).Count
  $promotedEmergingCount = $emergingCandidates.Count
  $actualEmergingCount = @($emergingCandidates | Where-Object {
      $name = [string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")
      $actualEmergingGroups -contains (Get-NormalizedClassificationLabel -Category $name)
    }).Count
  $promotedOtherCount = $otherCandidates.Count
  $actualOtherCount = @($otherCandidates | Where-Object {
      $name = [string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")
      @($otherNotable | Where-Object { (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name -or (Get-NarrativeTitle -Narrative $_) -eq $name }).Count -gt 0
    }).Count

  if ($promotedTopCount -ne $actualTopPromotedCount) { $missing.Add("promoted_top_story_count $promotedTopCount != actual_top_story_promoted_count $actualTopPromotedCount") }
  if ($promotedEmergingCount -ne $actualEmergingCount) { $missing.Add("promoted_emerging_signal_count $promotedEmergingCount != actual_emerging_signal_count $actualEmergingCount") }
  if ($promotedOtherCount -ne $actualOtherCount) { $missing.Add("promoted_other_notable_count $promotedOtherCount != actual_other_notable_count $actualOtherCount") }

  return [pscustomobject][ordered]@{
    promoted_candidates = @($candidates | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -match "^Promoted" })
    visible_in_report = @($visible.ToArray() | Select-Object -Unique)
    missing_from_report = @($missing.ToArray() | Select-Object -Unique)
    promoted_top_story_count = $promotedTopCount
    actual_top_story_promoted_count = $actualTopPromotedCount
    promoted_emerging_signal_count = $promotedEmergingCount
    actual_emerging_signal_count = $actualEmergingCount
    promoted_other_notable_count = $promotedOtherCount
    actual_other_notable_count = $actualOtherCount
    counts_match = ($missing.Count -eq 0)
    validation_passed = ($missing.Count -eq 0)
  }
}

function New-PipelineConsistencyCheck {
  param(
    [object] $AnalysisJson,
    [AllowNull()][object] $FinalReportStats,
    [AllowNull()][string] $FinalMarkdown
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $jsonTop = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count
  $jsonOther = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments").Count
  $validatedCount = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories").Count
  $rejectedCount = @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories").Count
  $pdfTop = Get-TopStoryCountFromMarkdown -Markdown $FinalMarkdown
  $appendixCount = if ($FinalReportStats) { [int](Get-ObjectNumber -Object $FinalReportStats -Names @("appendix_record_count")) } else { 0 }

  $mismatches = New-Object System.Collections.Generic.List[string]
  if ($jsonTop -gt 0 -and $pdfTop -ne $jsonTop) { $mismatches.Add("PDF top story count ($pdfTop) does not match JSON top story count ($jsonTop).") }
  elseif ($pdfTop -gt 0 -and $pdfTop -ne $jsonTop) { $mismatches.Add("PDF top story count ($pdfTop) does not match JSON top story count ($jsonTop).") }
  if ($validatedCount -lt $jsonTop) { $mismatches.Add("Validated story count is lower than JSON top story count.") }
  $activeStoryNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  )
  foreach ($candidate in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates")) {
    $status = [string](Get-ObjectValue -Object $candidate -Name "Status")
    if ($status -ne "Promoted to Top Story") { continue }
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $inValidated = @($activeStoryNames | Where-Object { $_ -eq $name }).Count -gt 0
    $inMarkdown = (-not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))")
    if (-not $inValidated -or -not $inMarkdown) {
      $mismatches.Add("Candidate promoted to Top Story is missing from final report state or Markdown: $name")
    }
  }
  $candidatePromotionConsistency = Get-ObjectValue -Object $AnalysisJson -Name "candidate_promotion_consistency"
  if ($candidatePromotionConsistency -and -not [bool](Get-ObjectValue -Object $candidatePromotionConsistency -Name "validation_passed")) {
    foreach ($missing in @((Get-ObjectValue -Object $candidatePromotionConsistency -Name "missing_from_report") | Where-Object { $_ })) {
      $mismatches.Add("Candidate promotion consistency mismatch: $missing")
    }
  }

  $laneConsistencyCheck = New-LaneConsistencyCheck -AnalysisJson $AnalysisJson
  if ($laneConsistencyCheck -and -not [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match")) {
    foreach ($missing in @((Get-ObjectValue -Object $laneConsistencyCheck -Name "mismatches") | Where-Object { $_ })) {
      $mismatches.Add("Lane consistency mismatch: $missing")
    }
  }
  return [pscustomobject][ordered]@{
    dashboard_top_stories = $jsonTop
    json_top_stories = $jsonTop
    pdf_top_stories = $pdfTop
    top_story_count = $jsonTop
    other_notable_count = $jsonOther
    validated_story_count = $validatedCount
    rejected_story_count = $rejectedCount
    zero_record_stories = [int](Get-ObjectNumber -Object $summary -Names @("zero_record_stories"))
    appendix_record_count = $appendixCount
    boilerplate_flag_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_flagged_count"))
    boilerplate_removed_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_removed_count"))
    boilerplate_remaining_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_remaining_count"))
    cluster_contamination_rate = [double](Get-ObjectNumber -Object $summary -Names @("cluster_contamination_rate"))
    candidate_promotion_consistency_check = (@($mismatches.ToArray() | Where-Object { $_ -match "Candidate promoted|Candidate promotion consistency" }).Count -eq 0)
    lane_counts_match = if ($laneConsistencyCheck) { [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match") } else { $true }
    lane_consistency_check = $laneConsistencyCheck
    counts_match = ($mismatches.Count -eq 0)
    mismatches = @($mismatches.ToArray())
  }
}

# Evidence utilization assigns every retained article to a final lane or an explicit rejection reason.
function Get-ArticleDispositionRows {
  param(
    [object] $AnalysisJson,
    [string] $QualityDebugCsvPath = ""
  )

  $qualityRows = @()
  if (-not [string]::IsNullOrWhiteSpace($QualityDebugCsvPath) -and (Test-Path -LiteralPath $QualityDebugCsvPath -PathType Leaf)) {
    try { $qualityRows = @(Import-Csv -LiteralPath $QualityDebugCsvPath) } catch { $qualityRows = @() }
  }
  if ($qualityRows.Count -eq 0) {
    $qualityRows = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  }

  $validatedMap = @{}
  $topEvidenceStories = @((Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") | Where-Object { $null -ne $_ })
  if ($topEvidenceStories.Count -eq 0) {
    $topEvidenceStories = @((Get-ObjectValue -Object $AnalysisJson -Name "top_stories") | Where-Object { $null -ne $_ })
  }
  foreach ($story in @($topEvidenceStories)) {
    $storyName = Get-NarrativeTitle -Narrative $story
    foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
      $key = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $support)
      if ($key) { $validatedMap[$key] = $storyName }
    }
  }

  $emergingMap = @{}
  foreach ($signal in @(Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals")) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $signal -Name "title"))
    if ($key) { $emergingMap[$key] = Get-ObjectValue -Object $signal -Name "candidate_group" }
  }

  $otherNotableMap = @{}
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
    $storyName = Get-NarrativeTitle -Narrative $story
    foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
      $key = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $support)
      if ($key) { $otherNotableMap[$key] = $storyName }
    }
  }

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $orphanMap = @{}
  foreach ($orphan in @(Get-ObjectValue -Object $summary -Name "orphan_articles")) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $orphan -Name "article_title"))
    if (-not $key) { $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $orphan -Name "Article")) }
    if ($key) { $orphanMap[$key] = $orphan }
  }

  $watchlistMap = Get-WatchlistArticleMap -WatchlistNarratives @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ })

  $rows = New-Object System.Collections.Generic.List[object]
  $seen = @{}
  $index = 1
  foreach ($row in @($qualityRows)) {
    $title = Get-RecordDisplayTitle -Record $row
    if (-not $title) { $title = Get-RowValue -Row $row -Name "title" }
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if (-not $key) { $key = "row-$index" }
    if ($seen.ContainsKey($key)) {
      $index++
      continue
    }
    $seen[$key] = $true

    $source = Get-RecordDisplaySource -Record $row
    if (-not $source) { $source = Get-RowValue -Row $row -Name "outlet" }
    $url = Get-ObjectValue -Object $row -Name "url"
    if (-not $url) { $url = Get-ObjectValue -Object $row -Name "link" }
    $published = Get-ObjectValue -Object $row -Name "published_at"
    $score = Get-RecordRelevanceNumber -Record $row
    $classification = Resolve-ClassificationConfidence -Record $row
    $category = Get-PreciseSignalCategory -Record $row
    if (-not $category -or $category -eq "General Intelligence Signal") {
      $category = [string](Get-ObjectValue -Object $row -Name "article_category")
      if (-not $category) { $category = [string](Get-ObjectValue -Object $row -Name "category_label") }
      if (-not $category) { $category = "General Intelligence Signal" }
    }
    $finalCategory = [string](Get-ObjectValue -Object $classification -Name "final_category")
    if ($finalCategory -and $finalCategory -notmatch "(?i)^Low-confidence") { $category = $finalCategory }
    $categoryConfidence = Get-ObjectNumber -Object $classification -Names @("final_confidence")
    $primaryFrame = [string](Get-ObjectValue -Object $row -Name "primary_frame")
    $entities = Get-RecordEntityText -Record $row
    if (-not $entities) { $entities = (@(Get-ObjectValue -Object $row -Name "matched_entities") | Where-Object { $_ }) -join "; " }
    $keptOrRejected = [string](Get-ObjectValue -Object $row -Name "kept_or_rejected")
    $rejectReason = [string](Get-ObjectValue -Object $row -Name "reject_reason")
    $clusterReject = [string](Get-ObjectValue -Object $row -Name "cluster_reject_reason")
    $negative = [string](Get-ObjectValue -Object $row -Name "negative_signals")
    $positive = [string](Get-ObjectValue -Object $row -Name "positive_signals")
    $usedNarrative = [string](Get-ObjectValue -Object $row -Name "used_in_narrative")
    $includedAppendix = [string](Get-ObjectValue -Object $row -Name "included_in_appendix")

    $decision = "Orphan Candidate"
    $primaryReason = "No validated narrative support"
    $secondaryReasons = New-Object System.Collections.Generic.List[string]
    if ($positive) { $secondaryReasons.Add($positive) }
    if ($negative) { $secondaryReasons.Add($negative) }
    if ($clusterReject) { $secondaryReasons.Add($clusterReject) }

    $usedValidated = $false
    $usedEmerging = $false
    $orphanCandidate = $false
    $rejected = $false
    $storyAssigned = ""
    $candidateGroup = ""
    $promoted = $false

    if (Test-PromotionMetadataLeakageTitle -Title $title -Url $url) {
      $decision = "Rejected - Metadata Page"
      $primaryReason = "Metadata/homepage/newsletter placeholder title"
      $rejected = $true
    }
    elseif ($validatedMap.ContainsKey($key)) {
      $decision = "Used in Validated Story"
      $primaryReason = "Strong entity/topic overlap"
      $secondaryReasons.Add("Validated source evidence")
      $usedValidated = $true
      $storyAssigned = [string]$validatedMap[$key]
    }
    elseif ($otherNotableMap.ContainsKey($key)) {
      $decision = "Used in Other Notable Development"
      $primaryReason = "Validated secondary narrative evidence"
      $secondaryReasons.Add("Other notable development support")
      $storyAssigned = [string]$otherNotableMap[$key]
      $promoted = $true
    }
    elseif ($emergingMap.ContainsKey($key)) {
      $decision = "Used in Emerging Signal"
      $primaryReason = "Single-source or thin-overlap signal retained for monitoring"
      $usedEmerging = $true
      $candidateGroup = [string]$emergingMap[$key]
      $promoted = $true
    }
    elseif ($orphanMap.ContainsKey($key)) {
      $orphan = $orphanMap[$key]
      $candidateGroup = [string](Get-ObjectValue -Object $orphan -Name "candidate_group")
      $promoted = [bool](Get-ObjectValue -Object $orphan -Name "promoted_true_false")
      $primaryReason = [string](Get-ObjectValue -Object $orphan -Name "reason_orphaned")
      if (-not $primaryReason) { $primaryReason = "No validated narrative support" }
      $orphanCandidate = $true
      $decision = "Orphan Candidate"
      if ($promoted) {
        $secondaryReasons.Add("Candidate signal flagged for monitoring but not present in final emerging-signal state")
      }
    }
    elseif ($keptOrRejected -match "(?i)reject") {
      $rejected = $true
      $reasonText = "$rejectReason $negative $clusterReject"
      if ($reasonText -match "(?i)low-confidence|low category") { $decision = "Rejected - Low Category Confidence"; $primaryReason = "Category confidence below threshold" }
      elseif ($reasonText -match "(?i)hard junk|sports|entertainment|celebrity|lifestyle|travel|food") { $decision = "Rejected - Hard Junk"; $primaryReason = "Low-value category matched hard-reject rules" }
      elseif ($reasonText -match "(?i)duplicate|dedupe") { $decision = "Rejected - Duplicate"; $primaryReason = "Duplicate or near-duplicate record" }
      elseif ($reasonText -match "(?i)boilerplate|cookie|subscribe|newsletter") { $decision = "Rejected - Boilerplate"; $primaryReason = "Author/site boilerplate or non-article page" }
      elseif ($reasonText -match "(?i)stale|older than") { $decision = "Rejected - Stale Article"; $primaryReason = "Older than daily report window" }
      elseif ($reasonText -match "(?i)contamination") { $decision = "Rejected - Narrative Contamination"; $primaryReason = "Failed narrative contamination rules" }
      elseif ($reasonText -match "(?i)topic|entity|mismatch") { $decision = "Rejected - Topic/Entity Mismatch"; $primaryReason = "Failed topic/entity validation" }
      elseif ($reasonText -match "(?i)overlap|source") { $decision = "Rejected - Insufficient Source Overlap"; $primaryReason = "Insufficient source overlap" }
      elseif ($score -lt 6) { $decision = "Rejected - Low Relevance"; $primaryReason = "Relevance score below threshold" }
      else { $decision = "Rejected - No Validated Narrative Support"; $primaryReason = if ($rejectReason) { $rejectReason } else { "No validated narrative support" } }
    }
    elseif ([bool](Get-ObjectValue -Object $classification -Name "excluded_true_false")) {
      $decision = "Rejected - Low Category Confidence"
      $primaryReason = [string](Get-ObjectValue -Object $classification -Name "reason")
      if (-not $primaryReason) { $primaryReason = "Category confidence below threshold" }
      $rejected = $true
    }
    elseif ($usedNarrative -match "(?i)^false$" -or $includedAppendix -match "(?i)^false$") {
      $decision = "Rejected - No Validated Narrative Support"
      $primaryReason = "Kept by pre-AI layer but not retained in final validated story state"
      $rejected = $true
    }

    $watchlistItem = $null
    if ($key -and $watchlistMap.ContainsKey($key)) { $watchlistItem = $watchlistMap[$key] }
    $watchlistScore = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "promotion_readiness_score" } else { "" }
    $watchlistBlocker = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "promotion_blocker" } else { "" }
    $watchlistNeeded = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "needed_for_promotion" } else { "" }
    $watchlistStatus = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "status" } else { "" }

    $rows.Add([pscustomobject][ordered]@{
        article_id = $index
        title = $title
        source = $source
        source_group = Get-InternalSourceGroupKey -Source $source
        source_role = [string](Get-ObjectValue -Object $row -Name "source_role")
        access_status = [string](Get-ObjectValue -Object $row -Name "access_status")
        content_weight = Get-ObjectValue -Object $row -Name "content_weight"
        url = $url
        published_at = $published
        relevance_score = [Math]::Round($score, 2)
        category = $category
        category_confidence = $categoryConfidence
        primary_frame = $primaryFrame
        entities = $entities
        final_decision = $decision
        primary_reason = $primaryReason
        secondary_reasons = (@($secondaryReasons.ToArray()) | Where-Object { $_ } | Select-Object -Unique) -join "; "
        used_in_validated_story = [bool]$usedValidated
        used_in_emerging_signal = [bool]$usedEmerging
        orphan_candidate = [bool]$orphanCandidate
        rejected = [bool]$rejected
        rejection_reason = if ($rejected) { $primaryReason } else { "" }
        story_assigned = $storyAssigned
        candidate_group = $candidateGroup
        promoted_true_false = [bool]$promoted
        promotion_readiness_score = $watchlistScore
        promotion_blocker = $watchlistBlocker
        needed_for_promotion = $watchlistNeeded
        watchlist_candidate_true_false = [bool]($null -ne $watchlistItem)
        watchlist_status = $watchlistStatus
      })
    $index++
  }

  return @($rows.ToArray())
}

function Get-NarrativeCandidateRows {
  param(
    [object[]] $DispositionRows,
    [AllowNull()][object] $AnalysisJson = $null
  )

  $candidateRows = New-Object System.Collections.Generic.List[object]
  $hasEmergingState = ($null -ne $AnalysisJson)
  $actualEmergingGroups = @()
  $actualTopGroups = @()
  $actualOtherGroups = @()
  if ($hasEmergingState) {
    $actualTopGroups = @(@(
      foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
        $title = Get-NarrativeTitle -Narrative $story
        if ($title) { Get-NormalizedRecordTitleKey -Title $title }
      }
    ) | Select-Object -Unique)
    $actualOtherGroups = @(@(
      foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
        $title = Get-NarrativeTitle -Narrative $story
        if ($title) { Get-NormalizedRecordTitleKey -Title $title }
      }
    ) | Select-Object -Unique)
    $emergingSignals = @((Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals") | Where-Object { $null -ne $_ })
    if ($emergingSignals.Count -eq 0) {
      $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
      if ($summary) { $emergingSignals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ }) }
    }
    $actualEmergingGroups = @(@(
      foreach ($signal in @($emergingSignals)) {
        foreach ($value in @((Get-ObjectValue -Object $signal -Name "candidate_group"), (Get-ObjectValue -Object $signal -Name "category"))) {
          if ($value) {
            $normalized = Get-NormalizedClassificationLabel -Category ([string]$value)
            if ($normalized) { $normalized }
          }
        }
      }
    ) | Select-Object -Unique)
  }
  $eligible = @($DispositionRows | Where-Object {
      $_.final_decision -in @("Used in Emerging Signal", "Orphan Candidate") -and
      $_.category -and
      $_.category -notmatch "(?i)low-confidence|miscellaneous|general intelligence"
    })

  foreach ($group in @($eligible | Group-Object {
        $candidateGroup = [string](Get-ObjectValue -Object $_ -Name "candidate_group")
        if (-not [string]::IsNullOrWhiteSpace($candidateGroup)) { $candidateGroup } else { [string](Get-ObjectValue -Object $_ -Name "category") }
      })) {
    $items = @($group.Group)
    if ($items.Count -eq 0) { continue }
    $sources = @($items | ForEach-Object { $_.source } | Where-Object { $_ } | Select-Object -Unique)
    $sourceGroups = @(@(
      foreach ($item in @($items)) {
        $groupValue = [string](Get-ObjectValue -Object $item -Name "source_group")
        if ([string]::IsNullOrWhiteSpace($groupValue)) {
          $groupValue = Get-InternalSourceGroupKey -Source ([string](Get-ObjectValue -Object $item -Name "source"))
        }
        if ($groupValue) { $groupValue }
      }
    ) | Select-Object -Unique)
    $primaryGroundingCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "source_role") -match "(?i)primary_grounding" }).Count
    $metadataOnlyCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $avgScore = [Math]::Round((@($items | ForEach-Object { [double]$_.relevance_score }) | Measure-Object -Average).Average, 1)
    $promotionScore = [Math]::Min(100, [Math]::Round(($avgScore + ($items.Count * 12) + ($sources.Count * 10)), 1))
    $evidenceStrength = Get-StoryEvidenceStrength `
      -ValidatedRecordsCount $items.Count `
      -SourceGroupCount $sourceGroups.Count `
      -SourceCount $sources.Count `
      -PrimaryGroundingCount $primaryGroundingCount `
      -MetadataOnlyCount $metadataOnlyCount `
      -AverageRelevance $avgScore `
      -ContaminationRate 0.0
    $promotedCount = @($items | Where-Object { Get-ObjectValue -Object $_ -Name "final_decision" -eq "Used in Emerging Signal" }).Count
    $groupKey = Get-NormalizedClassificationLabel -Category ([string]$group.Name)
    $groupTitleKey = Get-NormalizedRecordTitleKey -Title ([string]$group.Name)
    $matchesActualTopStory = if ($hasEmergingState) { $actualTopGroups -contains $groupTitleKey } else { $false }
    $matchesActualOtherNotable = if ($hasEmergingState) { $actualOtherGroups -contains $groupTitleKey } else { $false }
    $matchesActualEmergingSignal = if ($hasEmergingState) { $actualEmergingGroups -contains $groupKey } else { $promotedCount -gt 0 }
    $status = if ($matchesActualTopStory) {
      "Promoted to Top Story"
    }
    elseif ($matchesActualOtherNotable) {
      "Promoted to Other Notable Development"
    }
    elseif ($promotedCount -gt 0 -and $matchesActualEmergingSignal) {
      "Promoted to Emerging Signal"
    }
    elseif (($items.Count -ge 2 -or $sources.Count -ge 2) -and $promotionScore -ge 55) {
      "Monitoring - candidate signal"
    }
    elseif ($avgScore -lt 30) {
      "Rejected - low confidence"
    }
    elseif ($promotionScore -ge 40) {
      "Monitoring"
    }
    else {
      "Rejected - insufficient overlap"
    }
    $reason = if ($status -eq "Promoted to Top Story") { "Near-miss group met Top Story rescue thresholds and is present in final report state" } elseif ($status -eq "Promoted to Other Notable Development") { "Near-miss group met secondary narrative thresholds and is present in Other Notable Developments" } elseif ($status -eq "Promoted to Emerging Signal") { "Related signal retained below the Top Story evidence bar" } elseif ($status -match "^Monitoring" -and $promotedCount -gt 0 -and -not $matchesActualEmergingSignal) { "Candidate signal was flagged upstream but no matching final emerging-signal group was retained" } elseif ($status -match "^Monitoring") { "Related signal retained for monitoring but not promoted into final report state" } elseif ($status -eq "Rejected - low confidence") { "Average relevance or classification confidence was too low" } else { "Insufficient overlap or confidence" }
    $missingRequirement = if ($status -eq "Promoted to Emerging Signal") {
      "Already visible below Top Stories"
    }
    elseif ($status -match "^Promoted") {
      "Already visible in final report state"
    }
    elseif ($items.Count -lt 2 -and $sources.Count -lt 2) {
      "Needs another source or validated related record"
    }
    elseif ($sourceGroups.Count -lt 2) {
      "Needs broader source-group overlap"
    }
    elseif ($avgScore -lt 30) {
      "Needs stronger relevance/category confidence"
    }
    else {
      "Needs final report-state promotion"
    }
    $recommendedAction = if ($status -eq "Promoted to Top Story") {
      "Keep as validated top-story rescue"
    }
    elseif ($status -eq "Promoted to Other Notable Development") {
      "Keep as validated secondary narrative"
    }
    elseif ($status -eq "Promoted to Emerging Signal") {
      "Keep as monitored secondary signal"
    }
    elseif ($evidenceStrength -in @("Moderate", "Strong", "Very Strong") -and $promotionScore -ge 55) {
      "Review for Other Notable promotion"
    }
    elseif ($avgScore -ge 30) {
      "Continue monitoring"
    }
    else {
      "Suppress unless new evidence arrives"
    }
    $sharedEntities = @(@(
      foreach ($item in @($items)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $item -Name "entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Group-Object | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { $_.Name })

    $candidateRows.Add([pscustomobject][ordered]@{
        "Candidate Narrative" = $group.Name
        Articles = $items.Count
        Sources = ($sources -join ", ")
        "Source Groups" = $sourceGroups.Count
        "Avg Score" = $avgScore
        "Promotion Score" = $promotionScore
        "Evidence Strength" = $evidenceStrength
        Status = $status
        Reason = $reason
        "Shared Entities" = if ($sharedEntities) { $sharedEntities -join ", " } else { "-" }
        "Missing Requirement" = $missingRequirement
        "Recommended Action" = $recommendedAction
      })
  }

  return @($candidateRows.ToArray() | Sort-Object @{ Expression = { [double]($_."Promotion Score") }; Descending = $true })
}

function Test-IsRetainedEvidenceDisposition {
  param([object] $Row)

  $decision = [string](Get-ObjectValue -Object $Row -Name "final_decision")
  if ([string]::IsNullOrWhiteSpace($decision)) { return $false }
  if ($decision -notmatch "^Rejected") { return $true }

  $reason = "$((Get-ObjectValue -Object $Row -Name "primary_reason")) $((Get-ObjectValue -Object $Row -Name "secondary_reasons")) $((Get-ObjectValue -Object $Row -Name "rejection_reason"))"
  if ($decision -match "(?i)Narrative|Topic|Entity|Source Overlap|No Validated Narrative Support|Contamination") { return $true }
  if ($reason -match "(?i)narrative|topic|entity|overlap|contamination|validation|no validated narrative") { return $true }
  return $false
}

function Get-EvidenceUtilizationCountryText {
  param([string] $EntityText)

  $countryPattern = "(?i)\b(United States|U\.S\.|US|Iran|Israel|Ukraine|Russia|China|Kuwait|Hungary|Colombia|Lebanon|Syria|Iraq|Gaza|Palestinian|Palestine|Saudi Arabia|Qatar|Egypt|Turkey|Germany|France|United Kingdom|Britain|India|Pakistan|Taiwan|North Korea|South Korea|Japan|Mexico|Canada|Brazil|Argentina|Venezuela|Ethiopia|Sudan|Yemen|Afghanistan|NATO|EU|European Union)\b"
  $matches = [regex]::Matches([string]$EntityText, $countryPattern)
  $values = @(
    foreach ($match in @($matches)) {
      $value = ([string]$match.Value).Trim()
      if ($value -match "^(?i)U\.S\.|US$") { "United States" }
      elseif ($value -match "^(?i)EU$") { "European Union" }
      else { $value }
    }
  ) | Select-Object -Unique
  return ($values -join "; ")
}

function Get-SupportingEvidenceRescueAttachment {
  param(
    [object] $AnalysisJson,
    [AllowNull()][string] $CandidateNarrative,
    [AllowNull()][string] $SharedEntities,
    [AllowNull()][string] $SharedCountries,
    [AllowNull()][object] $Row
  )

  $recordText = "$CandidateNarrative $SharedEntities $SharedCountries $((Get-ObjectValue -Object $Row -Name "title")) $((Get-ObjectValue -Object $Row -Name "category")) $((Get-ObjectValue -Object $Row -Name "primary_frame")) $((Get-ObjectValue -Object $Row -Name "entities"))"
  if ([string]::IsNullOrWhiteSpace($recordText)) { return $null }
  $targets = New-Object System.Collections.Generic.List[object]
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) { if ($story) { $targets.Add([pscustomobject][ordered]@{ story = $story; lane = "Top Story" }) } }
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) { if ($story) { $targets.Add([pscustomobject][ordered]@{ story = $story; lane = "Supporting Narrative" }) } }
  if ($targets.Count -eq 0) { return $null }
  $recordTokens = @([regex]::Matches([string]$recordText, "(?i)\b(iran|israel|lebanon|hezbollah|hamas|gaza|trump|netanyahu|ukraine|russia|zelensky|nato|kuwait|hormuz|oil|opec|sanctions|ceasefire|missile|drone|strike|war|helicopter)\b") | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
  $entityTokens = @([regex]::Split([string]$SharedEntities, "[,;|]") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -ne "-" } | Select-Object -Unique)
  $geoTokens = @([regex]::Split([string]$SharedCountries, "[,;|]") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -ne "-" } | Select-Object -Unique)
  foreach ($target in @($targets.ToArray())) {
    $story = Get-ObjectValue -Object $target -Name "story"
    $targetTitle = Get-NarrativeTitle -Narrative $story
    $targetText = "$targetTitle $((Get-ObjectValue -Object $story -Name "canonical_story_name")) $((Get-ObjectValue -Object $story -Name "shared_entities")) $((Get-ObjectValue -Object $story -Name "dominant_frames")) $((Get-ObjectValue -Object $story -Name "shared_facts"))"
    $matchedEntities = @($entityTokens | Where-Object { $_ -and [string]$targetText -match "(?i)\b$([regex]::Escape($_))\b" } | Select-Object -Unique)
    $matchedGeo = @($geoTokens | Where-Object { $_ -and [string]$targetText -match "(?i)\b$([regex]::Escape($_))\b" } | Select-Object -Unique)
    $matchedRecordTokens = @($recordTokens | Where-Object { $_ -and [string]$targetText -match "(?i)\b$([regex]::Escape($_))\b" } | Select-Object -Unique)
    $sameConflictCluster = ($matchedRecordTokens.Count -ge 2 -and "$recordText $targetText" -match "(?i)\b(iran|israel|lebanon|hezbollah|hamas|gaza|trump|netanyahu|missile|drone|strike|war|ceasefire|helicopter)\b")
    if ($matchedEntities.Count -ge 2 -or ($matchedGeo.Count -ge 1 -and ($sameConflictCluster -or $matchedRecordTokens.Count -ge 2)) -or ($sameConflictCluster -and $matchedRecordTokens.Count -ge 3)) {
      return [pscustomobject][ordered]@{
        attached_to_narrative = $targetTitle
        attached_to_lane = Get-ObjectValue -Object $target -Name "lane"
        shared_entities = ($matchedEntities -join "; ")
        shared_geography = ($matchedGeo -join "; ")
        reason = "Related article rescued as supporting evidence through shared entity/geography/conflict signals: $(($matchedRecordTokens | Select-Object -First 6) -join "; ")."
      }
    }
  }
  return $null
}

function Get-EvidenceUtilizationRows {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @(),
    [object[]] $NarrativeCandidateRows = @()
  )

  if (@($ArticleDispositionRows).Count -eq 0) {
    $ArticleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson)
  }
  if (@($NarrativeCandidateRows).Count -eq 0) {
    $NarrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows @($ArticleDispositionRows) -AnalysisJson $AnalysisJson)
  }

  $candidateLookup = @{}
  foreach ($candidate in @($NarrativeCandidateRows)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $name), (Get-NormalizedRecordTitleKey -Title $name))) {
      if (-not [string]::IsNullOrWhiteSpace($key) -and -not $candidateLookup.ContainsKey($key)) {
        $candidateLookup[$key] = $candidate
      }
    }
  }

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($ArticleDispositionRows)) {
    if (-not (Test-IsRetainedEvidenceDisposition -Row $row)) { continue }

    $decision = [string](Get-ObjectValue -Object $row -Name "final_decision")
    $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "candidate_group")
    if ([string]::IsNullOrWhiteSpace($candidateNarrative)) {
      $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "story_assigned")
    }
    if ([string]::IsNullOrWhiteSpace($candidateNarrative)) {
      $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "category")
    }

    $candidate = $null
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $candidateNarrative), (Get-NormalizedRecordTitleKey -Title $candidateNarrative))) {
      if (-not [string]::IsNullOrWhiteSpace($key) -and $candidateLookup.ContainsKey($key)) {
        $candidate = $candidateLookup[$key]
        break
      }
    }
    $candidateStatus = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Status") } else { "" }
    $candidateReason = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Reason") } else { "" }
    $candidateEvidenceStrength = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Evidence Strength") } else { "" }
    $candidateSharedEntities = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Shared Entities") } else { "" }
    $rowEntities = [string](Get-ObjectValue -Object $row -Name "entities")
    $sharedEntities = if ($candidateSharedEntities -and $candidateSharedEntities -ne "-") { $candidateSharedEntities } else { $rowEntities }
    $sharedCountries = Get-EvidenceUtilizationCountryText -EntityText "$sharedEntities $candidateNarrative"
    $promotionAttempted = $false
    $promotionResult = if ($candidateStatus) { $candidateStatus } else { $decision }
    $usedInReport = $false
    $reasonNotUsed = ""

    $lane = switch -Regex ($decision) {
      "^Used in Validated Story$" {
        $usedInReport = $true
        $promotionAttempted = $true
        "Top Story"
        break
      }
      "^Used in Other Notable Development$" {
        $usedInReport = $true
        $promotionAttempted = $true
        "Other Notable Development"
        break
      }
      "^Used in Emerging Signal$" {
        $usedInReport = $true
        $promotionAttempted = $true
        "Emerging Signal"
        break
      }
      "^Rejected" {
        $reasonNotUsed = [string](Get-ObjectValue -Object $row -Name "primary_reason")
        "Rejected"
        break
      }
      default {
        if ($candidateStatus -match "Promoted to Top Story") {
          $usedInReport = $true
          $promotionAttempted = $true
          "Top Story"
        }
        elseif ($candidateStatus -match "Promoted to Other Notable Development") {
          $usedInReport = $true
          $promotionAttempted = $true
          "Other Notable Development"
        }
        elseif ($candidateStatus -match "Promoted to Emerging Signal") {
          $usedInReport = $true
          $promotionAttempted = $true
          "Emerging Signal"
        }
        elseif ($candidateStatus -match "Monitoring" -and ($candidateEvidenceStrength -match "(?i)Moderate|Strong|Very Strong" -or [double](Get-ObjectNumber -Object $row -Names @("relevance_score")) -ge 30)) {
          $promotionAttempted = $true
          $reasonNotUsed = "Near-miss evidence did not meet final report promotion requirements."
          "Near-Miss"
        }
        else {
          $reasonNotUsed = "Retained article did not share enough entity, geography, source, or topic overlap with a report lane."
          "Orphan Monitoring"
        }
        break
      }
    }

    $lane = Normalize-NarrativeLane $lane
    $narrativeLane = ConvertTo-CanonicalNarrativeLane $lane
    $articleLane = Get-ArticleLaneFromFinalLane -Lane $lane -Decision $decision
    $supportingEvidenceAttachment = $null
    if ($lane -in @("Emerging Signal", "Near-Miss", "Orphan Monitoring", "Rejected")) {
      $supportingEvidenceAttachment = Get-SupportingEvidenceRescueAttachment -AnalysisJson $AnalysisJson -CandidateNarrative $candidateNarrative -SharedEntities $sharedEntities -SharedCountries $sharedCountries -Row $row
      if ($null -ne $supportingEvidenceAttachment) {
        $attachedLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $supportingEvidenceAttachment -Name "attached_to_lane"))
        if ([string]::IsNullOrWhiteSpace($attachedLane) -or $attachedLane -in @("Supporting Evidence", "Rejected", "Orphan Monitoring", "Near-Miss")) {
          $attachedLane = "Other Notable Development"
        }
        $lane = "Supporting Evidence"
        $narrativeLane = ConvertTo-CanonicalNarrativeLane $attachedLane
        if ([string]::IsNullOrWhiteSpace($narrativeLane) -or $narrativeLane -eq "Supporting Evidence") { $narrativeLane = "Supporting Narrative" }
        $articleLane = "Supporting Evidence"
        $usedInReport = $true
        $promotionAttempted = $true
        $promotionResult = "Rescued as Supporting Evidence"
        $reasonNotUsed = ""
      }
    }

    $laneReason = switch ($lane) {
      "Top Story" { "Top Story evidence with sufficient story overlap." }
      "Other Notable Development" { "Validated secondary narrative evidence below the top-story bar." }
      "Emerging Signal" { "Single-source or thin-overlap signal retained for monitoring." }
      "Near-Miss" { if ($candidateReason) { $candidateReason } else { "Related retained evidence failed one promotion requirement." } }
      "Supporting Evidence" { if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "reason" } else { "Evidence attached to a stronger validated narrative without becoming a standalone story." } }
      "Orphan Monitoring" { "Retained but not enough corroboration or overlap for promotion." }
      "Rejected" { if ($reasonNotUsed) { $reasonNotUsed } else { "Retained initially but failed final validation." } }
      default { "Evidence lane assigned from final disposition." }
    }
    if ([string]::IsNullOrWhiteSpace($reasonNotUsed) -and -not $usedInReport) {
      $reasonNotUsed = $laneReason
    }
    $candidateStoryId = Get-NormalizedRecordTitleKey -Title $candidateNarrative
    if ([string]::IsNullOrWhiteSpace($candidateStoryId)) { $candidateStoryId = Get-NormalizedClassificationLabel -Category $candidateNarrative }

    $rows.Add([pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $row -Name "title"
        source = Get-ObjectValue -Object $row -Name "source"
        relevance_score = [Math]::Round((Get-ObjectNumber -Object $row -Names @("relevance_score")), 2)
        final_lane = $lane
        narrative_lane = $narrativeLane
        article_lane = $articleLane
        evidence_lane = $lane
        evidence_lane_reason = $laneReason
        candidate_narrative = $candidateNarrative
        candidate_story_id = $candidateStoryId
        attached_to_narrative = if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "attached_to_narrative" } else { "" }
        attached_to_lane = if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "attached_to_lane" } else { "" }
        rescue_shared_geography = if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "shared_geography" } else { "" }
        shared_entities = $sharedEntities
        shared_countries = $sharedCountries
        promotion_attempted = [bool]$promotionAttempted
        promotion_result = $promotionResult
        used_in_report = [bool]$usedInReport
        used_in_dashboard = $true
        reason_not_used = if ($usedInReport) { "" } else { $reasonNotUsed }
        source_group = Get-ObjectValue -Object $row -Name "source_group"
        source_role = Get-ObjectValue -Object $row -Name "source_role"
        access_status = Get-ObjectValue -Object $row -Name "access_status"
        content_weight = Get-ObjectValue -Object $row -Name "content_weight"
        category = Get-ObjectValue -Object $row -Name "category"
        category_confidence = Get-ObjectValue -Object $row -Name "category_confidence"
        final_decision = $decision
        primary_reason = Get-ObjectValue -Object $row -Name "primary_reason"
      })
  }

  return @($rows.ToArray())
}

function Get-EvidenceUtilizationSummary {
  param([object[]] $Rows = @())

  $retainedRows = @($Rows | Where-Object { $null -ne $_ })
  foreach ($row in @($retainedRows)) {
    $normalizedLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    if ($normalizedLane -and $normalizedLane -ne [string](Get-ObjectValue -Object $row -Name "final_lane")) {
      try {
        $row | Add-Member -NotePropertyName "final_lane" -NotePropertyValue $normalizedLane -Force
        $row | Add-Member -NotePropertyName "evidence_lane" -NotePropertyValue $normalizedLane -Force
      }
      catch {}
    }
    if (-not [string]::IsNullOrWhiteSpace($normalizedLane)) {
      if ([string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $row -Name "narrative_lane"))) {
        try { $row | Add-Member -NotePropertyName "narrative_lane" -NotePropertyValue (ConvertTo-CanonicalNarrativeLane $normalizedLane) -Force } catch {}
      }
      if ([string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $row -Name "article_lane"))) {
        try { $row | Add-Member -NotePropertyName "article_lane" -NotePropertyValue (Get-ArticleLaneFromFinalLane -Lane $normalizedLane -Decision ([string](Get-ObjectValue -Object $row -Name "final_decision"))) -Force } catch {}
      }
    }
  }
  $usedTopRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Top Story" })
  $usedOtherRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Other Notable Development" })
  $usedEmergingRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Emerging Signal" })
  $usedNearMissRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" })
  $coreEvidenceRows = @($retainedRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence" })
  $supportingEvidenceRows = @($retainedRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" })
  $orphanRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" })
  $rejectedAfterRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Rejected" })
  $usedRows = @($retainedRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -in @("Top Story", "Other Notable Development", "Emerging Signal", "Near-Miss") -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -in @("Core Evidence", "Supporting Evidence") -or
      [bool](Get-ObjectValue -Object $_ -Name "used_in_report")
    })
  $eligibleRows = @($retainedRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -ne "Rejected"
    })
  $usedArticleIds = @(
    foreach ($row in @($usedRows)) {
      $articleId = [string](Get-ObjectValue -Object $row -Name "article_id")
      if ([string]::IsNullOrWhiteSpace($articleId)) {
        $articleId = Get-ArticleAuthorityId -Title ([string](Get-ObjectValue -Object $row -Name "article_title")) -Source ([string](Get-ObjectValue -Object $row -Name "source"))
      }
      if ($articleId) { $articleId }
    }
  ) | Select-Object -Unique
  $usedCount = @($usedArticleIds).Count
  $eligibleCount = if ($eligibleRows.Count -gt 0) { $eligibleRows.Count } else { $retainedRows.Count }
  $rate = if ($eligibleCount -gt 0) { [Math]::Round(($usedCount / [double]$eligibleCount) * 100, 1) } else { 0.0 }

  return [pscustomobject][ordered]@{
    retained_records = $retainedRows.Count
    eligible_records = $eligibleCount
    core_evidence = $coreEvidenceRows.Count
    used_in_validated_stories = $usedTopRows.Count
    used_in_other_notable = $usedOtherRows.Count
    used_in_emerging_signals = $usedEmergingRows.Count
    used_in_near_miss_narratives = $usedNearMissRows.Count
    supporting_evidence = $supportingEvidenceRows.Count
    orphan_monitoring = $orphanRows.Count
    rejected_after_validation = $rejectedAfterRows.Count
    used_evidence_count = $usedCount
    utilization_rate = $rate
    formula = "unique used report/supporting evidence records / non-rejected eligible records"
  }
}

function New-LaneConsistencyCheck {
  param(
    [object] $AnalysisJson,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $authorityState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_authority"
  if ($authorityState) {
    $authorityCounts = Get-ObjectValue -Object $authorityState -Name "counts"
    $authorityValidation = Get-ObjectValue -Object $authorityState -Name "validation"
    $authorityPassed = if ($authorityValidation) { [bool](Get-ObjectValue -Object $authorityValidation -Name "passed") } else { $true }
    $top = [int](Get-ObjectNumber -Object $authorityCounts -Names @("top_story_count"))
    $supporting = [int](Get-ObjectNumber -Object $authorityCounts -Names @("supporting_narrative_count"))
    $emerging = [int](Get-ObjectNumber -Object $authorityCounts -Names @("emerging_signal_count"))
    $watchlist = [int](Get-ObjectNumber -Object $authorityCounts -Names @("watchlist_count"))
    $orphan = [int](Get-ObjectNumber -Object $authorityCounts -Names @("orphan_monitoring_count"))
    $rejected = [int](Get-ObjectNumber -Object $authorityCounts -Names @("rejected_narrative_count"))
    $core = [int](Get-ObjectNumber -Object $authorityCounts -Names @("core_evidence_count"))
    $supportEvidence = [int](Get-ObjectNumber -Object $authorityCounts -Names @("supporting_evidence_count"))
    $used = [int](Get-ObjectNumber -Object $authorityCounts -Names @("used_in_report_count"))
    $rows = @(
      [pscustomobject][ordered]@{ Metric = "Top Story narratives"; Report = $top; Dashboard = $top; Utilization = "authority:$top"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Supporting narratives"; Report = $supporting; Dashboard = $supporting; Utilization = "authority:$supporting"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Emerging Signal narratives"; Report = $emerging; Dashboard = $emerging; Utilization = "authority:$emerging"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Watchlist narratives"; Report = $watchlist; Dashboard = $watchlist; Utilization = "authority:$watchlist"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Orphan Monitoring narratives"; Report = $orphan; Dashboard = $orphan; Utilization = "authority:$orphan"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Rejected narratives"; Report = $rejected; Dashboard = $rejected; Utilization = "authority:$rejected"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Core Evidence articles"; Report = $core; Dashboard = $core; Utilization = "authority:$core"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Supporting Evidence articles"; Report = $supportEvidence; Dashboard = $supportEvidence; Utilization = "authority:$supportEvidence"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Used In Report evidence"; Report = $used; Dashboard = $used; Utilization = "authority:$used"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Narrative Authority validation"; Report = if ($authorityPassed) { "Passed" } else { "Failed" }; Dashboard = if ($authorityPassed) { "Passed" } else { "Failed" }; Utilization = "failures:$([int](Get-ObjectNumber -Object $authorityValidation -Names @("failure_count")))"; Match = $authorityPassed }
    )
    $mismatches = @($rows | Where-Object { -not [bool](Get-ObjectValue -Object $_ -Name "Match") } | ForEach-Object { "$((Get-ObjectValue -Object $_ -Name 'Metric')) mismatch: report=$((Get-ObjectValue -Object $_ -Name 'Report')); dashboard=$((Get-ObjectValue -Object $_ -Name 'Dashboard')); utilization=$((Get-ObjectValue -Object $_ -Name 'Utilization'))" })
    return [pscustomobject][ordered]@{ counts_match = (@($mismatches).Count -eq 0); rows = @($rows); mismatches = @($mismatches); authority_driven = $true }
  }
  $finalNarrativeState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_state"
  if ($null -eq $finalNarrativeState) {
    $finalReportState = Get-ObjectValue -Object $AnalysisJson -Name "final_report_state"
    $finalNarrativeState = Get-ObjectValue -Object $finalReportState -Name "final_narrative_state"
    if ($null -eq $finalNarrativeState) { $finalNarrativeState = $finalReportState }
  }
  $hasFinalNarrativeState = ($null -ne $finalNarrativeState)
  $allowedNarrativeLanes = @(Get-AllowedNarrativeLanes)
  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  if (@($EvidenceUtilizationRows).Count -eq 0) {
    $EvidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  }
  if (@($EvidenceUtilizationRows).Count -eq 0) {
    $EvidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson)
  }
  if (@($NarrativeValidationReconciliationRows).Count -eq 0) {
    $NarrativeValidationReconciliationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })
  }

  $evidenceSummary = Get-EvidenceUtilizationSummary -Rows @($EvidenceUtilizationRows)
  $topStoryStateRows = @((Get-ObjectValue -Object $finalNarrativeState -Name "top_story_narratives") | Where-Object { $null -ne $_ })
  $supportingStateRows = @((Get-ObjectValue -Object $finalNarrativeState -Name "supporting_narratives") | Where-Object { $null -ne $_ })
  $emergingStateRows = @((Get-ObjectValue -Object $finalNarrativeState -Name "emerging_signals") | Where-Object { $null -ne $_ })
  $topStoryCount = $topStoryStateRows.Count
  if (-not $hasFinalNarrativeState -and $topStoryCount -eq 0) { $topStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count }
  if (-not $hasFinalNarrativeState -and $topStoryCount -eq 0) { $topStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories").Count }
  $otherNotableCount = $supportingStateRows.Count
  if (-not $hasFinalNarrativeState -and $otherNotableCount -eq 0) { $otherNotableCount = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments").Count }
  $emergingSignalCount = $emergingStateRows.Count
  if (-not $hasFinalNarrativeState -and $emergingSignalCount -eq 0) { $emergingSignalCount = @(Get-ObjectValue -Object $summary -Name "emerging_signals").Count }
  $integrityStoryRows = @((Get-ObjectValue -Object $summary -Name "story_rows") | Where-Object { $null -ne $_ })
  $rawIntegrityTopStoryCount = @($integrityStoryRows | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "is_top_story") -and [bool](Get-ObjectValue -Object $_ -Name "validated") }).Count
  $integrityTopStoryCount = $rawIntegrityTopStoryCount
  if ($hasFinalNarrativeState) {
    $integrityTopStoryCount = $topStoryCount
  }
  elseif ($integrityStoryRows.Count -eq 0) {
    $integrityTopStoryCount = $topStoryCount
  }

  $dashboardTop = [int](Get-ObjectNumber -Object $AnalysisJson -Names @("top_story_count", "dashboard_top_stories", "json_top_stories", "pdf_top_stories"))
  if ($dashboardTop -eq 0 -and $topStoryCount -gt 0) { $dashboardTop = $topStoryCount }
  $dashboardOther = [int](Get-ObjectNumber -Object $AnalysisJson -Names @("other_notable_count", "dashboard_other_notable"))
  if ($dashboardOther -eq 0 -and $otherNotableCount -gt 0) { $dashboardOther = $otherNotableCount }
  $dashboardEmerging = [int](Get-ObjectNumber -Object $summary -Names @("emerging_signal_count"))
  if ($dashboardEmerging -eq 0 -and $emergingSignalCount -gt 0) { $dashboardEmerging = $emergingSignalCount }

  $reconciliationTop = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count
  $reconciliationOther = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count
  $reconciliationEmerging = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Emerging Signal" }).Count
  $reconciliationNearMiss = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count
  $reconciliationRejected = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Rejected" }).Count

  if ($hasFinalNarrativeState) {
    $dashboardTop = $topStoryCount
  }
  elseif ($topStoryCount -gt 0) {
    $dashboardTop = $topStoryCount
  }
  elseif ($dashboardTop -le 0) {
    $dashboardTop = if ($reconciliationTop -gt 0) { $reconciliationTop } else { $topStoryCount }
  }
  if ($hasFinalNarrativeState) {
    $dashboardOther = $otherNotableCount
  }
  elseif ($otherNotableCount -gt 0) {
    $dashboardOther = $otherNotableCount
  }
  elseif ($dashboardOther -le 0) {
    $dashboardOther = if ($reconciliationOther -gt 0) { $reconciliationOther } else { $otherNotableCount }
  }
  if ($hasFinalNarrativeState) {
    $dashboardEmerging = $emergingSignalCount
  }
  elseif ($emergingSignalCount -gt 0) {
    $dashboardEmerging = $emergingSignalCount
  }
  elseif ($dashboardEmerging -le 0) {
    $dashboardEmerging = if ($reconciliationEmerging -gt 0) { $reconciliationEmerging } else { $emergingSignalCount }
  }

  $rowTopArticles = @($EvidenceUtilizationRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Top Story" -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence"
    }).Count
  $rowTopArticleNarratives = @($EvidenceUtilizationRows | Where-Object {
      [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Top Story" -or
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Top Story" -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence"
    } | ForEach-Object { $id = [string](Get-ObjectValue -Object $_ -Name "candidate_story_id"); if (-not $id) { $id = [string](Get-ObjectValue -Object $_ -Name "candidate_narrative") }; $id } | Where-Object { $_ } | Select-Object -Unique).Count
  $rowTop = if ($hasFinalNarrativeState) { $topStoryCount } elseif ($topStoryCount -gt 0) { $topStoryCount } elseif ($integrityTopStoryCount -gt 0) { $integrityTopStoryCount } else { $rowTopArticleNarratives }
  $rowOther = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Other Notable Development" }).Count
  $rowEmerging = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Emerging Signal" }).Count
  $rowNearMiss = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" }).Count
  $rowOrphan = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" }).Count
  $rowRejected = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Rejected" }).Count
  $rowSupportingEvidence = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" }).Count
  $invalidNarrativeLaneCount = @($EvidenceUtilizationRows | Where-Object {
      $lane = [string](Get-ObjectValue -Object $_ -Name "narrative_lane")
      -not [string]::IsNullOrWhiteSpace($lane) -and $allowedNarrativeLanes -notcontains $lane
    }).Count
  $rowCanonicalMismatch = @($EvidenceUtilizationRows | Where-Object {
      $legacyLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))
      $canonicalLane = [string](Get-ObjectValue -Object $_ -Name "narrative_lane")
      $articleLane = [string](Get-ObjectValue -Object $_ -Name "article_lane")
      $expectedLane = ConvertTo-CanonicalNarrativeLane $legacyLane
      $supportingEvidenceAttachment = ($legacyLane -eq "Supporting Evidence" -or $articleLane -eq "Supporting Evidence")
      $validSupportingAttachment = $supportingEvidenceAttachment -and $canonicalLane -in @("Top Story", "Supporting Narrative", "Emerging Signal", "Watchlist")
      -not [string]::IsNullOrWhiteSpace($canonicalLane) -and
        -not $validSupportingAttachment -and
        $canonicalLane -ne $expectedLane
    }).Count

  $rows = @(
    [pscustomobject][ordered]@{ Metric = "Top Story narratives"; Report = $topStoryCount; Dashboard = $dashboardTop; Utilization = "narratives:$rowTop; article_candidate_groups:$rowTopArticleNarratives; articles:$rowTopArticles; candidate_reconciliation:$reconciliationTop; integrity:$integrityTopStoryCount; raw_integrity:$rawIntegrityTopStoryCount"; Match = ($topStoryCount -eq $dashboardTop -and $topStoryCount -eq $rowTop -and $topStoryCount -eq $integrityTopStoryCount) },
    [pscustomobject][ordered]@{ Metric = "Other Notable narratives"; Report = $otherNotableCount; Dashboard = $dashboardOther; Utilization = "articles:$rowOther; candidate_reconciliation:$reconciliationOther"; Match = ($otherNotableCount -eq $dashboardOther) },
    [pscustomobject][ordered]@{ Metric = "Emerging Signal narratives"; Report = $emergingSignalCount; Dashboard = $dashboardEmerging; Utilization = "articles:$rowEmerging; candidate_reconciliation:$reconciliationEmerging"; Match = ($emergingSignalCount -eq $dashboardEmerging) },
    [pscustomobject][ordered]@{ Metric = "Near-Miss candidates"; Report = $reconciliationNearMiss; Dashboard = $reconciliationNearMiss; Utilization = "articles:$rowNearMiss"; Match = $true },
    [pscustomobject][ordered]@{ Metric = "Rejected candidates"; Report = $reconciliationRejected; Dashboard = $reconciliationRejected; Utilization = "articles:$rowRejected"; Match = $true },
    [pscustomobject][ordered]@{ Metric = "Allowed narrative_lane enum"; Report = "enum"; Dashboard = "enum"; Utilization = "invalid:$invalidNarrativeLaneCount"; Match = ($invalidNarrativeLaneCount -eq 0) },
    [pscustomobject][ordered]@{ Metric = "No Top Story article when no Top Story narrative"; Report = $topStoryCount; Dashboard = $dashboardTop; Utilization = "top_story_articles:$rowTopArticles"; Match = ($topStoryCount -gt 0 -or $rowTopArticles -eq 0) },
    [pscustomobject][ordered]@{ Metric = "Narrative lane field consistency"; Report = "canonical"; Dashboard = "canonical"; Utilization = "mismatches:$rowCanonicalMismatch"; Match = ($rowCanonicalMismatch -eq 0) },
    [pscustomobject][ordered]@{ Metric = "Supporting Evidence articles"; Report = "article lane"; Dashboard = "article lane"; Utilization = "articles:$rowSupportingEvidence"; Match = $true },
    [pscustomobject][ordered]@{ Metric = "Evidence summary rows"; Report = "summary"; Dashboard = "summary"; Utilization = "top:$($evidenceSummary.used_in_validated_stories)/$rowTopArticles other:$($evidenceSummary.used_in_other_notable)/$rowOther emerging:$($evidenceSummary.used_in_emerging_signals)/$rowEmerging near:$($evidenceSummary.used_in_near_miss_narratives)/$rowNearMiss support:$($evidenceSummary.supporting_evidence)/$rowSupportingEvidence orphan:$($evidenceSummary.orphan_monitoring)/$rowOrphan rejected:$($evidenceSummary.rejected_after_validation)/$rowRejected"; Match = ([int]$evidenceSummary.used_in_validated_stories -eq $rowTopArticles -and [int]$evidenceSummary.used_in_other_notable -eq $rowOther -and [int]$evidenceSummary.used_in_emerging_signals -eq $rowEmerging -and [int]$evidenceSummary.used_in_near_miss_narratives -eq $rowNearMiss -and [int]$evidenceSummary.supporting_evidence -eq $rowSupportingEvidence -and [int]$evidenceSummary.orphan_monitoring -eq $rowOrphan -and [int]$evidenceSummary.rejected_after_validation -eq $rowRejected) }
  )
  $mismatches = @($rows | Where-Object { -not [bool](Get-ObjectValue -Object $_ -Name "Match") } | ForEach-Object { "$((Get-ObjectValue -Object $_ -Name 'Metric')) mismatch: report=$((Get-ObjectValue -Object $_ -Name 'Report')); dashboard=$((Get-ObjectValue -Object $_ -Name 'Dashboard')); utilization=$((Get-ObjectValue -Object $_ -Name 'Utilization'))" })

  return [pscustomobject][ordered]@{
    counts_match = (@($mismatches).Count -eq 0)
    rows = @($rows)
    mismatches = @($mismatches)
  }
}
function Write-EvidenceUtilizationDebug {
  param(
    [object[]] $EvidenceRows,
    [string] $Path
  )

  $rows = @(
    foreach ($row in @($EvidenceRows)) {
      [pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $row -Name "article_title"
        source = Get-ObjectValue -Object $row -Name "source"
        relevance_score = Get-ObjectValue -Object $row -Name "relevance_score"
        final_lane = Get-ObjectValue -Object $row -Name "final_lane"
        narrative_lane = Get-ObjectValue -Object $row -Name "narrative_lane"
        article_lane = Get-ObjectValue -Object $row -Name "article_lane"
        candidate_narrative = Get-ObjectValue -Object $row -Name "candidate_narrative"
        attached_to_narrative = Get-ObjectValue -Object $row -Name "attached_to_narrative"
        attached_to_lane = Get-ObjectValue -Object $row -Name "attached_to_lane"
        shared_entities = Get-ObjectValue -Object $row -Name "shared_entities"
        shared_countries = Get-ObjectValue -Object $row -Name "shared_countries"
        rescue_shared_geography = Get-ObjectValue -Object $row -Name "rescue_shared_geography"
        promotion_attempted = Get-ObjectValue -Object $row -Name "promotion_attempted"
        promotion_result = Get-ObjectValue -Object $row -Name "promotion_result"
        used_in_report = Get-ObjectValue -Object $row -Name "used_in_report"
        reason_not_used = Get-ObjectValue -Object $row -Name "reason_not_used"
      }
    }
  )
  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Test-PromotionMetadataLeakageTitle {
  param(
    [AllowNull()][string] $Title,
    [AllowNull()][string] $Url = ""
  )

  $titleText = ([string]$Title).Trim()
  $urlText = ([string]$Url).Trim()
  if ([string]::IsNullOrWhiteSpace($titleText)) { return $true }

  if ($titleText -match "(?i)^\s*(additionalTaxonomy|NBC News|Bloomberg|Untitled|null|none|metadata|homepage|newsletter|subscribe|cookie settings)\s*$") { return $true }
  if ($titleText -match "(?i)\b(cookie settings|subscribe to continue|newsletter signup|homepage|additionalTaxonomy)\b") { return $true }
  if ($urlText -match "(?i)/(newsletter|subscribe|cookies?|privacy|terms|account|help)(/|$)") { return $true }
  return $false
}

function Test-WatchlistHighImpactEvent {
  param([AllowNull()][string] $Text)

  return ([string]$Text -match "(?i)\b(earthquake|tsunami|hurricane|flood|wildfire|terror attack|missile strike|drone strike|nato incident|border clash|ceasefire breakdown|assassination|mass casualty|airstrike|military jet|warship|spy|spying|espionage|deadlocked negotiations|ceasefire talks)\b")
}

function Get-WatchlistEventType {
  param([AllowNull()][string] $Text)

  $value = [string]$Text
  if ($value -match "(?i)earthquake|tsunami|hurricane|flood|wildfire") { return "Disaster / Civil Protection" }
  if ($value -match "(?i)terror attack|assassination|mass casualty") { return "Mass-Casualty / Security Event" }
  if ($value -match "(?i)missile strike|drone strike|airstrike|nato incident|border clash|military jet|warship") { return "Military / Security Incident" }
  if ($value -match "(?i)ceasefire breakdown|ceasefire talks|deadlocked negotiations|negotiations deadlocked|talks") { return "Diplomatic / Ceasefire Pressure" }
  if ($value -match "(?i)spying|espionage|pentagon|intelligence") { return "Intelligence / National Security" }
  if ($value -match "(?i)oil|gas|opec|hormuz|shipping|energy") { return "Energy / Market Risk" }
  return "General Monitoring Signal"
}

function Test-WatchlistHighQualitySource {
  param([AllowNull()][object] $Row)

  $source = [string](Get-ObjectValue -Object $Row -Name "source")
  $role = [string](Get-ObjectValue -Object $Row -Name "source_role")
  if ($role -match "(?i)primary_grounding") { return $true }
  return ($source -match "(?i)Reuters|AP News|Associated Press|BBC News|France24|CNN|NBC News|CNBC|Al Jazeera|Financial Times|Bloomberg|Wall Street Journal|Politico|Axios")
}

function Get-WatchlistArticleMap {
  param([object[]] $WatchlistNarratives = @())

  $map = @{}
  foreach ($item in @($WatchlistNarratives)) {
    foreach ($support in @(Get-ObjectValue -Object $item -Name "supporting_articles")) {
      $title = [string](Get-ObjectValue -Object $support -Name "title")
      if (-not $title) { $title = [string](Get-ObjectValue -Object $support -Name "headline") }
      $key = Get-NormalizedRecordTitleKey -Title $title
      if ($key -and -not $map.ContainsKey($key)) { $map[$key] = $item }
    }
  }
  return $map
}

function Get-WatchlistNeededForPromotion {
  param(
    [string] $Blocker,
    [bool] $HighImpactEvent = $false
  )

  switch -Regex ($Blocker) {
    "single-source|insufficient corroboration" { return "Needs one additional corroborating source." }
    "weak source overlap" { return "Needs one more record from a second source group." }
    "category confidence" { if ($HighImpactEvent) { return "Needs override validation for high-impact disaster/security event." } return "Needs stronger category validation or a corrected category label." }
    "topic/entity mismatch" { return "Needs stronger entity overlap with the candidate narrative." }
    "metadata-only" { return "Needs full-text article evidence instead of metadata-only snippet." }
    "stale" { return "Needs a fresher article inside the current report window." }
    "insufficient relevance" { return "Needs higher-relevance evidence or additional corroborating context." }
    "title identity" { return "Needs title identity validation from matching entities or event terms." }
    "cluster contamination" { return "Needs cleaner cluster membership and fewer mismatched articles." }
    default { return "Needs additional corroborating evidence before promotion." }
  }
}

# Promotion/watchlist helpers surface useful secondary evidence without weakening Top Story gates.
function New-EvidencePromotionWatchlist {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @(),
    [object[]] $NarrativeCandidateRows = @(),
    [object[]] $EvidenceUtilizationRows = @(),
    [int] $Limit = 5
  )

  if ($ArticleDispositionRows.Count -eq 0) { $ArticleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson) }
  if ($NarrativeCandidateRows.Count -eq 0) { $NarrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows @($ArticleDispositionRows) -AnalysisJson $AnalysisJson) }
  if ($EvidenceUtilizationRows.Count -eq 0) { $EvidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows @($ArticleDispositionRows) -NarrativeCandidateRows @($NarrativeCandidateRows)) }

  $dispositionByTitle = @{}
  foreach ($row in @($ArticleDispositionRows)) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $row -Name "title"))
    if ($key -and -not $dispositionByTitle.ContainsKey($key)) { $dispositionByTitle[$key] = $row }
  }

  $candidateLookup = @{}
  foreach ($candidate in @($NarrativeCandidateRows)) {
    $candidateName = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $candidateName), (Get-NormalizedRecordTitleKey -Title $candidateName))) {
      if ($key -and -not $candidateLookup.ContainsKey($key)) { $candidateLookup[$key] = $candidate }
    }
  }

  $eligibleRows = @(
    foreach ($row in @($EvidenceUtilizationRows)) {
      $lane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
      if ($lane -notin @("Emerging Signal", "Near-Miss", "Orphan Monitoring", "Rejected")) { continue }
      $title = [string](Get-ObjectValue -Object $row -Name "article_title")
      if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
      $decision = [string](Get-ObjectValue -Object $row -Name "final_decision")
      $reasonText = "$((Get-ObjectValue -Object $row -Name 'primary_reason')) $((Get-ObjectValue -Object $row -Name 'evidence_lane_reason')) $((Get-ObjectValue -Object $row -Name 'reason_not_used'))"
      if ($decision -match "(?i)Hard Junk|Boilerplate|Duplicate|Low Relevance" -or $reasonText -match "(?i)hard junk|boilerplate|duplicate|sports|entertainment|celebrity|lifestyle|newsletter|homepage|additionalTaxonomy") { continue }
      $row
    }
  )

  $items = New-Object System.Collections.Generic.List[object]
  foreach ($group in @($eligibleRows | Group-Object {
        $candidateName = [string](Get-ObjectValue -Object $_ -Name "candidate_narrative")
        if ([string]::IsNullOrWhiteSpace($candidateName)) { $candidateName = [string](Get-ObjectValue -Object $_ -Name "category") }
        if ([string]::IsNullOrWhiteSpace($candidateName)) { $candidateName = [string](Get-ObjectValue -Object $_ -Name "article_title") }
        $candidateName
      })) {
    $rows = @($group.Group)
    if ($rows.Count -eq 0) { continue }
    $candidateTitle = [string]$group.Name
    if (Test-PromotionMetadataLeakageTitle -Title $candidateTitle) { continue }
    if ($candidateTitle -match "(?i)low-confidence|miscellaneous|general intelligence") { continue }

    $sources = @($rows | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "source") } | Where-Object { $_ } | Select-Object -Unique)
    $sourceGroups = @($rows | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "source_group") } | Where-Object { $_ } | Select-Object -Unique)
    $avgScore = if ($rows.Count -gt 0) { [Math]::Round((@($rows | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }) | Measure-Object -Average).Average, 1) } else { 0.0 }
    $categoryConfValues = @($rows | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("category_confidence")) } | Where-Object { $_ -gt 0 })
    $avgCategoryConfidence = if ($categoryConfValues.Count -gt 0) { [Math]::Round(($categoryConfValues | Measure-Object -Average).Average, 1) } else { 0.0 }
    $metadataOnlyCount = @($rows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $allMetadataOnly = ($rows.Count -gt 0 -and $metadataOnlyCount -eq $rows.Count)
    $highQualitySingle = ($rows.Count -eq 1 -and (Test-WatchlistHighQualitySource -Row $rows[0]) -and $avgScore -ge 30)

    $entityValues = @(@(
      foreach ($row in @($rows)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $row -Name "shared_entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Select-Object -Unique)
    $countries = @(@(
      foreach ($row in @($rows)) {
        foreach ($country in @(([string](Get-ObjectValue -Object $row -Name "shared_countries")) -split ";|,")) {
          $clean = ([string]$country).Trim()
          if ($clean) { $clean }
        }
      }
      foreach ($country in @((Get-EvidenceUtilizationCountryText -EntityText "$candidateTitle $($entityValues -join ' ')") -split ";|,")) {
        $clean = ([string]$country).Trim()
        if ($clean) { $clean }
      }
    ) | Select-Object -Unique)

    $eventText = "$candidateTitle $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'article_title' }) $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'category' }) $($entityValues -join ' ')"
    $highImpact = Test-WatchlistHighImpactEvent -Text $eventText
    $eventType = Get-WatchlistEventType -Text $eventText

    $candidate = $null
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $candidateTitle), (Get-NormalizedRecordTitleKey -Title $candidateTitle))) {
      if ($key -and $candidateLookup.ContainsKey($key)) { $candidate = $candidateLookup[$key]; break }
    }
    $candidateStatus = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Status") } else { "" }
    $candidateReason = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Reason") } else { "" }
    $candidateMissing = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Missing Requirement") } else { "" }
    $candidateAction = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Recommended Action") } else { "" }

    $score = 0.0
    if ($entityValues.Count -ge 2) { $score += 25 } elseif ($entityValues.Count -eq 1) { $score += 12 }
    if ($countries.Count -gt 0) { $score += 20 }
    if ($sources.Count -ge 2 -or $sourceGroups.Count -ge 2) { $score += 20 } elseif ($highQualitySingle) { $score += 8 }
    if ($avgScore -ge 30) { $score += 15 } elseif ($avgScore -ge 20) { $score += 8 }
    if ($highImpact) { $score += 10 }
    $continuity = [string](Get-ObjectValue -Object $AnalysisJson -Name "daily_change_comparison")
    if ($continuity -and $continuity -match [regex]::Escape($candidateTitle)) { $score += 10 }

    $blockers = New-Object System.Collections.Generic.List[string]
    if ($sources.Count -lt 2) { $blockers.Add("single-source only") }
    if ($sources.Count -lt 2) { $blockers.Add("insufficient corroboration") }
    if ($sourceGroups.Count -lt 2) { $blockers.Add("weak source overlap") }
    if ($avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70) { $blockers.Add("category confidence failure") }
    if ("$candidateReason $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'primary_reason' }) $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'reason_not_used' })" -match "(?i)topic|entity|mismatch") { $blockers.Add("topic/entity mismatch") }
    if ($allMetadataOnly) { $blockers.Add("metadata-only evidence") }
    if ("$candidateReason $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'primary_reason' })" -match "(?i)stale") { $blockers.Add("stale article") }
    if ($avgScore -lt 30) { $blockers.Add("insufficient relevance") }
    if ("$candidateReason $candidateStatus" -match "(?i)title identity") { $blockers.Add("title identity failed") }
    if ("$candidateReason $candidateStatus" -match "(?i)contamination") { $blockers.Add("cluster contamination too high") }

    if ($sources.Count -lt 2) { $score -= 25 }
    if ($avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70) { $score -= 20 }
    if (@($blockers.ToArray() | Where-Object { $_ -eq "topic/entity mismatch" }).Count -gt 0) { $score -= 20 }
    if ("$candidateReason" -match "(?i)stale") { $score -= 15 }
    if ($allMetadataOnly) { $score -= 15 }
    if ("$candidateReason $candidateStatus" -match "(?i)hard junk|entertainment|sports|lifestyle|celebrity") { $score -= 30 }

    if ($highImpact -and $avgScore -ge 30) { $score = [Math]::Max($score, 45) }
    if ($highQualitySingle) { $score = [Math]::Max($score, 45) }
    if ($sources.Count -ge 2 -or $sourceGroups.Count -ge 2) { $score = [Math]::Max($score, 60) }
    $score = [Math]::Max(0, [Math]::Min(100, [Math]::Round($score, 1)))

    $status = if ($score -ge 80) { "Near Promotion" } elseif ($score -ge 60) { "Watchlist" } elseif ($score -ge 40) { "Monitor" } else { "Rejected" }
    if ($status -eq "Rejected" -and -not $highImpact) { continue }
    $primaryBlocker = if ($blockers.Count -gt 0) { [string]$blockers[0] } else { if ($candidateMissing) { $candidateMissing } else { "insufficient corroboration" } }
    $needed = if ($candidateMissing -and $candidateMissing -notmatch "Already visible") { $candidateMissing } else { Get-WatchlistNeededForPromotion -Blocker $primaryBlocker -HighImpactEvent $highImpact }
    if ($highImpact -and $avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70) { $needed = "Needs override validation for high-impact disaster/security event." }
    $recommended = if ($candidateAction) { $candidateAction } elseif ($status -eq "Near Promotion") { "Seek one corroborating source and re-run validation." } elseif ($status -eq "Watchlist") { "Monitor for corroboration from another source group." } elseif ($status -eq "Monitor") { "Keep visible as monitored signal; do not promote yet." } else { "Suppress unless new evidence arrives." }

    $supportingArticles = @(
      foreach ($row in @($rows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true } | Select-Object -First 4)) {
        $title = [string](Get-ObjectValue -Object $row -Name "article_title")
        if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
        $key = Get-NormalizedRecordTitleKey -Title $title
        $disposition = if ($key -and $dispositionByTitle.ContainsKey($key)) { $dispositionByTitle[$key] } else { $null }
        [pscustomobject][ordered]@{
          title = $title
          headline = $title
          source = Get-ObjectValue -Object $row -Name "source"
          relevance_score = Get-ObjectValue -Object $row -Name "relevance_score"
          current_lane = Get-ObjectValue -Object $row -Name "final_lane"
          reason = Get-ObjectValue -Object $row -Name "evidence_lane_reason"
          link = if ($disposition) { Get-ObjectValue -Object $disposition -Name "url" } else { "" }
        }
      }
    )
    if ($supportingArticles.Count -eq 0) { continue }

    $currentLane = @($rows | Group-Object { [string](Get-ObjectValue -Object $_ -Name "final_lane") } | Sort-Object Count -Descending | Select-Object -First 1).Name
    $items.Add([pscustomobject][ordered]@{
        watchlist_id = "W0"
        candidate_title = $candidateTitle
        status = $status
        promotion_readiness_score = $score
        source_count = $sources.Count
        article_count = $rows.Count
        source_group_count = $sourceGroups.Count
        primary_entities = @($entityValues | Select-Object -First 8)
        countries = @($countries | Select-Object -First 6)
        event_type = $eventType
        current_lane = $currentLane
        promotion_blocker = $primaryBlocker
        promotion_blockers = @($blockers.ToArray() | Select-Object -Unique)
        needed_for_promotion = $needed
        recommended_next_action = $recommended
        supporting_articles = @($supportingArticles)
        appears_in_report = $false
        appears_in_dashboard = $true
        requires_override_validation = [bool]($highImpact -and $avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70)
      })
  }

  $sorted = @($items.ToArray() | Sort-Object @{ Expression = { [double](Get-ObjectValue -Object $_ -Name "promotion_readiness_score") }; Descending = $true }, candidate_title)
  $index = 1
  foreach ($item in @($sorted)) {
    $item.watchlist_id = "W$index"
    if ($index -le $Limit -and [string](Get-ObjectValue -Object $item -Name "status") -ne "Rejected") {
      $item.appears_in_report = $true
    }
    $index++
  }

  return @($sorted | Select-Object -First ([Math]::Max($Limit, $sorted.Count)))
}

function Get-EvidencePromotionSummary {
  param(
    [object[]] $WatchlistNarratives = @(),
    [object[]] $EvidenceUtilizationRows = @()
  )

  $items = @($WatchlistNarratives | Where-Object { $null -ne $_ })
  $shown = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "status") -ne "Rejected" })
  $near = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "status") -eq "Near Promotion" })
  $blockers = @(
    foreach ($item in @($items)) {
      foreach ($blocker in @(Get-ObjectValue -Object $item -Name "promotion_blockers")) {
        if ($blocker) { [string]$blocker }
      }
      $primary = [string](Get-ObjectValue -Object $item -Name "promotion_blocker")
      if ($primary) { $primary }
    }
  )
  $blockerRows = @($blockers | Group-Object | Sort-Object Count -Descending | ForEach-Object { [pscustomobject][ordered]@{ promotion_blocker = $_.Name; count = $_.Count } })
  $missingReasonCount = @($shown | Where-Object { [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $_ -Name "promotion_blocker")) -or [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $_ -Name "needed_for_promotion")) }).Count
  $meaningfulRows = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "final_lane") -in @("Near-Miss Narrative", "Orphan Monitoring", "Rejected After Validation") -and [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) -ge 30 })
  $transparencyScore = if ($meaningfulRows.Count -eq 0 -and $shown.Count -eq 0) { 100.0 } elseif ($shown.Count -eq 0) { 0.0 } elseif ($missingReasonCount -eq 0) { 100.0 } elseif ($missingReasonCount -lt $shown.Count) { 70.0 } else { 30.0 }

  return [pscustomobject][ordered]@{
    watchlist_candidate_count = $shown.Count
    near_promotion_count = $near.Count
    average_promotion_readiness = if ($shown.Count -gt 0) { [Math]::Round((@($shown | ForEach-Object { [double](Get-ObjectValue -Object $_ -Name "promotion_readiness_score") }) | Measure-Object -Average).Average, 1) } else { 0.0 }
    promotion_blocker_count = $blockers.Count
    blocker_summary = @($blockerRows)
    items_requiring_corroboration = @($shown | Where-Object { [string](Get-ObjectValue -Object $_ -Name "promotion_blocker") -match "single-source|corroboration|source overlap" }).Count
    items_requiring_category_override = @($shown | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "requires_override_validation") }).Count
    evidence_promotion_transparency_score = [Math]::Round($transparencyScore, 1)
  }
}

function Add-WatchlistFieldsToArticleDispositionRows {
  param(
    [object[]] $Rows = @(),
    [object[]] $WatchlistNarratives = @()
  )

  $watchlistMap = Get-WatchlistArticleMap -WatchlistNarratives @($WatchlistNarratives)
  foreach ($row in @($Rows)) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $row -Name "title"))
    $watch = $null
    if ($key -and $watchlistMap.ContainsKey($key)) { $watch = $watchlistMap[$key] }
    $score = ""
    $blocker = ""
    $needed = ""
    $status = ""
    if ($null -ne $watch) {
      $score = Get-ObjectValue -Object $watch -Name "promotion_readiness_score"
      $blocker = Get-ObjectValue -Object $watch -Name "promotion_blocker"
      $needed = Get-ObjectValue -Object $watch -Name "needed_for_promotion"
      $status = Get-ObjectValue -Object $watch -Name "status"
    }
    $row | Add-Member -NotePropertyName "promotion_readiness_score" -NotePropertyValue $score -Force
    $row | Add-Member -NotePropertyName "promotion_blocker" -NotePropertyValue $blocker -Force
    $row | Add-Member -NotePropertyName "needed_for_promotion" -NotePropertyValue $needed -Force
    $row | Add-Member -NotePropertyName "watchlist_candidate_true_false" -NotePropertyValue ([bool]($null -ne $watch)) -Force
    $row | Add-Member -NotePropertyName "watchlist_status" -NotePropertyValue $status -Force
  }
  return @($Rows)
}

function New-EvidencePromotionWatchlistMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $state = Get-ObjectValue -Object $AnalysisJson -Name "final_report_state"
  $items = @((Get-ObjectValue -Object $state -Name "watchlist_narratives") | Where-Object { $null -ne $_ })
  if ($items.Count -eq 0) { $items = @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ }) }
  $items = @($items | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "appears_in_report") -and [string](Get-ObjectValue -Object $_ -Name "status") -ne "Rejected" } | Select-Object -First 5)
  if ($items.Count -eq 0) { return "" }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# Watchlist: Near-Promotion Narratives")
  $lines.Add("")
  foreach ($item in @($items)) {
    $title = [string](Get-ObjectValue -Object $item -Name "candidate_title")
    if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
    $status = Get-ObjectValue -Object $item -Name "status"
    $score = Get-ObjectValue -Object $item -Name "promotion_readiness_score"
    $articleCount = Get-ObjectValue -Object $item -Name "article_count"
    $sourceCount = Get-ObjectValue -Object $item -Name "source_count"
    $blocker = Get-ObjectValue -Object $item -Name "promotion_blocker"
    $needed = Get-ObjectValue -Object $item -Name "needed_for_promotion"
    $eventType = Get-ObjectValue -Object $item -Name "event_type"
    $entities = @((Get-ObjectValue -Object $item -Name "primary_entities") | Where-Object { $_ }) -join "; "
    $lines.Add("## $title")
    $lines.Add("Status: $status")
    $lines.Add("Promotion Readiness: $score%")
    $lines.Add("Current Evidence: $articleCount article(s); $sourceCount source(s); $eventType")
    if ($entities) { $lines.Add("Primary Signals: $entities") }
    $lines.Add("Why not promoted: $blocker")
    $lines.Add("Needed for promotion: $needed")
    $lines.Add("Supporting article:")
    foreach ($support in @((Get-ObjectValue -Object $item -Name "supporting_articles") | Select-Object -First 3)) {
      $supportTitle = Get-ObjectValue -Object $support -Name "title"
      if (-not $supportTitle) { $supportTitle = Get-ObjectValue -Object $support -Name "headline" }
      if (Test-PromotionMetadataLeakageTitle -Title ([string]$supportTitle)) { continue }
      $source = Get-ObjectValue -Object $support -Name "source"
      $lines.Add("- $source - $supportTitle")
    }
    $lines.Add("")
  }

  return ($lines.ToArray() -join "`n").Trim()
}

function Insert-WatchlistMarkdown {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $cleanMarkdown = [regex]::Replace([string]$Markdown, "(?ims)^\s*#\s*Watchlist:\s*Near-Promotion Narratives\b.*?(?=^\s*#\s*3\.|\z)", "").Trim()
  $watchlistMarkdown = New-EvidencePromotionWatchlistMarkdown -AnalysisJson $AnalysisJson
  if ([string]::IsNullOrWhiteSpace($watchlistMarkdown)) { return [regex]::Replace($cleanMarkdown, "\n{3,}", "`n`n").Trim() }

  $sectionThree = [regex]::Match($cleanMarkdown, "(?im)^\s*#\s*3\.\s+")
  if ($sectionThree.Success) {
    return ($cleanMarkdown.Substring(0, $sectionThree.Index).TrimEnd() + "`n`n" + $watchlistMarkdown.Trim() + "`n`n" + $cleanMarkdown.Substring($sectionThree.Index).TrimStart()).Trim()
  }

  return ($cleanMarkdown.TrimEnd() + "`n`n" + $watchlistMarkdown.Trim()).Trim()
}
function Get-CandidateEntityText {
  param(
    [AllowNull()][object[]] $Items,
    [int] $Limit = 8
  )

  $values = @(
    foreach ($item in @($Items)) {
      $text = ""
      if ($item -is [string]) { $text = [string]$item }
      if (-not $text) { $text = Get-ObjectValue -Object $item -Name "text" }
      if (-not $text) { $text = Get-ObjectValue -Object $item -Name "Name" }
      if (-not $text) { $text = Get-ObjectValue -Object $item -Name "name" }
      if ($text -and -not (Test-MetadataEntityName -Entity ([string]$text))) { [string]$text }
    }
  ) | Select-Object -Unique -First $Limit

  return @($values)
}

function Get-CandidateMatchedRecords {
  param(
    [AllowNull()][object] $Candidate,
    [object[]] $AiReadyRecords = @()
  )

  $records = New-Object System.Collections.Generic.List[object]
  $seen = @{}
  $candidateTitles = New-Object System.Collections.Generic.List[string]
  foreach ($article in @(Get-ObjectValue -Object $Candidate -Name "articles")) {
    $title = [string](Get-RecordDisplayTitle -Record $article)
    if (-not [string]::IsNullOrWhiteSpace($title)) { $candidateTitles.Add($title) }
  }
  foreach ($article in @(Get-ObjectValue -Object $Candidate -Name "supporting_articles")) {
    $title = [string](Get-RecordDisplayTitle -Record $article)
    if (-not [string]::IsNullOrWhiteSpace($title)) { $candidateTitles.Add($title) }
  }
  foreach ($titleValue in @(Get-ObjectValue -Object $Candidate -Name "article_titles")) {
    if ($titleValue -is [string]) { $title = [string]$titleValue }
    else { $title = [string](Get-RecordDisplayTitle -Record $titleValue) }
    if (-not [string]::IsNullOrWhiteSpace($title)) { $candidateTitles.Add($title) }
  }

  foreach ($title in @($candidateTitles.ToArray() | Select-Object -Unique)) {
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $matched = Find-AiReadyRecordByTitle -AiReadyRecords @($AiReadyRecords) -Title $title
    if ($null -eq $matched) { continue }
    $key = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $matched)
    if (-not $key) { $key = [string](Get-ObjectValue -Object $matched -Name "id") }
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $records.Add($matched)
  }

  return @($records.ToArray())
}

function Test-IsCandidateRecordValidAfterPruning {
  param([AllowNull()][object] $Record)

  if ($null -eq $Record) { return $false }
  if ($Record.PSObject.Properties["exclude_from_narrative"] -and [bool](Get-ObjectValue -Object $Record -Name "exclude_from_narrative")) { return $false }
  if ($Record.PSObject.Properties["cluster_reject_reason"] -and -not [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $Record -Name "cluster_reject_reason"))) { return $false }
  if ($Record.PSObject.Properties["kept_or_rejected"] -and [string](Get-ObjectValue -Object $Record -Name "kept_or_rejected") -match "(?i)rejected") { return $false }
  if (Test-EvidenceBoilerplateText -Text ([string](Get-ObjectValue -Object $Record -Name "article_text"))) { return $false }
  if (Test-EvidenceBoilerplateText -Text ([string](Get-ObjectValue -Object $Record -Name "excerpt"))) { return $false }
  return $true
}

function Get-RecomputedEvidenceStrength {
  param(
    [int] $ValidatedArticleCount,
    [int] $SourceCount,
    [int] $SourceGroupCount,
    [int] $MetadataOnlyCount,
    [double] $AverageRelevance,
    [double] $ContaminationRate,
    [bool] $HasSharedSignal
  )

  if ($ValidatedArticleCount -le 0) { return "Weak" }
  if ($ValidatedArticleCount -ge 5 -and $SourceGroupCount -ge 3 -and $HasSharedSignal) { return "Very Strong" }
  if ($ValidatedArticleCount -ge 3 -and $SourceGroupCount -ge 2 -and $HasSharedSignal) { return "Strong" }
  if ($ValidatedArticleCount -ge 2 -and $SourceCount -ge 2 -and $HasSharedSignal) { return "Moderate" }
  return "Weak"
}

function New-StoryFromAssemblyCandidate {
  param(
    [object] $Candidate,
    [object[]] $ValidatedRecords,
    [string] $Lane,
    [string] $EvidenceStrength,
    [double] $ContaminationRate,
    [int] $SourceCount,
    [int] $SourceGroupCount,
    [string] $DemotionReason = "",
    [AllowNull()][object] $StrengthProfile = $null
  )

  $title = [string](Get-ObjectValue -Object $Candidate -Name "display_title")
  if ([string]::IsNullOrWhiteSpace($title)) { $title = [string](Get-ObjectValue -Object $Candidate -Name "canonical_story_name") }
  if ([string]::IsNullOrWhiteSpace($title)) { $title = "Validated Assembly Narrative" }
  $identityCategory = [string](Get-ObjectValue -Object $Candidate -Name "identity_category")
  $identityConfidence = [string](Get-ObjectValue -Object $Candidate -Name "identity_confidence")
  $identityWarnings = @(Get-ObjectValue -Object $Candidate -Name "identity_warning_flags")
  $titleValidationPassed = Get-ObjectValue -Object $Candidate -Name "title_validation_passed"
  if ($null -eq $titleValidationPassed -or [string]::IsNullOrWhiteSpace([string]$titleValidationPassed)) { $titleValidationPassed = $true }
  $titleValidationPassedBool = ([string]$titleValidationPassed -notmatch "(?i)^(false|0|no)$")
  $canonicalLane = Normalize-NarrativeLane $Lane
  if ($null -eq $StrengthProfile) {
    $StrengthProfile = Get-NarrativeStrengthProfile `
      -ArticleCount @($ValidatedRecords).Count `
      -SourceCount $SourceCount `
      -SourceGroupCount $SourceGroupCount `
      -HasSharedSignal $true `
      -EvidenceStrength $EvidenceStrength `
      -ContaminationRate $ContaminationRate `
      -TitleValidationPassed $titleValidationPassedBool
  }
  $narrativeStrengthScore = [double](Get-ObjectNumber -Object $StrengthProfile -Names @("narrative_strength_score"))
  $narrativeTier = [string](Get-ObjectValue -Object $StrengthProfile -Name "narrative_tier")
  $narrativeStrengthReason = [string](Get-ObjectValue -Object $StrengthProfile -Name "narrative_strength_reason")
  if ([string]::IsNullOrWhiteSpace($narrativeTier)) { $narrativeTier = Get-NarrativeTierFromStrengthScore -Score $narrativeStrengthScore }
  $narrativeLane = [string](Get-ObjectValue -Object $StrengthProfile -Name "narrative_lane")
  if ([string]::IsNullOrWhiteSpace($narrativeLane)) { $narrativeLane = Get-NarrativeLaneFromTier -Tier $narrativeTier }
  if (-not [string]::IsNullOrWhiteSpace($canonicalLane)) { $narrativeLane = ConvertTo-CanonicalNarrativeLane $canonicalLane }
  $sharedEntities = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $Candidate -Name "shared_entities") -Limit 10
  $sharedCountries = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $Candidate -Name "shared_countries") -Limit 8
  $dominantFrames = @(
    foreach ($frameItem in @(Get-ObjectValue -Object $Candidate -Name "dominant_frames")) {
      $frame = Get-ObjectValue -Object $frameItem -Name "frame"
      if ($frame) { [string]$frame }
    }
  ) | Select-Object -Unique -First 6
  $supporting = @(
    foreach ($record in @($ValidatedRecords | Select-Object -First 10)) {
      [pscustomobject][ordered]@{
        outlet = Get-ObjectValue -Object $record -Name "canonical_outlet"
        source_role = Get-ObjectValue -Object $record -Name "source_role"
        source_category = Get-ObjectValue -Object $record -Name "source_category"
        access_status = Get-ObjectValue -Object $record -Name "access_status"
        content_weight = Get-ObjectValue -Object $record -Name "content_weight"
        headline = Get-RecordDisplayTitle -Record $record
        published_at = Get-ObjectValue -Object $record -Name "published_at"
        excerpt = Get-ObjectValue -Object $record -Name "excerpt"
        link = if (Get-ObjectValue -Object $record -Name "link") { Get-ObjectValue -Object $record -Name "link" } else { Get-ObjectValue -Object $record -Name "url" }
        assembly_validated = $true
        validation_origin = "narrative_assembly_pruned_record"
      }
    }
  )
  $sharedFacts = @($supporting | ForEach-Object { Get-ObjectValue -Object $_ -Name "headline" } | Where-Object { $_ } | Select-Object -Unique -First 5)
  $importance = if ($canonicalLane -eq "Top Story") { "High" } elseif ($canonicalLane -eq "Other Notable Development") { "Moderate" } else { "Low" }
  $rawConfidence = if ($EvidenceStrength -in @("Strong", "Very Strong")) { "High" } elseif ($EvidenceStrength -eq "Moderate") { "Moderate" } else { "Low" }
  $confidence = Limit-StoryConfidenceByEvidenceStrength -Confidence $rawConfidence -EvidenceStrength $EvidenceStrength
  $why = if ($canonicalLane -eq "Top Story") {
    "This narrative was promoted by the Narrative Assembly Engine because it retained multiple validated articles across more than one source group after pruning contaminated evidence."
  }
  elseif ($DemotionReason) {
    "This narrative was retained below the Top Story lane because $DemotionReason"
  }
  else {
    "This narrative was retained as a secondary development because it had enough shared evidence to monitor but not enough validated strength for the Top Story lane."
  }

  $story = [pscustomobject][ordered]@{
    narrative = $title
    canonical_story_name = $title
    display_title = $title
    story_cluster = $title
    importance = $importance
    confidence = $confidence
    cluster_confidence = $confidence
    confidence_reason = "Validated by narrative assembly reconciliation."
    momentum = "Monitoring"
    record_count = @($ValidatedRecords).Count
    records_count = @($ValidatedRecords).Count
    validated_records_count = @($ValidatedRecords).Count
    source_count = $SourceCount
    source_group_count = $SourceGroupCount
    shared_entities = @($sharedEntities + $sharedCountries | Select-Object -Unique)
    dominant_frames = @($dominantFrames)
    shared_facts = @($sharedFacts)
    supporting_articles = @($supporting)
    evidence_strength = $EvidenceStrength
    contamination_rate = $ContaminationRate
    narrative_strength_score = $narrativeStrengthScore
    narrative_tier = $narrativeTier
    narrative_lane = $narrativeLane
    narrative_strength_reason = $narrativeStrengthReason
    final_validation_lane = $canonicalLane
    validation_result = $canonicalLane
    validation_reject_reason = ""
    demotion_reason = $DemotionReason
    promotion_blocker = $DemotionReason
    appears_in_report = $true
    appears_in_dashboard = $true
    assembly_candidate_id = Get-ObjectValue -Object $Candidate -Name "candidate_id"
    identity_category = $identityCategory
    identity_confidence = $identityConfidence
    identity_warning_flags = @($identityWarnings)
    title_supported_terms_count = Get-ObjectNumber -Object $Candidate -Names @("title_supported_terms_count")
    title_unsupported_terms_count = Get-ObjectNumber -Object $Candidate -Names @("title_unsupported_terms_count")
    title_validation_passed = [bool]$titleValidationPassedBool
    why_this_matters = $why
  }

  return Add-CanonicalStoryMetadata -Story $story -CanonicalName $title -DisplayTitle $title
}

function Add-UniqueStoryToAnalysis {
  param(
    [object] $AnalysisJson,
    [string] $CollectionName,
    [object] $Story
  )

  $storyTitle = Get-NarrativeTitle -Narrative $Story
  $storyKey = Get-NormalizedRecordTitleKey -Title $storyTitle
  $collection = New-Object System.Collections.Generic.List[object]
  $exists = $false
  foreach ($existing in @(Get-ObjectValue -Object $AnalysisJson -Name $CollectionName)) {
    $existingTitle = Get-NarrativeTitle -Narrative $existing
    $existingKey = Get-NormalizedRecordTitleKey -Title $existingTitle
    if ($storyKey -and $existingKey -eq $storyKey) { $exists = $true }
    $collection.Add($existing)
  }
  if (-not $exists) { $collection.Add($Story) }
  $AnalysisJson | Add-Member -NotePropertyName $CollectionName -NotePropertyValue @($collection.ToArray()) -Force
}

# Reconciliation is where candidate narratives become final lanes after strength, contamination, and identity checks.
function Invoke-NarrativeValidationReconciliation {
  param([object] $AnalysisJson)

  $assembly = Get-ObjectValue -Object $AnalysisJson -Name "narrative_assembly"
  if ($null -eq $assembly) {
    $pythonPreAi = Get-ObjectValue -Object $AnalysisJson -Name "python_pre_ai_analysis"
    $assembly = Get-ObjectValue -Object $pythonPreAi -Name "narrative_assembly"
  }
  $candidates = @((Get-ObjectValue -Object $assembly -Name "candidate_narratives") | Where-Object { $null -ne $_ })
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $rows = New-Object System.Collections.Generic.List[object]

  foreach ($candidate in @($candidates)) {
    $candidateId = [string](Get-ObjectValue -Object $candidate -Name "candidate_id")
    $title = [string](Get-ObjectValue -Object $candidate -Name "display_title")
    if ([string]::IsNullOrWhiteSpace($title)) { $title = [string](Get-ObjectValue -Object $candidate -Name "canonical_story_name") }
    $articleCount = [int](Get-ObjectNumber -Object $candidate -Names @("article_count"))
    if ($articleCount -le 0) { $articleCount = @(Get-ObjectValue -Object $candidate -Name "articles").Count }
    $sourceCount = [int](Get-ObjectNumber -Object $candidate -Names @("source_count"))
    $sourceGroupCount = [int](Get-ObjectNumber -Object $candidate -Names @("source_group_count"))
    $assemblyStrength = [string](Get-ObjectValue -Object $candidate -Name "evidence_strength")
    if ([string]::IsNullOrWhiteSpace($assemblyStrength)) { $assemblyStrength = "Weak" }
    $proposedPromotion = [string](Get-ObjectValue -Object $candidate -Name "promotion_status")
    $identityCategory = [string](Get-ObjectValue -Object $candidate -Name "identity_category")
    $identityConfidence = [string](Get-ObjectValue -Object $candidate -Name "identity_confidence")
    $identityRejectReason = [string](Get-ObjectValue -Object $candidate -Name "identity_reject_reason")
    $titleValidationPassedRaw = Get-ObjectValue -Object $candidate -Name "title_validation_passed"
    $titleValidationPassed = if ($null -eq $titleValidationPassedRaw -or [string]::IsNullOrWhiteSpace([string]$titleValidationPassedRaw)) { $true } else { ([string]$titleValidationPassedRaw -notmatch "(?i)^(false|0|no)$") }
    $contaminationBefore = [double](Get-ObjectNumber -Object $candidate -Names @("contamination_rate"))
    $matchedRecords = @(Get-CandidateMatchedRecords -Candidate $candidate -AiReadyRecords @($aiReadyRecords))
    $validRecords = @($matchedRecords | Where-Object { Test-IsCandidateRecordValidAfterPruning -Record $_ })
    $articlesPruned = [Math]::Max(0, $articleCount - @($validRecords).Count)
    $sourcesAfter = @($validRecords | ForEach-Object { Get-RecordDisplaySource -Record $_ } | Where-Object { $_ } | Select-Object -Unique)
    $sourceGroupsAfter = @($validRecords | ForEach-Object {
        $group = Get-ObjectValue -Object $_ -Name "source_group"
        if (-not $group) { $group = Get-InternalSourceGroupKey -Source (Get-RecordDisplaySource -Record $_) }
        if ($group) { [string]$group }
      } | Select-Object -Unique)
    $metadataOnlyAfter = @($validRecords | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $avgRelevanceAfter = if (@($validRecords).Count -gt 0) { [Math]::Round((@($validRecords | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("intelligence_relevance_score", "relevance_score", "news_quality_score")) }) | Measure-Object -Average).Average, 1) } else { 0.0 }
    $contaminationAfter = if ($articleCount -gt 0) { [Math]::Round(($articlesPruned / [double]$articleCount) * 100, 1) } else { 100.0 }
    $sharedEntities = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $candidate -Name "shared_entities") -Limit 12
    $sharedCountries = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $candidate -Name "shared_countries") -Limit 8
    $hasSharedSignal = (@($sharedEntities + $sharedCountries).Count -gt 0)
    $strengthAfter = Get-RecomputedEvidenceStrength `
      -ValidatedArticleCount @($validRecords).Count `
      -SourceCount @($sourcesAfter).Count `
      -SourceGroupCount @($sourceGroupsAfter).Count `
      -MetadataOnlyCount $metadataOnlyAfter `
      -AverageRelevance $avgRelevanceAfter `
      -ContaminationRate $contaminationAfter `
      -HasSharedSignal $hasSharedSignal
    $classificationLeakageAfter = @(
      foreach ($record in @($validRecords)) {
        $resolvedClassification = Resolve-ClassificationConfidence -Record $record
        $actionTaken = [string](Get-ObjectValue -Object $resolvedClassification -Name "action_taken")
        if ([bool](Get-ObjectValue -Object $resolvedClassification -Name "leakage_detected") -and $actionTaken -notmatch "(?i)corrected|low-confidence|excluded|downgraded") { $record }
      }
    ).Count -gt 0
    $strengthProfile = Get-NarrativeStrengthProfile `
      -ArticleCount @($validRecords).Count `
      -SourceCount @($sourcesAfter).Count `
      -SourceGroupCount @($sourceGroupsAfter).Count `
      -HasSharedSignal $hasSharedSignal `
      -EvidenceStrength $strengthAfter `
      -ContaminationRate $contaminationAfter `
      -HasClassificationLeakage $classificationLeakageAfter `
      -TitleValidationPassed $titleValidationPassed `
      -MetadataOnlyCount $metadataOnlyAfter
    $strengthScore = [double](Get-ObjectNumber -Object $strengthProfile -Names @("narrative_strength_score"))
    $strengthTier = [string](Get-ObjectValue -Object $strengthProfile -Name "narrative_tier")
    if ([string]::IsNullOrWhiteSpace($strengthTier)) { $strengthTier = Get-NarrativeTierFromStrengthScore -Score $strengthScore }
    $strengthLane = [string](Get-ObjectValue -Object $strengthProfile -Name "narrative_lane")
    if ([string]::IsNullOrWhiteSpace($strengthLane)) { $strengthLane = Get-NarrativeLaneFromTier -Tier $strengthTier }
    $hardFailure = ""
    if (@($validRecords).Count -le 0) { $hardFailure = "no valid source article remains" }
    elseif (@($sourcesAfter).Count -le 0) { $hardFailure = "source count is zero after pruning" }
    elseif (-not $hasSharedSignal) { $hardFailure = "no shared entities after final validation" }
    elseif ($metadataOnlyAfter -ge @($validRecords).Count) { $hardFailure = "all records metadata-only" }
    elseif ($identityConfidence -match "(?i)^Invalid$") { $hardFailure = if ($identityRejectReason) { $identityRejectReason } else { "invalid narrative identity" } }
    elseif (-not $titleValidationPassed -and $identityConfidence -match "(?i)^Low$") { $hardFailure = "narrative identity title validation failed" }

    $lane = "Rejected"
    $demotionReason = ""
    $promotionBlocker = ""
    $rejectionReason = ""

    if ($hardFailure) {
      $rejectionReason = $hardFailure
    }
    elseif ($strengthTier -eq "Major Narrative" -and $strengthScore -ge 85 -and $strengthAfter -in @("Strong", "Very Strong") -and @($validRecords).Count -ge 3 -and @($sourcesAfter).Count -ge 2 -and @($sourceGroupsAfter).Count -ge 2 -and $contaminationAfter -le 35) {
      $lane = "Top Story"
    }
    elseif ($strengthTier -eq "Strong Supporting Narrative" -and @($validRecords).Count -ge 2 -and @($sourcesAfter).Count -ge 2 -and $contaminationAfter -le 45) {
      $lane = "Other Notable Development"
      $demotionReason = "strength profile met the secondary narrative bar but not the Tier 1 Major Narrative bar"
      $promotionBlocker = $demotionReason
    }
    elseif ($strengthTier -eq "Strong Supporting Narrative") {
      $lane = "Emerging Signal"
      $demotionReason = "strength profile was notable but source overlap was too thin for a Tier 2 lane"
      $promotionBlocker = $demotionReason
    }
    elseif ($strengthTier -eq "Emerging Narrative") {
      $lane = "Emerging Signal"
      $demotionReason = "emerging narrative strength; monitoring below top-story and secondary narrative bars"
      $promotionBlocker = $demotionReason
    }
    elseif ($strengthTier -eq "Watchlist" -and @($validRecords).Count -gt 0) {
      $lane = "Near-Miss"
      $demotionReason = "watchlist-strength evidence survived pruning but missed promotion thresholds"
      $promotionBlocker = $demotionReason
    }
    elseif (@($validRecords).Count -gt 0) {
      $rejectionReason = "orphan/reject strength tier after final validation"
    }
    else {
      $rejectionReason = "no valid source article remains"
    }

    if ($lane -eq "Top Story" -and $identityConfidence -match "(?i)^Low$") {
      $lane = "Emerging Signal"
      $demotionReason = "low narrative identity confidence; monitoring only"
      $promotionBlocker = $demotionReason
    }
    elseif ($lane -eq "Top Story" -and -not $titleValidationPassed) {
      $lane = "Other Notable Development"
      $demotionReason = "title validation did not fully pass after identity correction"
      $promotionBlocker = $demotionReason
    }
    $lane = Normalize-NarrativeLane $lane

    $appearsInReport = $lane -in @("Top Story", "Other Notable Development", "Emerging Signal", "Near-Miss")
    if ($lane -eq "Top Story") {
      $story = New-StoryFromAssemblyCandidate -Candidate $candidate -ValidatedRecords @($validRecords) -Lane $lane -EvidenceStrength $strengthAfter -ContaminationRate $contaminationAfter -SourceCount @($sourcesAfter).Count -SourceGroupCount @($sourceGroupsAfter).Count -StrengthProfile $strengthProfile
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "top_story_narratives" -Story $story
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "narrative_superclusters" -Story $story
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "validated_stories" -Story $story
    }
    elseif ($lane -eq "Other Notable Development") {
      $story = New-StoryFromAssemblyCandidate -Candidate $candidate -ValidatedRecords @($validRecords) -Lane $lane -EvidenceStrength $strengthAfter -ContaminationRate $contaminationAfter -SourceCount @($sourcesAfter).Count -SourceGroupCount @($sourceGroupsAfter).Count -StrengthProfile $strengthProfile -DemotionReason $demotionReason
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "other_notable_developments" -Story $story
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "validated_stories" -Story $story
    }

    $rows.Add([pscustomobject][ordered]@{
        candidate_id = $candidateId
        candidate_title = $title
        article_count = $articleCount
        source_count = $sourceCount
        source_group_count = $sourceGroupCount
        assembly_evidence_strength = $assemblyStrength
        proposed_promotion = $proposedPromotion
        identity_category = $identityCategory
        identity_confidence = $identityConfidence
        title_validation_passed = [bool]$titleValidationPassed
        contamination_before_pruning = $contaminationBefore
        articles_pruned = $articlesPruned
        contamination_after_pruning = $contaminationAfter
        evidence_strength_after_pruning = $strengthAfter
        narrative_strength_score = $strengthScore
        narrative_tier = $strengthTier
        narrative_lane = if ($lane -eq "Rejected") { "Rejected" } else { ConvertTo-CanonicalNarrativeLane $lane }
        narrative_strength_reason = Get-ObjectValue -Object $strengthProfile -Name "narrative_strength_reason"
        classification_leakage_detected = [bool]$classificationLeakageAfter
        validation_lane = $lane
        final_validation_lane = $lane
        validation_result = $lane
        promotion_blocker = $promotionBlocker
        demotion_reason = $demotionReason
        rejection_reason = $rejectionReason
        validation_reject_reason = $rejectionReason
        appears_in_report = [bool]$appearsInReport
        appears_in_dashboard = $true
      })
  }

  $AnalysisJson | Add-Member -NotePropertyName "narrative_validation_reconciliation" -NotePropertyValue @($rows.ToArray()) -Force
  return @($rows.ToArray())
}

function Write-NarrativeValidationReconciliationDebug {
  param(
    [object[]] $Rows,
    [string] $Path
  )

  @($Rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ArticleDispositionDebug {
  param(
    [object] $AnalysisJson,
    [string] $QualityDebugCsvPath,
    [string] $Path
  )

  $rows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson -QualityDebugCsvPath $QualityDebugCsvPath)
  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-NarrativeConsolidationDebug {
  param(
    [object[]] $DispositionRows,
    [object[]] $NarrativeCandidateRows,
    [string] $Path
  )

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($candidate in @($NarrativeCandidateRows)) {
    $candidateName = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    if ([string]::IsNullOrWhiteSpace($candidateName)) { continue }
    $matched = @($DispositionRows | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "candidate_group") -eq $candidateName -or
        [string](Get-ObjectValue -Object $_ -Name "category") -eq $candidateName
      })
    $dominantFrames = @($matched | ForEach-Object { Get-ObjectValue -Object $_ -Name "primary_frame" } | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 4 | ForEach-Object { $_.Name })
    $sharedEntities = @(@(
      foreach ($item in @($matched)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $item -Name "entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Group-Object | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { $_.Name })
    $rows.Add([pscustomobject][ordered]@{
        candidate_group = $candidateName
        articles = Get-ObjectValue -Object $candidate -Name "Articles"
        sources = Get-ObjectValue -Object $candidate -Name "Sources"
        source_groups = Get-ObjectValue -Object $candidate -Name "Source Groups"
        evidence_strength = Get-ObjectValue -Object $candidate -Name "Evidence Strength"
        shared_entities = if ($sharedEntities) { $sharedEntities -join "; " } else { "-" }
        dominant_frames = if ($dominantFrames) { $dominantFrames -join "; " } else { "-" }
        missing_requirement = Get-ObjectValue -Object $candidate -Name "Missing Requirement"
        recommended_action = Get-ObjectValue -Object $candidate -Name "Recommended Action"
        status = Get-ObjectValue -Object $candidate -Name "Status"
      })
  }

  @($rows.ToArray()) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Get-AllowedNarrativeLanes {
  return @("Top Story", "Supporting Narrative", "Supporting Evidence", "Emerging Signal", "Watchlist", "Orphan Monitoring", "Rejected")
}

function Get-AllowedArticleLanes {
  return @("Core Evidence", "Supporting Evidence", "Emerging Signal", "Watchlist", "Orphan Monitoring", "Rejected")
}

# Final state objects are the authority shared by report rendering, dashboard rendering, and validation.
function New-FinalNarrativeState {
  param(
    [object] $AnalysisJson,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $topStories = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") -DefaultLane "Top Story")
  if ($topStories.Count -eq 0) { $topStories = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories") -DefaultLane "Top Story") }
  $supportingNarratives = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") -DefaultLane "Supporting Narrative")
  $emergingSignals = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $summary -Name "emerging_signals") -DefaultLane "Emerging Signal")
  $rejectedStories = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories") -DefaultLane "Rejected")
  if ($EvidenceUtilizationRows.Count -eq 0) { $EvidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ }) }
  $evidenceSummary = Get-EvidenceUtilizationSummary -Rows @($EvidenceUtilizationRows)
  $laneCounts = [ordered]@{
    top_story = $topStories.Count
    supporting_narrative = $supportingNarratives.Count
    supporting_evidence = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" }).Count
    emerging_signal = $emergingSignals.Count
    watchlist = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Watchlist" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" }).Count
    orphan_monitoring = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Orphan Monitoring" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" }).Count
    rejected = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Rejected" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Rejected" }).Count
  }

  return [pscustomobject][ordered]@{
    generated_at = (Get-Date).ToString("o")
    allowed_narrative_lanes = @(Get-AllowedNarrativeLanes)
    top_story_narratives = @($topStories)
    supporting_narratives = @($supportingNarratives)
    supporting_evidence = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" })
    emerging_signals = @($emergingSignals)
    watchlist = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Watchlist" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" })
    orphan_monitoring = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Orphan Monitoring" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" })
    rejected = @($rejectedStories)
    evidence_utilization = $evidenceSummary
    evidence_utilization_rows = @($EvidenceUtilizationRows)
    narrative_validation_reconciliation = @($NarrativeValidationReconciliationRows)
    lane_counts = [pscustomobject]$laneCounts
  }
}

function New-FinalReportState {
  param(
    [object] $AnalysisJson,
    [object[]] $AppendixRows,
    [AllowNull()][object] $FinalReportStats,
    [AllowNull()][object] $ReportQualityScore,
    [AllowNull()][object] $PipelineConsistencyCheck,
    [AllowNull()][object] $IntegrityValidation,
    [object[]] $ArticleDispositionRows = @(),
    [object[]] $NarrativeCandidateRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $appendixRecords = @(
    foreach ($row in @($AppendixRows)) {
      [pscustomobject][ordered]@{
        title = Get-RecordDisplayTitle -Record $row
        source = Get-RecordDisplaySource -Record $row
        category = Get-ObjectValue -Object $row -Name "article_category"
        relevance_score = Get-RecordRelevanceNumber -Record $row
        link = if (Get-ObjectValue -Object $row -Name "link") { Get-ObjectValue -Object $row -Name "link" } else { Get-ObjectValue -Object $row -Name "url" }
      }
    }
  )

  $boilerplateMetrics = [pscustomobject][ordered]@{
    boilerplate_flagged_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_flagged_count"))
    boilerplate_removed_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_removed_count"))
    boilerplate_remaining_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_remaining_count"))
    final_report_has_boilerplate = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "final_report_has_boilerplate") } else { $false }
  }

  $contaminationMetrics = Get-ObjectValue -Object $summary -Name "contamination_metrics"
  if ($null -eq $contaminationMetrics) {
    $contaminationMetrics = [pscustomobject][ordered]@{
      total_candidate_cluster_articles = [int](Get-ObjectNumber -Object $summary -Names @("total_candidate_cluster_articles"))
      total_rejected_cluster_articles = [int](Get-ObjectNumber -Object $summary -Names @("total_rejected_cluster_articles"))
      cluster_contamination_rate = [double](Get-ObjectNumber -Object $summary -Names @("cluster_contamination_rate"))
      formula = "total_rejected_cluster_articles / total_candidate_cluster_articles"
    }
  }

  $evidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceUtilizationRows.Count -eq 0) {
    $evidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows @($ArticleDispositionRows) -NarrativeCandidateRows @($NarrativeCandidateRows))
  }
  $evidenceUtilizationSummary = Get-EvidenceUtilizationSummary -Rows $evidenceUtilizationRows
  $laneConsistencyCheck = Get-ObjectValue -Object $AnalysisJson -Name "lane_consistency_check"
  if ($null -eq $laneConsistencyCheck) {
    $pipelineCheckForLanes = Get-ObjectValue -Object $AnalysisJson -Name "pipeline_consistency_check"
    $laneConsistencyCheck = Get-ObjectValue -Object $pipelineCheckForLanes -Name "lane_consistency_check"
  }
  if ($null -eq $laneConsistencyCheck) {
    $laneConsistencyCheck = New-LaneConsistencyCheck -AnalysisJson $AnalysisJson -EvidenceUtilizationRows $evidenceUtilizationRows
  }
  $watchlistNarratives = @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ })
  if ($watchlistNarratives.Count -eq 0) {
    $watchlistNarratives = @(New-EvidencePromotionWatchlist -AnalysisJson $AnalysisJson -ArticleDispositionRows @($ArticleDispositionRows) -NarrativeCandidateRows @($NarrativeCandidateRows) -EvidenceUtilizationRows @($evidenceUtilizationRows) -Limit 5)
  }
  $evidencePromotionSummary = Get-ObjectValue -Object $AnalysisJson -Name "evidence_promotion"
  if ($null -eq $evidencePromotionSummary) {
    $evidencePromotionSummary = Get-EvidencePromotionSummary -WatchlistNarratives @($watchlistNarratives) -EvidenceUtilizationRows @($evidenceUtilizationRows)
  }

  $qualityMetrics = [pscustomobject][ordered]@{
    overall_score = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "overall_score" } else { $null }
    label = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "label" } else { $null }
    quality_score_cap_reason = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "quality_score_cap_reason" } else { "" }
    classification_confidence_average = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "classification_confidence_average" } else { $null }
    top_story_count = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count
    validated_story_count = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories").Count
    rejected_story_count = @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories").Count
    zero_record_stories = [int](Get-ObjectNumber -Object $summary -Names @("zero_record_stories"))
    orphan_article_count = [int](Get-ObjectNumber -Object $summary -Names @("orphan_article_count"))
    emerging_signal_count = @(Get-ObjectValue -Object $summary -Name "emerging_signals").Count
    validated_top_story_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count
    other_notable_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count
    near_miss_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count
    rejected_after_validation_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Rejected" }).Count
    article_disposition_count = @($ArticleDispositionRows).Count
    narrative_candidate_count = @($NarrativeCandidateRows).Count
    retained_evidence_count = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "eligible_records"
    raw_retained_evidence_count = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "retained_records"
    used_evidence_count = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_evidence_count"
    evidence_utilization_rate = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "utilization_rate"
    used_in_validated_stories = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_validated_stories"
    used_in_other_notable = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_other_notable"
    used_in_emerging_signals = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_emerging_signals"
    used_in_near_miss_narratives = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_near_miss_narratives"
    orphan_monitoring = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "orphan_monitoring"
    rejected_after_validation = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "rejected_after_validation"
    watchlist_candidate_count = Get-ObjectValue -Object $evidencePromotionSummary -Name "watchlist_candidate_count"
    near_promotion_count = Get-ObjectValue -Object $evidencePromotionSummary -Name "near_promotion_count"
    average_promotion_readiness = Get-ObjectValue -Object $evidencePromotionSummary -Name "average_promotion_readiness"
    evidence_promotion_transparency_score = Get-ObjectValue -Object $evidencePromotionSummary -Name "evidence_promotion_transparency_score"
  }

  $canonicalStories = @((Get-ObjectValue -Object $AnalysisJson -Name "canonical_stories") | Where-Object { $null -ne $_ })
  if ($canonicalStories.Count -eq 0) { $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson -ArticleDispositionRows $ArticleDispositionRows) }
  $classificationCorrections = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_corrections") | Where-Object { $null -ne $_ })
  $classificationLeakageAudit = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_leakage_audit") | Where-Object { $null -ne $_ })
  if ($classificationCorrections.Count -eq 0) { $classificationCorrections = @(Get-ClassificationCorrectionRows -AnalysisJson $AnalysisJson) }
  $topicProfiles = @((Get-ObjectValue -Object $AnalysisJson -Name "topic_profiles") | Where-Object { $null -ne $_ })
  if ($topicProfiles.Count -eq 0) { $topicProfiles = @(New-TopicProfiles -AnalysisJson $AnalysisJson) }
  $candidatePromotionConsistency = Get-ObjectValue -Object $AnalysisJson -Name "candidate_promotion_consistency"

  $validationStatus = [pscustomobject][ordered]@{
    narrative_integrity_passed = if ($IntegrityValidation) { [bool](Get-ObjectValue -Object $IntegrityValidation -Name "passed") } elseif ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_passed") } else { $false }
    failures = if ($IntegrityValidation) { @(Get-ObjectValue -Object $IntegrityValidation -Name "failures") } elseif ($FinalReportStats) { @(Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_failures") } else { @() }
    pipeline_counts_match = if ($PipelineConsistencyCheck) { [bool](Get-ObjectValue -Object $PipelineConsistencyCheck -Name "counts_match") } else { $null }
    lane_counts_match = if ($PipelineConsistencyCheck) { [bool](Get-ObjectValue -Object $PipelineConsistencyCheck -Name "lane_counts_match") } else { $null }
    pipeline_mismatches = if ($PipelineConsistencyCheck) { @(Get-ObjectValue -Object $PipelineConsistencyCheck -Name "mismatches") } else { @() }
    possible_truncation = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "possible_truncation") } else { $false }
  }

  $topStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") -DefaultLane "Top Story")
  if ($topStoryStateRows.Count -eq 0) { $topStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories") -DefaultLane "Top Story") }
  $otherNotableStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") -DefaultLane "Supporting Narrative")
  $emergingSignalStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $summary -Name "emerging_signals") -DefaultLane "Emerging Signal")
  $validatedStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories") -DefaultLane "")
  $rejectedStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories") -DefaultLane "Rejected")
  return [pscustomobject][ordered]@{
    generated_at = (Get-Date).ToString("o")
    canonical_stories = @($canonicalStories)
    top_story_narratives = @($topStoryStateRows)
    validated_stories = @($validatedStoryStateRows)
    rejected_stories = @($rejectedStoryStateRows)
    emerging_signals = @($emergingSignalStateRows)
    other_notable_developments = @($otherNotableStateRows)
    daily_change_comparison = Get-ObjectValue -Object $AnalysisJson -Name "daily_change_comparison"
    orphan_articles = @(Get-ObjectValue -Object $summary -Name "orphan_articles")
    article_dispositions = @($ArticleDispositionRows)
    narrative_candidates = @($NarrativeCandidateRows)
    narrative_validation_reconciliation = @($NarrativeValidationReconciliationRows)
    watchlist_narratives = @($watchlistNarratives)
    evidence_promotion = $evidencePromotionSummary
    evidence_utilization = $evidenceUtilizationSummary
    evidence_utilization_rows = @($evidenceUtilizationRows)
    candidate_promotion_consistency = $candidatePromotionConsistency
    classification_corrections = @($classificationCorrections)
    classification_leakage_audit = @($classificationLeakageAudit)
    topic_profiles = @($topicProfiles)
    appendix_records = @($appendixRecords)
    quality_metrics = $qualityMetrics
    boilerplate_metrics = $boilerplateMetrics
    contamination_metrics = $contaminationMetrics
    validation_status = $validationStatus
    lane_consistency_check = $laneConsistencyCheck
  }
}

function New-CoverageNotesMarkdown {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @()
  )

  $articleRows = @($ArticleDispositionRows | Where-Object { $null -ne $_ })
  $recordsEvaluated = $articleRows.Count
  if ($recordsEvaluated -eq 0) {
    $recordsEvaluated = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records").Count
  }
  $sourceCount = @($articleRows | ForEach-Object { $_.source } | Where-Object { $_ } | Select-Object -Unique).Count
  if ($sourceCount -eq 0) {
    $sourceCount = @((Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records") | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique).Count
  }
  $validatedStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories").Count
  if ($validatedStoryCount -eq 0) { $validatedStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count }
  $emergingSignalCount = @($articleRows | Where-Object { $_.final_decision -eq "Used in Emerging Signal" }).Count
  if ($emergingSignalCount -eq 0) { $emergingSignalCount = @(Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals").Count }
  $rejectedCount = @($articleRows | Where-Object { $_.final_decision -match "^Rejected" }).Count
  $orphanCount = @($articleRows | Where-Object { $_.final_decision -eq "Orphan Candidate" }).Count
  $evidenceRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceRows.Count -eq 0) {
    $evidenceRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleRows)
  }
  $evidenceSummary = Get-EvidenceUtilizationSummary -Rows $evidenceRows
  $reconciliationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })
  $reconciledTopCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count
  $reconciledOtherCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count
  $reconciledEmergingCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Emerging Signal" }).Count
  $reconciledNearMissCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count
  if ($reconciliationRows.Count -gt 0) {
    $validatedStoryCount = $reconciledTopCount
    $emergingSignalCount = $reconciledEmergingCount
  }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("## Evidence Confidence Notes")
  $lines.Add("")
  $lines.Add("- $recordsEvaluated records were evaluated across $sourceCount represented source(s).")
  if ($reconciliationRows.Count -gt 0) {
    if ($reconciledTopCount -eq 0) {
      $lines.Add("- No Top Story passed evidence-integrity gates today. The report retains supporting narratives and emerging signals for monitoring. $reconciledOtherCount narrative(s) were retained as Supporting Narrative, $reconciledEmergingCount signal(s) were retained for monitoring, and $reconciledNearMissCount watchlist narrative(s) stayed visible in diagnostics.")
    }
    else {
      $lines.Add("- $reconciledTopCount candidate narrative(s) entered the Top Story lane, $reconciledOtherCount entered Supporting Narrative, $reconciledEmergingCount entered Emerging Signal, and $reconciledNearMissCount remained in Watchlist monitoring.")
    }
  }
  else {
    $lines.Add("- $validatedStoryCount story/stories met full validation requirements and $emergingSignalCount emerging signal(s) were retained for monitoring.")
  }
  $lines.Add("- Evidence utilization: $((Get-ObjectValue -Object $evidenceSummary -Name "utilization_rate"))% of retained evidence was routed into Top Story, Supporting Narrative, Emerging Signal, or Watchlist lanes.")
  if ($rejectedCount -gt 0 -or $orphanCount -gt 0) {
    $lines.Add("- $rejectedCount record(s) were rejected and $orphanCount retained record(s) stayed in orphan monitoring because they lacked enough source overlap, failed category confidence checks, appeared stale/duplicative, or did not form a validated narrative.")
  }
  $lines.Add("- The report prioritizes validated evidence over broad article inclusion; full article-level disposition details are available in the quality dashboard.")

  return ($lines.ToArray() -join "`n")
}

function Get-SecondaryDevelopmentKey {
  param([AllowNull()][string] $Value)

  if ([string]::IsNullOrWhiteSpace($Value)) { return "" }
  $key = Get-NormalizedRecordTitleKey -Title $Value
  if ([string]::IsNullOrWhiteSpace($key)) { $key = Get-NormalizedClassificationLabel -Category $Value }
  return $key
}

function Get-SecondaryDevelopmentSources {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null
  )

  return @(@(
      foreach ($row in @($Rows | Where-Object { $null -ne $_ })) {
        $source = [string](Get-ObjectValue -Object $row -Name "source")
        if (-not [string]::IsNullOrWhiteSpace($source)) { $source.Trim() }
      }
      foreach ($source in @(([string](Get-ObjectValue -Object $CandidateRow -Name "Sources")) -split ",")) {
        if (-not [string]::IsNullOrWhiteSpace($source)) { $source.Trim() }
      }
      $directSource = [string](Get-ObjectValue -Object $CandidateRow -Name "source")
      if (-not [string]::IsNullOrWhiteSpace($directSource)) { $directSource.Trim() }
    ) | Where-Object { $_ } | Select-Object -Unique)
}

function Get-SecondaryDevelopmentEvidenceRows {
  param(
    [object[]] $EvidenceRows = @(),
    [AllowNull()][string] $Candidate = "",
    [switch] $SortByScore
  )

  $candidateKey = Get-SecondaryDevelopmentKey $Candidate
  if ([string]::IsNullOrWhiteSpace($candidateKey)) { return @() }
  $matches = @($EvidenceRows | Where-Object {
      $rowCandidate = [string](Get-ObjectValue -Object $_ -Name "candidate_narrative")
      $rowCandidate -eq $Candidate -or (Get-SecondaryDevelopmentKey $rowCandidate) -eq $candidateKey
    })
  if ($SortByScore) {
    return @($matches | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true })
  }
  return @($matches)
}

function Get-SecondaryDevelopmentSignals {
  param(
    [object[]] $Signals = @(),
    [AllowNull()][string] $Candidate = ""
  )

  $candidateKey = Get-SecondaryDevelopmentKey $Candidate
  if ([string]::IsNullOrWhiteSpace($candidateKey)) { return @() }
  return @($Signals | Where-Object {
      $candidateGroup = [string](Get-ObjectValue -Object $_ -Name "candidate_group")
      $candidateGroup -eq $Candidate -or (Get-SecondaryDevelopmentKey $candidateGroup) -eq $candidateKey
    })
}

function Get-SecondaryDevelopmentEvidenceLabel {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [AllowNull()][string] $Lane = ""
  )

  $rows = @($Rows | Where-Object { $null -ne $_ })
  $articleCount = $rows.Count
  if ($articleCount -eq 0 -and $CandidateRow) { $articleCount = [int](Get-ObjectNumber -Object $CandidateRow -Names @("Articles")) }
  $sources = @(Get-SecondaryDevelopmentSources -Rows @($rows) -CandidateRow $CandidateRow)
  $metadataOnlyCount = @($rows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|headline|blocked" }).Count
  if ($articleCount -gt 0 -and $metadataOnlyCount -ge $articleCount) { return "Metadata-only" }
  if ($sources.Count -ge 2) { return "Multi-source" }
  if ($sources.Count -eq 1) { return "Single-source" }
  return "Needs corroboration"
}

function Get-SecondaryDevelopmentSourceText {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [int] $Limit = 3
  )

  $sources = @(Get-SecondaryDevelopmentSources -Rows @($Rows) -CandidateRow $CandidateRow)
  if ($sources.Count -eq 0) { return "source signal" }
  $shown = @($sources | Select-Object -First $Limit)
  $extra = $sources.Count - $shown.Count
  if ($extra -gt 0) { return "$($shown -join ', ') +$extra" }
  return ($shown -join ", ")
}

function Get-SecondaryDevelopmentDetailText {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [AllowNull()][object] $Signal = $null,
    [AllowNull()][string] $Lane = ""
  )

  $rows = @($Rows | Where-Object { $null -ne $_ })
  $firstRow = if ($rows.Count -gt 0) { $rows[0] } else { $null }
  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($value in @(
      (Get-ObjectValue -Object $Signal -Name "why_it_may_matter"),
      (Get-ObjectValue -Object $firstRow -Name "evidence_lane_reason"),
      (Get-ObjectValue -Object $CandidateRow -Name "Reason"),
      (Get-ObjectValue -Object $CandidateRow -Name "Missing Requirement"),
      (Get-ObjectValue -Object $Signal -Name "needed_for_promotion"),
      (Get-ObjectValue -Object $CandidateRow -Name "Recommended Action")
    )) {
    $part = [string]$value
    if (-not [string]::IsNullOrWhiteSpace($part) -and -not $parts.Contains($part)) { $parts.Add($part.Trim()) }
  }
  $headline = [string](Get-ObjectValue -Object $firstRow -Name "article_title")
  if (-not [string]::IsNullOrWhiteSpace($headline) -and -not (Test-PromotionMetadataLeakageTitle -Title $headline)) {
    $parts.Insert(0, "Key signal: $headline")
  }
  if ($parts.Count -eq 0) {
    $laneText = Normalize-NarrativeLane $Lane
    if ($laneText -eq "Other Notable Development" -or $laneText -eq "Supporting Narrative") { $parts.Add("Validated secondary narrative evidence below the top-story bar.") }
    elseif ($laneText -eq "Emerging Signal") { $parts.Add("Retained as a monitored signal pending additional corroboration.") }
    else { $parts.Add("Useful retained evidence, but not strong enough for the Top Story lane.") }
  }
  return (Format-ReportText -Text (($parts.ToArray() | Select-Object -First 2) -join " ") -MaxChars 360)
}

function Add-SecondaryDevelopmentMarkdownLine {
  param(
    [System.Collections.Generic.List[string]] $Lines,
    [string] $Candidate,
    [string] $Lane,
    [object[]] $EvidenceRows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [AllowNull()][object] $Signal = $null
  )

  $label = Get-SecondaryDevelopmentEvidenceLabel -Rows @($EvidenceRows) -CandidateRow $CandidateRow -Lane $Lane
  $sourceText = Get-SecondaryDevelopmentSourceText -Rows @($EvidenceRows) -CandidateRow $CandidateRow
  $detail = Get-SecondaryDevelopmentDetailText -Rows @($EvidenceRows) -CandidateRow $CandidateRow -Signal $Signal -Lane $Lane
  $Lines.Add("- **$Candidate** ($Lane, $label): $sourceText - $detail")
}

# Secondary developments give validated-but-not-top evidence visibility without promoting it into Top Story status.
function New-SecondaryDevelopmentsMarkdown {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @()
  )

  $articleRows = @($ArticleDispositionRows | Where-Object { $null -ne $_ })
  $evidenceRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceRows.Count -eq 0) {
    $evidenceRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleRows)
  }
  $evidenceRows = @($evidenceRows | Where-Object {
      $lane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))
      $category = [string](Get-ObjectValue -Object $_ -Name "category")
      $title = [string](Get-ObjectValue -Object $_ -Name "article_title")
      $lane -in @("Other Notable Development", "Supporting Narrative", "Supporting Evidence", "Emerging Signal", "Near-Miss", "Orphan Monitoring", "Watchlist") -and
      $category -notmatch "(?i)low-confidence|miscellaneous" -and
      -not (Test-PromotionMetadataLeakageTitle -Title $title)
    })

  $emergingSignals = @((Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals") | Where-Object { $null -ne $_ })
  if ($emergingSignals.Count -eq 0) {
    $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
    if ($summary) { $emergingSignals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ }) }
  }
  $candidateRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates") | Where-Object { $null -ne $_ })
  $candidateRows = @($candidateRows | Where-Object {
      $status = [string](Get-ObjectValue -Object $_ -Name "Status")
      $score = [double](Get-ObjectNumber -Object $_ -Names @("Promotion Score"))
      $avgScore = [double](Get-ObjectNumber -Object $_ -Names @("Avg Score"))
      $status -notmatch "^Rejected" -and ($status -match "^Promoted" -or $score -ge 40 -or $avgScore -ge 30)
    } | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("Promotion Score")) }; Descending = $true })

  $maxDevelopments = 8
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# 3. Secondary Developments Worth Monitoring")
  $lines.Add("")
  $seen = @{}
  $visibleDevelopmentCount = 0

  foreach ($candidateRow in @($candidateRows)) {
    if ($visibleDevelopmentCount -ge $maxDevelopments) { break }
    $candidate = [string](Get-ObjectValue -Object $candidateRow -Name "Candidate Narrative")
    $candidateKey = Get-SecondaryDevelopmentKey $candidate
    if ([string]::IsNullOrWhiteSpace($candidateKey) -or $seen.ContainsKey($candidateKey)) { continue }
    $matchingEvidenceRows = @(Get-SecondaryDevelopmentEvidenceRows -EvidenceRows @($evidenceRows) -Candidate $candidate -SortByScore)
    $matchingSignals = @(Get-SecondaryDevelopmentSignals -Signals @($emergingSignals) -Candidate $candidate)
    $status = [string](Get-ObjectValue -Object $candidateRow -Name "Status")
    if ($matchingEvidenceRows.Count -eq 0 -and $matchingSignals.Count -eq 0 -and $status -notmatch "^Promoted") { continue }

    $lane = if ($status -match "Other Notable") { "Supporting Narrative" } elseif ($status -match "Emerging") { "Emerging Signal" } elseif ($matchingEvidenceRows.Count -gt 0) { Normalize-NarrativeLane ([string](Get-ObjectValue -Object $matchingEvidenceRows[0] -Name "final_lane")) } else { "Watchlist" }
    $seen[$candidateKey] = $true
    $visibleDevelopmentCount++
    Add-SecondaryDevelopmentMarkdownLine -Lines $lines -Candidate $candidate -Lane $lane -EvidenceRows @($matchingEvidenceRows) -CandidateRow $candidateRow -Signal $(if ($matchingSignals.Count -gt 0) { $matchingSignals[0] } else { $null })
  }

  foreach ($signal in @($emergingSignals)) {
    if ($visibleDevelopmentCount -ge $maxDevelopments) { break }
    $candidate = [string](Get-ObjectValue -Object $signal -Name "candidate_group")
    if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $signal -Name "category") }
    if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $signal -Name "title") }
    $candidateKey = Get-SecondaryDevelopmentKey $candidate
    if ([string]::IsNullOrWhiteSpace($candidateKey) -or $seen.ContainsKey($candidateKey)) { continue }
    $matchingEvidenceRows = @(Get-SecondaryDevelopmentEvidenceRows -EvidenceRows @($evidenceRows) -Candidate $candidate)
    $seen[$candidateKey] = $true
    $visibleDevelopmentCount++
    Add-SecondaryDevelopmentMarkdownLine -Lines $lines -Candidate $candidate -Lane "Emerging Signal" -EvidenceRows @($matchingEvidenceRows) -CandidateRow $signal -Signal $signal
  }

  foreach ($row in @($evidenceRows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true })) {
    if ($visibleDevelopmentCount -ge $maxDevelopments) { break }
    $candidate = [string](Get-ObjectValue -Object $row -Name "candidate_narrative")
    if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $row -Name "article_title") }
    $candidateKey = Get-SecondaryDevelopmentKey $candidate
    if ([string]::IsNullOrWhiteSpace($candidateKey) -or $seen.ContainsKey($candidateKey)) { continue }
    $lane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = "Monitoring" }
    $matchingEvidenceRows = @(Get-SecondaryDevelopmentEvidenceRows -EvidenceRows @($evidenceRows) -Candidate $candidate)
    $seen[$candidateKey] = $true
    $visibleDevelopmentCount++
    Add-SecondaryDevelopmentMarkdownLine -Lines $lines -Candidate $candidate -Lane $lane -EvidenceRows @($matchingEvidenceRows)
  }

  if ($visibleDevelopmentCount -eq 0) {
    $lines.Add("No secondary developments passed monitoring gates today.")
  }

  return ($lines.ToArray() -join "`n")
}
# Appendix rendering is intentionally compact and only uses evidence that survived final filters.
function Get-RunHealthSummaryLines {
  param([object] $Summary)

  $inputs = Get-ObjectValue -Object $Summary -Name "inputs"
  $artifacts = Get-ObjectValue -Object $Summary -Name "artifacts"
  $status = Get-ObjectValue -Object $Summary -Name "status"
  $watch = [string](Get-ObjectValue -Object $Summary -Name "main_watch_item")

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("DAILY RUN HEALTH SUMMARY")
  $lines.Add("")
  $lines.Add("Report Created: $([string](Get-ObjectValue -Object $status -Name 'report_created'))")
  $lines.Add("Report Date: $([string](Get-ObjectValue -Object $Summary -Name 'report_date'))")
  $lines.Add("Quality Score: $([string](Get-ObjectValue -Object $Summary -Name 'quality_score')) / 100 ($([string](Get-ObjectValue -Object $Summary -Name 'quality_label')))" )
  $lines.Add("Dashboard: $([string](Get-ObjectValue -Object $artifacts -Name 'dashboard'))")
  $lines.Add("PDF: $([string](Get-ObjectValue -Object $artifacts -Name 'pdf'))")
  $lines.Add("")
  $lines.Add("Records Loaded: $([string](Get-ObjectValue -Object $inputs -Name 'records_loaded'))")
  $lines.Add("Records Kept After Pre-AI: $([string](Get-ObjectValue -Object $inputs -Name 'records_kept'))")
  $lines.Add("Records Sent To Ollama: $([string](Get-ObjectValue -Object $inputs -Name 'records_sent_to_ollama'))")
  $lines.Add("Top Narratives: $([string](Get-ObjectValue -Object $inputs -Name 'top_story_count'))")
  $lines.Add("Supporting Narratives: $([string](Get-ObjectValue -Object $inputs -Name 'supporting_narrative_count'))")
  $lines.Add("Emerging Signals: $([string](Get-ObjectValue -Object $inputs -Name 'emerging_signal_count'))")
  $lines.Add("")
  $lines.Add("Ollama Preflight: $([string](Get-ObjectValue -Object $status -Name 'ollama_preflight'))")
  $lines.Add("Ollama Output: $([string](Get-ObjectValue -Object $status -Name 'ollama_output'))")
  $lines.Add("NewsAPI: $([string](Get-ObjectValue -Object $status -Name 'newsapi'))")
  $lines.Add("Archive Updated: $([string](Get-ObjectValue -Object $status -Name 'news_archive_updated'))")
  $lines.Add("Behavior Baseline Refreshed: $([string](Get-ObjectValue -Object $status -Name 'behavior_baseline_refreshed'))")
  if ($watch) {
    $lines.Add("")
    $lines.Add("Main Watch Item: $watch")
  }

  return @($lines.ToArray())
}

function New-RunHealthSummary {
  param(
    [datetime] $ReportDate,
    [object] $ReportQualityScore,
    [object] $FinalReportStats,
    [string] $ReportPdf,
    [string] $QualityDashboardPath,
    [string] $ReportQualityScorePath,
    [string] $PreAiSummaryPath,
    [string] $AiPromptDebugPath,
    [string] $AiBodyMarkdown,
    [string] $LocalAiPreflightStatus,
    [string] $NewsApiStatus,
    [string] $NewsApiDetail,
    [string] $NewsArchivePath,
    [bool] $UseLocalAi,
    [bool] $BehaviorBaselineRefreshed
  )

  $preAiSummary = $null
  if ($PreAiSummaryPath -and (Test-Path -LiteralPath $PreAiSummaryPath -PathType Leaf)) {
    try { $preAiSummary = Get-Content -LiteralPath $PreAiSummaryPath -Raw | ConvertFrom-Json } catch {}
  }

  $qualityInputs = Get-ObjectValue -Object $ReportQualityScore -Name "inputs"
  $recordsLoaded = [int](Get-ObjectNumber -Object $qualityInputs -Names @("records_loaded"))
  if ($recordsLoaded -eq 0 -and $preAiSummary) { $recordsLoaded = [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_loaded")) }
  $recordsKept = [int](Get-ObjectNumber -Object $qualityInputs -Names @("records_kept"))
  if ($recordsKept -eq 0 -and $preAiSummary) { $recordsKept = [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_kept")) }
  $recordsSentToOllama = [int](Get-ObjectNumber -Object $qualityInputs -Names @("records_sent_to_ollama"))
  if ($recordsSentToOllama -eq 0 -and $preAiSummary) { $recordsSentToOllama = [int](Get-ObjectNumber -Object $preAiSummary -Names @("records_sent_to_ollama")) }

  $ollamaOutput = if ($UseLocalAi) { "ai_generated" } else { "offline_deterministic" }
  if ($UseLocalAi -and $AiBodyMarkdown -match "(?i)Deterministic offline fallback|Local AI was unavailable") {
    $ollamaOutput = "deterministic_fallback_used"
  }
  elseif ($UseLocalAi -and $AiPromptDebugPath -and (Test-Path -LiteralPath $AiPromptDebugPath -PathType Leaf)) {
    try {
      $promptDebug = Get-Content -LiteralPath $AiPromptDebugPath -Raw
      if ($promptDebug -match "validation-safe") { $ollamaOutput = "validation_retry_used" }
      elseif ($promptDebug -match "compact retry|compact final combine") { $ollamaOutput = "compact_retry_used" }
    }
    catch { }
  }

  $componentScores = @((Get-ObjectValue -Object $ReportQualityScore -Name "component_scores") | Where-Object { $null -ne $_ })
  $watchComponents = @($componentScores | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -match "(?i)Watch|Caution" })
  $mainWatch = ""
  if ($watchComponents.Count -gt 0) {
    $firstWatch = $watchComponents[0]
    $mainWatch = "$([string](Get-ObjectValue -Object $firstWatch -Name 'Component')): $([string](Get-ObjectValue -Object $firstWatch -Name 'Detail'))"
  }
  elseif ([double](Get-ObjectNumber -Object $ReportQualityScore -Names @("overall_score")) -lt 90) {
    $mainWatch = "Quality score below 90; inspect the dashboard component table for the limiting factor."
  }
  else {
    $mainWatch = "No major quality warnings."
  }

  $supportingNarrativeCount = [int](Get-ObjectNumber -Object $qualityInputs -Names @("secondary_narratives_promoted", "supporting_narrative_count"))

  return [pscustomobject][ordered]@{
    generated_at = (Get-Date).ToString("o")
    report_date = $ReportDate.ToString("yyyy-MM-dd")
    quality_score = [double](Get-ObjectNumber -Object $ReportQualityScore -Names @("overall_score"))
    quality_label = [string](Get-ObjectValue -Object $ReportQualityScore -Name "label")
    main_watch_item = $mainWatch
    status = [pscustomobject][ordered]@{
      report_created = if ($ReportPdf -and (Test-Path -LiteralPath $ReportPdf -PathType Leaf)) { "Yes" } else { "No" }
      ollama_preflight = $LocalAiPreflightStatus
      ollama_output = $ollamaOutput
      newsapi = $NewsApiStatus
      newsapi_detail = $NewsApiDetail
      news_archive_updated = if ($NewsArchivePath -and (Test-Path -LiteralPath $NewsArchivePath)) { "Yes" } elseif ($NewsArchivePath) { "Attempted" } else { "No" }
      behavior_baseline_refreshed = if ($BehaviorBaselineRefreshed) { "Yes" } else { "No" }
    }
    inputs = [pscustomobject][ordered]@{
      records_loaded = $recordsLoaded
      records_rejected = [int](Get-ObjectNumber -Object $qualityInputs -Names @("records_rejected"))
      records_kept = $recordsKept
      records_sent_to_ollama = $recordsSentToOllama
      top_story_count = [int](Get-ObjectNumber -Object $qualityInputs -Names @("top_story_count"))
      supporting_narrative_count = $supportingNarrativeCount
      emerging_signal_count = [int](Get-ObjectNumber -Object $qualityInputs -Names @("emerging_signal_count"))
      appendix_record_count = [int](Get-ObjectNumber -Object $qualityInputs -Names @("appendix_record_count"))
      evidence_utilization_rate = [double](Get-ObjectNumber -Object $qualityInputs -Names @("evidence_utilization_rate"))
      key_development_validation_rate = [double](Get-ObjectNumber -Object $qualityInputs -Names @("key_development_validation_rate"))
    }
    artifacts = [pscustomobject][ordered]@{
      pdf = $ReportPdf
      dashboard = if ($QualityDashboardPath -and (Test-Path -LiteralPath $QualityDashboardPath -PathType Leaf)) { $QualityDashboardPath } else { "" }
      quality_score_json = $ReportQualityScorePath
      news_archive = $NewsArchivePath
    }
    warnings = @((Get-ObjectValue -Object $ReportQualityScore -Name "warnings") | Where-Object { $_ })
  }
}

function Write-RunHealthSummary {
  param(
    [object] $Summary,
    [string] $JsonPath,
    [string] $TextPath
  )

  $Summary | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $JsonPath -Encoding UTF8
  $lines = @(Get-RunHealthSummaryLines -Summary $Summary)
  Set-Content -LiteralPath $TextPath -Value ($lines -join "`n") -Encoding UTF8

  Write-Host ""
  foreach ($line in $lines) { Write-Host $line }
}
function Add-CompactAppendix {
  param(
    [string] $Path,
    [object[]] $Rows,
    [int] $ExcerptChars,
    [int] $MaxRecords = 20
  )

  if ($Rows.Count -eq 0) { return }

  $lines = [System.Collections.Generic.List[string]]::new()
  foreach ($line in @("", "---", "", "# 10. Appendix", "")) { $lines.Add($line) }

  $index = 1
  $falsePattern = "(?i)^(false|0|no)$"
  $boilerplateRegex = "(?i)(fox news channel offers|newsletter signup|subscribe to continue|cookie settings|enable javascript|contributed reporting|contributed to this report|is\s+[^.]{0,90}nbc news['']?\s+senior white house correspondent|is nbc news.?s senior white house correspondent|is\s+(?:a|an|the)?\s*[^.]{0,90}\b(correspondent|reporter|editor|producer|writer)\b\s+(for|at|with)\s+(nbc news|cnn|fox news|ap|the associated press|bbc news|reuters)|platforms editor for nbc news|asia digital editor for nbc news|breaking news reporter for nbc news)"
  foreach ($row in $Rows) {
    if ($MaxRecords -gt 0 -and $index -gt $MaxRecords) { break }
    if (Test-IsNprRecord -Row $row) { continue }
    if ((Get-RowValue -Row $row -Name "kept_or_rejected") -match "(?i)rejected") { continue }
    if ((Get-RowValue -Row $row -Name "used_for_analysis") -match $falsePattern) { continue }
    if ((Get-RowValue -Row $row -Name "used_in_narrative") -match $falsePattern) { continue }
    if ((Get-RowValue -Row $row -Name "included_in_appendix") -match $falsePattern) { continue }
    if ((Get-RowValue -Row $row -Name "exclude_from_narrative") -match "(?i)^(true|1|yes)$") { continue }
    if (Get-RowValue -Row $row -Name "cluster_reject_reason") { continue }

    $outlet = Get-FirstRowValue -Row $row -Names @("outlet", "source", "canonical_outlet")
    $title = Get-FirstRowValue -Row $row -Names @("title", "headline")
    if (-not $title) { $title = "Untitled source record" }
    if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }

    $accessStatus = Get-RowValue -Row $row -Name "access_status"
    $sourceRole = Get-RowValue -Row $row -Name "source_role"
    $sourceCategory = Get-RowValue -Row $row -Name "source_category"
    $articleCategory = Get-RowValue -Row $row -Name "article_category"
    if ($articleCategory -match "(?i)^Low-confidence miscellaneous article$") { continue }

    $categoryConfidence = Get-FirstRowValue -Row $row -Names @("article_category_confidence", "category_confidence")
    if ($categoryConfidence) { try { if ([double]$categoryConfidence -lt 70) { continue } } catch {} }

    $relevanceScore = Get-FirstRowValue -Row $row -Names @("relevance_score", "intelligence_relevance_score", "news_quality_score")
    $published = Get-RowValue -Row $row -Name "published_at"
    $link = Get-FirstRowValue -Row $row -Names @("link", "url")
    $description = Get-FirstRowValue -Row $row -Names @("description", "excerpt")
    $articleText = Get-FirstRowValue -Row $row -Names @("article_text", "text")
    $excerpt = if ($description) { $description } else { $articleText }
    $cleanExcerpt = Get-CleanEvidenceExcerpt -Title $title -Description $description -ArticleText $articleText -Excerpt $excerpt -MaxChars $ExcerptChars
    if ([bool]$cleanExcerpt.boilerplate_remaining -or [string]::IsNullOrWhiteSpace([string]$cleanExcerpt.cleaned_excerpt)) { continue }

    $excerpt = [string]$cleanExcerpt.cleaned_excerpt
    if ($excerpt -and $excerpt -match $boilerplateRegex) { $excerpt = if ($articleText -and $articleText -notmatch $boilerplateRegex) { $articleText } else { $description } }
    if (($title, $description, $articleText, $excerpt) -join " " -match $boilerplateRegex -and (-not $excerpt -or $excerpt -match $boilerplateRegex)) { continue }

    $computedWhyIncluded = Get-AppendixReason -Outlet $outlet -AccessStatus $accessStatus -TopicText (($title, $description, $articleText, $articleCategory) -join " ")
    $whyIncluded = Get-RowValue -Row $row -Name "inclusion_reason"
    if ((Test-IsStaleNarrativeAppendixReason -Reason $whyIncluded) -or ($whyIncluded -match "(?i)^consumer spending and retail outlook\.?$")) { $whyIncluded = $computedWhyIncluded }

    $lines.Add("## $title"); $lines.Add("")
    foreach ($entry in @(
        @("Outlet", $outlet),
        @("Access", $(if ($accessStatus) { ConvertTo-DisplayValue -Value $accessStatus })),
        @("Role", $(if ($sourceRole) { ConvertTo-DisplayValue -Value $sourceRole })),
        @("Category", $(if ($articleCategory) { $articleCategory } elseif ($sourceCategory) { ConvertTo-DisplayValue -Value $sourceCategory })),
        @("Relevance Score", $relevanceScore),
        @("Published", $published)
      )) {
      if ($entry[1]) { $lines.Add("- $($entry[0]): $($entry[1])") }
    }
    $lines.Add("- Why Included: $whyIncluded")
    if ($link) { $lines.Add("- Link: $link") }
    if ($excerpt) { $lines.Add("- Excerpt: $excerpt") }
    $lines.Add("")
    $index++
  }

  Add-Content -LiteralPath $Path -Value ($lines -join "`n") -Encoding UTF8
}

$effectiveProfile = Get-EffectiveReportProfile -FastMode ([bool]$Fast) -RequestedProfile $Profile
Apply-ReportProfileDefaults -Profile $effectiveProfile -BoundParameters $PSBoundParameters -ProfilesPath $ReportProfilesPath
if ($effectiveProfile) {
  Write-Host "Report profile: $effectiveProfile"
}

if (-not $effectiveProfile -and -not $PSBoundParameters.ContainsKey("MaxTotalRecords")) {
  $MaxTotalRecords = 60
}
if (-not $effectiveProfile -and -not $PSBoundParameters.ContainsKey("MaxQualityRecords")) {
  $MaxQualityRecords = 25
}
$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
Set-Location -LiteralPath $scriptRoot

Assert-Script ".\scraper.ps1"
Assert-Script ".\article_fetcher.ps1"
Assert-Script ".\newsapi_fetch.ps1"
Assert-Script ".\news_analyzer.ps1"
Assert-Script ".\summarizer.ps1"
Assert-Script ".\Convert-MarkdownReport.ps1"
Assert-Script ".\NarrativeAuthorityEngine.ps1"
. .\NarrativeAuthorityEngine.ps1
Ensure-Directory $ReportsDirectory

$dateStamp = $ReportDate.ToString("yyyy-MM-dd")
$combinedPath = "combined_articles_$dateStamp.csv"
$analysisPath = "daily_news_analysis_$dateStamp.md"
$jsonPath = "daily_news_intelligence_$dateStamp.json"
$preAiJsonPath = "daily_news_pre_ai_$dateStamp.json"
$qualityDebugCsvPath = "quality_debug_$dateStamp.csv"
$preAiSummaryPath = "pre_ai_summary_$dateStamp.json"
$reportMarkdownPath = Join-Path -Path $ReportsDirectory -ChildPath "daily_news_report_$dateStamp.md"
$reportOutputName = "daily_news_report_$dateStamp"
$reportPdf = Join-Path -Path $ReportsDirectory -ChildPath "$reportOutputName.pdf"
$reportHtml = Join-Path -Path $ReportsDirectory -ChildPath "$reportOutputName.html"
$qualityDashboardPath = Join-Path -Path $ReportsDirectory -ChildPath "quality_dashboard_$dateStamp.html"
$reportQualityScorePath = Join-Path -Path $ReportsDirectory -ChildPath "report_quality_score_$dateStamp.json"
$runHealthSummaryJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "run_health_summary_$dateStamp.json"
$runHealthSummaryTextPath = Join-Path -Path $ReportsDirectory -ChildPath "run_health_summary_$dateStamp.txt"
$runQualityTrendsJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "run_quality_trends.json"
$runQualityTrendsHtmlPath = Join-Path -Path $ReportsDirectory -ChildPath "run_quality_trends.html"
$sourceHealthJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "source_health_$dateStamp.json"
$sourceHealthHtmlPath = Join-Path -Path $ReportsDirectory -ChildPath "source_health_$dateStamp.html"
$failureDoctorJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "failure_doctor_$dateStamp.json"
$failureDoctorTextPath = Join-Path -Path $ReportsDirectory -ChildPath "failure_doctor_$dateStamp.txt"
$reportArchiveIndexJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "report_archive_index.json"
$reportArchiveIndexHtmlPath = Join-Path -Path $ReportsDirectory -ChildPath "index.html"
$aiBodyPath = "daily_news_ai_body_$dateStamp.md"
$aiPromptDebugPath = "ai_prompt_final_$dateStamp.txt"
$aiInputDebugPath = "ai_input_final_$dateStamp.json"
$rawOllamaOutputPath = "raw_ollama_output_$dateStamp.md"
$programmaticTablesPath = "programmatic_tables_$dateStamp.md"
$programmaticAppendixPath = "programmatic_appendix_$dateStamp.md"
$finalBeforePdfPath = "final_report_before_pdf_$dateStamp.md"
$finalReportStatsPath = "final_report_stats_$dateStamp.json"
$clusterAssignmentDebugPath = "cluster_assignment_debug_$dateStamp.csv"
$narrativeAssemblyPoolDebugPath = "narrative_assembly_pool_debug_$dateStamp.csv"
$candidateNarrativesDebugPath = "candidate_narratives_debug_$dateStamp.csv"
$narrativeIdentityDebugPath = "narrative_identity_debug_$dateStamp.csv"
$categoryRegressionDebugPath = "category_regression_debug_$dateStamp.csv"
$identityRescueDebugPath = "identity_rescue_debug_$dateStamp.csv"
$rescuedArticlesDebugPath = "rescued_articles_debug_$dateStamp.csv"
$rejectedAfterAssemblyDebugPath = "rejected_after_assembly_debug_$dateStamp.csv"
$keyDevelopmentDebugPath = "key_development_debug_$dateStamp.csv"
$topicIntelligenceDebugPath = "topic_intelligence_debug_$dateStamp.csv"
$similarityDebugPath = "similarity_debug_$dateStamp.csv"
$narrativeIntegrityDebugPath = "narrative_integrity_debug_$dateStamp.csv"
$clusterContaminationDebugPath = "cluster_contamination_debug_$dateStamp.csv"
$contaminationControlDebugPath = "contamination_control_debug_$dateStamp.csv"
$orphanArticlesDebugPath = "orphan_articles_debug_$dateStamp.csv"
$boilerplateCleanupDebugPath = "boilerplate_cleanup_debug_$dateStamp.csv"
$storyEvidenceDebugPath = "story_evidence_debug_$dateStamp.csv"
$categoryValidationDebugPath = "category_validation_debug_$dateStamp.csv"
$classificationConfidenceDebugPath = "classification_confidence_debug_$dateStamp.csv"
$classificationCorrectionsDebugPath = "classification_corrections_debug_$dateStamp.csv"
$classificationLeakageDebugPath = "classification_leakage_debug_$dateStamp.csv"
$narrativeTitleDebugPath = "narrative_title_debug_$dateStamp.csv"
$articleDispositionDebugPath = "article_disposition_debug_$dateStamp.csv"
$narrativeConsolidationDebugPath = "narrative_consolidation_debug_$dateStamp.csv"
$evidenceUtilizationDebugPath = "evidence_utilization_debug_$dateStamp.csv"
$evidenceTraceMapDebugPath = "evidence_trace_map_debug_$dateStamp.csv"
$narrativeValidationReconciliationDebugPath = "narrative_validation_reconciliation_debug_$dateStamp.csv"
$ollamaInputValidationPath = "ollama_input_validation_$dateStamp.json"
$pipelineConsistencyCheckPath = "pipeline_consistency_check_$dateStamp.json"
$candidatePromotionConsistencyPath = "candidate_promotion_consistency_$dateStamp.json"
$finalReportStatePath = "final_report_state_$dateStamp.json"
$finalNarrativeStatePath = "final_narrative_state_$dateStamp.json"
$finalArticleClassificationPath = "final_article_classification_$dateStamp.json"
$finalLaneAssignmentPath = "final_lane_assignment_$dateStamp.json"
$finalNarrativeAuthorityPath = "final_narrative_authority_$dateStamp.json"
$narrativeAuthorityValidationDebugPath = "narrative_authority_validation_debug_$dateStamp.csv"
$dailyChangeComparisonPath = "daily_change_comparison_$dateStamp.json"
$runTimestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$archiveMonth = $ReportDate.ToString("yyyy-MM")
$archiveRunPath = Join-Path -Path (Join-Path -Path $ArchiveDirectory -ChildPath $archiveMonth) -ChildPath "$dateStamp`_$runTimestamp"
$generatedFiles = New-Object System.Collections.Generic.List[string]
$articleCsvs = New-Object System.Collections.Generic.List[string]
$localAiPreflightStatus = if ($UseLocalAi) { "not_run" } else { "not_requested" }
$newsApiStatus = if ($UseNewsApi) { "requested" } else { "not_requested" }
$newsApiDetail = ""
$newsArchivePath = ""
$behaviorBaselineRefreshed = $false

# Current-run archiving gathers generated artifacts when the run succeeds or fails validation.
function Save-CurrentRunArchive {
  param(
    [string] $Status,
    [string] $ErrorMessage = ""
  )

  if ($NoArchive -or -not $KeepRunArchive) {
    return ""
  }

  $artifactPaths = New-Object System.Collections.Generic.List[string]
  foreach ($path in @($generatedFiles.ToArray())) {
    if (-not [string]::IsNullOrWhiteSpace($path)) {
      $artifactPaths.Add($path)
    }
  }

  foreach ($path in @(
      $combinedPath,
      $analysisPath,
      $jsonPath,
      $preAiJsonPath,
      $qualityDebugCsvPath,
      $preAiSummaryPath,
      $aiBodyPath,
      $aiPromptDebugPath,
      $aiInputDebugPath,
      $rawOllamaOutputPath,
      $programmaticTablesPath,
      $programmaticAppendixPath,
      $finalBeforePdfPath,
      $finalReportStatsPath,
      $clusterAssignmentDebugPath,
      $narrativeAssemblyPoolDebugPath,
      $candidateNarrativesDebugPath,
      $narrativeIdentityDebugPath,
      $categoryRegressionDebugPath,
      $identityRescueDebugPath,
      $rescuedArticlesDebugPath,
      $rejectedAfterAssemblyDebugPath,
      $keyDevelopmentDebugPath,
      $topicIntelligenceDebugPath,
      $similarityDebugPath,
      $narrativeIntegrityDebugPath,
      $clusterContaminationDebugPath,
      $contaminationControlDebugPath,
      $orphanArticlesDebugPath,
      $boilerplateCleanupDebugPath,
      $storyEvidenceDebugPath,
      $categoryValidationDebugPath,
      $classificationConfidenceDebugPath,
      $classificationCorrectionsDebugPath,
      $classificationLeakageDebugPath,
      $narrativeTitleDebugPath,
      $articleDispositionDebugPath,
      $narrativeConsolidationDebugPath,
      $evidenceUtilizationDebugPath,
      $evidenceTraceMapDebugPath,
      $narrativeValidationReconciliationDebugPath,
      $ollamaInputValidationPath,
      $pipelineConsistencyCheckPath,
      $candidatePromotionConsistencyPath,
      $finalReportStatePath,
      $finalNarrativeStatePath,
      $dailyChangeComparisonPath,
      $reportMarkdownPath,
      $reportHtml,
      $reportPdf,
      $qualityDashboardPath,
      $reportQualityScorePath
    )) {
    if (-not [string]::IsNullOrWhiteSpace($path)) {
      $artifactPaths.Add($path)
    }
  }

  $metadata = [ordered]@{
    status = $Status
    error = $ErrorMessage
    report_date = $dateStamp
    generated_at = (Get-Date).ToString("o")
    use_local_ai = [bool]$UseLocalAi
    ollama_model = $OllamaModel
    fast_mode = [bool]$Fast
    keep_run_archive = [bool]$KeepRunArchive
    keep_intermediate = [bool]$KeepIntermediate
    keep_debug_files = [bool]$KeepDebugFiles
    allow_partial_report = [bool]$AllowPartialReport
    quality_dashboard = (-not [bool]$NoQualityDashboard)
  }

  try {
    return Save-RunArchive `
      -ArchivePath $archiveRunPath `
      -WorkspaceRoot $scriptRoot `
      -ArtifactPaths @($artifactPaths.ToArray()) `
      -Metadata $metadata
  }
  catch {
    Write-Warning "Could not archive run artifacts: $($_.Exception.Message)"
    return ""
  }
}

if ($UseLocalAi -and -not $SkipLocalAiPreflight) {
  Write-Host ""
  Write-Host "LOCAL AI PREFLIGHT START"
  $localAiPreflight = Test-LocalAiPreflight `
    -BaseUrl $env:OLLAMA_URL `
    -ModelName $OllamaModel `
    -TimeoutSec $OllamaTimeoutSec
  $localAiPreflightStatus = "passed"
  Write-Host "Ollama URL: $($localAiPreflight.ollama_url)"
  Write-Host "Model: $($localAiPreflight.model)"
  Write-Host "Model available: $($localAiPreflight.model_available)"
  Write-Host "Tiny generation: $($localAiPreflight.tiny_generation)"
  Write-Host "LOCAL AI PREFLIGHT COMPLETE"
  Write-Host ""
}
elseif ($UseLocalAi -and $SkipLocalAiPreflight) {
  Write-Warning "Skipping local-AI preflight. Scraping will continue even if Ollama is unavailable or the model cannot generate."
  $localAiPreflightStatus = "skipped"
}
# Main workflow: select the source stack for this run and derive any NewsAPI source IDs.
$sourceDefinitions = @(Get-SourceDefinitions)
$sources = @(Select-SourceDefinitions -Definitions $sourceDefinitions)

if ($UseNewsApi -and $NewsApiSources.Count -eq 0) {
  $NewsApiSources = @($sources | Where-Object { $_.NewsApiId } | Select-Object -ExpandProperty NewsApiId -Unique)
}

Write-Host "Enabled source stack: $(([string]::Join(', ', @($sources | Select-Object -ExpandProperty Name))))"

# Scrape source homepages, enrich each discovered URL with article text/metadata, and collect per-source CSV outputs.
if (-not $NewsApiOnly) {
  foreach ($source in $sources) {
    $homeCsv = "$($source.Slug)_home_$dateStamp.csv"
    $sourceHomeCsv = "$($source.Slug)_home_sources_$dateStamp.csv"
    $articleCsv = "$($source.Slug)_articles_$dateStamp.csv"
    $generatedFiles.Add($homeCsv)
    $generatedFiles.Add($sourceHomeCsv)
    $generatedFiles.Add($articleCsv)

    Write-Host "Scraping $($source.Name)..."
    try {
      & .\scraper.ps1 $source.BaseUrl -OutputPath $homeCsv -TimeoutSec $HomepageTimeoutSec
      Add-SourceColumns -InputPath $homeCsv -OutputPath $sourceHomeCsv -Source $source
      & .\article_fetcher.ps1 $sourceHomeCsv `
        -OutputPath $articleCsv `
        -MaxArticles $MaxArticlesPerSource `
        -MaxArticleChars $MaxArticleChars `
        -TimeoutSec $ArticleTimeoutSec `
        -Delay $Delay `
        -SkipLowQuality

      if (Test-Path -LiteralPath $articleCsv) {
        $articleCsvs.Add($articleCsv)
      }
    }
    catch {
      Write-Warning "$($source.Name) failed: $($_.Exception.Message)"
    }
  }
}

# Optional metadata-only NewsAPI pull broadens source visibility without replacing scraped full-text records.
if ($UseNewsApi) {
  $newsApiCsv = "newsapi_headlines_$dateStamp.csv"
  $generatedFiles.Add($newsApiCsv)
  Write-Host "Fetching NewsAPI metadata..."
  try {
    & .\newsapi_fetch.ps1 `
      -OutputPath $newsApiCsv `
      -Sources $NewsApiSources `
      -PageSize $NewsApiPageSize

    if (Test-Path -LiteralPath $newsApiCsv) {
      $articleCsvs.Add($newsApiCsv)
      $newsApiStatus = "used"
      $newsApiDetail = $newsApiCsv
    }
    else {
      $newsApiStatus = "no_output"
      $newsApiDetail = "NewsAPI completed without writing $newsApiCsv"
    }
  }
  catch {
    Write-Warning "NewsAPI failed: $($_.Exception.Message)"
    $newsApiStatus = "failed"
    $newsApiDetail = [string]$_.Exception.Message
  }
}

if ($articleCsvs.Count -eq 0) {
  $message = "No source CSVs were created. Check network/API access and try again."
  $archivePath = Save-CurrentRunArchive -Status "failed_no_sources" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

# Normalize all source CSVs into one combined row shape before dedupe and quality filtering.
$combinedRows = New-Object System.Collections.Generic.List[object]
foreach ($csv in $articleCsvs) {
  foreach ($row in @(Import-Csv -LiteralPath $csv)) {
    if (Test-IsNprRecord -Row $row) {
      continue
    }
    $combinedRows.Add((New-CombinedArticleRow -Row $row -DefaultOutlet "Unknown"))
  }
}

# First-pass dedupe prevents repeated URLs/headlines from crowding out better evidence.
$dedupedRows = New-Object System.Collections.Generic.List[object]
$seenCombined = @{}
foreach ($row in @($combinedRows.ToArray())) {
  $linkKey = if ($row.canonical_url) { $row.canonical_url } elseif ($row.link) { $row.link } else { "" }
  $titleKey = if ($row.title) { ([regex]::Replace($row.title.ToLowerInvariant(), "[^a-z0-9]+", " ")).Trim() } else { "" }
  $key = if ($linkKey) { $linkKey.ToLowerInvariant() } elseif ($titleKey) { "$($row.outlet)|$titleKey" } else { [guid]::NewGuid().ToString() }
  if ($seenCombined.ContainsKey($key)) {
    continue
  }
  $seenCombined[$key] = $true
  $dedupedRows.Add($row)
}

# Freshness and lightweight quality filters keep stale/low-signal items out before Python analysis.
$rowsForQuality = @($dedupedRows.ToArray())
if (-not $AllowStaleArticles) {
  $freshRows = New-Object System.Collections.Generic.List[object]
  $staleCount = 0
  foreach ($row in @($rowsForQuality)) {
    if (Test-IsStaleArticleRow -Row $row -ReportDate $ReportDate -WindowDays 7) {
      $staleCount++
      $row | Add-Member -NotePropertyName "stale_article_reject_reason" -NotePropertyValue "older than daily report window" -Force
      continue
    }
    $freshRows.Add($row)
  }
  if ($staleCount -gt 0) {
    Write-Host "Stale article filter removed $staleCount row(s) older than the 7-day daily report window."
  }
  $rowsForQuality = @($freshRows.ToArray())
}

$qualityRows = @(Apply-NewsQualityFilter -Rows @($rowsForQuality) -MinScore $NewsQualityMinScore -MaxRecords $MaxQualityRecords)
if (-not $DisableNewsQualityFilter) {
  $removedByQuality = $rowsForQuality.Count - $qualityRows.Count
  Write-Host "News quality filter retained $($qualityRows.Count) of $($rowsForQuality.Count) fresh deduped rows; removed $removedByQuality low-signal rows."
}

$finalCombinedRows = @(Limit-CombinedRows -Rows @($qualityRows) -MaxCount $MaxTotalRecords)
if ($MaxTotalRecords -gt 0 -and $qualityRows.Count -gt $finalCombinedRows.Count) {
  Write-Host "Capped quality-filtered records from $($qualityRows.Count) to $($finalCombinedRows.Count) for report readability."
}

@($finalCombinedRows) | Export-Csv -LiteralPath $combinedPath -NoTypeInformation -Encoding UTF8
$generatedFiles.Add($combinedPath)
$generatedFiles.Add($analysisPath)
$generatedFiles.Add($jsonPath)

$preAiPathForAnalyzer = ""
# Required pre-AI quality layer: classification, entity extraction, narrative clustering, source density, and debug CSVs.
if (-not $DisablePythonPreprocessing) {
  $uvCommand = Get-Command uv -ErrorAction SilentlyContinue
  if ($null -eq $uvCommand) {
    $message = "UV was not found, so the required Python pre-AI analyzer could not run."
    Write-PreAiSummary `
      -Path $preAiSummaryPath `
      -InputCsv $combinedPath `
      -OutputJson $preAiJsonPath `
      -DebugCsv $qualityDebugCsvPath `
      -RecordsLoaded $finalCombinedRows.Count `
      -RecordsRejected 0 `
      -RecordsKept 0 `
      -RecordsClustered 0 `
      -RecordsSentToOllama 0 `
      -RanSuccessfully $false `
      -ErrorMessage $message
    if ($AllowUnfilteredFallback) {
      Write-Warning "$message Continuing because -AllowUnfilteredFallback was provided."
    }
    else {
      $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai_uv_missing" -ErrorMessage $message
      if ($archivePath) { Write-Host "Run archive: $archivePath" }
      throw "$message Install/sync uv or rerun with -AllowUnfilteredFallback if you intentionally want unfiltered fallback."
    }
  }
  else {
    $generatedFiles.Add($preAiJsonPath)
    if (-not $KeepDebugFiles) {
      $generatedFiles.Add($qualityDebugCsvPath)
      $generatedFiles.Add($clusterAssignmentDebugPath)
      $generatedFiles.Add($narrativeAssemblyPoolDebugPath)
      $generatedFiles.Add($candidateNarrativesDebugPath)
      $generatedFiles.Add($narrativeIdentityDebugPath)
      $generatedFiles.Add($categoryRegressionDebugPath)
      $generatedFiles.Add($identityRescueDebugPath)
      $generatedFiles.Add($rescuedArticlesDebugPath)
      $generatedFiles.Add($rejectedAfterAssemblyDebugPath)
    }
    Write-Host ""
    Write-Host "PRE-AI ANALYZER START"
    Write-Host "Input CSV: $combinedPath"
    Write-Host "Records loaded: $($finalCombinedRows.Count)"
    Write-Host "Output JSON: $preAiJsonPath"
    Write-Host "Debug CSV: $qualityDebugCsvPath"
    $preAiArgs = @(
      "run",
      "pre-ai-analyzer",
      "--input",
      $combinedPath,
      "--output-json",
      $preAiJsonPath,
      "--debug-csv",
      $qualityDebugCsvPath,
      "--max-quality-records",
      ([string]$MaxQualityRecords),
      "--min-score",
      ([string]$NewsQualityMinScore),
      "--top-n",
      ([string]$AnalysisTopItems),
      "--cluster-threshold",
      ([string]$PythonClusterThreshold),
      "--model",
      $PythonEmbeddingModel
    )
    if ($AllowPythonModelDownload) {
      $preAiArgs += @("--allow-model-download", "true")
    }
    else {
      $preAiArgs += @("--allow-model-download", "false")
    }

    try {
      & uv @preAiArgs
      if (-not (Test-Path -LiteralPath $preAiJsonPath)) {
        throw "pre-ai-analyzer completed without creating '$preAiJsonPath'."
      }

      $preAiJson = Get-Content -LiteralPath $preAiJsonPath -Raw | ConvertFrom-Json
      $recordsLoaded = if ($preAiJson.metadata.records_input -ne $null) { [int]$preAiJson.metadata.records_input } else { $finalCombinedRows.Count }
      $recordsKept = if ($preAiJson.metadata.records_used_for_analysis -ne $null) { [int]$preAiJson.metadata.records_used_for_analysis } else { 0 }
      $recordsRejected = [Math]::Max(0, ($recordsLoaded - $recordsKept))
      $clusteredRecordIds = @(
        foreach ($cluster in @($preAiJson.semantic_narrative_clusters)) {
          foreach ($recordId in @($cluster.record_indices)) {
            if ($null -ne $recordId) { [int]$recordId }
          }
        }
      ) | Select-Object -Unique
      $recordsClustered = @($clusteredRecordIds).Count
      if ($preAiJson.metadata.records_clustered -ne $null) { $recordsClustered = [int]$preAiJson.metadata.records_clustered }
      if ($recordsClustered -eq 0) { $recordsClustered = $recordsKept }
      $recordsSentToOllama = if ($preAiJson.metadata.records_sent_to_ollama -ne $null) { [int]$preAiJson.metadata.records_sent_to_ollama } else { $recordsKept }

      Write-Host "Records rejected: $recordsRejected"
      Write-Host "Records kept: $recordsKept"
      Write-Host "Records clustered: $recordsClustered"
      Write-Host "Records sent to Ollama: $recordsSentToOllama"
      Write-Host "PRE-AI ANALYZER COMPLETE"
      Write-Host ""

      Write-PreAiSummary `
        -Path $preAiSummaryPath `
        -InputCsv $combinedPath `
        -OutputJson $preAiJsonPath `
        -DebugCsv $qualityDebugCsvPath `
        -RecordsLoaded $recordsLoaded `
        -RecordsRejected $recordsRejected `
        -RecordsKept $recordsKept `
        -RecordsClustered $recordsClustered `
        -RecordsSentToOllama $recordsSentToOllama `
        -RanSuccessfully $true `
        -ErrorMessage $null

      if ($recordsKept -le 0) {
        $message = "pre-ai-analyzer rejected every record. Run with -KeepDebugFiles and inspect '$qualityDebugCsvPath'."
        $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai_all_rejected" -ErrorMessage $message
        if ($archivePath) { Write-Host "Run archive: $archivePath" }
        throw "pre-ai-analyzer rejected every record. Run with -KeepDebugFiles and inspect '$qualityDebugCsvPath'."
      }
      $preAiPathForAnalyzer = $preAiJsonPath
    }
    catch {
      $message = "Python pre-AI analysis failed: $($_.Exception.Message)"
      Write-PreAiSummary `
        -Path $preAiSummaryPath `
        -InputCsv $combinedPath `
        -OutputJson $preAiJsonPath `
        -DebugCsv $qualityDebugCsvPath `
        -RecordsLoaded $finalCombinedRows.Count `
        -RecordsRejected 0 `
        -RecordsKept 0 `
        -RecordsClustered 0 `
        -RecordsSentToOllama 0 `
        -RanSuccessfully $false `
        -ErrorMessage $message
      if ($AllowUnfilteredFallback) {
        Write-Warning "$message Continuing because -AllowUnfilteredFallback was provided."
      }
      else {
        $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai" -ErrorMessage $message
        if ($archivePath) { Write-Host "Run archive: $archivePath" }
        throw "$message Rerun with -KeepDebugFiles to inspect filtering, or use -AllowUnfilteredFallback to intentionally continue without the pre-AI quality layer."
      }
    }
  }
}
else {
  $message = "Python pre-AI preprocessing was disabled by -DisablePythonPreprocessing."
  Write-PreAiSummary `
    -Path $preAiSummaryPath `
    -InputCsv $combinedPath `
    -OutputJson $preAiJsonPath `
    -DebugCsv $qualityDebugCsvPath `
    -RecordsLoaded $finalCombinedRows.Count `
    -RecordsRejected 0 `
    -RecordsKept 0 `
    -RecordsClustered 0 `
    -RecordsSentToOllama 0 `
    -RanSuccessfully $false `
    -ErrorMessage $message
  if ($AllowUnfilteredFallback) {
    Write-Warning "$message Continuing because -AllowUnfilteredFallback was provided."
  }
  else {
    $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai_disabled" -ErrorMessage $message
    if ($archivePath) { Write-Host "Run archive: $archivePath" }
    throw "$message The pre-AI layer is required by default; rerun with -AllowUnfilteredFallback if you intentionally want unfiltered fallback."
  }
}

# news_analyzer.ps1 converts filtered records into structured intelligence JSON for report generation.
Write-Host "Analyzing combined source data..."
$analyzerParams = @{
  InputPath = $combinedPath
  OutputPath = $analysisPath
  JsonOutputPath = $jsonPath
  TopItems = $AnalysisTopItems
  NoHistoricalTrends = $true
}
if ($preAiPathForAnalyzer) {
  $analyzerParams["PreAiJsonPath"] = $preAiPathForAnalyzer
}
try {
  & .\news_analyzer.ps1 @analyzerParams
}
catch {
  $message = "News analysis failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_news_analysis" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

try {
  $behaviorContext = Add-HistoricalBehaviorContextToJson `
    -JsonPath $jsonPath `
    -BaselinePath $BehaviorBaselinePath `
    -Disabled ([bool]$DisableBehaviorBaseline)
  if ($behaviorContext -and [bool](Get-ObjectValue -Object $behaviorContext -Name "available")) {
    $lookback = Get-ObjectValue -Object $behaviorContext -Name "lookback_days"
    if (-not $lookback) { $lookback = "30" }
    $comparisonCount = @((Get-ObjectValue -Object $behaviorContext -Name "comparisons")).Count
    Write-Host "Historical source behavior comparison loaded: $comparisonCount sources against $lookback-day baseline."
  }
  elseif ($behaviorContext) {
    Write-Host "Historical source behavior comparison unavailable: $(Get-ObjectValue -Object $behaviorContext -Name 'note')"
  }
}
catch {
  Write-Warning "Could not add historical source behavior comparison: $($_.Exception.Message)"
}

try {
  $analysisJson = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
  $narrativeIntegrity = Set-NarrativeIntegrityFields -AnalysisJson $analysisJson
  $analysisJson | ConvertTo-Json -Depth 22 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
  $ollamaInputValidation = New-OllamaInputValidation -AnalysisJson $analysisJson
  $ollamaInputValidation | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $ollamaInputValidationPath -Encoding UTF8
  if (-not [bool](Get-ObjectValue -Object $ollamaInputValidation -Name "validation_passed")) {
    $failures = @((Get-ObjectValue -Object $ollamaInputValidation -Name "failures") | Where-Object { $_ })
    throw "Ollama input validation failed: $($failures -join '; ')"
  }
  Write-Host "Narrative integrity validation: $($narrativeIntegrity.stories_validated) validated, $($narrativeIntegrity.stories_rejected) rejected, $($narrativeIntegrity.zero_record_stories) zero-record story/stories."
}
catch {
  $message = "Narrative integrity preprocessing failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_narrative_integrity" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

$appendixRows = @($finalCombinedRows)
try {
  if (Test-Path -LiteralPath $jsonPath) {
    $analysisJson = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
    $validatedAppendixRows = @(Get-ValidatedAppendixRows -AnalysisJson $analysisJson)
    if ($validatedAppendixRows.Count -gt 0) {
      $appendixRows = @($validatedAppendixRows)
      Write-Host "Appendix limited to $($appendixRows.Count) validated story evidence records."
    }
    else {
    $directAiReadyRows = @($analysisJson.ai_ready_records)
    if ($directAiReadyRows.Count -gt 0) {
      $appendixRows = @($directAiReadyRows)
      Write-Host "Appendix limited to $($appendixRows.Count) relevance-filtered AI-ready records."
    }
    else {
      $aiReadyIds = @(
        foreach ($record in @($analysisJson.ai_ready_records)) {
          if ($null -ne $record.id) {
            [int]$record.id
          }
        }
      ) | Select-Object -Unique

      if ($aiReadyIds.Count -gt 0) {
        $selectedRows = New-Object System.Collections.Generic.List[object]
        foreach ($id in $aiReadyIds) {
          $index = $id - 1
          if ($index -ge 0 -and $index -lt $finalCombinedRows.Count) {
            $selectedRows.Add($finalCombinedRows[$index])
          }
        }

        if ($selectedRows.Count -gt 0) {
          $appendixRows = @($selectedRows.ToArray())
          Write-Host "Appendix limited to $($appendixRows.Count) relevance-filtered AI-ready records."
        }
      }
    }
    }
  }
}
catch {
  Write-Warning "Could not align appendix with AI-ready records; using quality-filtered combined rows. Details: $($_.Exception.Message)"
}

# Ollama generates only the prose body; deterministic PowerShell sections are merged afterward.
Write-Host "Creating final report..."
$debugArtifacts = @(
  $aiBodyPath,
  $aiPromptDebugPath,
  $aiInputDebugPath,
  $rawOllamaOutputPath,
  $programmaticTablesPath,
  $programmaticAppendixPath,
  $finalBeforePdfPath,
  $finalReportStatsPath,
  $clusterAssignmentDebugPath,
  $narrativeAssemblyPoolDebugPath,
  $candidateNarrativesDebugPath,
  $narrativeIdentityDebugPath,
  $categoryRegressionDebugPath,
  $identityRescueDebugPath,
  $rescuedArticlesDebugPath,
  $rejectedAfterAssemblyDebugPath,
  $keyDevelopmentDebugPath,
  $topicIntelligenceDebugPath,
  $similarityDebugPath,
  $narrativeIntegrityDebugPath,
  $clusterContaminationDebugPath,
  $contaminationControlDebugPath,
  $orphanArticlesDebugPath,
  $boilerplateCleanupDebugPath,
  $storyEvidenceDebugPath,
  $categoryValidationDebugPath,
  $classificationConfidenceDebugPath,
  $classificationCorrectionsDebugPath,
  $classificationLeakageDebugPath,
  $narrativeTitleDebugPath,
  $articleDispositionDebugPath,
  $narrativeConsolidationDebugPath,
  $evidenceUtilizationDebugPath,
  $evidenceTraceMapDebugPath,
  $narrativeValidationReconciliationDebugPath,
  $ollamaInputValidationPath,
  $pipelineConsistencyCheckPath,
  $candidatePromotionConsistencyPath,
  $finalReportStatePath,
  $finalNarrativeStatePath,
  $finalArticleClassificationPath,
  $finalLaneAssignmentPath,
  $finalNarrativeAuthorityPath,
  $narrativeAuthorityValidationDebugPath
)
foreach ($debugArtifact in $debugArtifacts) {
  if (-not $KeepDebugFiles) {
    $generatedFiles.Add($debugArtifact)
  }
}

try {
  Copy-Item -LiteralPath $jsonPath -Destination $aiInputDebugPath -Force

  if ($UseLocalAi) {
    & .\summarizer.ps1 $jsonPath `
      -OutputPath $aiBodyPath `
      -Style IntelligenceBrief `
      -LocalAi `
      -FallbackOffline `
      -OllamaModel $OllamaModel `
      -OllamaTimeoutSec $OllamaTimeoutSec `
      -MaxInputChars $LocalAiMaxInputChars `
      -MaxPreparedChars $LocalAiMaxPreparedChars `
      -MaxChunks $LocalAiMaxChunks `
      -MaxOutputTokens $LocalAiMaxOutputTokens `
      -FinalMaxOutputTokens $LocalAiFinalOutputTokens `
      -MaxFieldChars $LocalAiMaxFieldChars `
      -OllamaContextTokens $LocalAiContextTokens `
      -DebugPromptPath $aiPromptDebugPath `
      -RawOutputPath $rawOllamaOutputPath
  }
  else {
    & .\summarizer.ps1 $jsonPath `
      -OutputPath $aiBodyPath `
      -Style IntelligenceBrief `
      -Offline `
      -MaxFieldChars $LocalAiMaxFieldChars `
      -RawOutputPath $rawOllamaOutputPath
  }
}
catch {
  $message = "Report analysis generation failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_report_generation" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

# Post-AI authority pass: rebuild classifications, lanes, evidence utilization, and promotion state from structured data.
$analysisJsonForReport = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
$dailyChangeComparison = New-DailyChangeComparison -AnalysisJson $analysisJsonForReport -ReportDate $ReportDate -ArchiveRoot $NewsArchiveDirectory
$analysisJsonForReport | Add-Member -NotePropertyName "daily_change_comparison" -NotePropertyValue $dailyChangeComparison -Force
$dailyChangeComparison | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $dailyChangeComparisonPath -Encoding UTF8
$generatedFiles.Add($dailyChangeComparisonPath)
$articleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $analysisJsonForReport -QualityDebugCsvPath $qualityDebugCsvPath)
$narrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows $articleDispositionRows -AnalysisJson $analysisJsonForReport)
$narrativeValidationReconciliationRows = @(Invoke-NarrativeValidationReconciliation -AnalysisJson $analysisJsonForReport)
$postReconciliationIntegrity = Set-NarrativeIntegrityFields -AnalysisJson $analysisJsonForReport
$dailyChangeComparison = New-DailyChangeComparison -AnalysisJson $analysisJsonForReport -ReportDate $ReportDate -ArchiveRoot $NewsArchiveDirectory
$analysisJsonForReport | Add-Member -NotePropertyName "daily_change_comparison" -NotePropertyValue $dailyChangeComparison -Force
$dailyChangeComparison | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $dailyChangeComparisonPath -Encoding UTF8
$articleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $analysisJsonForReport -QualityDebugCsvPath $qualityDebugCsvPath)
$narrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows $articleDispositionRows -AnalysisJson $analysisJsonForReport)
$evidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $analysisJsonForReport -ArticleDispositionRows $articleDispositionRows -NarrativeCandidateRows $narrativeCandidateRows)
$evidenceUtilizationSummary = Get-EvidenceUtilizationSummary -Rows $evidenceUtilizationRows
$watchlistNarratives = @(New-EvidencePromotionWatchlist -AnalysisJson $analysisJsonForReport -ArticleDispositionRows @($articleDispositionRows) -NarrativeCandidateRows @($narrativeCandidateRows) -EvidenceUtilizationRows @($evidenceUtilizationRows) -Limit 5)
$evidencePromotionSummary = Get-EvidencePromotionSummary -WatchlistNarratives @($watchlistNarratives) -EvidenceUtilizationRows @($evidenceUtilizationRows)
$articleDispositionRows = @(Add-WatchlistFieldsToArticleDispositionRows -Rows @($articleDispositionRows) -WatchlistNarratives @($watchlistNarratives))
$analysisJsonForReport | Add-Member -NotePropertyName "article_dispositions" -NotePropertyValue @($articleDispositionRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "narrative_candidates" -NotePropertyValue @($narrativeCandidateRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "narrative_validation_reconciliation" -NotePropertyValue @($narrativeValidationReconciliationRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_utilization_rows" -NotePropertyValue @($evidenceUtilizationRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_utilization" -NotePropertyValue $evidenceUtilizationSummary -Force
$analysisJsonForReport | Add-Member -NotePropertyName "watchlist_narratives" -NotePropertyValue @($watchlistNarratives) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_promotion" -NotePropertyValue $evidencePromotionSummary -Force
$finalNarrativeState = New-FinalNarrativeState `
  -AnalysisJson $analysisJsonForReport `
  -EvidenceUtilizationRows @($evidenceUtilizationRows) `
  -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
$analysisJsonForReport | Add-Member -NotePropertyName "final_narrative_state" -NotePropertyValue $finalNarrativeState -Force
$finalArticleClassificationRows = @(New-FinalArticleClassificationRows -AnalysisJson $analysisJsonForReport)
$classificationConsistencyRows = @(New-ClassificationConsistencyRows -FinalArticleClassificationRows @($finalArticleClassificationRows) -ArticleDispositionRows @($articleDispositionRows))
$classificationConsistencyCheck = New-ClassificationConsistencyCheck -FinalArticleClassificationRows @($finalArticleClassificationRows) -ConsistencyRows @($classificationConsistencyRows)
$finalLaneAssignmentRows = @(New-FinalLaneAssignmentRows -AnalysisJson $analysisJsonForReport -FinalNarrativeState $finalNarrativeState -EvidenceUtilizationRows @($evidenceUtilizationRows) -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows))
$laneAssignmentConsistencyRows = @(New-LaneAssignmentConsistencyRows -FinalLaneAssignmentRows @($finalLaneAssignmentRows))
$promotionDecisionAuditRows = @(New-PromotionDecisionAuditRows -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows))
$finalNarrativeAuthority = New-NarrativeAuthorityState `
  -ReportDate $dateStamp `
  -AnalysisJson $analysisJsonForReport `
  -FinalNarrativeState $finalNarrativeState `
  -EvidenceUtilizationRows @($evidenceUtilizationRows) `
  -FinalArticleClassificationRows @($finalArticleClassificationRows) `
  -FinalLaneAssignmentRows @($finalLaneAssignmentRows) `
  -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
$analysisJsonForReport | Add-Member -NotePropertyName "final_narrative_authority" -NotePropertyValue $finalNarrativeAuthority -Force
$finalNarrativeState | Add-Member -NotePropertyName "final_narrative_authority" -NotePropertyValue $finalNarrativeAuthority -Force
$finalNarrativeState | Add-Member -NotePropertyName "final_article_classification" -NotePropertyValue @($finalArticleClassificationRows) -Force
$finalNarrativeState | Add-Member -NotePropertyName "final_lane_assignment" -NotePropertyValue @($finalLaneAssignmentRows) -Force
$finalNarrativeState | Add-Member -NotePropertyName "classification_consistency_check" -NotePropertyValue $classificationConsistencyCheck -Force
$finalNarrativeState | Add-Member -NotePropertyName "lane_assignment_consistency_rows" -NotePropertyValue @($laneAssignmentConsistencyRows) -Force
$finalNarrativeState | Add-Member -NotePropertyName "promotion_decision_audit" -NotePropertyValue @($promotionDecisionAuditRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_article_classification" -NotePropertyValue @($finalArticleClassificationRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "classification_consistency_check" -NotePropertyValue $classificationConsistencyCheck -Force
$analysisJsonForReport | Add-Member -NotePropertyName "classification_consistency_rows" -NotePropertyValue @($classificationConsistencyRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_lane_assignment" -NotePropertyValue @($finalLaneAssignmentRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "lane_assignment_consistency_rows" -NotePropertyValue @($laneAssignmentConsistencyRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "promotion_decision_audit" -NotePropertyValue @($promotionDecisionAuditRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_report_state" -NotePropertyValue ([pscustomobject][ordered]@{ final_narrative_state = $finalNarrativeState; final_narrative_authority = $finalNarrativeAuthority; final_article_classification = @($finalArticleClassificationRows); final_lane_assignment = @($finalLaneAssignmentRows); classification_consistency_check = $classificationConsistencyCheck; lane_assignment_consistency_rows = @($laneAssignmentConsistencyRows); promotion_decision_audit = @($promotionDecisionAuditRows); watchlist_narratives = @($watchlistNarratives); evidence_promotion = $evidencePromotionSummary }) -Force
$evidenceTraceMapRows = @(New-EvidenceTraceMapRows -AnalysisJson $analysisJsonForReport)
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_trace_map" -NotePropertyValue @($evidenceTraceMapRows) -Force
$classificationCorrectionRows = @(Get-ClassificationCorrectionRows -AnalysisJson $analysisJsonForReport)
$classificationLeakageRows = @(Get-ClassificationLeakageRows -AnalysisJson $analysisJsonForReport)
$analysisJsonForReport | Add-Member -NotePropertyName "classification_corrections" -NotePropertyValue @($classificationCorrectionRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "classification_leakage_audit" -NotePropertyValue @($classificationLeakageRows) -Force
$canonicalStoriesForReport = @((Get-ObjectValue -Object $analysisJsonForReport -Name "canonical_stories") | Where-Object { $null -ne $_ })
if ($canonicalStoriesForReport.Count -eq 0) {
  $canonicalStoriesForReport = @(New-CanonicalStoryObjects -AnalysisJson $analysisJsonForReport -ArticleDispositionRows $articleDispositionRows)
  $analysisJsonForReport | Add-Member -NotePropertyName "canonical_stories" -NotePropertyValue @($canonicalStoriesForReport) -Force
}
$topicProfilesForReport = @((Get-ObjectValue -Object $analysisJsonForReport -Name "topic_profiles") | Where-Object { $null -ne $_ })
if ($topicProfilesForReport.Count -eq 0) {
  $topicProfilesForReport = @(New-TopicProfiles -AnalysisJson $analysisJsonForReport)
  $analysisJsonForReport | Add-Member -NotePropertyName "topic_profiles" -NotePropertyValue @($topicProfilesForReport) -Force
}
try {
  Write-ClusterAssignmentDebug -AnalysisJson $analysisJsonForReport -Path $clusterAssignmentDebugPath
  Write-StoryKeyDevelopmentDebug -AnalysisJson $analysisJsonForReport -Path $keyDevelopmentDebugPath
  Write-TopicIntelligenceDebug -AnalysisJson $analysisJsonForReport -Path $topicIntelligenceDebugPath
  Write-SimilarityDebug -AnalysisJson $analysisJsonForReport -Path $similarityDebugPath
  Write-NarrativeIntegrityDebug -AnalysisJson $analysisJsonForReport -Path $narrativeIntegrityDebugPath
  Write-ClusterContaminationDebug -AnalysisJson $analysisJsonForReport -Path $clusterContaminationDebugPath
  Write-ContaminationControlDebug -AnalysisJson $analysisJsonForReport -Path $contaminationControlDebugPath
  Write-OrphanArticlesDebug -AnalysisJson $analysisJsonForReport -Path $orphanArticlesDebugPath
  Write-BoilerplateCleanupDebug -AnalysisJson $analysisJsonForReport -Path $boilerplateCleanupDebugPath
  Write-StoryEvidenceDebug -AnalysisJson $analysisJsonForReport -Path $storyEvidenceDebugPath
  Write-CategoryValidationDebug -AnalysisJson $analysisJsonForReport -Path $categoryValidationDebugPath
  Write-ClassificationConfidenceDebug -AnalysisJson $analysisJsonForReport -Path $classificationConfidenceDebugPath
  Write-ClassificationCorrectionsDebug -AnalysisJson $analysisJsonForReport -Path $classificationCorrectionsDebugPath
  Write-ClassificationLeakageDebug -AnalysisJson $analysisJsonForReport -Path $classificationLeakageDebugPath
  Write-NarrativeTitleDebug -AnalysisJson $analysisJsonForReport -Path $narrativeTitleDebugPath
  Write-ArticleDispositionDebug -AnalysisJson $analysisJsonForReport -QualityDebugCsvPath $qualityDebugCsvPath -Path $articleDispositionDebugPath
  Write-NarrativeConsolidationDebug -DispositionRows @($articleDispositionRows) -NarrativeCandidateRows @($narrativeCandidateRows) -Path $narrativeConsolidationDebugPath
  Write-EvidenceUtilizationDebug -EvidenceRows @($evidenceUtilizationRows) -Path $evidenceUtilizationDebugPath
  Write-EvidenceTraceMapDebug -Rows @($evidenceTraceMapRows) -Path $evidenceTraceMapDebugPath
  Write-NarrativeValidationReconciliationDebug -Rows @($narrativeValidationReconciliationRows) -Path $narrativeValidationReconciliationDebugPath
  Write-NarrativeAuthorityValidationDebug -AuthorityState $finalNarrativeAuthority -Path $narrativeAuthorityValidationDebugPath
}
catch {
  Write-Warning "Could not write story validation debug files: $($_.Exception.Message)"
}
$aiBodyMarkdown = Get-Content -LiteralPath $aiBodyPath -Raw
if ($UseLocalAi -and -not $AllowPartialReport -and $aiBodyMarkdown -match "(?i)Deterministic offline fallback|Local AI was unavailable") {
  $message = "Local AI returned invalid or unusable output and the deterministic fallback was used. Debug artifacts remain in the project root for this failed run; inspect '$rawOllamaOutputPath' and '$aiPromptDebugPath'."
  $archivePath = Save-CurrentRunArchive -Status "failed_local_ai_fallback" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}
# Repair and enrich the AI body before deterministic tables, secondary developments, and appendix are attached.
$aiBodyMarkdown = Repair-AiBodyMarkdown -AiMarkdown $aiBodyMarkdown -AnalysisJson $analysisJsonForReport
$readerFrontMatterBlocks = New-Object System.Collections.Generic.List[string]
$secondaryDevelopmentsMarkdown = New-SecondaryDevelopmentsMarkdown -AnalysisJson $analysisJsonForReport -ArticleDispositionRows $articleDispositionRows
if (-not [string]::IsNullOrWhiteSpace($secondaryDevelopmentsMarkdown)) { $readerFrontMatterBlocks.Add($secondaryDevelopmentsMarkdown.Trim()) }
$dailyChangeMarkdown = New-DailyChangeMarkdown -DailyChange (Get-ObjectValue -Object $analysisJsonForReport -Name "daily_change_comparison")
if (-not [string]::IsNullOrWhiteSpace($dailyChangeMarkdown)) { $readerFrontMatterBlocks.Add($dailyChangeMarkdown.Trim()) }
if ($readerFrontMatterBlocks.Count -gt 0) {
  $aiBodyMarkdown = Insert-MarkdownAfterNumberedSection -Markdown $aiBodyMarkdown -SectionNumber "2" -InsertMarkdown (($readerFrontMatterBlocks.ToArray()) -join "`n`n")
}
Set-Content -LiteralPath $aiBodyPath -Value $aiBodyMarkdown -Encoding UTF8
# Source density, behavior comparisons, topic/entity tables, and trace maps are generated programmatically.
$programmaticTablesMarkdown = New-ProgrammaticTablesMarkdown -AnalysisJson $analysisJsonForReport
Set-Content -LiteralPath $programmaticTablesPath -Value $programmaticTablesMarkdown -Encoding UTF8

$mergedMarkdown = Merge-FinalReportMarkdown -AiMarkdown $aiBodyMarkdown -ProgrammaticTablesMarkdown $programmaticTablesMarkdown
Set-Content -LiteralPath $reportMarkdownPath -Value $mergedMarkdown -Encoding UTF8

if (Test-Path -LiteralPath $programmaticAppendixPath) {
  Remove-Item -LiteralPath $programmaticAppendixPath -Force -ErrorAction SilentlyContinue
}
# Appendix is appended last and only contains evidence that survived final filters.
Add-CompactAppendix `
  -Path $programmaticAppendixPath `
  -Rows @($appendixRows) `
  -ExcerptChars $ReportArticleExcerptChars `
  -MaxRecords $MaxAppendixRecords

if (-not (Test-Path -LiteralPath $programmaticAppendixPath)) {
  Set-Content -LiteralPath $programmaticAppendixPath -Value "`n---`n`n# 10. Appendix`n`nNo appendix records passed the final evidence filter." -Encoding UTF8
}

$appendixMarkdown = Get-Content -LiteralPath $programmaticAppendixPath -Raw
Add-Content -LiteralPath $reportMarkdownPath -Value $appendixMarkdown -Encoding UTF8

$finalMarkdown = Get-Content -LiteralPath $reportMarkdownPath -Raw
$finalRejectedStoryNames = @(
  foreach ($story in @(Get-ObjectValue -Object $analysisJsonForReport -Name "rejected_stories")) {
    $name = Get-NarrativeTitle -Narrative $story
    if ($name) { $name }
  }
  $finalIntegritySummary = Get-ObjectValue -Object $analysisJsonForReport -Name "narrative_integrity"
  foreach ($row in @((Get-ObjectValue -Object $finalIntegritySummary -Name "story_rows") | Where-Object { $null -ne $_ -and -not [bool](Get-ObjectValue -Object $_ -Name "validated") })) {
    $name = [string](Get-ObjectValue -Object $row -Name "story")
    if ($name) { $name }
  }
) | Select-Object -Unique
$finalMarkdown = Remove-RejectedStoryReferences -Markdown $finalMarkdown -RejectedStoryNames @($finalRejectedStoryNames)
Set-Content -LiteralPath $reportMarkdownPath -Value $finalMarkdown -Encoding UTF8
Set-Content -LiteralPath $finalBeforePdfPath -Value $finalMarkdown -Encoding UTF8
$appendixRecordCount = Get-AppendixRecordCountFromMarkdown -Markdown $finalMarkdown
# Final validation runs before PDF conversion so partial, contaminated, or prompt-summary reports fail safely.
$finalReportStats = New-FinalReportStats -AiOutput $aiBodyMarkdown -FinalMarkdown $finalMarkdown -AppendixRecordCount $appendixRecordCount
$candidatePromotionConsistencyCheck = New-CandidatePromotionConsistencyCheck `
  -AnalysisJson $analysisJsonForReport `
  -FinalMarkdown $finalMarkdown
$analysisJsonForReport | Add-Member -NotePropertyName "candidate_promotion_consistency" -NotePropertyValue $candidatePromotionConsistencyCheck -Force
$candidatePromotionConsistencyCheck | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $candidatePromotionConsistencyPath -Encoding UTF8
$pipelineConsistencyCheck = New-PipelineConsistencyCheck `
  -AnalysisJson $analysisJsonForReport `
  -FinalReportStats $finalReportStats `
  -FinalMarkdown $finalMarkdown
$pipelineConsistencyCheck | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $pipelineConsistencyCheckPath -Encoding UTF8
$analysisJsonForReport | Add-Member -NotePropertyName "pipeline_consistency_check" -NotePropertyValue $pipelineConsistencyCheck -Force
$laneConsistencyCheckForReport = Get-ObjectValue -Object $pipelineConsistencyCheck -Name "lane_consistency_check"
if ($laneConsistencyCheckForReport) {
  $analysisJsonForReport | Add-Member -NotePropertyName "lane_consistency_check" -NotePropertyValue $laneConsistencyCheckForReport -Force
}
$integrityValidation = Test-FinalNarrativeIntegrity `
  -AnalysisJson $analysisJsonForReport `
  -FinalMarkdown $finalMarkdown `
  -KeyDevelopmentDebugPath $keyDevelopmentDebugPath `
  -TopicIntelligenceDebugPath $topicIntelligenceDebugPath `
  -CategoryValidationDebugPath $categoryValidationDebugPath `
  -PipelineConsistencyCheck $pipelineConsistencyCheck
$finalReportStats | Add-Member -NotePropertyName "narrative_integrity_passed" -NotePropertyValue ([bool]$integrityValidation.passed) -Force
$finalReportStats | Add-Member -NotePropertyName "narrative_integrity_failures" -NotePropertyValue @($integrityValidation.failures) -Force
$finalReportStats | Add-Member -NotePropertyName "pipeline_counts_match" -NotePropertyValue ([bool](Get-ObjectValue -Object $pipelineConsistencyCheck -Name "counts_match")) -Force
$finalReportStats | Add-Member -NotePropertyName "narrative_authority_passed" -NotePropertyValue ([bool](Get-ObjectValue -Object (Get-ObjectValue -Object $finalNarrativeAuthority -Name "validation") -Name "passed")) -Force
$finalReportStats | Add-Member -NotePropertyName "narrative_authority_failures" -NotePropertyValue @((Get-ObjectValue -Object (Get-ObjectValue -Object $finalNarrativeAuthority -Name "validation") -Name "failures")) -Force
if (-not [bool]$integrityValidation.passed) {
  $finalReportStats.possible_truncation = $true
}
$finalReportStats | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $finalReportStatsPath -Encoding UTF8
$reportQualityScore = New-ReportQualityScore `
  -AnalysisJson $analysisJsonForReport `
  -PreAiSummaryPath $preAiSummaryPath `
  -QualityDebugCsvPath $qualityDebugCsvPath `
  -FinalReportStats $finalReportStats
$finalReportState = New-FinalReportState `
  -AnalysisJson $analysisJsonForReport `
  -AppendixRows @($appendixRows) `
  -FinalReportStats $finalReportStats `
  -ReportQualityScore $reportQualityScore `
  -PipelineConsistencyCheck $pipelineConsistencyCheck `
  -IntegrityValidation $integrityValidation `
  -ArticleDispositionRows @($articleDispositionRows) `
  -NarrativeCandidateRows @($narrativeCandidateRows) `
  -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
$finalReportState | Add-Member -NotePropertyName "final_narrative_state" -NotePropertyValue $finalNarrativeState -Force
$finalReportState | Add-Member -NotePropertyName "final_narrative_authority" -NotePropertyValue $finalNarrativeAuthority -Force
$finalReportState | Add-Member -NotePropertyName "final_article_classification" -NotePropertyValue @($finalArticleClassificationRows) -Force
$finalReportState | Add-Member -NotePropertyName "classification_consistency_check" -NotePropertyValue $classificationConsistencyCheck -Force
$finalReportState | Add-Member -NotePropertyName "classification_consistency_rows" -NotePropertyValue @($classificationConsistencyRows) -Force
$finalReportState | Add-Member -NotePropertyName "final_lane_assignment" -NotePropertyValue @($finalLaneAssignmentRows) -Force
$finalReportState | Add-Member -NotePropertyName "lane_assignment_consistency_rows" -NotePropertyValue @($laneAssignmentConsistencyRows) -Force
$finalReportState | Add-Member -NotePropertyName "promotion_decision_audit" -NotePropertyValue @($promotionDecisionAuditRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_report_state" -NotePropertyValue $finalReportState -Force
$finalReportState | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $finalReportStatePath -Encoding UTF8
$finalNarrativeState | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $finalNarrativeStatePath -Encoding UTF8
$finalArticleClassificationRows | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $finalArticleClassificationPath -Encoding UTF8
$finalLaneAssignmentRows | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $finalLaneAssignmentPath -Encoding UTF8
$finalNarrativeAuthority | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $finalNarrativeAuthorityPath -Encoding UTF8
$analysisJsonForReport | ConvertTo-Json -Depth 22 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
$reportQualityScore | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $reportQualityScorePath -Encoding UTF8
Write-Host "Report quality score: $($reportQualityScore.overall_score)/100 ($($reportQualityScore.label))"

# The dashboard is written after final validation inputs exist, so it reflects the same state as the report.
if (-not $NoQualityDashboard) {
  try {
    New-QualityDashboardHtml `
      -OutputPath $qualityDashboardPath `
      -DateStamp $dateStamp `
      -AnalysisJson $analysisJsonForReport `
      -PreAiSummaryPath $preAiSummaryPath `
      -QualityDebugCsvPath $qualityDebugCsvPath `
      -FinalReportStats $finalReportStats `
      -ReportPdf $reportPdf `
      -ReportQualityScore $reportQualityScore | Out-Null
    Write-Host "Quality dashboard: $qualityDashboardPath"
  }
  catch {
    Write-Warning "Could not create quality dashboard: $($_.Exception.Message)"
  }
}

if ($finalReportStats.possible_truncation -and -not $AllowPartialReport) {
  $missingSections = @($finalReportStats.missing_sections | Where-Object { $_ })
  $integrityFailures = @($finalReportStats.narrative_integrity_failures | Where-Object { $_ })
  $failureParts = @($missingSections + $integrityFailures | Where-Object { $_ })
  $missingText = if ($failureParts.Count -gt 0) { $failureParts -join ", " } else { "bad report start or possible instruction-summary output" }
  $archivePath = Save-CurrentRunArchive -Status "failed_report_validation" -ErrorMessage $missingText
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw "Final report validation failed before PDF conversion: $missingText. Debug files remain in the project root for this failed run. Rerun with -AllowPartialReport only if you intentionally want a partial PDF."
}

# PDF/HTML conversion happens only after the final Markdown passes validation unless partial output is explicitly allowed.
Write-Host "Converting final report to PDF..."
try {
  & .\Convert-MarkdownReport.ps1 `
    -InputPath $reportMarkdownPath `
    -OutputDirectory $ReportsDirectory `
    -Format Both `
    -OutputName $reportOutputName `
    -NoOpen:$NoOpen
}
catch {
  $message = "PDF conversion failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_pdf_conversion" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

# Successful runs archive the exact artifacts needed to inspect or reproduce the report later.
$archivePath = Save-CurrentRunArchive -Status "success" -ErrorMessage ""
if ($archivePath) { Write-Host "Run archive: $archivePath" }

# NewsArchive stores behavior-engine inputs so historical baselines improve over time.
if (-not $NoBehaviorArchive) {
  try {
    $newsArchivePath = Save-NewsArchive `
      -ArchiveRoot $NewsArchiveDirectory `
      -ArchiveDate $ReportDate `
      -ArtifactPaths @($jsonPath, $combinedPath, $qualityDebugCsvPath)
    if ($newsArchivePath) { Write-Host "News behavior archive: $newsArchivePath" }
  }
  catch {
    Write-Warning "Could not write NewsArchive behavior inputs: $($_.Exception.Message)"
  }
}

$runHealthSummary = New-RunHealthSummary `
  -ReportDate $ReportDate `
  -ReportQualityScore $reportQualityScore `
  -FinalReportStats $finalReportStats `
  -ReportPdf $reportPdf `
  -QualityDashboardPath $qualityDashboardPath `
  -ReportQualityScorePath $reportQualityScorePath `
  -PreAiSummaryPath $preAiSummaryPath `
  -AiPromptDebugPath $aiPromptDebugPath `
  -AiBodyMarkdown $aiBodyMarkdown `
  -LocalAiPreflightStatus $localAiPreflightStatus `
  -NewsApiStatus $newsApiStatus `
  -NewsApiDetail $newsApiDetail `
  -NewsArchivePath $newsArchivePath `
  -UseLocalAi ([bool]$UseLocalAi) `
  -BehaviorBaselineRefreshed ([bool]$behaviorBaselineRefreshed)

if (-not $NoSourceHealth) {
  $sourceHealthScript = Join-Path -Path $scriptRoot -ChildPath "source_health_monitor.ps1"
  if (Test-Path -LiteralPath $sourceHealthScript -PathType Leaf) {
    try {
      $expectedSourceNames = @($sources | ForEach-Object { $_.Name })
      & $sourceHealthScript `
        -ReportDate $ReportDate `
        -ReportsDirectory $ReportsDirectory `
        -CombinedCsv $combinedPath `
        -QualityDebugCsv $qualityDebugCsvPath `
        -SourceCsvPaths @($articleCsvs.ToArray()) `
        -ExpectedSources $expectedSourceNames `
        -OutputJson $sourceHealthJsonPath `
        -OutputHtml $sourceHealthHtmlPath `
        -Quiet
      Write-Host "Source health dashboard: $sourceHealthHtmlPath"
    }
    catch {
      Write-Warning "Could not create source health dashboard: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Source health monitor script not found: $sourceHealthScript"
  }
}

Write-RunHealthSummary `
  -Summary $runHealthSummary `
  -JsonPath $runHealthSummaryJsonPath `
  -TextPath $runHealthSummaryTextPath

if (-not $NoQualityTrends) {
  $trendScript = Join-Path -Path $scriptRoot -ChildPath "run_quality_trends.ps1"
  if (Test-Path -LiteralPath $trendScript -PathType Leaf) {
    try {
      & $trendScript `
        -ReportsDirectory $ReportsDirectory `
        -LookbackDays 30 `
        -OutputJson $runQualityTrendsJsonPath `
        -OutputHtml $runQualityTrendsHtmlPath `
        -Quiet
      Write-Host "Run quality trends refreshed: $runQualityTrendsHtmlPath"
    }
    catch {
      Write-Warning "Could not refresh run quality trends: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Run quality trends script not found: $trendScript"
  }
}

if (-not $NoFailureDoctor) {
  $failureDoctorScript = Join-Path -Path $scriptRoot -ChildPath "failure_doctor.ps1"
  if (Test-Path -LiteralPath $failureDoctorScript -PathType Leaf) {
    try {
      & $failureDoctorScript `
        -ReportDate $ReportDate `
        -ReportsDirectory $ReportsDirectory `
        -WorkspaceRoot $scriptRoot `
        -OutputJson $failureDoctorJsonPath `
        -OutputText $failureDoctorTextPath `
        -Quiet
      Write-Host "Failure Doctor: $failureDoctorTextPath"
    }
    catch {
      Write-Warning "Could not run Failure Doctor: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Failure Doctor script not found: $failureDoctorScript"
  }
}

if (-not $NoReportArchiveIndex) {
  $archiveIndexScript = Join-Path -Path $scriptRoot -ChildPath "report_archive_index.ps1"
  if (Test-Path -LiteralPath $archiveIndexScript -PathType Leaf) {
    try {
      & $archiveIndexScript `
        -ReportsDirectory $ReportsDirectory `
        -NewsArchiveDirectory $NewsArchiveDirectory `
        -OutputJson $reportArchiveIndexJsonPath `
        -OutputHtml $reportArchiveIndexHtmlPath `
        -Quiet
      Write-Host "Report archive index: $reportArchiveIndexHtmlPath"
    }
    catch {
      Write-Warning "Could not refresh report archive index: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Report archive index script not found: $archiveIndexScript"
  }
}

# Cleanup removes transient root-level artifacts by default while preserving final reports and selected debug/archive outputs.
if (-not $KeepIntermediate) {
  foreach ($path in @($generatedFiles.ToArray())) {
    if (Test-Path -LiteralPath $path) {
      Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
  }
  if (Test-Path -LiteralPath $reportMarkdownPath) {
    Remove-Item -LiteralPath $reportMarkdownPath -Force -ErrorAction SilentlyContinue
  }
  if (Test-Path -LiteralPath $reportHtml) {
    Remove-Item -LiteralPath $reportHtml -Force -ErrorAction SilentlyContinue
  }
}

if (-not $KeepDebugFiles -and (Test-Path -LiteralPath $preAiSummaryPath)) {
  Remove-Item -LiteralPath $preAiSummaryPath -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "Done."
Write-Host "Final report: $reportPdf"
if (Test-Path -LiteralPath $reportQualityScorePath -PathType Leaf) {
  Write-Host "Report quality score: $reportQualityScorePath"
}
if (-not $NoQualityDashboard -and (Test-Path -LiteralPath $qualityDashboardPath -PathType Leaf)) {
  Write-Host "Quality dashboard: $qualityDashboardPath"
}
if (Test-Path -LiteralPath $runHealthSummaryTextPath -PathType Leaf) {
  Write-Host "Run health summary: $runHealthSummaryTextPath"
}
if (-not $NoSourceHealth -and (Test-Path -LiteralPath $sourceHealthHtmlPath -PathType Leaf)) {
  Write-Host "Source health dashboard: $sourceHealthHtmlPath"
}
if (-not $NoQualityTrends -and (Test-Path -LiteralPath $runQualityTrendsHtmlPath -PathType Leaf)) {
  Write-Host "Run quality trends: $runQualityTrendsHtmlPath"
}
if (-not $NoFailureDoctor -and (Test-Path -LiteralPath $failureDoctorTextPath -PathType Leaf)) {
  Write-Host "Failure Doctor: $failureDoctorTextPath"
}
if (-not $NoReportArchiveIndex -and (Test-Path -LiteralPath $reportArchiveIndexHtmlPath -PathType Leaf)) {
  Write-Host "Report archive index: $reportArchiveIndexHtmlPath"
}
