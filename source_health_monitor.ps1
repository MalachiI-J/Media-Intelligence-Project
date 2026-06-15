<#
Source Health Monitor 2.0

Builds a per-source health dashboard from the same daily artifacts used by the
report pipeline. It measures observable input quality only: collected records,
full-text access, metadata-only ratio, rejected rows, boilerplate indicators,
category confidence, relevance, and final evidence usage.
#>
[CmdletBinding()]
param(
  [datetime] $ReportDate = (Get-Date).Date,
  [string] $ReportsDirectory = "NewsReports",
  [string] $CombinedCsv = "",
  [string] $QualityDebugCsv = "",
  [string[]] $SourceCsvPaths = @(),
  [string[]] $ExpectedSources = @(),
  [string] $OutputJson = "",
  [string] $OutputHtml = "",
  [switch] $NoHtml,
  [switch] $Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

function Ensure-Directory {
  param([string] $Path)
  if ($Path -and -not (Test-Path -LiteralPath $Path)) {
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
  }
}

function Get-ObjectValue {
  param(
    [object] $Object,
    [string[]] $Names,
    [object] $Default = ""
  )

  if ($null -eq $Object) { return $Default }
  foreach ($name in $Names) {
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $property = $Object.PSObject.Properties[$name]
    if ($property -and $null -ne $property.Value -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
      return $property.Value
    }
  }
  return $Default
}

function Get-ObjectNumber {
  param(
    [object] $Object,
    [string[]] $Names,
    [double] $Default = 0.0
  )

  $value = Get-ObjectValue -Object $Object -Names $Names -Default $null
  if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) { return $Default }
  try { return [double]$value } catch { return $Default }
}

function Get-BoolValue {
  param([object] $Value)

  $text = ([string]$Value).Trim()
  return ($text -match "(?i)^(true|1|yes)$")
}

function ConvertTo-HtmlText {
  param([object] $Value)
  return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

function Normalize-SourceName {
  param([string] $Name)

  if ([string]::IsNullOrWhiteSpace($Name)) { return "Unknown" }
  $clean = $Name.Trim()
  $map = @{
    "AP News" = "AP"
    "Associated Press" = "AP"
    "Reuters" = "Reuters"
    "BBC News" = "BBC"
    "BBC" = "BBC"
    "Al Jazeera English" = "Al Jazeera"
    "The Guardian" = "The Guardian"
    "Guardian" = "The Guardian"
    "Financial Times" = "FT"
    "The Wall Street Journal" = "WSJ"
    "Wall Street Journal" = "WSJ"
    "Yahoo Finance" = "Yahoo Finance"
    "Fox News" = "Fox"
    "NBC News" = "NBC"
    "CNN" = "CNN"
    "CNBC" = "CNBC"
    "Bloomberg" = "Bloomberg"
    "Politico" = "Politico"
    "Axios" = "Axios"
    "France 24" = "France24"
    "France24" = "France24"
  }
  if ($map.ContainsKey($clean)) { return $map[$clean] }
  return $clean
}

function Find-RunArtifact {
  param(
    [string] $Pattern,
    [datetime] $Date
  )

  $dateStamp = $Date.ToString("yyyy-MM-dd")
  $candidates = @(
    Join-Path -Path (Get-Location).Path -ChildPath ($Pattern -f $dateStamp),
    Join-Path -Path (Join-Path -Path (Get-Location).Path -ChildPath "NewsArchive\$dateStamp") -ChildPath ($Pattern -f $dateStamp)
  )
  foreach ($candidate in $candidates) {
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
  }
  return ""
}

function Get-SourceGroupFromName {
  param([string] $Name)

  $normalized = Normalize-SourceName $Name
  switch -Regex ($normalized) {
    "^(AP|Reuters)$" { return "wire_institutional" }
    "^(CNN|NBC)$" { return "us_mainstream" }
    "^Fox$" { return "security_political" }
    "^(BBC|France24|The Guardian)$" { return "international_governance" }
    "^Al Jazeera$" { return "regional_humanitarian" }
    "^(CNBC|Bloomberg|FT|WSJ|Yahoo Finance)$" { return "financial_market" }
    "^(Politico|Axios)$" { return "policy_signal" }
    default { return "other" }
  }
}

function New-SourceBucket {
  param([string] $SourceName)

  $name = Normalize-SourceName $SourceName
  return [pscustomobject][ordered]@{
    source = $name
    source_group = Get-SourceGroupFromName -Name $name
    expected = $false
    scrape_file_present = $false
    scrape_records = 0
    combined_records = 0
    quality_records = 0
    kept_records = 0
    rejected_records = 0
    full_text_records = 0
    metadata_only_records = 0
    blocked_records = 0
    failed_records = 0
    boilerplate_flag_count = 0
    used_in_narrative = 0
    used_in_framing = 0
    included_in_appendix = 0
    top_story_records = 0
    supporting_records = 0
    emerging_records = 0
    relevance_values = New-Object System.Collections.Generic.List[double]
    confidence_values = New-Object System.Collections.Generic.List[double]
    rejection_reasons = New-Object System.Collections.Generic.List[string]
    health_score = 0.0
    health_status = "No Output"
    main_issue = "No records observed."
  }
}

function Add-SourceMetricRow {
  param(
    [hashtable] $Buckets,
    [object] $Row,
    [string] $Kind
  )

  $sourceName = Normalize-SourceName ([string](Get-ObjectValue -Object $Row -Names @("canonical_outlet", "outlet", "source", "source_name") -Default "Unknown"))
  if (-not $Buckets.ContainsKey($sourceName)) { $Buckets[$sourceName] = New-SourceBucket -SourceName $sourceName }
  $bucket = $Buckets[$sourceName]

  if ($Kind -eq "combined") {
    $bucket.combined_records++
    $access = ([string](Get-ObjectValue -Object $Row -Names @("access_status") -Default "")).ToLowerInvariant()
    if ($access -match "full_text") { $bucket.full_text_records++ }
    elseif ($access -match "metadata") { $bucket.metadata_only_records++ }
    elseif ($access -match "block|headline") { $bucket.blocked_records++ }
    elseif ($access -match "fail|error") { $bucket.failed_records++ }
    else { $bucket.metadata_only_records++ }
    $relevance = Get-ObjectNumber -Object $Row -Names @("intelligence_relevance_score", "news_quality_score", "relevance_score")
    if ($relevance -gt 0) { $bucket.relevance_values.Add($relevance) }
  }
  elseif ($Kind -eq "quality") {
    $bucket.quality_records++
    $decision = [string](Get-ObjectValue -Object $Row -Names @("kept_or_rejected") -Default "")
    if ($decision -match "(?i)^kept$") { $bucket.kept_records++ }
    elseif ($decision -match "(?i)reject") { $bucket.rejected_records++ }

    if (Get-BoolValue (Get-ObjectValue -Object $Row -Names @("used_in_narrative") -Default "False")) { $bucket.used_in_narrative++ }
    if (Get-BoolValue (Get-ObjectValue -Object $Row -Names @("used_in_framing_analysis") -Default "False")) { $bucket.used_in_framing++ }
    if (Get-BoolValue (Get-ObjectValue -Object $Row -Names @("included_in_appendix") -Default "False")) { $bucket.included_in_appendix++ }

    $promotion = [string](Get-ObjectValue -Object $Row -Names @("promotion_status", "final_lane") -Default "")
    if ($promotion -match "(?i)top") { $bucket.top_story_records++ }
    elseif ($promotion -match "(?i)support") { $bucket.supporting_records++ }
    elseif ($promotion -match "(?i)emerging") { $bucket.emerging_records++ }

    $relevance = Get-ObjectNumber -Object $Row -Names @("relevance_score")
    if ($relevance -gt 0) { $bucket.relevance_values.Add($relevance) }
    $confidence = Get-ObjectNumber -Object $Row -Names @("category_confidence", "classification_confidence")
    if ($confidence -gt 0) { $bucket.confidence_values.Add($confidence) }

    $diagnosticText = @(
      [string](Get-ObjectValue -Object $Row -Names @("reject_reason") -Default ""),
      [string](Get-ObjectValue -Object $Row -Names @("negative_signals") -Default ""),
      [string](Get-ObjectValue -Object $Row -Names @("assembly_rejection_reason") -Default ""),
      [string](Get-ObjectValue -Object $Row -Names @("cluster_reject_reason") -Default "")
    ) -join " "
    if ($diagnosticText -match "(?i)boilerplate|cookie|subscribe|newsletter|author bio|enable javascript|publisher branding") { $bucket.boilerplate_flag_count++ }
    if (-not [string]::IsNullOrWhiteSpace($diagnosticText)) { $bucket.rejection_reasons.Add($diagnosticText.Trim()) }
  }
}

function Finalize-SourceBucket {
  param([object] $Bucket)

  $qualityBase = [Math]::Max(1, [int]$Bucket.quality_records)
  $combinedBase = [Math]::Max(1, [int]$Bucket.combined_records)
  $rejectionRate = if ($Bucket.quality_records -gt 0) { [Math]::Round(100.0 * $Bucket.rejected_records / $qualityBase, 1) } else { 0.0 }
  $fullTextRate = if ($Bucket.combined_records -gt 0) { [Math]::Round(100.0 * $Bucket.full_text_records / $combinedBase, 1) } else { 0.0 }
  $metadataRate = if ($Bucket.combined_records -gt 0) { [Math]::Round(100.0 * $Bucket.metadata_only_records / $combinedBase, 1) } else { 0.0 }
  $boilerplateRate = if ($Bucket.quality_records -gt 0) { [Math]::Round(100.0 * $Bucket.boilerplate_flag_count / $qualityBase, 1) } else { 0.0 }
  $usedCount = [int]$Bucket.used_in_narrative + [int]$Bucket.used_in_framing + [int]$Bucket.included_in_appendix
  $usageRate = if ($Bucket.quality_records -gt 0) { [Math]::Round(100.0 * $usedCount / $qualityBase, 1) } else { 0.0 }
  $avgRelevance = if ($Bucket.relevance_values.Count -gt 0) { [Math]::Round(($Bucket.relevance_values | Measure-Object -Average).Average, 1) } else { 0.0 }
  $avgConfidence = if ($Bucket.confidence_values.Count -gt 0) { [Math]::Round(($Bucket.confidence_values | Measure-Object -Average).Average, 1) } else { 0.0 }

  $score = 100.0
  if ($Bucket.expected -and $Bucket.combined_records -eq 0) { $score = 0.0 }
  else {
    $score -= [Math]::Min(30, $rejectionRate * 0.30)
    $score -= [Math]::Min(20, $metadataRate * 0.20)
    $score -= [Math]::Min(20, ($Bucket.blocked_records + $Bucket.failed_records) * 8)
    $score -= [Math]::Min(25, $boilerplateRate * 0.35)
    if ($avgConfidence -gt 0 -and $avgConfidence -lt 70) { $score -= [Math]::Min(12, (70 - $avgConfidence) * 0.25) }
    if ($avgRelevance -gt 0 -and $avgRelevance -lt 20) { $score -= [Math]::Min(10, (20 - $avgRelevance) * 0.30) }
    if ($Bucket.combined_records -gt 0 -and $Bucket.kept_records -eq 0) { $score -= 12 }
    if ($Bucket.scrape_file_present -and $Bucket.scrape_records -eq 0) { $score -= 15 }
  }
  $score = [Math]::Round([Math]::Max(0, [Math]::Min(100, $score)), 1)

  $issues = New-Object System.Collections.Generic.List[string]
  if ($Bucket.expected -and $Bucket.combined_records -eq 0) { $issues.Add("No usable records collected") }
  if ($Bucket.scrape_file_present -and $Bucket.scrape_records -eq 0) { $issues.Add("Scrape file had zero records") }
  if ($rejectionRate -ge 50) { $issues.Add("High rejection rate ($rejectionRate%)") }
  if ($metadataRate -ge 60) { $issues.Add("Metadata-only heavy ($metadataRate%)") }
  if ($boilerplateRate -gt 0) { $issues.Add("Boilerplate indicators detected ($boilerplateRate%)") }
  if (($Bucket.blocked_records + $Bucket.failed_records) -gt 0) { $issues.Add("Blocked/failed access records present") }
  if ($avgConfidence -gt 0 -and $avgConfidence -lt 70) { $issues.Add("Low category confidence average ($avgConfidence)") }
  if ($issues.Count -eq 0) { $issues.Add("No major source-health issue detected") }

  $status = if ($Bucket.expected -and $Bucket.combined_records -eq 0) { "No Output" }
    elseif ($score -ge 85) { "Healthy" }
    elseif ($score -ge 65) { "Degraded" }
    else { "Failing" }

  return [pscustomobject][ordered]@{
    source = $Bucket.source
    source_group = $Bucket.source_group
    expected = [bool]$Bucket.expected
    scrape_file_present = [bool]$Bucket.scrape_file_present
    scrape_records = [int]$Bucket.scrape_records
    combined_records = [int]$Bucket.combined_records
    quality_records = [int]$Bucket.quality_records
    kept_records = [int]$Bucket.kept_records
    rejected_records = [int]$Bucket.rejected_records
    rejection_rate = $rejectionRate
    full_text_records = [int]$Bucket.full_text_records
    metadata_only_records = [int]$Bucket.metadata_only_records
    full_text_rate = $fullTextRate
    metadata_only_rate = $metadataRate
    blocked_records = [int]$Bucket.blocked_records
    failed_records = [int]$Bucket.failed_records
    boilerplate_flag_count = [int]$Bucket.boilerplate_flag_count
    boilerplate_rate = $boilerplateRate
    average_relevance = $avgRelevance
    average_category_confidence = $avgConfidence
    used_in_narrative = [int]$Bucket.used_in_narrative
    used_in_framing = [int]$Bucket.used_in_framing
    included_in_appendix = [int]$Bucket.included_in_appendix
    usage_rate = $usageRate
    top_story_records = [int]$Bucket.top_story_records
    supporting_records = [int]$Bucket.supporting_records
    emerging_records = [int]$Bucket.emerging_records
    health_score = $score
    health_status = $status
    main_issue = ($issues.ToArray() -join "; ")
  }
}

function Build-SourceHealthHtml {
  param([object] $Health)

  $sources = @((Get-ObjectValue -Object $Health -Names @("sources") -Default @()) | Where-Object { $null -ne $_ })
  $summary = Get-ObjectValue -Object $Health -Names @("summary")
  $rows = New-Object System.Collections.Generic.List[string]
  foreach ($source in @($sources | Sort-Object health_score, source)) {
    $status = [string]$source.health_status
    $class = if ($status -eq "Healthy") { "good" } elseif ($status -eq "Degraded") { "warn" } else { "bad" }
    $rows.Add("<tr><td>$(ConvertTo-HtmlText $source.source)</td><td>$(ConvertTo-HtmlText $source.source_group)</td><td class='$class'>$(ConvertTo-HtmlText $status)</td><td class='num'>$($source.health_score)</td><td class='num'>$($source.combined_records)</td><td class='num'>$($source.full_text_rate)%</td><td class='num'>$($source.metadata_only_rate)%</td><td class='num'>$($source.rejection_rate)%</td><td class='num'>$($source.average_relevance)</td><td class='num'>$($source.average_category_confidence)</td><td class='num'>$($source.usage_rate)%</td><td>$(ConvertTo-HtmlText $source.main_issue)</td></tr>")
  }
  if ($rows.Count -eq 0) { $rows.Add("<tr><td colspan='12'>No source records were available.</td></tr>") }

  return @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Source Health Monitor</title>
<style>
  body { margin: 0; font-family: "Segoe UI", Arial, sans-serif; background: #f6f8fb; color: #182234; }
  main { max-width: 1200px; margin: 0 auto; padding: 28px; }
  h1 { margin: 0 0 6px; font-size: 30px; }
  h2 { margin-top: 26px; font-size: 20px; }
  .muted { color: #687385; }
  .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 12px; margin: 18px 0; }
  .card { background: #fff; border: 1px solid #dfe6ef; border-radius: 8px; padding: 15px; box-shadow: 0 1px 2px rgba(20,30,50,.05); }
  .label { color: #687385; font-size: 13px; }
  .value { font-size: 24px; font-weight: 700; margin-top: 5px; }
  table { width: 100%; border-collapse: collapse; background: white; border: 1px solid #dfe6ef; border-radius: 8px; overflow: hidden; }
  th, td { padding: 9px 10px; border-bottom: 1px solid #e8edf5; text-align: left; vertical-align: top; font-size: 13px; }
  th { background: #eef3f9; color: #344056; }
  tr:last-child td { border-bottom: 0; }
  .num { text-align: right; white-space: nowrap; }
  .good { color: #147a46; font-weight: 700; }
  .warn { color: #a16207; font-weight: 700; }
  .bad { color: #b42318; font-weight: 700; }
</style>
</head>
<body>
<main>
  <h1>Source Health Monitor</h1>
  <div class="muted">Report date: $(ConvertTo-HtmlText $Health.report_date). Measures input reliability and evidence usefulness, not outlet ideology.</div>
  <section class="cards">
    <div class="card"><div class="label">Sources Checked</div><div class="value">$($summary.source_count)</div></div>
    <div class="card"><div class="label">Healthy</div><div class="value">$($summary.healthy_count)</div></div>
    <div class="card"><div class="label">Degraded</div><div class="value">$($summary.degraded_count)</div></div>
    <div class="card"><div class="label">Failing / No Output</div><div class="value">$($summary.failing_count)</div></div>
    <div class="card"><div class="label">Average Health</div><div class="value">$($summary.average_health_score)</div></div>
    <div class="card"><div class="label">Full Text Rate</div><div class="value">$($summary.full_text_rate)%</div></div>
  </section>
  <h2>Source Detail</h2>
  <table>
    <thead><tr><th>Source</th><th>Group</th><th>Status</th><th>Score</th><th>Records</th><th>Full Text</th><th>Metadata Only</th><th>Rejected</th><th>Avg Relevance</th><th>Avg Category Confidence</th><th>Used</th><th>Main Issue</th></tr></thead>
    <tbody>
      $($rows -join "`n      ")
    </tbody>
  </table>
</main>
</body>
</html>
"@
}

$dateStamp = $ReportDate.ToString("yyyy-MM-dd")
Ensure-Directory $ReportsDirectory
if ([string]::IsNullOrWhiteSpace($CombinedCsv)) { $CombinedCsv = Find-RunArtifact -Pattern "combined_articles_{0}.csv" -Date $ReportDate }
if ([string]::IsNullOrWhiteSpace($QualityDebugCsv)) { $QualityDebugCsv = Find-RunArtifact -Pattern "quality_debug_{0}.csv" -Date $ReportDate }
if ([string]::IsNullOrWhiteSpace($OutputJson)) { $OutputJson = Join-Path -Path $ReportsDirectory -ChildPath "source_health_$dateStamp.json" }
if ([string]::IsNullOrWhiteSpace($OutputHtml)) { $OutputHtml = Join-Path -Path $ReportsDirectory -ChildPath "source_health_$dateStamp.html" }

$buckets = @{}
foreach ($sourceName in @($ExpectedSources | Where-Object { $_ })) {
  $normalized = Normalize-SourceName $sourceName
  if (-not $buckets.ContainsKey($normalized)) { $buckets[$normalized] = New-SourceBucket -SourceName $normalized }
  $buckets[$normalized].expected = $true
}

foreach ($sourceCsv in @($SourceCsvPaths | Where-Object { $_ })) {
  $sourceFile = $sourceCsv
  if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) { continue }
  $nameFromFile = [System.IO.Path]::GetFileNameWithoutExtension($sourceFile) -replace "_(home|sources|headlines)?_?\d{4}-\d{2}-\d{2}.*$", "" -replace "_", " "
  $rows = @(Import-Csv -LiteralPath $sourceFile)
  $sourceName = if ($rows.Count -gt 0) { [string](Get-ObjectValue -Object $rows[0] -Names @("canonical_outlet", "outlet", "source", "source_name") -Default $nameFromFile) } else { $nameFromFile }
  $normalized = Normalize-SourceName $sourceName
  if (-not $buckets.ContainsKey($normalized)) { $buckets[$normalized] = New-SourceBucket -SourceName $normalized }
  $buckets[$normalized].scrape_file_present = $true
  $buckets[$normalized].scrape_records += $rows.Count
}

if (Test-Path -LiteralPath $CombinedCsv -PathType Leaf) {
  foreach ($row in @(Import-Csv -LiteralPath $CombinedCsv)) { Add-SourceMetricRow -Buckets $buckets -Row $row -Kind "combined" }
}
if (Test-Path -LiteralPath $QualityDebugCsv -PathType Leaf) {
  foreach ($row in @(Import-Csv -LiteralPath $QualityDebugCsv)) { Add-SourceMetricRow -Buckets $buckets -Row $row -Kind "quality" }
}

$sources = @($buckets.Values | ForEach-Object { Finalize-SourceBucket -Bucket $_ } | Sort-Object health_score, source)
$totalCombined = [Math]::Max(1, (@($sources | Measure-Object combined_records -Sum).Sum))
$totalFullText = (@($sources | Measure-Object full_text_records -Sum).Sum)
$averageHealth = if ($sources.Count -gt 0) { [Math]::Round((@($sources | ForEach-Object { [double]$_.health_score }) | Measure-Object -Average).Average, 1) } else { 0.0 }
$summary = [pscustomobject][ordered]@{
  source_count = $sources.Count
  healthy_count = @($sources | Where-Object { $_.health_status -eq "Healthy" }).Count
  degraded_count = @($sources | Where-Object { $_.health_status -eq "Degraded" }).Count
  failing_count = @($sources | Where-Object { $_.health_status -in @("Failing", "No Output") }).Count
  average_health_score = $averageHealth
  full_text_rate = [Math]::Round(100.0 * $totalFullText / $totalCombined, 1)
  total_combined_records = [int](@($sources | Measure-Object combined_records -Sum).Sum)
  total_quality_records = [int](@($sources | Measure-Object quality_records -Sum).Sum)
}

$health = [pscustomobject][ordered]@{
  generated_at = (Get-Date).ToString("o")
  report_date = $dateStamp
  input_files = [pscustomobject][ordered]@{
    combined_csv = $CombinedCsv
    quality_debug_csv = $QualityDebugCsv
    source_csv_count = @($SourceCsvPaths | Where-Object { $_ }).Count
  }
  summary = $summary
  sources = @($sources)
  methodology_note = "Source health measures observed scrape/output quality in the available run artifacts. It does not evaluate outlet ideology or motive."
}

$health | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputJson -Encoding UTF8
if (-not $NoHtml) { Build-SourceHealthHtml -Health $health | Set-Content -LiteralPath $OutputHtml -Encoding UTF8 }

if (-not $Quiet) {
  Write-Host "Source health JSON: $OutputJson"
  if (-not $NoHtml) { Write-Host "Source health dashboard: $OutputHtml" }
  Write-Host "Average source health: $($summary.average_health_score); healthy: $($summary.healthy_count); degraded: $($summary.degraded_count); failing/no-output: $($summary.failing_count)"
}