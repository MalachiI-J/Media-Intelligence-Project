<#
Run Health Engine

This module writes the short human-readable and JSON run-health summaries after a daily
run. It summarizes artifacts, scores, archive status, and operational warnings so failures
are easier to debug without opening every generated file.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
# Convert the run-health object into a short terminal/text summary.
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

# Build the run-health object from final report stats, scoring, archives, and artifact paths.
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

# Persist run-health JSON/text files and echo the concise summary to the console.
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
