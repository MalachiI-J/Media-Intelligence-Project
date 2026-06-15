<#
Builds a lightweight run-history dashboard from saved daily report artifacts.

The daily pipeline writes report_quality_score_YYYY-MM-DD.json and, on newer runs,
run_health_summary_YYYY-MM-DD.json. This script reads those files, compares recent
runs, and writes a compact JSON + HTML trend monitor that answers: "what changed,
and what is holding the score back?"
#>
[CmdletBinding()]
param(
  [string] $ReportsDirectory = "NewsReports",
  [int] $LookbackDays = 30,
  [int] $MaxRuns = 30,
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
    [string] $Name,
    [object] $Default = $null
  )

  if ($null -eq $Object -or [string]::IsNullOrWhiteSpace($Name)) { return $Default }
  $property = $Object.PSObject.Properties[$Name]
  if ($property) { return $property.Value }
  return $Default
}

function Get-ObjectNumber {
  param(
    [object] $Object,
    [string[]] $Names,
    [double] $Default = 0.0
  )

  foreach ($name in $Names) {
    $value = Get-ObjectValue -Object $Object -Name $name
    if ($null -eq $value -or [string]::IsNullOrWhiteSpace([string]$value)) { continue }
    try { return [double]$value } catch { }
  }
  return $Default
}

function ConvertTo-HtmlText {
  param([object] $Value)
  return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

function Get-DateFromArtifactName {
  param([string] $Name)

  if ($Name -match "(\d{4}-\d{2}-\d{2})") {
    try { return [datetime]::ParseExact($Matches[1], "yyyy-MM-dd", $null) } catch { return $null }
  }
  return $null
}

function Read-JsonFile {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { return $null }
}

function Get-ComponentScoreMap {
  param([object] $QualityJson)

  $map = [ordered]@{}
  foreach ($component in @((Get-ObjectValue -Object $QualityJson -Name "component_scores") | Where-Object { $null -ne $_ })) {
    $name = [string](Get-ObjectValue -Object $component -Name "Component")
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $map[$name] = [pscustomobject][ordered]@{
      score = [double](Get-ObjectNumber -Object $component -Names @("Score"))
      status = [string](Get-ObjectValue -Object $component -Name "Status")
      detail = [string](Get-ObjectValue -Object $component -Name "Detail")
    }
  }
  return [pscustomobject]$map
}

function Get-ComponentEntry {
  param(
    [object] $ComponentMap,
    [string] $Name
  )

  if ($null -eq $ComponentMap) { return $null }
  $property = $ComponentMap.PSObject.Properties[$Name]
  if ($property) { return $property.Value }
  return $null
}

function Get-RunRecord {
  param(
    [datetime] $RunDate,
    [object] $QualityJson,
    [object] $HealthJson,
    [string] $QualityPath,
    [string] $HealthPath
  )

  $qualityInputs = Get-ObjectValue -Object $QualityJson -Name "inputs"
  $healthInputs = Get-ObjectValue -Object $HealthJson -Name "inputs"
  $healthStatus = Get-ObjectValue -Object $HealthJson -Name "status"
  $componentMap = Get-ComponentScoreMap -QualityJson $QualityJson

  $watchComponents = New-Object System.Collections.Generic.List[object]
  foreach ($component in @((Get-ObjectValue -Object $QualityJson -Name "component_scores") | Where-Object { $null -ne $_ })) {
    $score = [double](Get-ObjectNumber -Object $component -Names @("Score"))
    $status = [string](Get-ObjectValue -Object $component -Name "Status")
    if ($score -lt 90 -or $status -match "(?i)watch|caution|weak|usable") {
      $watchComponents.Add([pscustomobject][ordered]@{
        component = [string](Get-ObjectValue -Object $component -Name "Component")
        score = $score
        status = $status
        detail = [string](Get-ObjectValue -Object $component -Name "Detail")
      })
    }
  }

  $primaryWatch = "No major quality warning."
  if ($watchComponents.Count -gt 0) {
    $lowest = @($watchComponents | Sort-Object Score | Select-Object -First 1)[0]
    $primaryWatch = "$($lowest.component): $($lowest.score) - $($lowest.detail)"
  }
  elseif ($HealthJson) {
    $primaryWatch = [string](Get-ObjectValue -Object $HealthJson -Name "main_watch_item" -Default $primaryWatch)
  }

  $sourceDiversity = Get-ComponentEntry -ComponentMap $componentMap -Name "Source Diversity"
  $narrativeConfidence = Get-ComponentEntry -ComponentMap $componentMap -Name "Narrative Confidence"
  $historicalBaseline = Get-ComponentEntry -ComponentMap $componentMap -Name "Historical Baseline Strength"
  $evidenceUtilization = Get-ComponentEntry -ComponentMap $componentMap -Name "Evidence Utilization"
  $narrativePromotion = Get-ComponentEntry -ComponentMap $componentMap -Name "Narrative Promotion"

  return [pscustomobject][ordered]@{
    report_date = $RunDate.ToString("yyyy-MM-dd")
    generated_at = [string](Get-ObjectValue -Object $QualityJson -Name "generated_at")
    quality_score = [double](Get-ObjectNumber -Object $QualityJson -Names @("overall_score", "quality_score"))
    quality_label = [string](Get-ObjectValue -Object $QualityJson -Name "label" -Default (Get-ObjectValue -Object $HealthJson -Name "quality_label"))
    score_cap_reason = [string](Get-ObjectValue -Object $QualityJson -Name "quality_score_cap_reason")
    records_loaded = [int](Get-ObjectNumber -Object $healthInputs -Names @("records_loaded") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("records_loaded")))
    records_kept = [int](Get-ObjectNumber -Object $healthInputs -Names @("records_kept") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("records_kept")))
    records_rejected = [int](Get-ObjectNumber -Object $healthInputs -Names @("records_rejected") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("records_rejected")))
    top_story_count = [int](Get-ObjectNumber -Object $healthInputs -Names @("top_story_count") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("top_story_count")))
    supporting_narrative_count = [int](Get-ObjectNumber -Object $healthInputs -Names @("supporting_narrative_count", "secondary_narratives_promoted") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("secondary_narratives_promoted")))
    emerging_signal_count = [int](Get-ObjectNumber -Object $healthInputs -Names @("emerging_signal_count") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("emerging_signal_count")))
    evidence_utilization_rate = [double](Get-ObjectNumber -Object $healthInputs -Names @("evidence_utilization_rate") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("evidence_utilization_rate")))
    key_development_validation_rate = [double](Get-ObjectNumber -Object $healthInputs -Names @("key_development_validation_rate") -Default (Get-ObjectNumber -Object $qualityInputs -Names @("key_development_validation_rate")))
    source_diversity_score = if ($sourceDiversity) { [double]$sourceDiversity.score } else { 0.0 }
    narrative_confidence_score = if ($narrativeConfidence) { [double]$narrativeConfidence.score } else { 0.0 }
    historical_baseline_score = if ($historicalBaseline) { [double]$historicalBaseline.score } else { 0.0 }
    evidence_utilization_score = if ($evidenceUtilization) { [double]$evidenceUtilization.score } else { 0.0 }
    narrative_promotion_score = if ($narrativePromotion) { [double]$narrativePromotion.score } else { 0.0 }
    ollama_preflight = [string](Get-ObjectValue -Object $healthStatus -Name "ollama_preflight" -Default "unknown")
    ollama_output = [string](Get-ObjectValue -Object $healthStatus -Name "ollama_output" -Default "unknown")
    newsapi = [string](Get-ObjectValue -Object $healthStatus -Name "newsapi" -Default "unknown")
    archive_updated = [string](Get-ObjectValue -Object $healthStatus -Name "news_archive_updated" -Default "unknown")
    main_watch_item = $primaryWatch
    watch_components = @($watchComponents.ToArray())
    warnings = @((Get-ObjectValue -Object $QualityJson -Name "warnings") | Where-Object { $_ })
    quality_json = $QualityPath
    health_json = if ($HealthJson) { $HealthPath } else { "" }
  }
}

function Get-Recommendations {
  param([object] $LatestRun)

  $recommendations = New-Object System.Collections.Generic.List[string]
  if ($null -eq $LatestRun) { return @("No runs were available to analyze.") }

  if ([double]$LatestRun.evidence_utilization_rate -lt 70 -or [double]$LatestRun.evidence_utilization_score -lt 85) {
    $recommendations.Add("Evidence utilization is the main drag. Inspect evidence_utilization_debug_DATE.csv and candidate_narratives_debug_DATE.csv for retained records that failed lane assignment.")
  }
  if ([double]$LatestRun.source_diversity_score -lt 85) {
    $recommendations.Add("Source diversity is below the 90+ target. Check source health and whether one source group dominated the validated narratives.")
  }
  if ([double]$LatestRun.historical_baseline_score -lt 80) {
    $recommendations.Add("Historical baseline strength is still thin. Keep daily NewsArchive writes enabled and rerun the behavior observer after several more report days.")
  }
  if ([double]$LatestRun.narrative_promotion_score -lt 85) {
    $recommendations.Add("Narrative promotion is holding the score back. Review final_narrative_promotion.json and candidate promotion consistency outputs.")
  }
  if ([string]$LatestRun.ollama_output -match "fallback|retry|unknown") {
    $recommendations.Add("Local AI did not use the cleanest generation path. Inspect raw_ollama_output_DATE.md and ai_prompt_final_DATE.txt if the prose looks weak.")
  }
  if ([string]$LatestRun.newsapi -match "failed|no_output") {
    $recommendations.Add("NewsAPI did not contribute metadata this run. Confirm NEWSAPI_KEY if source breadth feels narrow.")
  }
  if ($recommendations.Count -eq 0) {
    $recommendations.Add("No major blocker detected. The next gains likely come from stronger historical baselines and more consistent multi-source overlap.")
  }
  return @($recommendations.ToArray())
}

function Build-QualityTrendHtml {
  param([object] $Trend)

  $runs = @((Get-ObjectValue -Object $Trend -Name "runs") | Where-Object { $null -ne $_ })
  $latest = Get-ObjectValue -Object $Trend -Name "latest_run"
  $recurring = @((Get-ObjectValue -Object $Trend -Name "recurring_watch_components") | Where-Object { $null -ne $_ })
  $recommendations = @((Get-ObjectValue -Object $Trend -Name "recommended_actions") | Where-Object { $_ })

  $score = [double](Get-ObjectNumber -Object $latest -Names @("quality_score"))
  $delta = [double](Get-ObjectNumber -Object $Trend -Names @("score_delta"))
  $directionClass = if ($delta -gt 0.5) { "good" } elseif ($delta -lt -0.5) { "bad" } else { "neutral" }
  $runRows = New-Object System.Collections.Generic.List[string]
  foreach ($run in @($runs | Sort-Object report_date -Descending | Select-Object -First 18)) {
    $runScore = [double](Get-ObjectNumber -Object $run -Names @("quality_score"))
    $barWidth = [Math]::Max(2, [Math]::Min(100, [int][Math]::Round($runScore)))
    $runRows.Add("<tr><td>$(ConvertTo-HtmlText $run.report_date)</td><td class='num'>$runScore</td><td><div class='bar'><span style='width:$barWidth%'></span></div></td><td class='num'>$($run.top_story_count)</td><td class='num'>$($run.supporting_narrative_count)</td><td class='num'>$($run.emerging_signal_count)</td><td class='num'>$($run.evidence_utilization_rate)%</td><td>$(ConvertTo-HtmlText $run.ollama_output)</td><td>$(ConvertTo-HtmlText $run.newsapi)</td><td>$(ConvertTo-HtmlText $run.main_watch_item)</td></tr>")
  }

  $componentRows = New-Object System.Collections.Generic.List[string]
  foreach ($component in @($recurring | Sort-Object @{Expression="count";Descending=$true}, @{Expression="average_score";Ascending=$true} | Select-Object -First 10)) {
    $componentRows.Add("<tr><td>$(ConvertTo-HtmlText $component.component)</td><td class='num'>$($component.count)</td><td class='num'>$($component.average_score)</td><td>$(ConvertTo-HtmlText $component.latest_detail)</td></tr>")
  }
  if ($componentRows.Count -eq 0) { $componentRows.Add("<tr><td colspan='4'>No recurring watch components in the selected window.</td></tr>") }

  $recommendationItems = New-Object System.Collections.Generic.List[string]
  foreach ($recommendation in $recommendations) {
    $recommendationItems.Add("<li>$(ConvertTo-HtmlText $recommendation)</li>")
  }

  $updated = ConvertTo-HtmlText (Get-ObjectValue -Object $Trend -Name "generated_at")
  if ($runRows.Count -eq 0) { $runRows.Add("<tr><td colspan='10'>No report quality artifacts were found for the selected window.</td></tr>") }

  $latestDate = if ($latest) { ConvertTo-HtmlText (Get-ObjectValue -Object $latest -Name "report_date") } else { "No runs" }
  $label = if ($latest) { ConvertTo-HtmlText (Get-ObjectValue -Object $latest -Name "quality_label") } else { "No saved report artifacts" }
  $avg = [double](Get-ObjectNumber -Object $Trend -Names @("average_score"))
  $best = Get-ObjectValue -Object $Trend -Name "best_run"
  $worst = Get-ObjectValue -Object $Trend -Name "worst_run"
  $bestScore = if ($best) { [string]$best.quality_score } else { "n/a" }
  $bestDate = if ($best) { ConvertTo-HtmlText $best.report_date } else { "No runs" }
  $worstScore = if ($worst) { [string]$worst.quality_score } else { "n/a" }
  $worstDate = if ($worst) { ConvertTo-HtmlText $worst.report_date } else { "No runs" }

  return @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Daily Report Quality Trends</title>
<style>
  :root { color-scheme: light; font-family: "Segoe UI", Arial, sans-serif; }
  body { margin: 0; background: #f5f7fb; color: #172033; }
  main { max-width: 1180px; margin: 0 auto; padding: 28px; }
  h1 { margin: 0 0 6px; font-size: 30px; }
  h2 { margin-top: 28px; font-size: 20px; }
  .muted { color: #657084; }
  .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(190px, 1fr)); gap: 12px; margin-top: 18px; }
  .card { background: white; border: 1px solid #dfe5ef; border-radius: 8px; padding: 16px; box-shadow: 0 1px 2px rgba(20,30,50,.05); }
  .label { color: #657084; font-size: 13px; }
  .value { font-size: 25px; font-weight: 700; margin-top: 6px; }
  .good { color: #137a46; }
  .bad { color: #b42318; }
  .neutral { color: #6b7280; }
  table { width: 100%; border-collapse: collapse; background: white; border: 1px solid #dfe5ef; border-radius: 8px; overflow: hidden; }
  th, td { padding: 9px 10px; border-bottom: 1px solid #e8edf5; text-align: left; vertical-align: top; font-size: 13px; }
  th { background: #eef3f9; color: #38445a; }
  tr:last-child td { border-bottom: 0; }
  .num { text-align: right; white-space: nowrap; }
  .bar { height: 9px; background: #edf1f7; border-radius: 999px; overflow: hidden; min-width: 90px; }
  .bar span { display: block; height: 100%; background: #2563eb; }
  ul { background: white; border: 1px solid #dfe5ef; border-radius: 8px; margin: 0; padding: 14px 22px; }
  li { margin: 6px 0; }
</style>
</head>
<body>
<main>
  <h1>Daily Report Quality Trends</h1>
  <div class="muted">Updated $updated from the saved NewsReports artifacts.</div>

  <section class="cards">
    <div class="card"><div class="label">Latest Run</div><div class="value">$latestDate</div><div class="muted">$label</div></div>
    <div class="card"><div class="label">Latest Score</div><div class="value">$score</div></div>
    <div class="card"><div class="label">Change vs Previous</div><div class="value $directionClass">$delta</div></div>
    <div class="card"><div class="label">Average Score</div><div class="value">$avg</div></div>
    <div class="card"><div class="label">Best Run</div><div class="value">$bestScore</div><div class="muted">$bestDate</div></div>
    <div class="card"><div class="label">Weakest Run</div><div class="value">$worstScore</div><div class="muted">$worstDate</div></div>
  </section>

  <h2>Recommended Actions</h2>
  <ul>
    $($recommendationItems -join "`n    ")
  </ul>

  <h2>Recent Runs</h2>
  <table>
    <thead><tr><th>Date</th><th>Score</th><th>Score Bar</th><th>Top</th><th>Support</th><th>Emerging</th><th>Evidence Used</th><th>Ollama</th><th>NewsAPI</th><th>Main Watch Item</th></tr></thead>
    <tbody>
      $($runRows -join "`n      ")
    </tbody>
  </table>

  <h2>Recurring Watch Components</h2>
  <table>
    <thead><tr><th>Component</th><th>Watch Count</th><th>Average Score</th><th>Latest Detail</th></tr></thead>
    <tbody>
      $($componentRows -join "`n      ")
    </tbody>
  </table>
</main>
</body>
</html>
"@
}

$resolvedReportsDirectory = $ReportsDirectory
Ensure-Directory $resolvedReportsDirectory
if ([string]::IsNullOrWhiteSpace($OutputJson)) { $OutputJson = Join-Path -Path $resolvedReportsDirectory -ChildPath "run_quality_trends.json" }
if ([string]::IsNullOrWhiteSpace($OutputHtml)) { $OutputHtml = Join-Path -Path $resolvedReportsDirectory -ChildPath "run_quality_trends.html" }
Ensure-Directory ([System.IO.Path]::GetDirectoryName((Resolve-Path -LiteralPath $resolvedReportsDirectory).Path))

$cutoff = (Get-Date).Date.AddDays(-1 * [Math]::Max(1, $LookbackDays))
$qualityFiles = @(Get-ChildItem -LiteralPath $resolvedReportsDirectory -Filter "report_quality_score_*.json" -File -ErrorAction SilentlyContinue)
$records = New-Object System.Collections.Generic.List[object]

foreach ($file in $qualityFiles) {
  $runDate = Get-DateFromArtifactName -Name $file.Name
  if ($null -eq $runDate -or $runDate -lt $cutoff) { continue }
  $qualityJson = Read-JsonFile -Path $file.FullName
  if ($null -eq $qualityJson) { continue }
  $healthPath = Join-Path -Path $resolvedReportsDirectory -ChildPath "run_health_summary_$($runDate.ToString('yyyy-MM-dd')).json"
  $healthJson = Read-JsonFile -Path $healthPath
  $records.Add((Get-RunRecord -RunDate $runDate -QualityJson $qualityJson -HealthJson $healthJson -QualityPath $file.FullName -HealthPath $healthPath))
}

$runs = @($records.ToArray() | Sort-Object report_date)
if ($MaxRuns -gt 0 -and $runs.Count -gt $MaxRuns) { $runs = @($runs | Select-Object -Last $MaxRuns) }
$latest = if ($runs.Count -gt 0) { $runs[-1] } else { $null }
$previous = if ($runs.Count -gt 1) { $runs[-2] } else { $null }
$scoreDelta = if ($latest -and $previous) { [Math]::Round(([double]$latest.quality_score - [double]$previous.quality_score), 1) } else { 0.0 }
$averageScore = if ($runs.Count -gt 0) { [Math]::Round((@($runs | ForEach-Object { [double]$_.quality_score }) | Measure-Object -Average).Average, 1) } else { 0.0 }
$bestRun = if ($runs.Count -gt 0) { @($runs | Sort-Object quality_score -Descending | Select-Object -First 1)[0] } else { $null }
$worstRun = if ($runs.Count -gt 0) { @($runs | Sort-Object quality_score | Select-Object -First 1)[0] } else { $null }

$watchBuckets = @{}
foreach ($run in $runs) {
  foreach ($component in @($run.watch_components)) {
    $name = [string]$component.component
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    if (-not $watchBuckets.ContainsKey($name)) {
      $watchBuckets[$name] = [pscustomobject][ordered]@{ component = $name; count = 0; scores = New-Object System.Collections.Generic.List[double]; latest_detail = "" }
    }
    $watchBuckets[$name].count++
    $watchBuckets[$name].scores.Add([double]$component.score)
    $watchBuckets[$name].latest_detail = [string]$component.detail
  }
}
$recurring = @(
  foreach ($bucket in $watchBuckets.Values) {
    [pscustomobject][ordered]@{
      component = $bucket.component
      count = [int]$bucket.count
      average_score = if ($bucket.scores.Count -gt 0) { [Math]::Round(($bucket.scores | Measure-Object -Average).Average, 1) } else { 0.0 }
      latest_detail = $bucket.latest_detail
    }
  }
)

$trend = [pscustomobject][ordered]@{
  generated_at = (Get-Date).ToString("o")
  reports_directory = $resolvedReportsDirectory
  lookback_days = $LookbackDays
  run_count = $runs.Count
  latest_run = $latest
  previous_run = $previous
  score_delta = $scoreDelta
  average_score = $averageScore
  best_run = $bestRun
  worst_run = $worstRun
  runs_below_90 = @($runs | Where-Object { [double]$_.quality_score -lt 90 }).Count
  recurring_watch_components = @($recurring | Sort-Object @{Expression="count";Descending=$true}, @{Expression="average_score";Ascending=$true})
  recommended_actions = @(Get-Recommendations -LatestRun $latest)
  runs = @($runs)
}

$trend | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $OutputJson -Encoding UTF8
if (-not $NoHtml) {
  Build-QualityTrendHtml -Trend $trend | Set-Content -LiteralPath $OutputHtml -Encoding UTF8
}

if (-not $Quiet) {
  Write-Host "Run quality trends: $OutputJson"
  if (-not $NoHtml) { Write-Host "Run quality trends dashboard: $OutputHtml" }
  if ($latest) { Write-Host "Latest score: $($latest.quality_score) ($($latest.report_date)); change vs previous: $scoreDelta" }
}