<#
Creates a focused one-off report for a single website.

This is separate from the daily intelligence workflow: it scrapes one homepage,
fetches article pages, builds a compact Markdown report, and can optionally send
that smaller evidence set to local AI.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [string] $Url,

  [string] $SiteName,
  [int] $MaxArticles = 10,
  [int] $MaxArticleChars = 12000,
  [int] $HomepageTimeoutSec = 20,
  [int] $ArticleTimeoutSec = 10,
  [double] $Delay = 1,
  [int] $ReportArticleExcerptChars = 1000,
  [int] $OfflineTopLinks = 25,
  [int] $OfflineTopSentences = 12,
  [string[]] $IncludePattern = @(),
  [string[]] $ExcludePattern = @(),
  [switch] $IncludeVideos,
  [switch] $UseLocalAi,
  [string] $OllamaModel = "mistral",
  [string] $OllamaUrl = "http://localhost:11434",
  [double] $OllamaTemperature = 0.2,
  [int] $OllamaTimeoutSec = 180,
  [int] $OllamaContextTokens = 4096,
  [int] $LocalAiMaxInputChars = 8000,
  [int] $LocalAiMaxOutputTokens = 500,
  [int] $LocalAiFinalOutputTokens = 1200,
  [int] $LocalAiMaxFieldChars = 1000,
  [string] $ReportsDirectory = "Reports",
  [switch] $KeepCsv,
  [switch] $NoOpen
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Small filesystem helpers make each stage fail with a clear message when an expected artifact is missing.
function Assert-FileCreated {
  param(
    [string] $Path,
    [string] $StepName
  )

  if (-not (Test-Path -LiteralPath $Path)) {
    throw "$StepName did not create '$Path'."
  }

  if ((Get-Item -LiteralPath $Path).Length -eq 0) {
    throw "$StepName created '$Path', but the file is empty."
  }
}

function Ensure-Directory {
  param([string] $Path)

  if ([string]::IsNullOrWhiteSpace($Path)) {
    throw "Reports directory cannot be blank."
  }

  if (Test-Path -LiteralPath $Path) {
    $item = Get-Item -LiteralPath $Path
    if (-not $item.PSIsContainer) {
      throw "'$Path' exists, but it is not a folder."
    }

    return
  }

  New-Item -ItemType Directory -Path $Path -Force | Out-Null
}

function Get-CsvRows {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path)) {
    return @()
  }

  return @(Import-Csv -LiteralPath $Path)
}

function Get-RowValue {
  param(
    [object] $Row,
    [string] $Name
  )

  $property = $Row.PSObject.Properties[$Name]
  if ($null -eq $property -or $null -eq $property.Value) {
    return ""
  }

  return ([string]$property.Value).Trim()
}

function Get-SiteDisplayName {
  param(
    [string] $PageUrl,
    [string] $Name
  )

  if (-not [string]::IsNullOrWhiteSpace($Name)) {
    return $Name.Trim()
  }

  try {
    $uri = [System.Uri]::new($PageUrl)
    return ($uri.Host -replace "^www\.", "")
  }
  catch {
    return $PageUrl
  }
}

function New-SafeSlug {
  param([string] $Text)

  $slug = $Text.ToLowerInvariant()
  $slug = $slug -replace "^https?://", ""
  $slug = $slug -replace "^www\.", ""
  $slug = $slug -replace "[^a-z0-9]+", "-"
  $slug = $slug.Trim("-")

  if ($slug.Length -gt 60) {
    $slug = $slug.Substring(0, 60).Trim("-")
  }

  if (-not $slug) {
    return "site"
  }

  return $slug
}

function Format-ReportText {
  param(
    [string] $Text,
    [int] $MaxChars = 0
  )

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return ""
  }

  $clean = $Text.Trim()
  $clean = $clean -replace "`r`n", "`n"
  $clean = $clean -replace "`r", "`n"
  $fence = ([string][char]96) + ([string][char]96) + ([string][char]96)
  $clean = $clean.Replace($fence, "'''")

  if ($MaxChars -gt 0 -and $clean.Length -gt $MaxChars) {
    return $clean.Substring(0, $MaxChars).Trim() + " ... [excerpt]"
  }

  return $clean
}

# Inclusion reasons explain why each article was selected for the single-site report.
function Get-SpecificInclusionReason {
  param(
    [string] $SourceName,
    [string] $AccessStatus,
    [string] $Text
  )

  $topicText = if ($Text) { $Text } else { "" }
  if ($topicText -match "(?i)\b(hormuz|strait of hormuz|oil|crude|energy market|shipping lane|tanker|oil price|oil prices)\b") {
    return "Oil market instability"
  }
  if ($topicText -match "(?i)\b(sanction|sanctions|export control|asset freeze|economic penalty)\b") {
    return "Sanctions escalation"
  }
  if ($topicText -match "(?i)\b(iran|kuwait|red sea|houthi|missile|strike|military escalation|proxy|deterrence|warship|airstrike)\b") {
    return "Military escalation signal"
  }
  if ($topicText -match "(?i)\b(gaza|humanitarian|aid access|unrest|famine|displacement|civilian casualties|refugee)\b") {
    return "Humanitarian unrest"
  }
  if ($topicText -match "(?i)\b(ebola|outbreak|epidemic|infectious disease|virus|public health alert|disease spread)\b") {
    return "Epidemic warning"
  }
  if ($topicText -match "(?i)\b(nato|alliance|troop deployment|military alignment|defense pact|joint exercise|security alliance)\b") {
    return "NATO alignment shift"
  }
  if ($topicText -match "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|redistricting|voting rights|election law|injunction|federal authority)\b") {
    return "Judicial/political conflict"
  }
  if ($topicText -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|removal flight)\b") {
    return "Immigration enforcement pressure"
  }
  if ($topicText -match "(?i)\b(election|primary|runoff|campaign|paxton|cornyn|trump-backed|maga|party realignment)\b") {
    return "Electoral power shift"
  }
  if ($topicText -match "(?i)\b(inflation|recession|market|stocks|fed|tariff|budget|spending|trade|jobs)\b") {
    return "Economic pressure signal"
  }
  if ($SourceName -match "(?i)financial times|ft\.com" -and $AccessStatus -eq "metadata_only") {
    return "Financial metadata signal"
  }
  if ($AccessStatus -eq "metadata_only") {
    return "Metadata/snippet signal"
  }

  return "Fetched page record"
}

# Markdown builders assemble the human-readable single-site report sections.
function Add-ReportHeader {
  param(
    [string] $Path,
    [string] $DisplayName,
    [string] $PageUrl,
    [int] $HomepageRows,
    [int] $ArticleRows
  )

  $existing = Get-Content -LiteralPath $Path -Raw
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# Single Site Report: $DisplayName")
  $lines.Add("")
  $lines.Add("- URL: $PageUrl")
  $lines.Add("- Generated: $(Get-Date -Format "yyyy-MM-dd HH:mm:ss")")
  $lines.Add("- Homepage rows: $HomepageRows")
  $lines.Add("- Fetched article/page rows: $ArticleRows")
  $lines.Add("")
  $lines.Add("---")
  $lines.Add("")
  $lines.Add($existing.Trim())

  Set-Content -LiteralPath $Path -Value ($lines -join "`n") -Encoding UTF8
}

function Add-FetchedArticlesToReport {
  param(
    [string] $Path,
    [object[]] $Rows,
    [int] $ExcerptChars
  )

  if ($Rows.Count -eq 0) {
    return
  }

  $codeFence = ([string][char]96) + ([string][char]96) + ([string][char]96)
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("")
  $lines.Add("---")
  $lines.Add("")
  $lines.Add("# Fetched Pages")
  $lines.Add("")
  $lines.Add("- Records included: $($Rows.Count)")
  $lines.Add("- Fetched text is included as an excerpt. Use the source link for the full page.")
  $lines.Add("")

  $index = 1
  foreach ($row in $Rows) {
    $title = Get-RowValue -Row $row -Name "title"
    $link = Get-RowValue -Row $row -Name "link"
    if (-not $link) {
      $link = Get-RowValue -Row $row -Name "url"
    }
    if (-not $title) {
      $title = if ($link) { $link } else { "Fetched page" }
    }

    $sourceName = Get-RowValue -Row $row -Name "source_name"
    $publishedAt = Get-RowValue -Row $row -Name "published_at"
    $accessStatus = Get-RowValue -Row $row -Name "access_status"
    $sourceRole = Get-RowValue -Row $row -Name "source_role"
    $description = Format-ReportText -Text (Get-RowValue -Row $row -Name "description")
    $articleText = Format-ReportText -Text (Get-RowValue -Row $row -Name "article_text") -MaxChars $ExcerptChars
    $textLength = Get-RowValue -Row $row -Name "text_length"
    $whyIncluded = Get-SpecificInclusionReason -SourceName $sourceName -AccessStatus $accessStatus -Text (($title, $description, $articleText) -join " ")

    $lines.Add("## $index. $title")
    $lines.Add("")

    if ($sourceName) {
      $lines.Add("- Source: $sourceName")
    }
    if ($publishedAt) {
      $lines.Add("- Published: $publishedAt")
    }
    if ($accessStatus) {
      $lines.Add("- Access: $($accessStatus -replace '_', ' ')")
    }
    if ($sourceRole) {
      $lines.Add("- Role: $($sourceRole -replace '_', ' ')")
    }
    $lines.Add("- Why Included: $whyIncluded")
    if ($textLength) {
      $lines.Add("- Fetched text length: $textLength characters")
    }
    if ($link) {
      $lines.Add("- Link: $link")
    }

    if ($description) {
      $lines.Add("")
      $lines.Add("**Description**")
      $lines.Add("")
      $lines.Add($description)
    }

    if ($articleText) {
      $lines.Add("")
      $lines.Add("**Fetched Text Excerpt**")
      $lines.Add("")
      $lines.Add("${codeFence}text")
      $lines.Add($articleText)
      $lines.Add($codeFence)
    }

    $lines.Add("")
    $index++
  }

  Add-Content -LiteralPath $Path -Value ($lines -join "`n") -Encoding UTF8
}

function Add-HomepageRowsToReport {
  param(
    [string] $Path,
    [object[]] $Rows,
    [int] $MaxLinks = 50
  )

  if ($Rows.Count -eq 0) {
    return
  }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("")
  $lines.Add("---")
  $lines.Add("")
  $lines.Add("# Homepage Scrape")
  $lines.Add("")

  foreach ($row in $Rows) {
    $title = Get-RowValue -Row $row -Name "title"
    $pageUrl = Get-RowValue -Row $row -Name "url"
    $headings = Format-ReportText -Text (Get-RowValue -Row $row -Name "headings") -MaxChars 4000
    $links = Get-RowValue -Row $row -Name "links"

    if ($title) {
      $lines.Add("## $title")
      $lines.Add("")
    }
    if ($pageUrl) {
      $lines.Add("- URL: $pageUrl")
      $lines.Add("")
    }
    if ($headings) {
      $lines.Add("**Headings**")
      $lines.Add("")
      $lines.Add($headings)
      $lines.Add("")
    }
    if ($links) {
      $linkItems = @($links -split "\s+\|\s+" | Where-Object { $_ } | Select-Object -First $MaxLinks)
      if ($linkItems.Count -gt 0) {
        $lines.Add("**Links Captured**")
        $lines.Add("")
        foreach ($item in $linkItems) {
          $lines.Add("- $item")
        }
        $lines.Add("")
      }
    }
  }

  Add-Content -LiteralPath $Path -Value ($lines -join "`n") -Encoding UTF8
}

# Main execution: scrape homepage, fetch article text, build report, optionally summarize, then clean intermediates.
$displayName = Get-SiteDisplayName -PageUrl $Url -Name $SiteName
$slug = New-SafeSlug -Text $displayName
$timestamp = Get-Date -Format "yyyy-MM-dd_HHmmss"

Ensure-Directory -Path $ReportsDirectory

$homeFile = Join-Path -Path $ReportsDirectory -ChildPath "${slug}_home_$timestamp.csv"
$articleFile = Join-Path -Path $ReportsDirectory -ChildPath "${slug}_articles_$timestamp.csv"
$reportFile = Join-Path -Path $ReportsDirectory -ChildPath "${slug}_report_$timestamp.md"

Write-Host ""
Write-Host "Single site scrape/report: $displayName"
Write-Host "URL: $Url"
Write-Host "Reports folder: $ReportsDirectory"
Write-Host ""

Write-Host "1/4 Scraping homepage..."
.\scraper.ps1 $Url `
  -OutputPath $homeFile `
  -Delay 0 `
  -TimeoutSec $HomepageTimeoutSec

Assert-FileCreated -Path $homeFile -StepName "Homepage scrape"
$homepageRows = @(Get-CsvRows -Path $homeFile)

$articleRows = @()
$useArticleSummary = $false

if ($MaxArticles -gt 0) {
  Write-Host "2/4 Fetching article-like pages..."

  try {
    $fetchParams = @{
      OutputPath = $articleFile
      MaxArticles = $MaxArticles
      MaxArticleChars = $MaxArticleChars
      TimeoutSec = $ArticleTimeoutSec
      Delay = $Delay
      MinArticleChars = 1
    }

    if ($IncludePattern.Count -gt 0) {
      $fetchParams.IncludePattern = $IncludePattern
    }
    if ($ExcludePattern.Count -gt 0) {
      $fetchParams.ExcludePattern = $ExcludePattern
    }
    if ($IncludeVideos) {
      $fetchParams.IncludeVideos = $true
    }

    .\article_fetcher.ps1 $homeFile @fetchParams
    Assert-FileCreated -Path $articleFile -StepName "Article/page fetch"

    $articleRows = @(Get-CsvRows -Path $articleFile)
    if ($articleRows.Count -gt 0) {
      $useArticleSummary = $true
    }

    $textRows = @($articleRows | Where-Object { $_.article_text -and $_.article_text.Trim().Length -gt 0 })
    Write-Host "    Saved $($articleRows.Count) fetched page rows; $($textRows.Count) include readable text."
  }
  catch {
    Write-Warning "Article/page fetch did not find usable article-like links: $($_.Exception.Message)"
    Write-Warning "The report will summarize the homepage scrape instead."
  }
}
else {
  Write-Host "2/4 Skipping article/page fetch because -MaxArticles is 0."
}

if ($UseLocalAi) {
  Write-Host "3/4 Creating local AI report with Ollama model $OllamaModel..."
}
else {
  Write-Host "3/4 Creating offline report..."
}

if ($useArticleSummary) {
  $summaryInput = $articleFile
  $summaryColumns = @("source_name", "title", "description", "published_at", "article_text", "link")
}
else {
  $summaryInput = $homeFile
  $summaryColumns = @("url", "title", "headings", "links")
}

if ($UseLocalAi) {
  .\summarizer.ps1 $summaryInput `
    -LocalAi `
    -OllamaModel $OllamaModel `
    -OllamaUrl $OllamaUrl `
    -OllamaTemperature $OllamaTemperature `
    -OllamaTimeoutSec $OllamaTimeoutSec `
    -OllamaContextTokens $OllamaContextTokens `
    -MaxInputChars $LocalAiMaxInputChars `
    -MaxOutputTokens $LocalAiMaxOutputTokens `
    -FinalMaxOutputTokens $LocalAiFinalOutputTokens `
    -MaxFieldChars $LocalAiMaxFieldChars `
    -FallbackOffline `
    -Columns $summaryColumns `
    -OfflineTopLinks $OfflineTopLinks `
    -OfflineTopSentences $OfflineTopSentences `
    -OutputPath $reportFile
}
else {
  .\summarizer.ps1 $summaryInput `
    -Offline `
    -Columns $summaryColumns `
    -OfflineTopLinks $OfflineTopLinks `
    -OfflineTopSentences $OfflineTopSentences `
    -OutputPath $reportFile
}

Assert-FileCreated -Path $reportFile -StepName "Summary report"

Add-ReportHeader `
  -Path $reportFile `
  -DisplayName $displayName `
  -PageUrl $Url `
  -HomepageRows $homepageRows.Count `
  -ArticleRows $articleRows.Count

if ($useArticleSummary) {
  Add-FetchedArticlesToReport `
    -Path $reportFile `
    -Rows $articleRows `
    -ExcerptChars $ReportArticleExcerptChars
}
else {
  Add-HomepageRowsToReport `
    -Path $reportFile `
    -Rows $homepageRows
}

Assert-FileCreated -Path $reportFile -StepName "Final single-site report"

Write-Host "4/4 Cleaning up..."
if ($KeepCsv) {
  Write-Host "Keeping generated CSV files because -KeepCsv was used."
  Write-Host "Homepage scrape: $homeFile"
  if (Test-Path -LiteralPath $articleFile) {
    Write-Host "Fetched pages:   $articleFile"
  }
}
else {
  foreach ($path in @($homeFile, $articleFile)) {
    if (Test-Path -LiteralPath $path) {
      Remove-Item -LiteralPath $path -Force
    }
  }
  Write-Host "Generated CSV files were deleted after the report was completed."
}

Write-Host ""
Write-Host "Done."
Write-Host "Single-site report: $reportFile"
Write-Host ""

if (-not $NoOpen) {
  notepad $reportFile
}
