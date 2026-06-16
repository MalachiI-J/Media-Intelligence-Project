<#
Final State Engine

Builds the final narrative, lane, promotion, and report-state authority objects that all downstream surfaces should read from.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-ArticleAuthorityId {
  param(
    [AllowNull()][object] $Record,
    [AllowNull()][string] $Title = "",
    [AllowNull()][string] $Source = ""
  )

  if ([string]::IsNullOrWhiteSpace($Title) -and $null -ne $Record) { $Title = Get-RecordDisplayTitle -Record $Record }
  if ([string]::IsNullOrWhiteSpace($Source) -and $null -ne $Record) { $Source = Get-RecordDisplaySource -Record $Record }
  $url = if ($null -ne $Record) { [string](Get-ObjectValue -Object $Record -Name "url") } else { "" }
  if ([string]::IsNullOrWhiteSpace($url) -and $null -ne $Record) { $url = [string](Get-ObjectValue -Object $Record -Name "link") }
  $basis = "$Source $Title $url"
  $id = Get-NormalizedRecordTitleKey -Title $basis
  if ([string]::IsNullOrWhiteSpace($id)) { $id = Get-NormalizedRecordTitleKey -Title "$Source $Title" }
  if ([string]::IsNullOrWhiteSpace($id)) { $id = "article-unknown" }
  return $id
}

function New-FinalLaneAssignmentRows {
  param(
    [AllowNull()][object] $AnalysisJson,
    [AllowNull()][object] $FinalNarrativeState,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $topNarrativeIds = @{}
  foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "top_story_narratives") | Where-Object { $null -ne $_ })) {
    $storyName = Get-NarrativeTitle -Narrative $story
    $storyId = Get-NormalizedRecordTitleKey -Title $storyName
    if ($storyId) { $topNarrativeIds[$storyId] = $true }
  }
  $topStoryCount = $topNarrativeIds.Count
  $strengthByNarrative = @{}
  foreach ($row in @($NarrativeValidationReconciliationRows)) {
    $name = [string](Get-ObjectValue -Object $row -Name "candidate_narrative")
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $name
    if (-not $key) { $key = Get-NormalizedClassificationLabel -Category $name }
    if ($key) { $strengthByNarrative[$key] = $row }
  }

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($EvidenceUtilizationRows)) {
    $title = [string](Get-ObjectValue -Object $row -Name "article_title")
    $source = [string](Get-ObjectValue -Object $row -Name "source")
    $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "candidate_narrative")
    $narrativeId = Get-NormalizedRecordTitleKey -Title $candidateNarrative
    if ([string]::IsNullOrWhiteSpace($narrativeId)) { $narrativeId = Get-NormalizedClassificationLabel -Category $candidateNarrative }
    $rawLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    $finalDecision = [string](Get-ObjectValue -Object $row -Name "final_decision")
    $usedInReport = [bool](Get-ObjectValue -Object $row -Name "used_in_report")
    $canonicalLane = ConvertTo-CanonicalNarrativeLane $rawLane
    if ([string]::IsNullOrWhiteSpace($canonicalLane)) { $canonicalLane = "Orphan Monitoring" }
    if ($finalDecision -match "(?i)^Rejected" -or $rawLane -eq "Rejected") {
      $canonicalLane = "Rejected"
      $usedInReport = $false
    }
    elseif ($topStoryCount -eq 0 -and $canonicalLane -eq "Top Story") {
      $canonicalLane = "Orphan Monitoring"
      $usedInReport = $false
    }
    $articleLane = [string](Get-ObjectValue -Object $row -Name "article_lane")
    if ([string]::IsNullOrWhiteSpace($articleLane) -or (Get-AllowedArticleLanes) -notcontains $articleLane) {
      $articleLane = Get-ArticleLaneFromFinalLane -Lane $rawLane -Decision $finalDecision
    }
    if ($canonicalLane -eq "Top Story") { $articleLane = "Core Evidence" }
    elseif ($canonicalLane -eq "Supporting Narrative" -or $rawLane -eq "Supporting Evidence") { $articleLane = "Supporting Evidence" }
    elseif ($canonicalLane -eq "Rejected") { $articleLane = "Rejected" }
    elseif ($topStoryCount -eq 0 -and $articleLane -eq "Core Evidence") { $articleLane = "Orphan Monitoring" }
    if ($usedInReport -and $canonicalLane -eq "Orphan Monitoring" -and $articleLane -eq "Supporting Evidence") { $canonicalLane = "Supporting Narrative" }
    $strengthRow = if ($narrativeId -and $strengthByNarrative.ContainsKey($narrativeId)) { $strengthByNarrative[$narrativeId] } else { $null }
    $strengthScore = if ($strengthRow) { Get-ObjectValue -Object $strengthRow -Name "narrative_strength_score" } else { "" }
    $promotionReason = if ($strengthRow) { Get-ObjectValue -Object $strengthRow -Name "final_reason" } else { Get-ObjectValue -Object $row -Name "lane_reason" }
    $rows.Add([pscustomobject][ordered]@{
        article_id = Get-ArticleAuthorityId -Title $title -Source $source
        title = $title
        source = $source
        narrative_id = $narrativeId
        narrative = $candidateNarrative
        final_lane = $canonicalLane
        article_lane = $articleLane
        narrative_lane = $canonicalLane
        strength_score = $strengthScore
        promotion_reason = $promotionReason
        used_in_report = [bool]$usedInReport
      })
  }
  return @($rows.ToArray())
}

function New-LaneAssignmentConsistencyRows {
  param([object[]] $FinalLaneAssignmentRows = @())

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($FinalLaneAssignmentRows)) {
    $finalLane = [string](Get-ObjectValue -Object $row -Name "final_lane")
    $rows.Add([pscustomobject][ordered]@{
        "Article/Narrative" = if (Get-ObjectValue -Object $row -Name "title") { Get-ObjectValue -Object $row -Name "title" } else { Get-ObjectValue -Object $row -Name "narrative" }
        "Final Lane" = $finalLane
        "Report Lane" = $finalLane
        "Dashboard Lane" = $finalLane
        "Utilization Lane" = $finalLane
        Match = [bool]((Get-AllowedNarrativeLanes) -contains $finalLane)
      })
  }
  return @($rows.ToArray())
}

function New-PromotionDecisionAuditRows {
  param([object[]] $NarrativeValidationReconciliationRows = @())

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($NarrativeValidationReconciliationRows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("narrative_strength_score")) }; Descending = $true })) {
    $rows.Add([pscustomobject][ordered]@{
        Narrative = Get-ObjectValue -Object $row -Name "candidate_narrative"
        Strength = Get-ObjectValue -Object $row -Name "narrative_strength_score"
        "Chosen Lane" = ConvertTo-CanonicalNarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_validation_lane"))
        "Why Promoted / Demoted" = Get-ObjectValue -Object $row -Name "final_reason"
      })
  }
  return @($rows.ToArray())
}

function Get-AllowedNarrativeLanes {
  return @("Top Story", "Supporting Narrative", "Supporting Evidence", "Emerging Signal", "Watchlist", "Orphan Monitoring", "Rejected")
}

function Get-AllowedArticleLanes {
  return @("Core Evidence", "Supporting Evidence", "Emerging Signal", "Watchlist", "Orphan Monitoring", "Rejected")
}

# Build the canonical final narrative/evidence state used by report, dashboard, and validation.
function New-FinalNarrativeState {
  param(
    [object] $AnalysisJson,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $topStories = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") -DefaultLane "Top Story")
  if ($topStories.Count -eq 0) { $topStories = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories") -DefaultLane "Top Story") }
  $supportingNarratives = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") -DefaultLane "Supporting Narrative")
  $emergingSignals = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $summary -Name "emerging_signals") -DefaultLane "Emerging Signal")
  $rejectedStories = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories") -DefaultLane "Rejected")
  if ($EvidenceUtilizationRows.Count -eq 0) { $EvidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ }) }
  $evidenceSummary = Get-EvidenceUtilizationSummary -Rows @($EvidenceUtilizationRows)
  $laneCounts = [ordered]@{
    top_story = $topStories.Count
    supporting_narrative = $supportingNarratives.Count
    supporting_evidence = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" }).Count
    emerging_signal = $emergingSignals.Count
    watchlist = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Watchlist" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" }).Count
    orphan_monitoring = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Orphan Monitoring" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" }).Count
    rejected = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Rejected" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Rejected" }).Count
  }

  return [pscustomobject][ordered]@{
    generated_at = (Get-Date).ToString("o")
    allowed_narrative_lanes = @(Get-AllowedNarrativeLanes)
    top_story_narratives = @($topStories)
    supporting_narratives = @($supportingNarratives)
    supporting_evidence = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" })
    emerging_signals = @($emergingSignals)
    watchlist = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Watchlist" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" })
    orphan_monitoring = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Orphan Monitoring" -or (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" })
    rejected = @($rejectedStories)
    evidence_utilization = $evidenceSummary
    evidence_utilization_rows = @($EvidenceUtilizationRows)
    narrative_validation_reconciliation = @($NarrativeValidationReconciliationRows)
    lane_counts = [pscustomobject]$laneCounts
  }
}

# Build the final report-state summary consumed by dashboard scoring and run-health output.
function New-FinalReportState {
  param(
    [object] $AnalysisJson,
    [object[]] $AppendixRows,
    [AllowNull()][object] $FinalReportStats,
    [AllowNull()][object] $ReportQualityScore,
    [AllowNull()][object] $PipelineConsistencyCheck,
    [AllowNull()][object] $IntegrityValidation,
    [object[]] $ArticleDispositionRows = @(),
    [object[]] $NarrativeCandidateRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $appendixRecords = @(
    foreach ($row in @($AppendixRows)) {
      [pscustomobject][ordered]@{
        title = Get-RecordDisplayTitle -Record $row
        source = Get-RecordDisplaySource -Record $row
        category = Get-ObjectValue -Object $row -Name "article_category"
        relevance_score = Get-RecordRelevanceNumber -Record $row
        link = if (Get-ObjectValue -Object $row -Name "link") { Get-ObjectValue -Object $row -Name "link" } else { Get-ObjectValue -Object $row -Name "url" }
      }
    }
  )

  $boilerplateMetrics = [pscustomobject][ordered]@{
    boilerplate_flagged_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_flagged_count"))
    boilerplate_removed_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_removed_count"))
    boilerplate_remaining_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_remaining_count"))
    final_report_has_boilerplate = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "final_report_has_boilerplate") } else { $false }
  }

  $contaminationMetrics = Get-ObjectValue -Object $summary -Name "contamination_metrics"
  if ($null -eq $contaminationMetrics) {
    $contaminationMetrics = [pscustomobject][ordered]@{
      total_candidate_cluster_articles = [int](Get-ObjectNumber -Object $summary -Names @("total_candidate_cluster_articles"))
      total_rejected_cluster_articles = [int](Get-ObjectNumber -Object $summary -Names @("total_rejected_cluster_articles"))
      cluster_contamination_rate = [double](Get-ObjectNumber -Object $summary -Names @("cluster_contamination_rate"))
      formula = "total_rejected_cluster_articles / total_candidate_cluster_articles"
    }
  }

  $evidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceUtilizationRows.Count -eq 0) {
    $evidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows @($ArticleDispositionRows) -NarrativeCandidateRows @($NarrativeCandidateRows))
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
    $watchlistNarratives = @(New-EvidencePromotionWatchlist -AnalysisJson $AnalysisJson -ArticleDispositionRows @($ArticleDispositionRows) -NarrativeCandidateRows @($NarrativeCandidateRows) -EvidenceUtilizationRows @($evidenceUtilizationRows) -Limit 5)
  }
  $evidencePromotionSummary = Get-ObjectValue -Object $AnalysisJson -Name "evidence_promotion"
  if ($null -eq $evidencePromotionSummary) {
    $evidencePromotionSummary = Get-EvidencePromotionSummary -WatchlistNarratives @($watchlistNarratives) -EvidenceUtilizationRows @($evidenceUtilizationRows)
  }

  $qualityMetrics = [pscustomobject][ordered]@{
    overall_score = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "overall_score" } else { $null }
    label = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "label" } else { $null }
    quality_score_cap_reason = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "quality_score_cap_reason" } else { "" }
    classification_confidence_average = if ($ReportQualityScore) { Get-ObjectValue -Object $ReportQualityScore -Name "classification_confidence_average" } else { $null }
    top_story_count = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count
    validated_story_count = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories").Count
    rejected_story_count = @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories").Count
    zero_record_stories = [int](Get-ObjectNumber -Object $summary -Names @("zero_record_stories"))
    orphan_article_count = [int](Get-ObjectNumber -Object $summary -Names @("orphan_article_count"))
    emerging_signal_count = @(Get-ObjectValue -Object $summary -Name "emerging_signals").Count
    validated_top_story_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count
    other_notable_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count
    near_miss_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count
    rejected_after_validation_count = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Rejected" }).Count
    article_disposition_count = @($ArticleDispositionRows).Count
    narrative_candidate_count = @($NarrativeCandidateRows).Count
    retained_evidence_count = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "eligible_records"
    raw_retained_evidence_count = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "retained_records"
    used_evidence_count = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_evidence_count"
    evidence_utilization_rate = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "utilization_rate"
    used_in_validated_stories = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_validated_stories"
    used_in_other_notable = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_other_notable"
    used_in_emerging_signals = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_emerging_signals"
    used_in_near_miss_narratives = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "used_in_near_miss_narratives"
    orphan_monitoring = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "orphan_monitoring"
    rejected_after_validation = Get-ObjectValue -Object $evidenceUtilizationSummary -Name "rejected_after_validation"
    watchlist_candidate_count = Get-ObjectValue -Object $evidencePromotionSummary -Name "watchlist_candidate_count"
    near_promotion_count = Get-ObjectValue -Object $evidencePromotionSummary -Name "near_promotion_count"
    average_promotion_readiness = Get-ObjectValue -Object $evidencePromotionSummary -Name "average_promotion_readiness"
    evidence_promotion_transparency_score = Get-ObjectValue -Object $evidencePromotionSummary -Name "evidence_promotion_transparency_score"
  }

  $canonicalStories = @((Get-ObjectValue -Object $AnalysisJson -Name "canonical_stories") | Where-Object { $null -ne $_ })
  if ($canonicalStories.Count -eq 0) { $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson -ArticleDispositionRows $ArticleDispositionRows) }
  $classificationCorrections = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_corrections") | Where-Object { $null -ne $_ })
  $classificationLeakageAudit = @((Get-ObjectValue -Object $AnalysisJson -Name "classification_leakage_audit") | Where-Object { $null -ne $_ })
  if ($classificationCorrections.Count -eq 0) { $classificationCorrections = @(Get-ClassificationCorrectionRows -AnalysisJson $AnalysisJson) }
  $topicProfiles = @((Get-ObjectValue -Object $AnalysisJson -Name "topic_profiles") | Where-Object { $null -ne $_ })
  if ($topicProfiles.Count -eq 0) { $topicProfiles = @(New-TopicProfiles -AnalysisJson $AnalysisJson) }
  $candidatePromotionConsistency = Get-ObjectValue -Object $AnalysisJson -Name "candidate_promotion_consistency"

  $validationStatus = [pscustomobject][ordered]@{
    narrative_integrity_passed = if ($IntegrityValidation) { [bool](Get-ObjectValue -Object $IntegrityValidation -Name "passed") } elseif ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_passed") } else { $false }
    failures = if ($IntegrityValidation) { @(Get-ObjectValue -Object $IntegrityValidation -Name "failures") } elseif ($FinalReportStats) { @(Get-ObjectValue -Object $FinalReportStats -Name "narrative_integrity_failures") } else { @() }
    pipeline_counts_match = if ($PipelineConsistencyCheck) { [bool](Get-ObjectValue -Object $PipelineConsistencyCheck -Name "counts_match") } else { $null }
    lane_counts_match = if ($PipelineConsistencyCheck) { [bool](Get-ObjectValue -Object $PipelineConsistencyCheck -Name "lane_counts_match") } else { $null }
    pipeline_mismatches = if ($PipelineConsistencyCheck) { @(Get-ObjectValue -Object $PipelineConsistencyCheck -Name "mismatches") } else { @() }
    possible_truncation = if ($FinalReportStats) { [bool](Get-ObjectValue -Object $FinalReportStats -Name "possible_truncation") } else { $false }
  }

  $topStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") -DefaultLane "Top Story")
  if ($topStoryStateRows.Count -eq 0) { $topStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories") -DefaultLane "Top Story") }
  $otherNotableStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") -DefaultLane "Supporting Narrative")
  $emergingSignalStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $summary -Name "emerging_signals") -DefaultLane "Emerging Signal")
  $validatedStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories") -DefaultLane "")
  $rejectedStoryStateRows = @(Set-CanonicalNarrativeLaneOnRows -Rows @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories") -DefaultLane "Rejected")
  return [pscustomobject][ordered]@{
    generated_at = (Get-Date).ToString("o")
    canonical_stories = @($canonicalStories)
    top_story_narratives = @($topStoryStateRows)
    validated_stories = @($validatedStoryStateRows)
    rejected_stories = @($rejectedStoryStateRows)
    emerging_signals = @($emergingSignalStateRows)
    other_notable_developments = @($otherNotableStateRows)
    daily_change_comparison = Get-ObjectValue -Object $AnalysisJson -Name "daily_change_comparison"
    orphan_articles = @(Get-ObjectValue -Object $summary -Name "orphan_articles")
    article_dispositions = @($ArticleDispositionRows)
    narrative_candidates = @($NarrativeCandidateRows)
    narrative_validation_reconciliation = @($NarrativeValidationReconciliationRows)
    watchlist_narratives = @($watchlistNarratives)
    evidence_promotion = $evidencePromotionSummary
    evidence_utilization = $evidenceUtilizationSummary
    evidence_utilization_rows = @($evidenceUtilizationRows)
    candidate_promotion_consistency = $candidatePromotionConsistency
    classification_corrections = @($classificationCorrections)
    classification_leakage_audit = @($classificationLeakageAudit)
    topic_profiles = @($topicProfiles)
    appendix_records = @($appendixRecords)
    quality_metrics = $qualityMetrics
    boilerplate_metrics = $boilerplateMetrics
    contamination_metrics = $contaminationMetrics
    validation_status = $validationStatus
    lane_consistency_check = $laneConsistencyCheck
  }
}
