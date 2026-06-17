<#
Report Quality Engine

This module owns the scoring rules for the Daily Media Intelligence quality dashboard.
It does not scrape sources, call Ollama, write PDFs, or change narrative assignments.
Instead, it reads the final pipeline state and debug artifacts, then produces one
quality-score object that the daily orchestrator can render in reports and dashboards.

Why this exists outside daily_free_news.ps1:
- The daily script remains the one-command workflow entry point.
- Quality scoring is easier to review and tune in a focused engine file.
- New contributors can inspect the dashboard score logic without reading the full scraper.
#>
# Map a numeric component score to the short status text shown in the quality dashboard.
function Get-ScoreStatus {
  param([double] $Score)

  if ($Score -ge 85) { return "Strong" }
  if ($Score -ge 70) { return "Good" }
  if ($Score -ge 55) { return "Watch" }
  return "Weak"
}

# Convert the final 0-100 quality score into the user-facing report quality label.
function Get-ReportQualityLabel {
  param([double] $Score)

  if ($Score -ge 85) { return "Strong report inputs" }
  if ($Score -ge 75) { return "Good report inputs" }
  if ($Score -ge 60) { return "Usable with caveats" }
  return "Needs review"
}

# Build the full quality-score object consumed by the dashboard, run logs, and report health files.
# The function gathers signals from the pre-AI summary, debug CSVs, final report stats,
# narrative authority output, evidence utilization, lane consistency, and classification audits.
# It intentionally returns data only; rendering stays in daily_free_news.ps1.
function New-ReportQualityScore {
  param(
    [object] $AnalysisJson,
    [string] $PreAiSummaryPath,
    [string] $QualityDebugCsvPath,
    [AllowNull()][object] $FinalReportStats
  )

  # Load the pre-AI summary and quality-debug rows when they exist; missing debug files
  # are treated as empty inputs so normal report runs are not blocked.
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
  $visibleEvidenceSourceGroups = @(
    foreach ($source in @($visibleEvidenceSources)) {
      Get-InternalSourceGroupKey -Source ([string]$source)
    }
  ) | Where-Object { $_ } | Select-Object -Unique
  $visibleEvidenceSourceGroupCount = @($visibleEvidenceSourceGroups).Count
  $sourceDiversityScore = if ($avgStorySources -ge 5 -or $visibleEvidenceSourceCount -ge 8 -or $visibleEvidenceSourceGroupCount -ge 6) {
    100.0
  }
  elseif ($avgStorySources -ge 3 -or $visibleEvidenceSourceCount -ge 5 -or $visibleEvidenceSourceGroupCount -ge 4) {
    88.0
  }
  elseif ($avgStorySources -ge 2 -or $visibleEvidenceSourceCount -ge 3 -or $visibleEvidenceSourceGroupCount -ge 3) {
    78.0
  }
  elseif ($avgStorySources -gt 0 -or $visibleEvidenceSourceCount -gt 0) {
    55.0
  }
  else {
    30.0
  }

  $avgContamination = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("cluster_contamination_rate"))
  $totalCandidateClusterArticles = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("total_candidate_cluster_articles"))
  $totalRejectedClusterArticles = [int](Get-ObjectNumber -Object $narrativeIntegrity -Names @("total_rejected_cluster_articles"))
  $smallContaminationSample = ($totalCandidateClusterArticles -gt 0 -and $totalCandidateClusterArticles -lt 8)
  $clusteringQualityScore = if ($smallContaminationSample -and $totalRejectedClusterArticles -eq 0 -and $avgContamination -le 0) { 92.0 } elseif ($smallContaminationSample -and $totalRejectedClusterArticles -le 2) { 72.0 } elseif ($avgContamination -le 5) { 100.0 } elseif ($avgContamination -le 10) { 92.0 } elseif ($avgContamination -le 15) { 86.0 } elseif ($avgContamination -le 25) { 60.0 } elseif ($avgContamination -le 50) { 30.0 } else { 5.0 }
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
  $boilerplateRemovalScore = if ($finalReportHasBoilerplate) { 0.0 } elseif ($boilerplateFlagged -gt 0 -and $boilerplateRemaining -eq 0) { 100.0 } elseif ($boilerplateFlagged -eq 0 -and $boilerplateRemaining -eq 0) { 100.0 } elseif ($boilerplateRemoved -gt 0 -and $boilerplateRemaining -gt 0) { 40.0 } else { 0.0 }

  $topicValidationScore = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("topic_validation_pass_rate"))
  if ($topicValidationScore -le 0) { $topicValidationScore = 100.0 }
  $keyDevelopmentValidationRate = [double](Get-ObjectNumber -Object $narrativeIntegrity -Names @("key_development_validation_rate"))
  if ($keyDevelopmentValidationRate -le 0) { $keyDevelopmentValidationRate = 100.0 }
  $rawKeyDevelopmentValidationRate = $keyDevelopmentValidationRate
  $finalKeyDevelopmentValidationRate = if ($FinalReportStats) { [double](Get-ObjectNumber -Object $FinalReportStats -Names @("final_key_development_validation_rate")) } else { 0.0 }
  $finalInvalidKeyDevelopmentCount = if ($FinalReportStats) { [int](Get-ObjectNumber -Object $FinalReportStats -Names @("final_invalid_key_development_count")) } else { 0 }
  $finalKeyDevelopmentCount = if ($FinalReportStats) { [int](Get-ObjectNumber -Object $FinalReportStats -Names @("final_key_development_count")) } else { 0 }
  if ($finalKeyDevelopmentCount -gt 0 -and $finalInvalidKeyDevelopmentCount -eq 0 -and $finalKeyDevelopmentValidationRate -gt $keyDevelopmentValidationRate) {
    $keyDevelopmentValidationRate = $finalKeyDevelopmentValidationRate
  }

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
  $visibleSecondaryEvidenceCount = $otherNotableRows.Count + $emergingRows.Count + $nearMissRows.Count + $supportingEvidenceRows.Count
  if ($hasStrongSecondaryEvidence -and $narrativeConfidenceScore -lt 84) {
    $narrativeConfidenceScore = 84.0
  }
  if ($visibleNarrativeCount -ge 4 -and $visibleSecondaryEvidenceCount -ge 3 -and $evidenceUtilizationRate -ge 70 -and $narrativeConfidenceScore -lt 90) {
    $narrativeConfidenceScore = 90.0
  }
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
    [pscustomobject][ordered]@{ Component = "Source Diversity"; Score = [Math]::Round($sourceDiversityScore, 1); Status = Get-ScoreStatus $sourceDiversityScore; Detail = "Average represented sources per validated top story: $([Math]::Round($avgStorySources, 1)); visible evidence sources across report lanes: $visibleEvidenceSourceCount; visible source groups: $visibleEvidenceSourceGroupCount." },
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

  # Return one authoritative quality object so every downstream surface reports the
  # same score, warnings, and supporting measurements.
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
      raw_key_development_validation_rate = $rawKeyDevelopmentValidationRate
      final_key_development_validation_rate = $finalKeyDevelopmentValidationRate
      final_key_development_count = $finalKeyDevelopmentCount
      final_invalid_key_development_count = $finalInvalidKeyDevelopmentCount
      visible_evidence_source_group_count = $visibleEvidenceSourceGroupCount
      visible_secondary_evidence_count = $visibleSecondaryEvidenceCount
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






function Get-QualityImprovementRecommendation {
  param([AllowNull()][string] $Component)

  switch -Regex ($Component) {
    "Narrative Confidence" { return "Increase validated narrative richness: promote evidence-backed secondary/emerging groups, but keep weak single-source items out of Top Story." }
    "Source Diversity" { return "Improve visible source mix: retain validated supporting evidence from additional source groups when entity/topic/frame checks pass." }
    "Clustering Quality" { return "Reduce contamination: prune mismatched supporting articles before narrative assembly and review cluster_contamination_debug when kept." }
    "Historical Baseline Strength" { return "Refresh the behavior engine after daily runs so more archived sources receive baseline confidence." }
    "Evidence Utilization" { return "Review orphan and near-miss lanes; useful retained records should become core, supporting, emerging, or near-miss evidence." }
    "Narrative Promotion" { return "Inspect candidate promotion consistency and make sure the strongest valid narrative appears in the final state." }
    "Report Completeness" { return "Inspect final_report_before_pdf and raw Ollama output for missing required sections or prompt-summary leakage." }
    default { return "Inspect this component in the quality dashboard and compare it with the relevant debug CSV for the same date." }
  }
}

function New-QualityImprovementPlanMarkdown {
  param(
    [AllowNull()][object] $ReportQualityScore,
    [AllowNull()][object] $AnalysisJson,
    [string] $DateStamp = ""
  )

  $lines = New-Object System.Collections.Generic.List[string]
  $score = [double](Get-ObjectNumber -Object $ReportQualityScore -Names @("overall_score"))
  $label = [string](Get-ObjectValue -Object $ReportQualityScore -Name "label")
  $capReason = [string](Get-ObjectValue -Object $ReportQualityScore -Name "quality_score_cap_reason")
  $inputs = Get-ObjectValue -Object $ReportQualityScore -Name "inputs"

  $lines.Add("# Quality Improvement Plan")
  $lines.Add("")
  if ($DateStamp) { $lines.Add("Date: $DateStamp") }
  $labelSuffix = if ($label) { " ($label)" } else { "" }
  $lines.Add("Current Score: $score/100$labelSuffix")
  $lines.Add("Target Score: 95/100")
  $lines.Add("")

  if ($capReason) {
    $lines.Add("## Active Score Cap")
    $lines.Add("")
    $lines.Add($capReason)
    $lines.Add("")
  }

  $lines.Add("## Fastest Path To 95")
  $lines.Add("")
  $keyRate = [double](Get-ObjectNumber -Object $inputs -Names @("key_development_validation_rate"))
  $finalKeyRate = [double](Get-ObjectNumber -Object $inputs -Names @("final_key_development_validation_rate"))
  $contamination = [double](Get-ObjectNumber -Object $inputs -Names @("cluster_contamination_rate"))
  $visibleGroups = [int](Get-ObjectNumber -Object $inputs -Names @("visible_evidence_source_group_count"))
  $visibleSecondary = [int](Get-ObjectNumber -Object $inputs -Names @("visible_secondary_evidence_count"))
  $baselineRows = [int](Get-ObjectNumber -Object $inputs -Names @("historical_baseline_rows"))
  $topStoryCount = [int](Get-ObjectNumber -Object $inputs -Names @("top_story_count"))

  if ($keyRate -lt 95) { $lines.Add("- Raise key-development validation from $keyRate% to 95%+: keep final bullets sourced only from validated supporting articles. Final repaired rate: $finalKeyRate%.") }
  if ($contamination -gt 15) { $lines.Add("- Reduce cluster contamination from $contamination% to 15% or lower by pruning entity/topic/frame mismatches before scoring.") }
  if ($visibleGroups -lt 4) { $lines.Add("- Increase visible source-group coverage from $visibleGroups to at least 4 by retaining valid supporting or emerging evidence from underrepresented groups.") }
  if ($topStoryCount -lt 2 -and $visibleSecondary -lt 3) { $lines.Add("- Add narrative richness safely: keep strict Top Story gates, but surface more validated secondary/emerging evidence.") }
  if ($baselineRows -lt 5) { $lines.Add("- Refresh behavior baselines after daily runs; only $baselineRows historical source baseline row(s) were available.") }
  if ($lines[$lines.Count - 1] -eq "") { $lines.Add("- No obvious blocker was detected; compare the component table below for the lowest remaining scores.") }
  $lines.Add("")

  $lines.Add("## Lowest Components")
  $lines.Add("")
  $lines.Add("| Component | Score | Status | Recommended Action |")
  $lines.Add("| --- | ---: | --- | --- |")
  foreach ($component in @((Get-ObjectValue -Object $ReportQualityScore -Name "component_scores") | Sort-Object Score | Select-Object -First 6)) {
    $name = [string](Get-ObjectValue -Object $component -Name "Component")
    $componentScore = [double](Get-ObjectNumber -Object $component -Names @("Score"))
    $status = [string](Get-ObjectValue -Object $component -Name "Status")
    $recommendation = Get-QualityImprovementRecommendation -Component $name
    $lines.Add("| $name | $componentScore | $status | $recommendation |")
  }
  $lines.Add("")

  $warnings = @((Get-ObjectValue -Object $ReportQualityScore -Name "warnings") | Where-Object { $_ })
  if ($warnings.Count -gt 0) {
    $lines.Add("## Warnings")
    $lines.Add("")
    foreach ($warning in @($warnings)) { $lines.Add("- $warning") }
    $lines.Add("")
  }

  $lines.Add("## Key Metrics")
  $lines.Add("")
  $lines.Add("| Metric | Value | 95+ Target |")
  $lines.Add("| --- | ---: | --- |")
  $lines.Add("| Key development validation | $keyRate% | 95%+ |")
  $lines.Add("| Final repaired key-development validation | $finalKeyRate% | 100% |")
  $lines.Add("| Cluster contamination | $contamination% | 15% or lower |")
  $lines.Add("| Visible source groups | $visibleGroups | 4+ |")
  $lines.Add("| Visible secondary evidence | $visibleSecondary | 3+ when top-story count is thin |")
  $lines.Add("| Historical baseline rows | $baselineRows | grows with archive maturity |")
  $lines.Add("")
  $lines.Add("This file is deterministic. It describes observable pipeline metrics and does not loosen evidence gates or make political/ideological claims.")

  return ($lines.ToArray() -join "`n")
}