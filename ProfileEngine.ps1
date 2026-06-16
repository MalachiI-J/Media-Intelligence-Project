<#
Profile Engine

Loads Fast, Medium, Long, and custom report profile defaults before the daily workflow starts. This keeps everyday commands short while keeping tunable settings in config files.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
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

# Read a named profile from config/report_profiles.json and return only supported keys.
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

# Apply profile defaults only for parameters the user did not explicitly pass.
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
