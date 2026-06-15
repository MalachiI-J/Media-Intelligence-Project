<#
Failure Doctor

Reads the latest daily report artifacts and debug files, then explains the most
likely failure or score-limiting causes in plain English. This is intentionally
rule-based so it can run after failed local-AI/report-generation attempts without
calling Ollama or scraping live sites.
#>
[CmdletBinding()]
param(
  [datetime] $ReportDate = (Get-Date).Date,
  [string] $ReportsDirectory = "NewsReports",
  [string] $WorkspaceRoot = (Get-Location).Path,
  [string] $OutputJson = "",
  [string] $OutputText = "",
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

function Read-JsonFile {
  param([string] $Path)

  if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { return $null }
}

function Read-TextFile {
  param([string] $Path)

  if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return "" }
  try { return Get-Content -LiteralPath $Path -Raw } catch { return "" }
}

function Find-Artifact {
  param(
    [string] $FileName,
    [string[]] $Folders
  )

  foreach ($folder in $Folders) {
    if ([string]::IsNullOrWhiteSpace($folder)) { continue }
    $candidate = Join-Path -Path $folder -ChildPath $FileName
    if (Test-Path -LiteralPath $candidate -PathType Leaf) { return $candidate }
  }
  return ""
}

function Find-ArtifactLike {
  param(
    [string] $Pattern,
    [string[]] $Folders
  )

  foreach ($folder in $Folders) {
    if ([string]::IsNullOrWhiteSpace($folder) -or -not (Test-Path -LiteralPath $folder)) { continue }
    $match = @(Get-ChildItem -LiteralPath $folder -File -Filter $Pattern -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1)
    if ($match.Count -gt 0) { return $match[0].FullName }
  }
  return ""
}

function Count-CsvRows {
  param([string] $Path)

  if (-not $Path -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 0 }
  try { return @(Import-Csv -LiteralPath $Path).Count } catch { return 0 }
}

function Add-Issue {
  param(
    [System.Collections.Generic.List[object]] $Issues,
    [string] $Severity,
    [string] $Title,
    [string] $Evidence,
    [string[]] $FirstChecks,
    [string] $Recommendation,
    [string] $Confidence = "Moderate"
  )

  $rank = switch ($Severity) {
    "Critical" { 4 }
    "High" { 3 }
    "Medium" { 2 }
    default { 1 }
  }

  $impactBonus = 0.0
  if ($Evidence -match "([0-9]+(?:\.[0-9]+)?)\s*/\s*100") {
    try { $impactBonus = [Math]::Max(0, 100.0 - [double]$Matches[1]) } catch { $impactBonus = 0.0 }
  }

  $Issues.Add([pscustomobject][ordered]@{
    severity = $Severity
    severity_rank = $rank
    impact_score = [Math]::Round(($rank * 100.0) + $impactBonus, 1)
    title = $Title
    evidence = $Evidence
    first_checks = @($FirstChecks | Where-Object { $_ })
    recommendation = $Recommendation
    confidence = $Confidence
  })
}

function Get-ComponentRows {
  param([object] $QualityJson)

  return @((Get-ObjectValue -Object $QualityJson -Names @("component_scores") -Default @()) | Where-Object { $null -ne $_ })
}

function Get-DebugArtifacts {
  param(
    [string] $DateStamp,
    [string[]] $Folders
  )

  $names = [ordered]@{
    raw_ollama_output = "raw_ollama_output_$DateStamp.md"
    ai_prompt = "ai_prompt_final_$DateStamp.txt"
    ai_input = "ai_input_final_$DateStamp.json"
    final_report_before_pdf = "final_report_before_pdf_$DateStamp.md"
    final_report_stats = "final_report_stats_$DateStamp.json"
    final_state_validation = "final_state_validation_debug_$DateStamp.csv"
    candidate_promotion = "candidate_promotion_consistency_$DateStamp.json"
    narrative_promotion = "final_narrative_promotion_$DateStamp.json"
    narrative_state = "final_narrative_state_$DateStamp.json"
    classification = "final_article_classification_$DateStamp.json"
    lane_assignment = "final_lane_assignment_$DateStamp.json"
    evidence_utilization = "evidence_utilization_debug_$DateStamp.csv"
    narrative_integrity = "narrative_integrity_debug_$DateStamp.csv"
    candidate_narratives = "candidate_narratives_debug_$DateStamp.csv"
    key_development = "key_development_debug_$DateStamp.csv"
    classification_leakage = "classification_leakage_debug_$DateStamp.csv"
    cluster_contamination = "cluster_contamination_debug_$DateStamp.csv"
    quality_debug = "quality_debug_$DateStamp.csv"
  }

  $artifacts = [ordered]@{}
  foreach ($key in $names.Keys) {
    $artifacts[$key] = Find-Artifact -FileName $names[$key] -Folders $Folders
  }
  return [pscustomobject]$artifacts
}

function New-DoctorLines {
  param([object] $Diagnosis)

  $lines = New-Object System.Collections.Generic.List[string]
  $latest = Get-ObjectValue -Object $Diagnosis -Names @("most_likely_issue")
  $issues = @((Get-ObjectValue -Object $Diagnosis -Names @("issues") -Default @()) | Where-Object { $null -ne $_ })
  $artifacts = Get-ObjectValue -Object $Diagnosis -Names @("artifacts")

  $lines.Add("FAILURE DOCTOR")
  $lines.Add("")
  $lines.Add("Report Date: $([string](Get-ObjectValue -Object $Diagnosis -Names @('report_date')))" )
  $lines.Add("Run Status: $([string](Get-ObjectValue -Object $Diagnosis -Names @('run_status')))" )
  $lines.Add("Quality Score: $([string](Get-ObjectValue -Object $Diagnosis -Names @('quality_score')))" )
  $lines.Add("")

  if ($latest) {
    $lines.Add("Most Likely Issue:")
    $lines.Add("[$($latest.severity)] $($latest.title)")
    $lines.Add("Evidence: $($latest.evidence)")
    $lines.Add("Recommendation: $($latest.recommendation)")
    if (@($latest.first_checks).Count -gt 0) {
      $lines.Add("")
      $lines.Add("First Checks:")
      foreach ($check in @($latest.first_checks)) { $lines.Add("- $check") }
    }
  }
  else {
    $lines.Add("Most Likely Issue:")
    $lines.Add("No major failure pattern was detected from available artifacts.")
  }

  $lines.Add("")
  $lines.Add("Other Findings:")
  foreach ($issue in @($issues | Select-Object -Skip 1 -First 8)) {
    $lines.Add("- [$($issue.severity)] $($issue.title): $($issue.evidence)")
  }
  if ($issues.Count -le 1) { $lines.Add("- None detected.") }

  $lines.Add("")
  $lines.Add("Useful Artifacts:")
  foreach ($property in @($artifacts.PSObject.Properties | Where-Object { $_.Value })) {
    $lines.Add("- $($property.Name): $($property.Value)")
  }

  return @($lines.ToArray())
}

$dateStamp = $ReportDate.ToString("yyyy-MM-dd")
$reportsPath = if ([System.IO.Path]::IsPathRooted($ReportsDirectory)) { $ReportsDirectory } else { Join-Path -Path $WorkspaceRoot -ChildPath $ReportsDirectory }
Ensure-Directory $reportsPath
if ([string]::IsNullOrWhiteSpace($OutputJson)) { $OutputJson = Join-Path -Path $reportsPath -ChildPath "failure_doctor_$dateStamp.json" }
if ([string]::IsNullOrWhiteSpace($OutputText)) { $OutputText = Join-Path -Path $reportsPath -ChildPath "failure_doctor_$dateStamp.txt" }

$searchFolders = @($reportsPath, $WorkspaceRoot) | Select-Object -Unique
$qualityPath = Find-Artifact -FileName "report_quality_score_$dateStamp.json" -Folders $searchFolders
$healthPath = Find-Artifact -FileName "run_health_summary_$dateStamp.json" -Folders $searchFolders
$sourceHealthPath = Find-Artifact -FileName "source_health_$dateStamp.json" -Folders $searchFolders
$trendsPath = Find-Artifact -FileName "run_quality_trends.json" -Folders $searchFolders
$pdfPath = Find-Artifact -FileName "daily_news_report_$dateStamp.pdf" -Folders $searchFolders
$dashboardPath = Find-Artifact -FileName "quality_dashboard_$dateStamp.html" -Folders $searchFolders
$debug = Get-DebugArtifacts -DateStamp $dateStamp -Folders $searchFolders

$quality = Read-JsonFile -Path $qualityPath
$health = Read-JsonFile -Path $healthPath
$sourceHealth = Read-JsonFile -Path $sourceHealthPath
$trends = Read-JsonFile -Path $trendsPath
$finalStats = Read-JsonFile -Path (Get-ObjectValue -Object $debug -Names @("final_report_stats") -Default "")
$candidatePromotionText = Read-TextFile -Path (Get-ObjectValue -Object $debug -Names @("candidate_promotion") -Default "")
$rawOllama = Read-TextFile -Path (Get-ObjectValue -Object $debug -Names @("raw_ollama_output") -Default "")
$finalMarkdown = Read-TextFile -Path (Get-ObjectValue -Object $debug -Names @("final_report_before_pdf") -Default "")

$issues = New-Object System.Collections.Generic.List[object]
$qualityInputs = Get-ObjectValue -Object $quality -Names @("inputs")
$healthStatus = Get-ObjectValue -Object $health -Names @("status")
$healthInputs = Get-ObjectValue -Object $health -Names @("inputs")
$sourceSummary = Get-ObjectValue -Object $sourceHealth -Names @("summary")

$qualityScore = if ($quality) { [double](Get-ObjectNumber -Object $quality -Names @("overall_score", "quality_score")) } elseif ($health) { [double](Get-ObjectNumber -Object $health -Names @("quality_score")) } else { 0.0 }
$reportCreated = if ($pdfPath) { $true } else { $false }
$runStatus = if ($reportCreated) { "Report PDF found" } else { "Report PDF missing or workflow failed before PDF conversion" }

if (-not $reportCreated) {
  Add-Issue -Issues $issues -Severity "Critical" -Title "Final PDF was not created" -Evidence "No daily_news_report_$dateStamp.pdf was found in $reportsPath or $WorkspaceRoot." -FirstChecks @($debug.final_report_stats, $debug.final_state_validation, $debug.raw_ollama_output, $qualityPath) -Recommendation "Inspect final validation/debug artifacts first, then rerun only after the validation error is understood." -Confidence "High"
}

if (-not $quality) {
  Add-Issue -Issues $issues -Severity "High" -Title "Quality score JSON is missing" -Evidence "report_quality_score_$dateStamp.json was not found." -FirstChecks @($debug.quality_debug, $debug.final_report_stats, $debug.raw_ollama_output) -Recommendation "The run likely failed before or during report-quality scoring. Inspect root debug files for the same date." -Confidence "High"
}

$capReason = [string](Get-ObjectValue -Object $quality -Names @("quality_score_cap_reason") -Default "")
if (-not [string]::IsNullOrWhiteSpace($capReason)) {
  Add-Issue -Issues $issues -Severity "High" -Title "Quality score was capped" -Evidence $capReason -FirstChecks @($debug.final_state_validation, $debug.candidate_promotion, $debug.classification_leakage, $debug.evidence_utilization) -Recommendation "Fix the cap reason before trying to raise the dashboard score; caps intentionally prevent 90+ scores." -Confidence "High"
}

if ($qualityScore -gt 0 -and $qualityScore -lt 80) {
  Add-Issue -Issues $issues -Severity "High" -Title "Report score is below usable target" -Evidence "Quality score is $qualityScore." -FirstChecks @($qualityPath, $sourceHealthPath, $debug.evidence_utilization, $debug.candidate_narratives) -Recommendation "Start with the lowest component scores and source-health failures rather than changing report wording." -Confidence "High"
}
elseif ($qualityScore -ge 80 -and $qualityScore -lt 90) {
  Add-Issue -Issues $issues -Severity "Medium" -Title "Report score is below 90 target" -Evidence "Quality score is $qualityScore." -FirstChecks @($qualityPath, $sourceHealthPath, $trendsPath) -Recommendation "Inspect watch components and recurring trend monitor recommendations." -Confidence "High"
}

foreach ($component in Get-ComponentRows -QualityJson $quality) {
  $componentName = [string](Get-ObjectValue -Object $component -Names @("Component") -Default "Unknown Component")
  $componentScore = [double](Get-ObjectNumber -Object $component -Names @("Score"))
  $status = [string](Get-ObjectValue -Object $component -Names @("Status") -Default "")
  $detail = [string](Get-ObjectValue -Object $component -Names @("Detail") -Default "")
  $componentChecks = New-Object System.Collections.Generic.List[string]
  foreach ($check in @($qualityPath, $trendsPath)) { if ($check) { $componentChecks.Add($check) } }
  switch -Regex ($componentName) {
    "Narrative Promotion" { foreach ($check in @($debug.narrative_promotion, $debug.candidate_promotion, $debug.candidate_narratives, $debug.evidence_utilization)) { if ($check) { $componentChecks.Add($check) } } }
    "Evidence" { foreach ($check in @($debug.evidence_utilization, $debug.narrative_integrity, $debug.candidate_narratives)) { if ($check) { $componentChecks.Add($check) } } }
    "Source Diversity" { foreach ($check in @($sourceHealthPath, $debug.quality_debug)) { if ($check) { $componentChecks.Add($check) } } }
    "Historical" { foreach ($check in @($trendsPath, $healthPath)) { if ($check) { $componentChecks.Add($check) } } }
    "Classification|Topic" { foreach ($check in @($debug.classification_leakage, $debug.classification, $debug.quality_debug)) { if ($check) { $componentChecks.Add($check) } } }
    "Clustering|Narrative Confidence" { foreach ($check in @($debug.narrative_integrity, $debug.candidate_narratives, $debug.cluster_contamination)) { if ($check) { $componentChecks.Add($check) } } }
    "Boilerplate" { foreach ($check in @($debug.quality_debug, $sourceHealthPath)) { if ($check) { $componentChecks.Add($check) } } }
  }
  $componentFirstChecks = @($componentChecks.ToArray() | Select-Object -Unique)
  if ($componentScore -lt 75) {
    Add-Issue -Issues $issues -Severity "High" -Title "$componentName is weak" -Evidence "$componentScore / 100. $detail" -FirstChecks $componentFirstChecks -Recommendation "Fix this component first; scores under 75 usually block a 9/10 report." -Confidence "High"
  }
  elseif ($componentScore -lt 90 -or $status -match "(?i)watch|caution") {
    Add-Issue -Issues $issues -Severity "Medium" -Title "$componentName is below 90" -Evidence "$componentScore / 100. $detail" -FirstChecks $componentFirstChecks -Recommendation "Use this as a targeted improvement area after critical failures are resolved." -Confidence "Moderate"
  }
}

$ollamaOutput = [string](Get-ObjectValue -Object $healthStatus -Names @("ollama_output") -Default "")
if ($ollamaOutput -match "(?i)fallback") {
  Add-Issue -Issues $issues -Severity "High" -Title "Local AI fallback was used" -Evidence "Run health reported Ollama output mode: $ollamaOutput." -FirstChecks @($debug.raw_ollama_output, $debug.ai_prompt, $healthPath) -Recommendation "Inspect raw Ollama output for prompt-summary behavior or malformed sections. Consider a smaller profile/model-safe prompt if it recurs." -Confidence "High"
}
elseif ($ollamaOutput -match "(?i)retry|compact") {
  Add-Issue -Issues $issues -Severity "Medium" -Title "Local AI needed a retry path" -Evidence "Run health reported Ollama output mode: $ollamaOutput." -FirstChecks @($debug.raw_ollama_output, $debug.ai_prompt, $healthPath) -Recommendation "The report recovered, but prompt/model stability is worth watching if prose quality looks thin." -Confidence "Moderate"
}

if ($rawOllama -match "(?i)the provided text appears|the document outlines|summary of the guidelines|this appears to be|prompt instructions") {
  Add-Issue -Issues $issues -Severity "High" -Title "Ollama likely summarized instructions" -Evidence "raw_ollama_output_$dateStamp.md contains prompt-summary language." -FirstChecks @($debug.raw_ollama_output, $debug.ai_prompt) -Recommendation "Use the validation-safe retry output or reduce the final prompt/input size before rerunning." -Confidence "High"
}

if ($candidatePromotionText -match "(?i)mismatch|missing|contradiction|failed") {
  Add-Issue -Issues $issues -Severity "Critical" -Title "Candidate promotion consistency issue" -Evidence "candidate_promotion_consistency_$dateStamp.json contains mismatch/failure language." -FirstChecks @($debug.candidate_promotion, $debug.narrative_promotion, $debug.narrative_state, $debug.evidence_utilization) -Recommendation "Compare promoted narrative titles/lanes against final narrative state before rerunning." -Confidence "High"
}

$evidenceUtilization = [double](Get-ObjectNumber -Object $qualityInputs -Names @("evidence_utilization_rate") -Default (Get-ObjectNumber -Object $healthInputs -Names @("evidence_utilization_rate")))
if ($evidenceUtilization -gt 0 -and $evidenceUtilization -lt 70) {
  Add-Issue -Issues $issues -Severity "High" -Title "Low evidence utilization" -Evidence "Evidence utilization is $evidenceUtilization%." -FirstChecks @($debug.evidence_utilization, $debug.candidate_narratives, $debug.narrative_integrity) -Recommendation "Look for retained records stuck as orphan/near-miss and decide whether they should be support, emerging signal, or rejected earlier." -Confidence "High"
}

$keyRate = [double](Get-ObjectNumber -Object $qualityInputs -Names @("key_development_validation_rate") -Default (Get-ObjectNumber -Object $healthInputs -Names @("key_development_validation_rate")))
if ($keyRate -gt 0 -and $keyRate -lt 85) {
  Add-Issue -Issues $issues -Severity "High" -Title "Key developments are not reliably sourced" -Evidence "Key development validation rate is $keyRate%." -FirstChecks @($debug.key_development, $debug.narrative_integrity) -Recommendation "Remove or repair unsourced key developments before PDF conversion." -Confidence "High"
}

$classificationContradictions = [int](Get-ObjectNumber -Object $qualityInputs -Names @("classification_contradiction_count"))
$classificationLeakage = [int](Get-ObjectNumber -Object $qualityInputs -Names @("classification_leakage_active_count"))
if ($classificationContradictions -gt 0 -or $classificationLeakage -gt 0) {
  Add-Issue -Issues $issues -Severity "Critical" -Title "Classification consistency failed" -Evidence "Contradictions: $classificationContradictions; active leakage: $classificationLeakage." -FirstChecks @($debug.classification_leakage, $debug.classification, $debug.quality_debug) -Recommendation "Repair final_article_classification authority before narrative/report rendering." -Confidence "High"
}

$laneCountsMatch = Get-ObjectValue -Object $qualityInputs -Names @("lane_counts_match") -Default $true
if ([string]$laneCountsMatch -match "(?i)^false$") {
  Add-Issue -Issues $issues -Severity "Critical" -Title "Lane consistency failed" -Evidence "Quality inputs report lane_counts_match = false." -FirstChecks @($debug.final_state_validation, $debug.evidence_utilization, $debug.narrative_state, $debug.lane_assignment) -Recommendation "Make dashboard/report/utilization read from the same final lane authority." -Confidence "High"
}

$sourceFailingCount = [int](Get-ObjectNumber -Object $sourceSummary -Names @("failing_count"))
$sourceAverage = [double](Get-ObjectNumber -Object $sourceSummary -Names @("average_health_score"))
if ($sourceFailingCount -gt 0) {
  Add-Issue -Issues $issues -Severity "Medium" -Title "One or more sources are failing" -Evidence "$sourceFailingCount source(s) are failing/no-output; average source health is $sourceAverage." -FirstChecks @($sourceHealthPath) -Recommendation "Open source health first. If key source groups are failing, source diversity and narrative confidence may drop even with good logic." -Confidence "High"
}
elseif ($sourceAverage -gt 0 -and $sourceAverage -lt 80) {
  Add-Issue -Issues $issues -Severity "Medium" -Title "Source health is degraded" -Evidence "Average source health is $sourceAverage." -FirstChecks @($sourceHealthPath) -Recommendation "Inspect rejection and metadata-only rates by source." -Confidence "Moderate"
}

$newsApiStatus = [string](Get-ObjectValue -Object $healthStatus -Names @("newsapi") -Default "")
if ($newsApiStatus -match "(?i)failed|no_output") {
  Add-Issue -Issues $issues -Severity "Low" -Title "NewsAPI did not contribute normally" -Evidence "NewsAPI status: $newsApiStatus." -FirstChecks @($healthPath) -Recommendation "If source breadth feels narrow, confirm NEWSAPI_KEY or intentionally run without NewsAPI." -Confidence "Moderate"
}

$finalStatsMissing = @()
foreach ($sectionName in @("has_executive_summary", "has_top_5_stories", "has_cross_source_analysis", "has_coverage_density", "has_topic_intelligence", "has_entity_intelligence", "has_appendix")) {
  $value = Get-ObjectValue -Object $finalStats -Names @($sectionName) -Default $null
  if ($null -ne $value -and [string]$value -match "(?i)^false$") { $finalStatsMissing += $sectionName }
}
if ($finalStatsMissing.Count -gt 0) {
  Add-Issue -Issues $issues -Severity "Critical" -Title "Final report is missing required sections" -Evidence "Missing/false section checks: $($finalStatsMissing -join ', ')." -FirstChecks @($debug.final_report_stats, $debug.final_report_before_pdf, $debug.raw_ollama_output) -Recommendation "Do not create the PDF until the Markdown contains all required sections." -Confidence "High"
}
if ([string](Get-ObjectValue -Object $finalStats -Names @("possible_truncation") -Default "False") -match "(?i)^true$") {
  Add-Issue -Issues $issues -Severity "High" -Title "Possible report truncation" -Evidence "final_report_stats reports possible_truncation = true." -FirstChecks @($debug.final_report_stats, $debug.raw_ollama_output, $debug.final_report_before_pdf) -Recommendation "Keep appendix/tables programmatic and reduce AI body scope if this repeats." -Confidence "High"
}

if ($finalMarkdown -match "(?i)the provided text appears|the document outlines|summary of the guidelines|this appears to be") {
  Add-Issue -Issues $issues -Severity "Critical" -Title "Prompt instructions leaked into final Markdown" -Evidence "final_report_before_pdf_$dateStamp.md contains instruction-summary language." -FirstChecks @($debug.final_report_before_pdf, $debug.raw_ollama_output, $debug.ai_prompt) -Recommendation "Use deterministic fallback/validation retry and block PDF generation for this output." -Confidence "High"
}

$validationRows = Count-CsvRows -Path (Get-ObjectValue -Object $debug -Names @("final_state_validation") -Default "")
if ($validationRows -gt 0) {
  Add-Issue -Issues $issues -Severity "High" -Title "Final state validation errors were written" -Evidence "final_state_validation_debug_$dateStamp.csv contains $validationRows row(s)." -FirstChecks @($debug.final_state_validation) -Recommendation "Open this CSV first; it should directly list authority/consistency failures." -Confidence "High"
}

if ($issues.Count -eq 0) {
  Add-Issue -Issues $issues -Severity "Low" -Title "No major failure pattern detected" -Evidence "Available artifacts look internally consistent." -FirstChecks @($qualityPath, $healthPath, $sourceHealthPath, $trendsPath) -Recommendation "If the report still looks weak, inspect the PDF content itself and source-health details rather than pipeline failure artifacts." -Confidence "Moderate"
}

$orderedIssues = @($issues.ToArray() | Sort-Object @{Expression="impact_score";Descending=$true}, @{Expression="title";Ascending=$true})
$mostLikely = $orderedIssues[0]
$artifactObject = [pscustomobject][ordered]@{
  report_pdf = $pdfPath
  quality_score = $qualityPath
  run_health = $healthPath
  source_health = $sourceHealthPath
  quality_trends = $trendsPath
  dashboard = $dashboardPath
  raw_ollama_output = $debug.raw_ollama_output
  ai_prompt = $debug.ai_prompt
  final_report_stats = $debug.final_report_stats
  final_state_validation = $debug.final_state_validation
  candidate_promotion = $debug.candidate_promotion
  evidence_utilization = $debug.evidence_utilization
  key_development = $debug.key_development
  classification_leakage = $debug.classification_leakage
  quality_debug = $debug.quality_debug
}

$diagnosis = [pscustomobject][ordered]@{
  generated_at = (Get-Date).ToString("o")
  report_date = $dateStamp
  run_status = $runStatus
  quality_score = $qualityScore
  most_likely_issue = $mostLikely
  issues = @($orderedIssues)
  artifacts = $artifactObject
  methodology_note = "Failure Doctor is a deterministic artifact scanner. It identifies likely causes from saved debug/report files and does not call AI or scrape sources."
}

$diagnosis | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $OutputJson -Encoding UTF8
$doctorLines = New-DoctorLines -Diagnosis $diagnosis
Set-Content -LiteralPath $OutputText -Value ($doctorLines -join "`n") -Encoding UTF8

if (-not $Quiet) {
  foreach ($line in $doctorLines) { Write-Host $line }
  Write-Host ""
  Write-Host "Failure Doctor JSON: $OutputJson"
  Write-Host "Failure Doctor text: $OutputText"
}
