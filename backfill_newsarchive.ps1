<#
Backfills NewsArchive inputs for the historical media behavior engine.

The script walks backward from a start date, pulls NewsAPI metadata for each day,
normalizes/deduplicates it, and stores daily archive folders that can later be
used to build 30/90-day source behavior baselines.
#>
[CmdletBinding()]
param(
  [datetime] $StartDate = (Get-Date).Date.AddDays(-1),
  [int] $Days = 90,
  [string] $OutputDirectory = "NewsArchive",
  [string] $BehaviorOutputDirectory = "behavior_output",
  [string[]] $NewsApiSources = @(
    "associated-press",
    "reuters",
    "cnn",
    "fox-news",
    "nbc-news",
    "bbc-news",
    "al-jazeera-english",
    "the-guardian-uk",
    "cnbc",
    "financial-times",
    "bloomberg",
    "the-wall-street-journal",
    "politico",
    "axios"
  ),
  [int] $NewsApiPageSize = 50,
  [int] $MaxPagesPerDay = 2,
  [int] $MaxQualityRecords = 35,
  [double] $MinScore = 6.0,
  [double] $ClusterThreshold = 0.50,
  [string] $PythonEmbeddingModel = "sentence-transformers/all-MiniLM-L6-v2",
  [switch] $AllowPythonModelDownload,
  [switch] $BuildBaseline,
  [switch] $Force,
  [switch] $StopOnError,
  [int] $NewsApiTimeoutSec = 30,
  [int] $RetryCount = 2,
  [int] $RetryDelaySec = 5,
  [switch] $ContinueAfterUpgradeRequired
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Ensure-Directory {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path)) {
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
  }
}

# Path guards keep backfill writes inside the intended archive/output directories.
function Assert-WorkspacePath {
  param([string] $Path)

  $workspace = (Resolve-Path .).Path
  $resolved = Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue
  if (-not $resolved) {
    return
  }
  if (-not $resolved.Path.StartsWith($workspace, [System.StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to operate outside the workspace: $($resolved.Path)"
  }
}

# Deduplication keys prevent repeated archived metadata rows for the same URL/title/source.
function Get-RowKey {
  param([object] $Row)

  $url = ""
  foreach ($name in @("canonical_url", "url", "link")) {
    if ($Row.PSObject.Properties[$name] -and -not [string]::IsNullOrWhiteSpace([string]$Row.$name)) {
      $url = [string]$Row.$name
      break
    }
  }

  if ($url) {
    return $url.ToLowerInvariant()
  }

  $source = if ($Row.PSObject.Properties["canonical_outlet"]) { [string]$Row.canonical_outlet } else { "" }
  $title = if ($Row.PSObject.Properties["title"]) { [string]$Row.title } else { "" }
  $normalizedTitle = ([regex]::Replace($title.ToLowerInvariant(), "[^a-z0-9]+", " ")).Trim()
  if ($normalizedTitle) {
    return "$source|$normalizedTitle"
  }

  return [guid]::NewGuid().ToString()
}

function Import-CsvIfPresent {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    return @()
  }

  $item = Get-Item -LiteralPath $Path
  if ($item.Length -le 0) {
    return @()
  }

  try {
    return @(Import-Csv -LiteralPath $Path)
  }
  catch {
    Write-Warning "Could not import '$Path': $($_.Exception.Message)"
    return @()
  }
}

# Retry wrapper handles transient NewsAPI failures and reports hard quota/window limits clearly.
function Invoke-NewsApiFetchWithRetry {
  param(
    [string] $OutputPath,
    [string] $From,
    [string] $To,
    [int] $Page,
    [int] $PageSize,
    [string[]] $Sources,
    [int] $TimeoutSec,
    [int] $MaxRetries,
    [int] $RetryDelay
  )

  $attempt = 0
  while ($true) {
    $attempt++
    try {
      & .\newsapi_fetch.ps1 `
        -Endpoint Everything `
        -Sources $Sources `
        -From $From `
        -To $To `
        -SortBy publishedAt `
        -PageSize $PageSize `
        -Page $Page `
        -OutputPath $OutputPath `
        -Format Csv `
        -TimeoutSec $TimeoutSec
      return
    }
    catch {
      $message = $_.Exception.Message
      if ($message -match "\(426\) Upgrade Required|Upgrade Required") {
        throw
      }
      if ($attempt -gt $MaxRetries) {
        throw
      }
      Write-Warning "NewsAPI page $Page attempt $attempt failed: $message. Retrying in $RetryDelay seconds..."
      Start-Sleep -Seconds $RetryDelay
    }
  }
}

if ($Days -lt 1) {
  throw "-Days must be at least 1."
}
if ($NewsApiPageSize -lt 1 -or $NewsApiPageSize -gt 100) {
  throw "-NewsApiPageSize must be between 1 and 100."
}
if ($MaxPagesPerDay -lt 1) {
  throw "-MaxPagesPerDay must be at least 1."
}
if ($RetryCount -lt 0) {
  throw "-RetryCount cannot be negative."
}
if (-not $env:NEWSAPI_KEY) {
  throw "Set NEWSAPI_KEY before running the backfill."
}
if (-not (Test-Path -LiteralPath ".\newsapi_fetch.ps1" -PathType Leaf)) {
  throw "Missing .\newsapi_fetch.ps1"
}
if (-not (Get-Command uv -ErrorAction SilentlyContinue)) {
  throw "uv is required so the Python pre-AI analyzer can run."
}

Ensure-Directory $OutputDirectory
# Main execution: loop day-by-day, fetch metadata pages, archive results, and write a backfill summary.
$summaryRows = New-Object System.Collections.Generic.List[object]
$hitHistoricalLimit = $false

Write-Host "90-day NewsArchive backfill starting"
Write-Host "Start date: $($StartDate.ToString('yyyy-MM-dd'))"
Write-Host "Days: $Days"
Write-Host "Output: $OutputDirectory"
Write-Host "Sources: $($NewsApiSources -join ', ')"
Write-Host ""

for ($offset = 0; $offset -lt $Days; $offset++) {
  if ($hitHistoricalLimit -and -not $ContinueAfterUpgradeRequired) {
    break
  }

  $day = $StartDate.Date.AddDays(-1 * $offset)
  $dateStamp = $day.ToString("yyyy-MM-dd")
  $archiveDay = Join-Path -Path $OutputDirectory -ChildPath $dateStamp
  $combinedPath = Join-Path -Path $archiveDay -ChildPath "combined_articles_$dateStamp.csv"
  $intelligencePath = Join-Path -Path $archiveDay -ChildPath "daily_news_intelligence_$dateStamp.json"
  $debugPath = Join-Path -Path $archiveDay -ChildPath "quality_debug_$dateStamp.csv"
  $tmpDir = Join-Path -Path $archiveDay -ChildPath "_tmp"

  if ((Test-Path -LiteralPath $intelligencePath -PathType Leaf) -and -not $Force) {
    Write-Host "[$dateStamp] already exists, skipping. Use -Force to refresh."
    $summaryRows.Add([pscustomobject][ordered]@{
      date = $dateStamp
      status = "skipped_existing"
      fetched_rows = 0
      archived_path = $archiveDay
      error = ""
    })
    continue
  }

  Ensure-Directory $archiveDay
  Ensure-Directory $tmpDir

  $dateStart = "${dateStamp}T00:00:00"
  $dateEnd = "${dateStamp}T23:59:59"
  $allRows = New-Object System.Collections.Generic.List[object]
  $errorMessage = ""

  try {
    for ($page = 1; $page -le $MaxPagesPerDay; $page++) {
      $pagePath = Join-Path -Path $tmpDir -ChildPath "newsapi_${dateStamp}_page_$page.csv"
      Write-Host "[$dateStamp] NewsAPI page $page..."
      Invoke-NewsApiFetchWithRetry `
        -OutputPath $pagePath `
        -From $dateStart `
        -To $dateEnd `
        -Page $page `
        -PageSize $NewsApiPageSize `
        -Sources $NewsApiSources `
        -TimeoutSec $NewsApiTimeoutSec `
        -MaxRetries $RetryCount `
        -RetryDelay $RetryDelaySec

      $rows = @(Import-CsvIfPresent -Path $pagePath)
      foreach ($row in $rows) {
        $allRows.Add($row)
      }

      if ($rows.Count -lt $NewsApiPageSize) {
        break
      }
    }

    $seen = @{}
    $deduped = New-Object System.Collections.Generic.List[object]
    foreach ($row in @($allRows.ToArray())) {
      $key = Get-RowKey -Row $row
      if ($seen.ContainsKey($key)) {
        continue
      }
      $seen[$key] = $true
      $deduped.Add($row)
    }

    if ($deduped.Count -le 0) {
      Write-Warning "[$dateStamp] no rows returned."
      $summaryRows.Add([pscustomobject][ordered]@{
        date = $dateStamp
        status = "no_rows"
        fetched_rows = 0
        archived_path = $archiveDay
        error = ""
      })
      continue
    }

    @($deduped.ToArray()) | Export-Csv -LiteralPath $combinedPath -NoTypeInformation -Encoding UTF8

    Write-Host "[$dateStamp] pre-AI analyzer on $($deduped.Count) records..."
    $allowDownload = if ($AllowPythonModelDownload) { "true" } else { "false" }
    & uv run pre-ai-analyzer `
      --input $combinedPath `
      --output-json $intelligencePath `
      --debug-csv $debugPath `
      --max-quality-records $MaxQualityRecords `
      --min-score $MinScore `
      --cluster-threshold $ClusterThreshold `
      --allow-model-download $allowDownload `
      --model $PythonEmbeddingModel

    $manifest = [ordered]@{
      date = $dateStamp
      created_at = (Get-Date).ToString("o")
      source = "NewsAPI Everything endpoint"
      from = $dateStart
      to = $dateEnd
      page_size = $NewsApiPageSize
      max_pages = $MaxPagesPerDay
      source_ids = @($NewsApiSources)
      files = @(
        (Split-Path -Path $combinedPath -Leaf),
        (Split-Path -Path $intelligencePath -Leaf),
        (Split-Path -Path $debugPath -Leaf)
      )
    }
    $manifestPath = Join-Path -Path $archiveDay -ChildPath "news_archive_manifest.json"
    $manifest | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

    $summaryRows.Add([pscustomobject][ordered]@{
      date = $dateStamp
      status = "ok"
      fetched_rows = $deduped.Count
      archived_path = $archiveDay
      error = ""
    })
  }
  catch {
    $errorMessage = $_.Exception.Message
    $status = "failed"
    if ($errorMessage -match "\(426\) Upgrade Required|Upgrade Required") {
      $status = "historical_limit"
      $hitHistoricalLimit = $true
      Write-Warning "[$dateStamp] NewsAPI plan historical limit reached. Older dates will be skipped unless -ContinueAfterUpgradeRequired is used."
    }
    Write-Warning "[$dateStamp] failed: $errorMessage"
    $summaryRows.Add([pscustomobject][ordered]@{
      date = $dateStamp
      status = $status
      fetched_rows = $allRows.Count
      archived_path = $archiveDay
      error = $errorMessage
    })
    if ($StopOnError) {
      throw
    }
  }
  finally {
    $resolvedTmp = Resolve-Path -LiteralPath $tmpDir -ErrorAction SilentlyContinue
    if ($resolvedTmp) {
      Assert-WorkspacePath -Path $resolvedTmp.Path
      Remove-Item -LiteralPath $resolvedTmp.Path -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (-not (Test-Path -LiteralPath $combinedPath -PathType Leaf) -and
        -not (Test-Path -LiteralPath $intelligencePath -PathType Leaf) -and
        -not (Test-Path -LiteralPath $debugPath -PathType Leaf)) {
      $resolvedDay = Resolve-Path -LiteralPath $archiveDay -ErrorAction SilentlyContinue
      if ($resolvedDay) {
        Assert-WorkspacePath -Path $resolvedDay.Path
        $remainingFiles = @(Get-ChildItem -LiteralPath $resolvedDay.Path -Force -ErrorAction SilentlyContinue)
        if ($remainingFiles.Count -eq 0) {
          Remove-Item -LiteralPath $resolvedDay.Path -Force -ErrorAction SilentlyContinue
        }
      }
    }
  }
}

$summaryPath = Join-Path -Path $OutputDirectory -ChildPath ("backfill_summary_{0}.csv" -f (Get-Date -Format "yyyyMMdd_HHmmss"))
@($summaryRows.ToArray()) | Export-Csv -LiteralPath $summaryPath -NoTypeInformation -Encoding UTF8
Write-Host ""
Write-Host "Backfill summary: $summaryPath"

if ($BuildBaseline) {
  Write-Host "Building media behavior baseline..."
  & uv run media-behavior-engine `
    --input-dir $OutputDirectory `
    --lookback-days $Days `
    --output-dir $BehaviorOutputDirectory
  Write-Host "Behavior baseline output: $BehaviorOutputDirectory"
}

Write-Host "90-day NewsArchive backfill complete."
