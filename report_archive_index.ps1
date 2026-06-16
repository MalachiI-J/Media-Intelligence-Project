<#
Report Archive Index

Builds a single landing page for daily report outputs. The index links each date's
PDF, quality dashboard, run health, source health, failure doctor, and archive
manifest when available. It does not alter report generation or call external
services.
#>
[CmdletBinding()]
param(
  [string] $ReportsDirectory = "NewsReports",
  [string] $NewsArchiveDirectory = "NewsArchive",
  [int] $LookbackDays = 0,
  [int] $MaxRuns = 120,
  [string] $OutputJson = "",
  [string] $OutputHtml = "",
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
    [object] $Default = $null
  )

  if ($null -eq $Object) { return $Default }
  foreach ($name in $Names) {
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $property = $Object.PSObject.Properties[$name]
    if ($property -and $null -ne $property.Value) { return $property.Value }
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

function ConvertTo-HtmlText {
  param([object] $Value)
  return [System.Net.WebUtility]::HtmlEncode([string]$Value)
}

function Read-JsonFile {
  param([string] $Path)
  if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { return $null }
}

function Get-DateFromName {
  param([string] $Name)
  if ($Name -match "(\d{4}-\d{2}-\d{2})") {
    try { return [datetime]::ParseExact($Matches[1], "yyyy-MM-dd", $null) } catch { return $null }
  }
  return $null
}

function Get-ArtifactPath {
  param(
    [string] $Directory,
    [string] $FileName
  )

  $path = Join-Path -Path $Directory -ChildPath $FileName
  if (Test-Path -LiteralPath $path -PathType Leaf) { return $path }
  return ""
}

function New-LinkObject {
  param(
    [string] $Label,
    [string] $Path,
    [string] $BaseDirectory
  )

  if (-not $Path -or -not (Test-Path -LiteralPath $Path)) {
    return [pscustomobject][ordered]@{ label = $Label; exists = $false; path = ""; href = "" }
  }

  $href = ""
  try {
    $base = [System.IO.Path]::GetFullPath($BaseDirectory)
    $full = [System.IO.Path]::GetFullPath($Path)
    if (-not $base.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
      $base = $base + [System.IO.Path]::DirectorySeparatorChar
    }
    $baseUri = New-Object System.Uri($base)
    $fullUri = New-Object System.Uri($full)
    $href = $baseUri.MakeRelativeUri($fullUri).ToString() -replace "\\", "/"
  }
  catch {
    $href = $Path -replace "\\", "/"
  }

  return [pscustomobject][ordered]@{ label = $Label; exists = $true; path = $Path; href = $href }
}

function Get-RunRecord {
  param(
    [datetime] $RunDate,
    [string] $ReportsDirectory,
    [string] $NewsArchiveDirectory
  )

  $dateStamp = $RunDate.ToString("yyyy-MM-dd")
  $qualityPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "report_quality_score_$dateStamp.json"
  $runHealthPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "run_health_summary_$dateStamp.json"
  $sourceHealthPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "source_health_$dateStamp.json"
  $failureDoctorPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "failure_doctor_$dateStamp.json"
  $pdfPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "daily_news_report_$dateStamp.pdf"
  $dashboardPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "quality_dashboard_$dateStamp.html"
  $runHealthTextPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "run_health_summary_$dateStamp.txt"
  $sourceHealthHtmlPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "source_health_$dateStamp.html"
  $failureDoctorTextPath = Get-ArtifactPath -Directory $ReportsDirectory -FileName "failure_doctor_$dateStamp.txt"

  $archiveDirectory = Join-Path -Path $NewsArchiveDirectory -ChildPath $dateStamp
  $archiveManifest = Join-Path -Path $archiveDirectory -ChildPath "news_archive_manifest.json"
  $archivePath = if (Test-Path -LiteralPath $archiveManifest -PathType Leaf) { $archiveManifest } elseif (Test-Path -LiteralPath $archiveDirectory -PathType Container) { $archiveDirectory } else { "" }

  $quality = Read-JsonFile -Path $qualityPath
  $runHealth = Read-JsonFile -Path $runHealthPath
  $sourceHealth = Read-JsonFile -Path $sourceHealthPath
  $failureDoctor = Read-JsonFile -Path $failureDoctorPath
  $sourceSummary = Get-ObjectValue -Object $sourceHealth -Names @("summary")
  $runStatus = Get-ObjectValue -Object $runHealth -Names @("status")
  $qualityInputs = Get-ObjectValue -Object $quality -Names @("inputs")
  $mostLikelyIssue = Get-ObjectValue -Object $failureDoctor -Names @("most_likely_issue")

  $score = [double](Get-ObjectNumber -Object $quality -Names @("overall_score", "quality_score") -Default (Get-ObjectNumber -Object $runHealth -Names @("quality_score")))
  $label = [string](Get-ObjectValue -Object $quality -Names @("label") -Default (Get-ObjectValue -Object $runHealth -Names @("quality_label") -Default ""))

  $missing = New-Object System.Collections.Generic.List[string]
  foreach ($pair in @(
    @("PDF", $pdfPath),
    @("Quality score", $qualityPath),
    @("Quality dashboard", $dashboardPath),
    @("Run health", $runHealthPath),
    @("Source health", $sourceHealthPath),
    @("Failure Doctor", $failureDoctorPath),
    @("NewsArchive", $archivePath)
  )) {
    if (-not $pair[1]) { $missing.Add([string]$pair[0]) }
  }

  return [pscustomobject][ordered]@{
    report_date = $dateStamp
    generated_at = [string](Get-ObjectValue -Object $quality -Names @("generated_at") -Default (Get-ObjectValue -Object $runHealth -Names @("generated_at") -Default ""))
    score = $score
    label = $label
    top_story_count = [int](Get-ObjectNumber -Object $qualityInputs -Names @("top_story_count"))
    evidence_utilization_rate = [double](Get-ObjectNumber -Object $qualityInputs -Names @("evidence_utilization_rate"))
    source_health_score = [double](Get-ObjectNumber -Object $sourceSummary -Names @("average_health_score"))
    source_health_status = if ($sourceSummary) { "Healthy: $([int](Get-ObjectNumber -Object $sourceSummary -Names @('healthy_count'))), Degraded: $([int](Get-ObjectNumber -Object $sourceSummary -Names @('degraded_count'))), Failing: $([int](Get-ObjectNumber -Object $sourceSummary -Names @('failing_count')))" } else { "" }
    newsapi_status = [string](Get-ObjectValue -Object $runStatus -Names @("newsapi") -Default "")
    ollama_output = [string](Get-ObjectValue -Object $runStatus -Names @("ollama_output") -Default "")
    main_watch_item = [string](Get-ObjectValue -Object $runHealth -Names @("main_watch_item") -Default "")
    failure_doctor_issue = [string](Get-ObjectValue -Object $mostLikelyIssue -Names @("title") -Default "")
    missing_artifacts = @($missing.ToArray())
    links = [pscustomobject][ordered]@{
      pdf = New-LinkObject -Label "PDF" -Path $pdfPath -BaseDirectory $ReportsDirectory
      quality_dashboard = New-LinkObject -Label "Quality Dashboard" -Path $dashboardPath -BaseDirectory $ReportsDirectory
      run_health = New-LinkObject -Label "Run Health" -Path $runHealthTextPath -BaseDirectory $ReportsDirectory
      source_health = New-LinkObject -Label "Source Health" -Path $sourceHealthHtmlPath -BaseDirectory $ReportsDirectory
      failure_doctor = New-LinkObject -Label "Failure Doctor" -Path $failureDoctorTextPath -BaseDirectory $ReportsDirectory
      archive = New-LinkObject -Label "Archive" -Path $archivePath -BaseDirectory $ReportsDirectory
      quality_json = New-LinkObject -Label "Quality JSON" -Path $qualityPath -BaseDirectory $ReportsDirectory
    }
  }
}

function New-ArtifactCell {
  param(
    [object] $Link,
    [string] $Text = "Open"
  )

  if ($null -eq $Link -or -not [bool](Get-ObjectValue -Object $Link -Names @("exists") -Default $false)) {
    return "<span class='missing'>Missing</span>"
  }
  $href = ConvertTo-HtmlText (Get-ObjectValue -Object $Link -Names @("href") -Default "")
  return "<a href='$href'>$Text</a>"
}

function Build-ArchiveIndexHtml {
  param([object] $Index)

  $runs = @((Get-ObjectValue -Object $Index -Names @("runs") -Default @()) | Where-Object { $null -ne $_ })
  $summary = Get-ObjectValue -Object $Index -Names @("summary")
  $rows = New-Object System.Collections.Generic.List[string]

  foreach ($run in @($runs | Sort-Object report_date -Descending)) {
    $score = if ([double]$run.score -gt 0) { [string]$run.score } else { "n/a" }
    $scoreClass = if ([double]$run.score -ge 90) { "good" } elseif ([double]$run.score -ge 80) { "warn" } elseif ([double]$run.score -gt 0) { "bad" } else { "neutral" }
    $missingText = if (@($run.missing_artifacts).Count -gt 0) { @($run.missing_artifacts) -join ", " } else { "Complete" }
    $rows.Add("<tr><td>$(ConvertTo-HtmlText $run.report_date)</td><td class='num $scoreClass'>$score</td><td>$(ConvertTo-HtmlText $run.label)</td><td class='num'>$($run.top_story_count)</td><td class='num'>$($run.evidence_utilization_rate)%</td><td>$(New-ArtifactCell -Link $run.links.pdf)</td><td>$(New-ArtifactCell -Link $run.links.quality_dashboard)</td><td>$(New-ArtifactCell -Link $run.links.source_health)</td><td>$(New-ArtifactCell -Link $run.links.failure_doctor)</td><td>$(New-ArtifactCell -Link $run.links.run_health)</td><td>$(New-ArtifactCell -Link $run.links.archive)</td><td>$(ConvertTo-HtmlText $run.failure_doctor_issue)</td><td>$(ConvertTo-HtmlText $missingText)</td></tr>")
  }
  if ($rows.Count -eq 0) { $rows.Add("<tr><td colspan='13'>No report artifacts were found.</td></tr>") }

  $updated = ConvertTo-HtmlText (Get-ObjectValue -Object $Index -Names @("generated_at") -Default "")
  $bestRun = Get-ObjectValue -Object $summary -Names @("best_run")
  $worstRun = Get-ObjectValue -Object $summary -Names @("worst_run")
  $bestText = if ($bestRun) { "$($bestRun.score) on $($bestRun.report_date)" } else { "n/a" }
  $worstText = if ($worstRun) { "$($worstRun.score) on $($worstRun.report_date)" } else { "n/a" }

  return @"
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<title>Daily Media Intelligence Archive</title>
<style>
  body { margin: 0; font-family: "Segoe UI", Arial, sans-serif; background: #f6f8fb; color: #172033; }
  main { max-width: 1320px; margin: 0 auto; padding: 28px; }
  h1 { margin: 0 0 6px; font-size: 30px; }
  .muted { color: #667085; }
  .cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px; margin: 18px 0 24px; }
  .card { background: white; border: 1px solid #dfe6ef; border-radius: 8px; padding: 15px; box-shadow: 0 1px 2px rgba(20,30,50,.05); }
  .label { color: #667085; font-size: 13px; }
  .value { font-size: 23px; font-weight: 700; margin-top: 5px; }
  table { width: 100%; border-collapse: collapse; background: white; border: 1px solid #dfe6ef; border-radius: 8px; overflow: hidden; }
  th, td { padding: 9px 10px; border-bottom: 1px solid #e8edf5; text-align: left; vertical-align: top; font-size: 13px; }
  th { background: #eef3f9; color: #344056; position: sticky; top: 0; }
  tr:last-child td { border-bottom: 0; }
  .num { text-align: right; white-space: nowrap; }
  a { color: #1d4ed8; text-decoration: none; font-weight: 600; }
  a:hover { text-decoration: underline; }
  .missing { color: #9a3412; font-weight: 600; }
  .good { color: #147a46; font-weight: 700; }
  .warn { color: #a16207; font-weight: 700; }
  .bad { color: #b42318; font-weight: 700; }
  .neutral { color: #667085; }
</style>
</head>
<body>
<main>
  <h1>Daily Media Intelligence Archive</h1>
  <div class="muted">Updated $updated. Links are generated from saved NewsReports and NewsArchive artifacts.</div>
  <section class="cards">
    <div class="card"><div class="label">Runs Indexed</div><div class="value">$($summary.run_count)</div></div>
    <div class="card"><div class="label">Average Score</div><div class="value">$($summary.average_score)</div></div>
    <div class="card"><div class="label">Best Run</div><div class="value">$(ConvertTo-HtmlText $bestText)</div></div>
    <div class="card"><div class="label">Lowest Run</div><div class="value">$(ConvertTo-HtmlText $worstText)</div></div>
    <div class="card"><div class="label">Runs 90+</div><div class="value">$($summary.runs_at_or_above_90)</div></div>
    <div class="card"><div class="label">Missing Artifact Flags</div><div class="value">$($summary.missing_artifact_flags)</div></div>
  </section>
  <table>
    <thead><tr><th>Date</th><th>Score</th><th>Label</th><th>Top</th><th>Evidence Used</th><th>PDF</th><th>Quality</th><th>Source Health</th><th>Failure Doctor</th><th>Run Health</th><th>Archive</th><th>Main Issue</th><th>Missing</th></tr></thead>
    <tbody>
      $($rows -join "`n      ")
    </tbody>
  </table>
</main>
</body>
</html>
"@
}

$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$reportsPath = if ([System.IO.Path]::IsPathRooted($ReportsDirectory)) { $ReportsDirectory } else { Join-Path -Path $scriptRoot -ChildPath $ReportsDirectory }
$archivePath = if ([System.IO.Path]::IsPathRooted($NewsArchiveDirectory)) { $NewsArchiveDirectory } else { Join-Path -Path $scriptRoot -ChildPath $NewsArchiveDirectory }
Ensure-Directory $reportsPath
if ([string]::IsNullOrWhiteSpace($OutputJson)) { $OutputJson = Join-Path -Path $reportsPath -ChildPath "report_archive_index.json" }
if ([string]::IsNullOrWhiteSpace($OutputHtml)) { $OutputHtml = Join-Path -Path $reportsPath -ChildPath "index.html" }

$dateSet = @{}
foreach ($file in @(Get-ChildItem -LiteralPath $reportsPath -File -ErrorAction SilentlyContinue)) {
  $date = Get-DateFromName -Name $file.Name
  if ($date) { $dateSet[$date.ToString("yyyy-MM-dd")] = $date }
}
if (Test-Path -LiteralPath $archivePath -PathType Container) {
  foreach ($folder in @(Get-ChildItem -LiteralPath $archivePath -Directory -ErrorAction SilentlyContinue)) {
    $date = Get-DateFromName -Name $folder.Name
    if ($date) { $dateSet[$date.ToString("yyyy-MM-dd")] = $date }
  }
}

$cutoff = if ($LookbackDays -gt 0) { (Get-Date).Date.AddDays(-1 * $LookbackDays) } else { [datetime]::MinValue }
$runs = @(
  foreach ($date in @($dateSet.Values | Sort-Object -Descending)) {
    if ($date -lt $cutoff) { continue }
    Get-RunRecord -RunDate $date -ReportsDirectory $reportsPath -NewsArchiveDirectory $archivePath
  }
)
if ($MaxRuns -gt 0 -and $runs.Count -gt $MaxRuns) { $runs = @($runs | Sort-Object report_date -Descending | Select-Object -First $MaxRuns) }
$scoreRuns = @($runs | Where-Object { [double]$_.score -gt 0 })
$averageScore = if ($scoreRuns.Count -gt 0) { [Math]::Round((@($scoreRuns | ForEach-Object { [double]$_.score }) | Measure-Object -Average).Average, 1) } else { 0.0 }
$bestRun = if ($scoreRuns.Count -gt 0) { @($scoreRuns | Sort-Object score -Descending | Select-Object -First 1)[0] } else { $null }
$worstRun = if ($scoreRuns.Count -gt 0) { @($scoreRuns | Sort-Object score | Select-Object -First 1)[0] } else { $null }
$missingFlags = (@($runs | ForEach-Object { @($_.missing_artifacts).Count }) | Measure-Object -Sum).Sum
if ($null -eq $missingFlags) { $missingFlags = 0 }

$index = [pscustomobject][ordered]@{
  generated_at = (Get-Date).ToString("o")
  reports_directory = $reportsPath
  news_archive_directory = $archivePath
  summary = [pscustomobject][ordered]@{
    run_count = @($runs).Count
    average_score = $averageScore
    best_run = $bestRun
    worst_run = $worstRun
    runs_at_or_above_90 = @($scoreRuns | Where-Object { [double]$_.score -ge 90 }).Count
    runs_below_80 = @($scoreRuns | Where-Object { [double]$_.score -lt 80 }).Count
    missing_artifact_flags = [int]$missingFlags
  }
  runs = @($runs | Sort-Object report_date -Descending)
}

$index | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $OutputJson -Encoding UTF8
Build-ArchiveIndexHtml -Index $index | Set-Content -LiteralPath $OutputHtml -Encoding UTF8

if (-not $Quiet) {
  Write-Host "Report archive index: $OutputHtml"
  Write-Host "Report archive index JSON: $OutputJson"
  Write-Host "Runs indexed: $($index.summary.run_count); average score: $($index.summary.average_score)"
}
