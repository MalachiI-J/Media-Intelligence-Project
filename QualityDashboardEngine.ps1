<#
Quality Dashboard Engine

This module renders the HTML quality dashboard for a completed Daily Media Intelligence run.
It is intentionally presentation-focused: it reads already-decided pipeline state, formats
that state into tables, and writes the dashboard file. It must not make new classification,
lane, narrative, or evidence-promotion decisions.

Keeping this separate from daily_free_news.ps1 makes the large daily orchestrator easier to
read while preserving the same one-command workflow.
#>
# Clean table cell text for Markdown tables by collapsing whitespace and escaping pipes.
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

# HTML-encode dashboard text so titles, notes, and warnings render safely in the browser.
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

# Normalize numeric dashboard values so empty inputs appear as 0 and decimals stay readable.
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

# Render a small HTML table from objects. The caller decides which columns are shown.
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

# Build the quality dashboard HTML from the same final state used by the report.
# This renderer summarizes quality score components, narrative integrity, evidence routing,
# classification/lane audits, source coverage, and final warnings for quick debugging.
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
      $(New-DashboardTable -Headers @("Article", "Final Category", "Downstream Category", "Report Category", "Dashboard Category", "Utilization Category", "Category Gate", "Authority Applied", "Match") -Rows $classificationConsistencyDashboardRows)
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