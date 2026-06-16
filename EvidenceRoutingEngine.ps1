<#
Evidence Routing Engine

Owns article disposition, narrative candidate rows, evidence utilization, lane consistency, watchlist promotion readiness, and final evidence-routing summaries.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function New-CandidatePromotionConsistencyCheck {
  param(
    [object] $AnalysisJson,
    [AllowNull()][string] $FinalMarkdown
  )

  $candidates = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates") | Where-Object { $null -ne $_ })
  $validatedStories = @((Get-ObjectValue -Object $AnalysisJson -Name "validated_stories") | Where-Object { $null -ne $_ })
  $otherNotable = @((Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") | Where-Object { $null -ne $_ })
  $emergingSignals = @((Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals") | Where-Object { $null -ne $_ })
  if ($emergingSignals.Count -eq 0) {
    $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
    if ($summary) { $emergingSignals = @(Get-ObjectValue -Object $summary -Name "emerging_signals") }
  }

  $actualEmergingGroups = @(
    foreach ($signal in @($emergingSignals)) {
      foreach ($value in @((Get-ObjectValue -Object $signal -Name "candidate_group"), (Get-ObjectValue -Object $signal -Name "category"))) {
        if ($value) {
          $normalized = Get-NormalizedClassificationLabel -Category ([string]$value)
          if ($normalized) { $normalized }
        }
      }
    }
  ) | Select-Object -Unique
  $topCandidates = @($candidates | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -eq "Promoted to Top Story" })
  $emergingCandidates = @($candidates | Where-Object {
      [string](Get-ObjectValue -Object $_ -Name "Status") -eq "Promoted to Emerging Signal" -and
      $actualEmergingGroups -contains (Get-NormalizedClassificationLabel -Category ([string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")))
    })
  $otherCandidates = @($candidates | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -eq "Promoted to Other Notable Development" })

  $missing = New-Object System.Collections.Generic.List[string]
  $visible = New-Object System.Collections.Generic.List[string]

  foreach ($candidate in @($topCandidates)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $inState = @($validatedStories | Where-Object {
        (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name
      }).Count -gt 0
    $inMarkdown = -not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))"
    if ($inState -and $inMarkdown) { $visible.Add($name) } else { $missing.Add("Promoted Top Story missing: $name") }
  }

  foreach ($candidate in @($emergingCandidates)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $nameKey = Get-NormalizedClassificationLabel -Category $name
    $signalsForGroup = @($emergingSignals | Where-Object {
        $candidateGroup = [string](Get-ObjectValue -Object $_ -Name "candidate_group")
        $category = [string](Get-ObjectValue -Object $_ -Name "category")
        $candidateGroup -eq $name -or
        $category -eq $name -or
        (Get-NormalizedClassificationLabel -Category $candidateGroup) -eq $nameKey -or
        (Get-NormalizedClassificationLabel -Category $category) -eq $nameKey
      })
    $inMarkdown = -not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))"
    if ($signalsForGroup.Count -gt 0 -and $inMarkdown) { $visible.Add($name) } else { $missing.Add("Promoted Emerging Signal missing: $name") }
  }

  foreach ($candidate in @($otherCandidates)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $inState = @($otherNotable | Where-Object {
        (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name -or (Get-NarrativeTitle -Narrative $_) -eq $name
      }).Count -gt 0
    $inMarkdown = -not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))"
    if ($inState -and $inMarkdown) { $visible.Add($name) } else { $missing.Add("Promoted Other Notable Development missing: $name") }
  }

  $promotedTopCount = $topCandidates.Count
  $actualTopPromotedCount = @($topCandidates | Where-Object {
      $name = [string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")
      @($validatedStories | Where-Object { (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name }).Count -gt 0
    }).Count
  $promotedEmergingCount = $emergingCandidates.Count
  $actualEmergingCount = @($emergingCandidates | Where-Object {
      $name = [string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")
      $actualEmergingGroups -contains (Get-NormalizedClassificationLabel -Category $name)
    }).Count
  $promotedOtherCount = $otherCandidates.Count
  $actualOtherCount = @($otherCandidates | Where-Object {
      $name = [string](Get-ObjectValue -Object $_ -Name "Candidate Narrative")
      @($otherNotable | Where-Object { (Get-CanonicalStoryName -Story $_) -eq $name -or (Get-DisplayStoryTitle -Story $_) -eq $name -or (Get-NarrativeTitle -Narrative $_) -eq $name }).Count -gt 0
    }).Count

  if ($promotedTopCount -ne $actualTopPromotedCount) { $missing.Add("promoted_top_story_count $promotedTopCount != actual_top_story_promoted_count $actualTopPromotedCount") }
  if ($promotedEmergingCount -ne $actualEmergingCount) { $missing.Add("promoted_emerging_signal_count $promotedEmergingCount != actual_emerging_signal_count $actualEmergingCount") }
  if ($promotedOtherCount -ne $actualOtherCount) { $missing.Add("promoted_other_notable_count $promotedOtherCount != actual_other_notable_count $actualOtherCount") }

  return [pscustomobject][ordered]@{
    promoted_candidates = @($candidates | Where-Object { [string](Get-ObjectValue -Object $_ -Name "Status") -match "^Promoted" })
    visible_in_report = @($visible.ToArray() | Select-Object -Unique)
    missing_from_report = @($missing.ToArray() | Select-Object -Unique)
    promoted_top_story_count = $promotedTopCount
    actual_top_story_promoted_count = $actualTopPromotedCount
    promoted_emerging_signal_count = $promotedEmergingCount
    actual_emerging_signal_count = $actualEmergingCount
    promoted_other_notable_count = $promotedOtherCount
    actual_other_notable_count = $actualOtherCount
    counts_match = ($missing.Count -eq 0)
    validation_passed = ($missing.Count -eq 0)
  }
}

# Verify report, dashboard, utilization, and narrative authority counts all agree.
function New-PipelineConsistencyCheck {
  param(
    [object] $AnalysisJson,
    [AllowNull()][object] $FinalReportStats,
    [AllowNull()][string] $FinalMarkdown
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $jsonTop = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count
  $jsonOther = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments").Count
  $validatedCount = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories").Count
  $rejectedCount = @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories").Count
  $pdfTop = Get-TopStoryCountFromMarkdown -Markdown $FinalMarkdown
  $appendixCount = if ($FinalReportStats) { [int](Get-ObjectNumber -Object $FinalReportStats -Names @("appendix_record_count")) } else { 0 }

  $mismatches = New-Object System.Collections.Generic.List[string]
  if ($jsonTop -gt 0 -and $pdfTop -ne $jsonTop) { $mismatches.Add("PDF top story count ($pdfTop) does not match JSON top story count ($jsonTop).") }
  elseif ($pdfTop -gt 0 -and $pdfTop -ne $jsonTop) { $mismatches.Add("PDF top story count ($pdfTop) does not match JSON top story count ($jsonTop).") }
  if ($validatedCount -lt $jsonTop) { $mismatches.Add("Validated story count is lower than JSON top story count.") }
  $activeStoryNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  )
  foreach ($candidate in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates")) {
    $status = [string](Get-ObjectValue -Object $candidate -Name "Status")
    if ($status -ne "Promoted to Top Story") { continue }
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    $inValidated = @($activeStoryNames | Where-Object { $_ -eq $name }).Count -gt 0
    $inMarkdown = (-not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and $FinalMarkdown -match "(?i)$([regex]::Escape($name))")
    if (-not $inValidated -or -not $inMarkdown) {
      $mismatches.Add("Candidate promoted to Top Story is missing from final report state or Markdown: $name")
    }
  }
  $candidatePromotionConsistency = Get-ObjectValue -Object $AnalysisJson -Name "candidate_promotion_consistency"
  if ($candidatePromotionConsistency -and -not [bool](Get-ObjectValue -Object $candidatePromotionConsistency -Name "validation_passed")) {
    foreach ($missing in @((Get-ObjectValue -Object $candidatePromotionConsistency -Name "missing_from_report") | Where-Object { $_ })) {
      $mismatches.Add("Candidate promotion consistency mismatch: $missing")
    }
  }

  $laneConsistencyCheck = New-LaneConsistencyCheck -AnalysisJson $AnalysisJson
  if ($laneConsistencyCheck -and -not [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match")) {
    foreach ($missing in @((Get-ObjectValue -Object $laneConsistencyCheck -Name "mismatches") | Where-Object { $_ })) {
      $mismatches.Add("Lane consistency mismatch: $missing")
    }
  }
  return [pscustomobject][ordered]@{
    dashboard_top_stories = $jsonTop
    json_top_stories = $jsonTop
    pdf_top_stories = $pdfTop
    top_story_count = $jsonTop
    other_notable_count = $jsonOther
    validated_story_count = $validatedCount
    rejected_story_count = $rejectedCount
    zero_record_stories = [int](Get-ObjectNumber -Object $summary -Names @("zero_record_stories"))
    appendix_record_count = $appendixCount
    boilerplate_flag_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_flagged_count"))
    boilerplate_removed_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_removed_count"))
    boilerplate_remaining_count = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_remaining_count"))
    cluster_contamination_rate = [double](Get-ObjectNumber -Object $summary -Names @("cluster_contamination_rate"))
    candidate_promotion_consistency_check = (@($mismatches.ToArray() | Where-Object { $_ -match "Candidate promoted|Candidate promotion consistency" }).Count -eq 0)
    lane_counts_match = if ($laneConsistencyCheck) { [bool](Get-ObjectValue -Object $laneConsistencyCheck -Name "counts_match") } else { $true }
    lane_consistency_check = $laneConsistencyCheck
    counts_match = ($mismatches.Count -eq 0)
    mismatches = @($mismatches.ToArray())
  }
}

function Get-ArticleDispositionRows {
  param(
    [object] $AnalysisJson,
    [string] $QualityDebugCsvPath = ""
  )

  $qualityRows = @()
  if (-not [string]::IsNullOrWhiteSpace($QualityDebugCsvPath) -and (Test-Path -LiteralPath $QualityDebugCsvPath -PathType Leaf)) {
    try { $qualityRows = @(Import-Csv -LiteralPath $QualityDebugCsvPath) } catch { $qualityRows = @() }
  }
  if ($qualityRows.Count -eq 0) {
    $qualityRows = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  }

  $validatedMap = @{}
  $topEvidenceStories = @((Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") | Where-Object { $null -ne $_ })
  if ($topEvidenceStories.Count -eq 0) {
    $topEvidenceStories = @((Get-ObjectValue -Object $AnalysisJson -Name "top_stories") | Where-Object { $null -ne $_ })
  }
  foreach ($story in @($topEvidenceStories)) {
    $storyName = Get-NarrativeTitle -Narrative $story
    foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
      $key = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $support)
      if ($key) { $validatedMap[$key] = $storyName }
    }
  }

  $emergingMap = @{}
  foreach ($signal in @(Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals")) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $signal -Name "title"))
    if ($key) { $emergingMap[$key] = Get-ObjectValue -Object $signal -Name "candidate_group" }
  }

  $otherNotableMap = @{}
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
    $storyName = Get-NarrativeTitle -Narrative $story
    foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
      $key = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $support)
      if ($key) { $otherNotableMap[$key] = $storyName }
    }
  }

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $orphanMap = @{}
  foreach ($orphan in @(Get-ObjectValue -Object $summary -Name "orphan_articles")) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $orphan -Name "article_title"))
    if (-not $key) { $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $orphan -Name "Article")) }
    if ($key) { $orphanMap[$key] = $orphan }
  }

  $watchlistMap = Get-WatchlistArticleMap -WatchlistNarratives @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ })

  $rows = New-Object System.Collections.Generic.List[object]
  $seen = @{}
  $index = 1
  foreach ($row in @($qualityRows)) {
    $title = Get-RecordDisplayTitle -Record $row
    if (-not $title) { $title = Get-RowValue -Row $row -Name "title" }
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if (-not $key) { $key = "row-$index" }
    if ($seen.ContainsKey($key)) {
      $index++
      continue
    }
    $seen[$key] = $true

    $source = Get-RecordDisplaySource -Record $row
    if (-not $source) { $source = Get-RowValue -Row $row -Name "outlet" }
    $url = Get-ObjectValue -Object $row -Name "url"
    if (-not $url) { $url = Get-ObjectValue -Object $row -Name "link" }
    $published = Get-ObjectValue -Object $row -Name "published_at"
    $score = Get-RecordRelevanceNumber -Record $row
    $classification = Resolve-ClassificationConfidence -Record $row
    $category = Get-PreciseSignalCategory -Record $row
    if (-not $category -or $category -eq "General Intelligence Signal") {
      $category = [string](Get-ObjectValue -Object $row -Name "article_category")
      if (-not $category) { $category = [string](Get-ObjectValue -Object $row -Name "category_label") }
      if (-not $category) { $category = "General Intelligence Signal" }
    }
    $finalCategory = [string](Get-ObjectValue -Object $classification -Name "final_category")
    if ($finalCategory -and $finalCategory -notmatch "(?i)^Low-confidence") { $category = $finalCategory }
    $categoryConfidence = Get-ObjectNumber -Object $classification -Names @("final_confidence")
    $primaryFrame = [string](Get-ObjectValue -Object $row -Name "primary_frame")
    $entities = Get-RecordEntityText -Record $row
    if (-not $entities) { $entities = (@(Get-ObjectValue -Object $row -Name "matched_entities") | Where-Object { $_ }) -join "; " }
    $keptOrRejected = [string](Get-ObjectValue -Object $row -Name "kept_or_rejected")
    $rejectReason = [string](Get-ObjectValue -Object $row -Name "reject_reason")
    $clusterReject = [string](Get-ObjectValue -Object $row -Name "cluster_reject_reason")
    $negative = [string](Get-ObjectValue -Object $row -Name "negative_signals")
    $positive = [string](Get-ObjectValue -Object $row -Name "positive_signals")
    $usedNarrative = [string](Get-ObjectValue -Object $row -Name "used_in_narrative")
    $includedAppendix = [string](Get-ObjectValue -Object $row -Name "included_in_appendix")

    $decision = "Orphan Candidate"
    $primaryReason = "No validated narrative support"
    $secondaryReasons = New-Object System.Collections.Generic.List[string]
    if ($positive) { $secondaryReasons.Add($positive) }
    if ($negative) { $secondaryReasons.Add($negative) }
    if ($clusterReject) { $secondaryReasons.Add($clusterReject) }

    $usedValidated = $false
    $usedEmerging = $false
    $orphanCandidate = $false
    $rejected = $false
    $storyAssigned = ""
    $candidateGroup = ""
    $promoted = $false

    if (Test-PromotionMetadataLeakageTitle -Title $title -Url $url) {
      $decision = "Rejected - Metadata Page"
      $primaryReason = "Metadata/homepage/newsletter placeholder title"
      $rejected = $true
    }
    elseif ($validatedMap.ContainsKey($key)) {
      $decision = "Used in Validated Story"
      $primaryReason = "Strong entity/topic overlap"
      $secondaryReasons.Add("Validated source evidence")
      $usedValidated = $true
      $storyAssigned = [string]$validatedMap[$key]
    }
    elseif ($otherNotableMap.ContainsKey($key)) {
      $decision = "Used in Other Notable Development"
      $primaryReason = "Validated secondary narrative evidence"
      $secondaryReasons.Add("Other notable development support")
      $storyAssigned = [string]$otherNotableMap[$key]
      $promoted = $true
    }
    elseif ($emergingMap.ContainsKey($key)) {
      $decision = "Used in Emerging Signal"
      $primaryReason = "Single-source or thin-overlap signal retained for monitoring"
      $usedEmerging = $true
      $candidateGroup = [string]$emergingMap[$key]
      $promoted = $true
    }
    elseif ($orphanMap.ContainsKey($key)) {
      $orphan = $orphanMap[$key]
      $candidateGroup = [string](Get-ObjectValue -Object $orphan -Name "candidate_group")
      $promoted = [bool](Get-ObjectValue -Object $orphan -Name "promoted_true_false")
      $primaryReason = [string](Get-ObjectValue -Object $orphan -Name "reason_orphaned")
      if (-not $primaryReason) { $primaryReason = "No validated narrative support" }
      $orphanCandidate = $true
      $decision = "Orphan Candidate"
      if ($promoted) {
        $secondaryReasons.Add("Candidate signal flagged for monitoring but not present in final emerging-signal state")
      }
    }
    elseif ($keptOrRejected -match "(?i)reject") {
      $rejected = $true
      $reasonText = "$rejectReason $negative $clusterReject"
      if ($reasonText -match "(?i)low-confidence|low category") { $decision = "Rejected - Low Category Confidence"; $primaryReason = "Category confidence below threshold" }
      elseif ($reasonText -match "(?i)hard junk|sports|entertainment|celebrity|lifestyle|travel|food") { $decision = "Rejected - Hard Junk"; $primaryReason = "Low-value category matched hard-reject rules" }
      elseif ($reasonText -match "(?i)duplicate|dedupe") { $decision = "Rejected - Duplicate"; $primaryReason = "Duplicate or near-duplicate record" }
      elseif ($reasonText -match "(?i)boilerplate|cookie|subscribe|newsletter") { $decision = "Rejected - Boilerplate"; $primaryReason = "Author/site boilerplate or non-article page" }
      elseif ($reasonText -match "(?i)stale|older than") { $decision = "Rejected - Stale Article"; $primaryReason = "Older than daily report window" }
      elseif ($reasonText -match "(?i)contamination") { $decision = "Rejected - Narrative Contamination"; $primaryReason = "Failed narrative contamination rules" }
      elseif ($reasonText -match "(?i)topic|entity|mismatch") { $decision = "Rejected - Topic/Entity Mismatch"; $primaryReason = "Failed topic/entity validation" }
      elseif ($reasonText -match "(?i)overlap|source") { $decision = "Rejected - Insufficient Source Overlap"; $primaryReason = "Insufficient source overlap" }
      elseif ($score -lt 6) { $decision = "Rejected - Low Relevance"; $primaryReason = "Relevance score below threshold" }
      else { $decision = "Rejected - No Validated Narrative Support"; $primaryReason = if ($rejectReason) { $rejectReason } else { "No validated narrative support" } }
    }
    elseif ([bool](Get-ObjectValue -Object $classification -Name "excluded_true_false")) {
      $decision = "Rejected - Low Category Confidence"
      $primaryReason = [string](Get-ObjectValue -Object $classification -Name "reason")
      if (-not $primaryReason) { $primaryReason = "Category confidence below threshold" }
      $rejected = $true
    }
    elseif ($usedNarrative -match "(?i)^false$" -or $includedAppendix -match "(?i)^false$") {
      $decision = "Rejected - No Validated Narrative Support"
      $primaryReason = "Kept by pre-AI layer but not retained in final validated story state"
      $rejected = $true
    }

    $watchlistItem = $null
    if ($key -and $watchlistMap.ContainsKey($key)) { $watchlistItem = $watchlistMap[$key] }
    $watchlistScore = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "promotion_readiness_score" } else { "" }
    $watchlistBlocker = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "promotion_blocker" } else { "" }
    $watchlistNeeded = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "needed_for_promotion" } else { "" }
    $watchlistStatus = if ($null -ne $watchlistItem) { Get-ObjectValue -Object $watchlistItem -Name "status" } else { "" }

    $rows.Add([pscustomobject][ordered]@{
        article_id = $index
        title = $title
        source = $source
        source_group = Get-InternalSourceGroupKey -Source $source
        source_role = [string](Get-ObjectValue -Object $row -Name "source_role")
        access_status = [string](Get-ObjectValue -Object $row -Name "access_status")
        content_weight = Get-ObjectValue -Object $row -Name "content_weight"
        url = $url
        published_at = $published
        relevance_score = [Math]::Round($score, 2)
        category = $category
        category_confidence = $categoryConfidence
        primary_frame = $primaryFrame
        entities = $entities
        final_decision = $decision
        primary_reason = $primaryReason
        secondary_reasons = (@($secondaryReasons.ToArray()) | Where-Object { $_ } | Select-Object -Unique) -join "; "
        used_in_validated_story = [bool]$usedValidated
        used_in_emerging_signal = [bool]$usedEmerging
        orphan_candidate = [bool]$orphanCandidate
        rejected = [bool]$rejected
        rejection_reason = if ($rejected) { $primaryReason } else { "" }
        story_assigned = $storyAssigned
        candidate_group = $candidateGroup
        promoted_true_false = [bool]$promoted
        promotion_readiness_score = $watchlistScore
        promotion_blocker = $watchlistBlocker
        needed_for_promotion = $watchlistNeeded
        watchlist_candidate_true_false = [bool]($null -ne $watchlistItem)
        watchlist_status = $watchlistStatus
      })
    $index++
  }

  return @($rows.ToArray())
}

function Get-NarrativeCandidateRows {
  param(
    [object[]] $DispositionRows,
    [AllowNull()][object] $AnalysisJson = $null
  )

  $candidateRows = New-Object System.Collections.Generic.List[object]
  $hasEmergingState = ($null -ne $AnalysisJson)
  $actualEmergingGroups = @()
  $actualTopGroups = @()
  $actualOtherGroups = @()
  if ($hasEmergingState) {
    $actualTopGroups = @(@(
      foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
        $title = Get-NarrativeTitle -Narrative $story
        if ($title) { Get-NormalizedRecordTitleKey -Title $title }
      }
    ) | Select-Object -Unique)
    $actualOtherGroups = @(@(
      foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
        $title = Get-NarrativeTitle -Narrative $story
        if ($title) { Get-NormalizedRecordTitleKey -Title $title }
      }
    ) | Select-Object -Unique)
    $emergingSignals = @((Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals") | Where-Object { $null -ne $_ })
    if ($emergingSignals.Count -eq 0) {
      $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
      if ($summary) { $emergingSignals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ }) }
    }
    $actualEmergingGroups = @(@(
      foreach ($signal in @($emergingSignals)) {
        foreach ($value in @((Get-ObjectValue -Object $signal -Name "candidate_group"), (Get-ObjectValue -Object $signal -Name "category"))) {
          if ($value) {
            $normalized = Get-NormalizedClassificationLabel -Category ([string]$value)
            if ($normalized) { $normalized }
          }
        }
      }
    ) | Select-Object -Unique)
  }
  $eligible = @($DispositionRows | Where-Object {
      $_.final_decision -in @("Used in Emerging Signal", "Orphan Candidate") -and
      $_.category -and
      $_.category -notmatch "(?i)low-confidence|miscellaneous|general intelligence"
    })

  foreach ($group in @($eligible | Group-Object {
        $candidateGroup = [string](Get-ObjectValue -Object $_ -Name "candidate_group")
        if (-not [string]::IsNullOrWhiteSpace($candidateGroup)) { $candidateGroup } else { [string](Get-ObjectValue -Object $_ -Name "category") }
      })) {
    $items = @($group.Group)
    if ($items.Count -eq 0) { continue }
    $sources = @($items | ForEach-Object { $_.source } | Where-Object { $_ } | Select-Object -Unique)
    $sourceGroups = @(@(
      foreach ($item in @($items)) {
        $groupValue = [string](Get-ObjectValue -Object $item -Name "source_group")
        if ([string]::IsNullOrWhiteSpace($groupValue)) {
          $groupValue = Get-InternalSourceGroupKey -Source ([string](Get-ObjectValue -Object $item -Name "source"))
        }
        if ($groupValue) { $groupValue }
      }
    ) | Select-Object -Unique)
    $primaryGroundingCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "source_role") -match "(?i)primary_grounding" }).Count
    $metadataOnlyCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $avgScore = [Math]::Round((@($items | ForEach-Object { [double]$_.relevance_score }) | Measure-Object -Average).Average, 1)
    $promotionScore = [Math]::Min(100, [Math]::Round(($avgScore + ($items.Count * 12) + ($sources.Count * 10)), 1))
    $evidenceStrength = Get-StoryEvidenceStrength `
      -ValidatedRecordsCount $items.Count `
      -SourceGroupCount $sourceGroups.Count `
      -SourceCount $sources.Count `
      -PrimaryGroundingCount $primaryGroundingCount `
      -MetadataOnlyCount $metadataOnlyCount `
      -AverageRelevance $avgScore `
      -ContaminationRate 0.0
    $promotedCount = @($items | Where-Object { Get-ObjectValue -Object $_ -Name "final_decision" -eq "Used in Emerging Signal" }).Count
    $groupKey = Get-NormalizedClassificationLabel -Category ([string]$group.Name)
    $groupTitleKey = Get-NormalizedRecordTitleKey -Title ([string]$group.Name)
    $matchesActualTopStory = if ($hasEmergingState) { $actualTopGroups -contains $groupTitleKey } else { $false }
    $matchesActualOtherNotable = if ($hasEmergingState) { $actualOtherGroups -contains $groupTitleKey } else { $false }
    $matchesActualEmergingSignal = if ($hasEmergingState) { $actualEmergingGroups -contains $groupKey } else { $promotedCount -gt 0 }
    $status = if ($matchesActualTopStory) {
      "Promoted to Top Story"
    }
    elseif ($matchesActualOtherNotable) {
      "Promoted to Other Notable Development"
    }
    elseif ($promotedCount -gt 0 -and $matchesActualEmergingSignal) {
      "Promoted to Emerging Signal"
    }
    elseif (($items.Count -ge 2 -or $sources.Count -ge 2) -and $promotionScore -ge 55) {
      "Monitoring - candidate signal"
    }
    elseif ($avgScore -lt 30) {
      "Rejected - low confidence"
    }
    elseif ($promotionScore -ge 40) {
      "Monitoring"
    }
    else {
      "Rejected - insufficient overlap"
    }
    $reason = if ($status -eq "Promoted to Top Story") { "Near-miss group met Top Story rescue thresholds and is present in final report state" } elseif ($status -eq "Promoted to Other Notable Development") { "Near-miss group met secondary narrative thresholds and is present in Other Notable Developments" } elseif ($status -eq "Promoted to Emerging Signal") { "Related signal retained below the Top Story evidence bar" } elseif ($status -match "^Monitoring" -and $promotedCount -gt 0 -and -not $matchesActualEmergingSignal) { "Candidate signal was flagged upstream but no matching final emerging-signal group was retained" } elseif ($status -match "^Monitoring") { "Related signal retained for monitoring but not promoted into final report state" } elseif ($status -eq "Rejected - low confidence") { "Average relevance or classification confidence was too low" } else { "Insufficient overlap or confidence" }
    $missingRequirement = if ($status -eq "Promoted to Emerging Signal") {
      "Already visible below Top Stories"
    }
    elseif ($status -match "^Promoted") {
      "Already visible in final report state"
    }
    elseif ($items.Count -lt 2 -and $sources.Count -lt 2) {
      "Needs another source or validated related record"
    }
    elseif ($sourceGroups.Count -lt 2) {
      "Needs broader source-group overlap"
    }
    elseif ($avgScore -lt 30) {
      "Needs stronger relevance/category confidence"
    }
    else {
      "Needs final report-state promotion"
    }
    $recommendedAction = if ($status -eq "Promoted to Top Story") {
      "Keep as validated top-story rescue"
    }
    elseif ($status -eq "Promoted to Other Notable Development") {
      "Keep as validated secondary narrative"
    }
    elseif ($status -eq "Promoted to Emerging Signal") {
      "Keep as monitored secondary signal"
    }
    elseif ($evidenceStrength -in @("Moderate", "Strong", "Very Strong") -and $promotionScore -ge 55) {
      "Review for Other Notable promotion"
    }
    elseif ($avgScore -ge 30) {
      "Continue monitoring"
    }
    else {
      "Suppress unless new evidence arrives"
    }
    $sharedEntities = @(@(
      foreach ($item in @($items)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $item -Name "entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Group-Object | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { $_.Name })

    $candidateRows.Add([pscustomobject][ordered]@{
        "Candidate Narrative" = $group.Name
        Articles = $items.Count
        Sources = ($sources -join ", ")
        "Source Groups" = $sourceGroups.Count
        "Avg Score" = $avgScore
        "Promotion Score" = $promotionScore
        "Evidence Strength" = $evidenceStrength
        Status = $status
        Reason = $reason
        "Shared Entities" = if ($sharedEntities) { $sharedEntities -join ", " } else { "-" }
        "Missing Requirement" = $missingRequirement
        "Recommended Action" = $recommendedAction
      })
  }

  return @($candidateRows.ToArray() | Sort-Object @{ Expression = { [double]($_."Promotion Score") }; Descending = $true })
}

function Test-IsRetainedEvidenceDisposition {
  param([object] $Row)

  $decision = [string](Get-ObjectValue -Object $Row -Name "final_decision")
  if ([string]::IsNullOrWhiteSpace($decision)) { return $false }
  if ($decision -notmatch "^Rejected") { return $true }

  $reason = "$((Get-ObjectValue -Object $Row -Name "primary_reason")) $((Get-ObjectValue -Object $Row -Name "secondary_reasons")) $((Get-ObjectValue -Object $Row -Name "rejection_reason"))"
  if ($decision -match "(?i)Narrative|Topic|Entity|Source Overlap|No Validated Narrative Support|Contamination") { return $true }
  if ($reason -match "(?i)narrative|topic|entity|overlap|contamination|validation|no validated narrative") { return $true }
  return $false
}

function Get-EvidenceUtilizationCountryText {
  param([string] $EntityText)

  $countryPattern = "(?i)\b(United States|U\.S\.|US|Iran|Israel|Ukraine|Russia|China|Kuwait|Hungary|Colombia|Lebanon|Syria|Iraq|Gaza|Palestinian|Palestine|Saudi Arabia|Qatar|Egypt|Turkey|Germany|France|United Kingdom|Britain|India|Pakistan|Taiwan|North Korea|South Korea|Japan|Mexico|Canada|Brazil|Argentina|Venezuela|Ethiopia|Sudan|Yemen|Afghanistan|NATO|EU|European Union)\b"
  $matches = [regex]::Matches([string]$EntityText, $countryPattern)
  $values = @(
    foreach ($match in @($matches)) {
      $value = ([string]$match.Value).Trim()
      if ($value -match "^(?i)U\.S\.|US$") { "United States" }
      elseif ($value -match "^(?i)EU$") { "European Union" }
      else { $value }
    }
  ) | Select-Object -Unique
  return ($values -join "; ")
}

function Get-SupportingEvidenceRescueAttachment {
  param(
    [object] $AnalysisJson,
    [AllowNull()][string] $CandidateNarrative,
    [AllowNull()][string] $SharedEntities,
    [AllowNull()][string] $SharedCountries,
    [AllowNull()][object] $Row
  )

  $recordText = "$CandidateNarrative $SharedEntities $SharedCountries $((Get-ObjectValue -Object $Row -Name "title")) $((Get-ObjectValue -Object $Row -Name "category")) $((Get-ObjectValue -Object $Row -Name "primary_frame")) $((Get-ObjectValue -Object $Row -Name "entities"))"
  if ([string]::IsNullOrWhiteSpace($recordText)) { return $null }
  $targets = New-Object System.Collections.Generic.List[object]
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) { if ($story) { $targets.Add([pscustomobject][ordered]@{ story = $story; lane = "Top Story" }) } }
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) { if ($story) { $targets.Add([pscustomobject][ordered]@{ story = $story; lane = "Supporting Narrative" }) } }
  if ($targets.Count -eq 0) { return $null }
  $recordTokens = @([regex]::Matches([string]$recordText, "(?i)\b(iran|israel|lebanon|hezbollah|hamas|gaza|trump|netanyahu|ukraine|russia|zelensky|nato|kuwait|hormuz|oil|opec|sanctions|ceasefire|missile|drone|strike|war|helicopter)\b") | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
  $entityTokens = @([regex]::Split([string]$SharedEntities, "[,;|]") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -ne "-" } | Select-Object -Unique)
  $geoTokens = @([regex]::Split([string]$SharedCountries, "[,;|]") | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ -and $_ -ne "-" } | Select-Object -Unique)
  foreach ($target in @($targets.ToArray())) {
    $story = Get-ObjectValue -Object $target -Name "story"
    $targetTitle = Get-NarrativeTitle -Narrative $story
    $targetText = "$targetTitle $((Get-ObjectValue -Object $story -Name "canonical_story_name")) $((Get-ObjectValue -Object $story -Name "shared_entities")) $((Get-ObjectValue -Object $story -Name "dominant_frames")) $((Get-ObjectValue -Object $story -Name "shared_facts"))"
    $matchedEntities = @($entityTokens | Where-Object { $_ -and [string]$targetText -match "(?i)\b$([regex]::Escape($_))\b" } | Select-Object -Unique)
    $matchedGeo = @($geoTokens | Where-Object { $_ -and [string]$targetText -match "(?i)\b$([regex]::Escape($_))\b" } | Select-Object -Unique)
    $matchedRecordTokens = @($recordTokens | Where-Object { $_ -and [string]$targetText -match "(?i)\b$([regex]::Escape($_))\b" } | Select-Object -Unique)
    $sameConflictCluster = ($matchedRecordTokens.Count -ge 2 -and "$recordText $targetText" -match "(?i)\b(iran|israel|lebanon|hezbollah|hamas|gaza|trump|netanyahu|missile|drone|strike|war|ceasefire|helicopter)\b")
    if ($matchedEntities.Count -ge 2 -or ($matchedGeo.Count -ge 1 -and ($sameConflictCluster -or $matchedRecordTokens.Count -ge 2)) -or ($sameConflictCluster -and $matchedRecordTokens.Count -ge 3)) {
      return [pscustomobject][ordered]@{
        attached_to_narrative = $targetTitle
        attached_to_lane = Get-ObjectValue -Object $target -Name "lane"
        shared_entities = ($matchedEntities -join "; ")
        shared_geography = ($matchedGeo -join "; ")
        reason = "Related article rescued as supporting evidence through shared entity/geography/conflict signals: $(($matchedRecordTokens | Select-Object -First 6) -join "; ")."
      }
    }
  }
  return $null
}

# Assign retained article records to final evidence lanes for report/dashboard consistency.
function Get-EvidenceUtilizationRows {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @(),
    [object[]] $NarrativeCandidateRows = @()
  )

  if (@($ArticleDispositionRows).Count -eq 0) {
    $ArticleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson)
  }
  if (@($NarrativeCandidateRows).Count -eq 0) {
    $NarrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows @($ArticleDispositionRows) -AnalysisJson $AnalysisJson)
  }

  $candidateLookup = @{}
  foreach ($candidate in @($NarrativeCandidateRows)) {
    $name = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    if ([string]::IsNullOrWhiteSpace($name)) { continue }
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $name), (Get-NormalizedRecordTitleKey -Title $name))) {
      if (-not [string]::IsNullOrWhiteSpace($key) -and -not $candidateLookup.ContainsKey($key)) {
        $candidateLookup[$key] = $candidate
      }
    }
  }

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($ArticleDispositionRows)) {
    if (-not (Test-IsRetainedEvidenceDisposition -Row $row)) { continue }

    $decision = [string](Get-ObjectValue -Object $row -Name "final_decision")
    $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "candidate_group")
    if ([string]::IsNullOrWhiteSpace($candidateNarrative)) {
      $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "story_assigned")
    }
    if ([string]::IsNullOrWhiteSpace($candidateNarrative)) {
      $candidateNarrative = [string](Get-ObjectValue -Object $row -Name "category")
    }

    $candidate = $null
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $candidateNarrative), (Get-NormalizedRecordTitleKey -Title $candidateNarrative))) {
      if (-not [string]::IsNullOrWhiteSpace($key) -and $candidateLookup.ContainsKey($key)) {
        $candidate = $candidateLookup[$key]
        break
      }
    }
    $candidateStatus = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Status") } else { "" }
    $candidateReason = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Reason") } else { "" }
    $candidateEvidenceStrength = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Evidence Strength") } else { "" }
    $candidateSharedEntities = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Shared Entities") } else { "" }
    $rowEntities = [string](Get-ObjectValue -Object $row -Name "entities")
    $sharedEntities = if ($candidateSharedEntities -and $candidateSharedEntities -ne "-") { $candidateSharedEntities } else { $rowEntities }
    $sharedCountries = Get-EvidenceUtilizationCountryText -EntityText "$sharedEntities $candidateNarrative"
    $promotionAttempted = $false
    $promotionResult = if ($candidateStatus) { $candidateStatus } else { $decision }
    $usedInReport = $false
    $reasonNotUsed = ""

    $lane = switch -Regex ($decision) {
      "^Used in Validated Story$" {
        $usedInReport = $true
        $promotionAttempted = $true
        "Top Story"
        break
      }
      "^Used in Other Notable Development$" {
        $usedInReport = $true
        $promotionAttempted = $true
        "Other Notable Development"
        break
      }
      "^Used in Emerging Signal$" {
        $usedInReport = $true
        $promotionAttempted = $true
        "Emerging Signal"
        break
      }
      "^Rejected" {
        $reasonNotUsed = [string](Get-ObjectValue -Object $row -Name "primary_reason")
        "Rejected"
        break
      }
      default {
        if ($candidateStatus -match "Promoted to Top Story") {
          $usedInReport = $true
          $promotionAttempted = $true
          "Top Story"
        }
        elseif ($candidateStatus -match "Promoted to Other Notable Development") {
          $usedInReport = $true
          $promotionAttempted = $true
          "Other Notable Development"
        }
        elseif ($candidateStatus -match "Promoted to Emerging Signal") {
          $usedInReport = $true
          $promotionAttempted = $true
          "Emerging Signal"
        }
        elseif ($candidateStatus -match "Monitoring" -and ($candidateEvidenceStrength -match "(?i)Moderate|Strong|Very Strong" -or [double](Get-ObjectNumber -Object $row -Names @("relevance_score")) -ge 30)) {
          $promotionAttempted = $true
          $reasonNotUsed = "Near-miss evidence did not meet final report promotion requirements."
          "Near-Miss"
        }
        else {
          $reasonNotUsed = "Retained article did not share enough entity, geography, source, or topic overlap with a report lane."
          "Orphan Monitoring"
        }
        break
      }
    }

    $lane = Normalize-NarrativeLane $lane
    $narrativeLane = ConvertTo-CanonicalNarrativeLane $lane
    $articleLane = Get-ArticleLaneFromFinalLane -Lane $lane -Decision $decision
    $supportingEvidenceAttachment = $null
    if ($lane -in @("Emerging Signal", "Near-Miss", "Orphan Monitoring", "Rejected")) {
      $supportingEvidenceAttachment = Get-SupportingEvidenceRescueAttachment -AnalysisJson $AnalysisJson -CandidateNarrative $candidateNarrative -SharedEntities $sharedEntities -SharedCountries $sharedCountries -Row $row
      if ($null -ne $supportingEvidenceAttachment) {
        $attachedLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $supportingEvidenceAttachment -Name "attached_to_lane"))
        if ([string]::IsNullOrWhiteSpace($attachedLane) -or $attachedLane -in @("Supporting Evidence", "Rejected", "Orphan Monitoring", "Near-Miss")) {
          $attachedLane = "Other Notable Development"
        }
        $lane = "Supporting Evidence"
        $narrativeLane = ConvertTo-CanonicalNarrativeLane $attachedLane
        if ([string]::IsNullOrWhiteSpace($narrativeLane) -or $narrativeLane -eq "Supporting Evidence") { $narrativeLane = "Supporting Narrative" }
        $articleLane = "Supporting Evidence"
        $usedInReport = $true
        $promotionAttempted = $true
        $promotionResult = "Rescued as Supporting Evidence"
        $reasonNotUsed = ""
      }
    }

    $laneReason = switch ($lane) {
      "Top Story" { "Top Story evidence with sufficient story overlap." }
      "Other Notable Development" { "Validated secondary narrative evidence below the top-story bar." }
      "Emerging Signal" { "Single-source or thin-overlap signal retained for monitoring." }
      "Near-Miss" { if ($candidateReason) { $candidateReason } else { "Related retained evidence failed one promotion requirement." } }
      "Supporting Evidence" { if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "reason" } else { "Evidence attached to a stronger validated narrative without becoming a standalone story." } }
      "Orphan Monitoring" { "Retained but not enough corroboration or overlap for promotion." }
      "Rejected" { if ($reasonNotUsed) { $reasonNotUsed } else { "Retained initially but failed final validation." } }
      default { "Evidence lane assigned from final disposition." }
    }
    if ([string]::IsNullOrWhiteSpace($reasonNotUsed) -and -not $usedInReport) {
      $reasonNotUsed = $laneReason
    }
    $candidateStoryId = Get-NormalizedRecordTitleKey -Title $candidateNarrative
    if ([string]::IsNullOrWhiteSpace($candidateStoryId)) { $candidateStoryId = Get-NormalizedClassificationLabel -Category $candidateNarrative }

    $rows.Add([pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $row -Name "title"
        source = Get-ObjectValue -Object $row -Name "source"
        relevance_score = [Math]::Round((Get-ObjectNumber -Object $row -Names @("relevance_score")), 2)
        final_lane = $lane
        narrative_lane = $narrativeLane
        article_lane = $articleLane
        evidence_lane = $lane
        evidence_lane_reason = $laneReason
        candidate_narrative = $candidateNarrative
        candidate_story_id = $candidateStoryId
        attached_to_narrative = if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "attached_to_narrative" } else { "" }
        attached_to_lane = if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "attached_to_lane" } else { "" }
        rescue_shared_geography = if ($supportingEvidenceAttachment) { Get-ObjectValue -Object $supportingEvidenceAttachment -Name "shared_geography" } else { "" }
        shared_entities = $sharedEntities
        shared_countries = $sharedCountries
        promotion_attempted = [bool]$promotionAttempted
        promotion_result = $promotionResult
        used_in_report = [bool]$usedInReport
        used_in_dashboard = $true
        reason_not_used = if ($usedInReport) { "" } else { $reasonNotUsed }
        source_group = Get-ObjectValue -Object $row -Name "source_group"
        source_role = Get-ObjectValue -Object $row -Name "source_role"
        access_status = Get-ObjectValue -Object $row -Name "access_status"
        content_weight = Get-ObjectValue -Object $row -Name "content_weight"
        category = Get-ObjectValue -Object $row -Name "category"
        category_confidence = Get-ObjectValue -Object $row -Name "category_confidence"
        final_decision = $decision
        primary_reason = Get-ObjectValue -Object $row -Name "primary_reason"
      })
  }

  return @($rows.ToArray())
}

function Get-EvidenceUtilizationSummary {
  param([object[]] $Rows = @())

  $retainedRows = @($Rows | Where-Object { $null -ne $_ })
  foreach ($row in @($retainedRows)) {
    $normalizedLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    if ($normalizedLane -and $normalizedLane -ne [string](Get-ObjectValue -Object $row -Name "final_lane")) {
      try {
        $row | Add-Member -NotePropertyName "final_lane" -NotePropertyValue $normalizedLane -Force
        $row | Add-Member -NotePropertyName "evidence_lane" -NotePropertyValue $normalizedLane -Force
      }
      catch {}
    }
    if (-not [string]::IsNullOrWhiteSpace($normalizedLane)) {
      if ([string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $row -Name "narrative_lane"))) {
        try { $row | Add-Member -NotePropertyName "narrative_lane" -NotePropertyValue (ConvertTo-CanonicalNarrativeLane $normalizedLane) -Force } catch {}
      }
      if ([string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $row -Name "article_lane"))) {
        try { $row | Add-Member -NotePropertyName "article_lane" -NotePropertyValue (Get-ArticleLaneFromFinalLane -Lane $normalizedLane -Decision ([string](Get-ObjectValue -Object $row -Name "final_decision"))) -Force } catch {}
      }
    }
  }
  $usedTopRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Top Story" })
  $usedOtherRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Other Notable Development" })
  $usedEmergingRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Emerging Signal" })
  $usedNearMissRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" })
  $coreEvidenceRows = @($retainedRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence" })
  $supportingEvidenceRows = @($retainedRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" })
  $orphanRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" })
  $rejectedAfterRows = @($retainedRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Rejected" })
  $usedRows = @($retainedRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -in @("Top Story", "Other Notable Development", "Emerging Signal", "Near-Miss") -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -in @("Core Evidence", "Supporting Evidence") -or
      [bool](Get-ObjectValue -Object $_ -Name "used_in_report")
    })
  $eligibleRows = @($retainedRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -ne "Rejected"
    })
  $usedArticleIds = @(
    foreach ($row in @($usedRows)) {
      $articleId = [string](Get-ObjectValue -Object $row -Name "article_id")
      if ([string]::IsNullOrWhiteSpace($articleId)) {
        $articleId = Get-ArticleAuthorityId -Title ([string](Get-ObjectValue -Object $row -Name "article_title")) -Source ([string](Get-ObjectValue -Object $row -Name "source"))
      }
      if ($articleId) { $articleId }
    }
  ) | Select-Object -Unique
  $usedCount = @($usedArticleIds).Count
  $eligibleCount = if ($eligibleRows.Count -gt 0) { $eligibleRows.Count } else { $retainedRows.Count }
  $rate = if ($eligibleCount -gt 0) { [Math]::Round(($usedCount / [double]$eligibleCount) * 100, 1) } else { 0.0 }

  return [pscustomobject][ordered]@{
    retained_records = $retainedRows.Count
    eligible_records = $eligibleCount
    core_evidence = $coreEvidenceRows.Count
    used_in_validated_stories = $usedTopRows.Count
    used_in_other_notable = $usedOtherRows.Count
    used_in_emerging_signals = $usedEmergingRows.Count
    used_in_near_miss_narratives = $usedNearMissRows.Count
    supporting_evidence = $supportingEvidenceRows.Count
    orphan_monitoring = $orphanRows.Count
    rejected_after_validation = $rejectedAfterRows.Count
    used_evidence_count = $usedCount
    utilization_rate = $rate
    formula = "unique used report/supporting evidence records / non-rejected eligible records"
  }
}

function New-LaneConsistencyCheck {
  param(
    [object] $AnalysisJson,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $authorityState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_authority"
  if ($authorityState) {
    $authorityCounts = Get-ObjectValue -Object $authorityState -Name "counts"
    $authorityValidation = Get-ObjectValue -Object $authorityState -Name "validation"
    $authorityPassed = if ($authorityValidation) { [bool](Get-ObjectValue -Object $authorityValidation -Name "passed") } else { $true }
    $top = [int](Get-ObjectNumber -Object $authorityCounts -Names @("top_story_count"))
    $supporting = [int](Get-ObjectNumber -Object $authorityCounts -Names @("supporting_narrative_count"))
    $emerging = [int](Get-ObjectNumber -Object $authorityCounts -Names @("emerging_signal_count"))
    $watchlist = [int](Get-ObjectNumber -Object $authorityCounts -Names @("watchlist_count"))
    $orphan = [int](Get-ObjectNumber -Object $authorityCounts -Names @("orphan_monitoring_count"))
    $rejected = [int](Get-ObjectNumber -Object $authorityCounts -Names @("rejected_narrative_count"))
    $core = [int](Get-ObjectNumber -Object $authorityCounts -Names @("core_evidence_count"))
    $supportEvidence = [int](Get-ObjectNumber -Object $authorityCounts -Names @("supporting_evidence_count"))
    $used = [int](Get-ObjectNumber -Object $authorityCounts -Names @("used_in_report_count"))
    $rows = @(
      [pscustomobject][ordered]@{ Metric = "Top Story narratives"; Report = $top; Dashboard = $top; Utilization = "authority:$top"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Supporting narratives"; Report = $supporting; Dashboard = $supporting; Utilization = "authority:$supporting"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Emerging Signal narratives"; Report = $emerging; Dashboard = $emerging; Utilization = "authority:$emerging"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Watchlist narratives"; Report = $watchlist; Dashboard = $watchlist; Utilization = "authority:$watchlist"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Orphan Monitoring narratives"; Report = $orphan; Dashboard = $orphan; Utilization = "authority:$orphan"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Rejected narratives"; Report = $rejected; Dashboard = $rejected; Utilization = "authority:$rejected"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Core Evidence articles"; Report = $core; Dashboard = $core; Utilization = "authority:$core"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Supporting Evidence articles"; Report = $supportEvidence; Dashboard = $supportEvidence; Utilization = "authority:$supportEvidence"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Used In Report evidence"; Report = $used; Dashboard = $used; Utilization = "authority:$used"; Match = $true },
      [pscustomobject][ordered]@{ Metric = "Narrative Authority validation"; Report = if ($authorityPassed) { "Passed" } else { "Failed" }; Dashboard = if ($authorityPassed) { "Passed" } else { "Failed" }; Utilization = "failures:$([int](Get-ObjectNumber -Object $authorityValidation -Names @("failure_count")))"; Match = $authorityPassed }
    )
    $mismatches = @($rows | Where-Object { -not [bool](Get-ObjectValue -Object $_ -Name "Match") } | ForEach-Object { "$((Get-ObjectValue -Object $_ -Name 'Metric')) mismatch: report=$((Get-ObjectValue -Object $_ -Name 'Report')); dashboard=$((Get-ObjectValue -Object $_ -Name 'Dashboard')); utilization=$((Get-ObjectValue -Object $_ -Name 'Utilization'))" })
    return [pscustomobject][ordered]@{ counts_match = (@($mismatches).Count -eq 0); rows = @($rows); mismatches = @($mismatches); authority_driven = $true }
  }
  $finalNarrativeState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_state"
  if ($null -eq $finalNarrativeState) {
    $finalReportState = Get-ObjectValue -Object $AnalysisJson -Name "final_report_state"
    $finalNarrativeState = Get-ObjectValue -Object $finalReportState -Name "final_narrative_state"
    if ($null -eq $finalNarrativeState) { $finalNarrativeState = $finalReportState }
  }
  $hasFinalNarrativeState = ($null -ne $finalNarrativeState)
  $allowedNarrativeLanes = @(Get-AllowedNarrativeLanes)
  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  if (@($EvidenceUtilizationRows).Count -eq 0) {
    $EvidenceUtilizationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  }
  if (@($EvidenceUtilizationRows).Count -eq 0) {
    $EvidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson)
  }
  if (@($NarrativeValidationReconciliationRows).Count -eq 0) {
    $NarrativeValidationReconciliationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })
  }

  $evidenceSummary = Get-EvidenceUtilizationSummary -Rows @($EvidenceUtilizationRows)
  $topStoryStateRows = @((Get-ObjectValue -Object $finalNarrativeState -Name "top_story_narratives") | Where-Object { $null -ne $_ })
  $supportingStateRows = @((Get-ObjectValue -Object $finalNarrativeState -Name "supporting_narratives") | Where-Object { $null -ne $_ })
  $emergingStateRows = @((Get-ObjectValue -Object $finalNarrativeState -Name "emerging_signals") | Where-Object { $null -ne $_ })
  $topStoryCount = $topStoryStateRows.Count
  if (-not $hasFinalNarrativeState -and $topStoryCount -eq 0) { $topStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count }
  if (-not $hasFinalNarrativeState -and $topStoryCount -eq 0) { $topStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories").Count }
  $otherNotableCount = $supportingStateRows.Count
  if (-not $hasFinalNarrativeState -and $otherNotableCount -eq 0) { $otherNotableCount = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments").Count }
  $emergingSignalCount = $emergingStateRows.Count
  if (-not $hasFinalNarrativeState -and $emergingSignalCount -eq 0) { $emergingSignalCount = @(Get-ObjectValue -Object $summary -Name "emerging_signals").Count }
  $integrityStoryRows = @((Get-ObjectValue -Object $summary -Name "story_rows") | Where-Object { $null -ne $_ })
  $rawIntegrityTopStoryCount = @($integrityStoryRows | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "is_top_story") -and [bool](Get-ObjectValue -Object $_ -Name "validated") }).Count
  $integrityTopStoryCount = $rawIntegrityTopStoryCount
  if ($hasFinalNarrativeState) {
    $integrityTopStoryCount = $topStoryCount
  }
  elseif ($integrityStoryRows.Count -eq 0) {
    $integrityTopStoryCount = $topStoryCount
  }

  $dashboardTop = [int](Get-ObjectNumber -Object $AnalysisJson -Names @("top_story_count", "dashboard_top_stories", "json_top_stories", "pdf_top_stories"))
  if ($dashboardTop -eq 0 -and $topStoryCount -gt 0) { $dashboardTop = $topStoryCount }
  $dashboardOther = [int](Get-ObjectNumber -Object $AnalysisJson -Names @("other_notable_count", "dashboard_other_notable"))
  if ($dashboardOther -eq 0 -and $otherNotableCount -gt 0) { $dashboardOther = $otherNotableCount }
  $dashboardEmerging = [int](Get-ObjectNumber -Object $summary -Names @("emerging_signal_count"))
  if ($dashboardEmerging -eq 0 -and $emergingSignalCount -gt 0) { $dashboardEmerging = $emergingSignalCount }

  $reconciliationTop = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count
  $reconciliationOther = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count
  $reconciliationEmerging = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Emerging Signal" }).Count
  $reconciliationNearMiss = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count
  $reconciliationRejected = @($NarrativeValidationReconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Rejected" }).Count

  if ($hasFinalNarrativeState) {
    $dashboardTop = $topStoryCount
  }
  elseif ($topStoryCount -gt 0) {
    $dashboardTop = $topStoryCount
  }
  elseif ($dashboardTop -le 0) {
    $dashboardTop = if ($reconciliationTop -gt 0) { $reconciliationTop } else { $topStoryCount }
  }
  if ($hasFinalNarrativeState) {
    $dashboardOther = $otherNotableCount
  }
  elseif ($otherNotableCount -gt 0) {
    $dashboardOther = $otherNotableCount
  }
  elseif ($dashboardOther -le 0) {
    $dashboardOther = if ($reconciliationOther -gt 0) { $reconciliationOther } else { $otherNotableCount }
  }
  if ($hasFinalNarrativeState) {
    $dashboardEmerging = $emergingSignalCount
  }
  elseif ($emergingSignalCount -gt 0) {
    $dashboardEmerging = $emergingSignalCount
  }
  elseif ($dashboardEmerging -le 0) {
    $dashboardEmerging = if ($reconciliationEmerging -gt 0) { $reconciliationEmerging } else { $emergingSignalCount }
  }

  $rowTopArticles = @($EvidenceUtilizationRows | Where-Object {
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Top Story" -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence"
    }).Count
  $rowTopArticleNarratives = @($EvidenceUtilizationRows | Where-Object {
      [string](Get-ObjectValue -Object $_ -Name "narrative_lane") -eq "Top Story" -or
      (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Top Story" -or
      [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Core Evidence"
    } | ForEach-Object { $id = [string](Get-ObjectValue -Object $_ -Name "candidate_story_id"); if (-not $id) { $id = [string](Get-ObjectValue -Object $_ -Name "candidate_narrative") }; $id } | Where-Object { $_ } | Select-Object -Unique).Count
  $rowTop = if ($hasFinalNarrativeState) { $topStoryCount } elseif ($topStoryCount -gt 0) { $topStoryCount } elseif ($integrityTopStoryCount -gt 0) { $integrityTopStoryCount } else { $rowTopArticleNarratives }
  $rowOther = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Other Notable Development" }).Count
  $rowEmerging = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Emerging Signal" }).Count
  $rowNearMiss = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Near-Miss" }).Count
  $rowOrphan = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Orphan Monitoring" }).Count
  $rowRejected = @($EvidenceUtilizationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))) -eq "Rejected" }).Count
  $rowSupportingEvidence = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_lane") -eq "Supporting Evidence" }).Count
  $invalidNarrativeLaneCount = @($EvidenceUtilizationRows | Where-Object {
      $lane = [string](Get-ObjectValue -Object $_ -Name "narrative_lane")
      -not [string]::IsNullOrWhiteSpace($lane) -and $allowedNarrativeLanes -notcontains $lane
    }).Count
  $rowCanonicalMismatch = @($EvidenceUtilizationRows | Where-Object {
      $legacyLane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))
      $canonicalLane = [string](Get-ObjectValue -Object $_ -Name "narrative_lane")
      $articleLane = [string](Get-ObjectValue -Object $_ -Name "article_lane")
      $expectedLane = ConvertTo-CanonicalNarrativeLane $legacyLane
      $supportingEvidenceAttachment = ($legacyLane -eq "Supporting Evidence" -or $articleLane -eq "Supporting Evidence")
      $validSupportingAttachment = $supportingEvidenceAttachment -and $canonicalLane -in @("Top Story", "Supporting Narrative", "Emerging Signal", "Watchlist")
      -not [string]::IsNullOrWhiteSpace($canonicalLane) -and
        -not $validSupportingAttachment -and
        $canonicalLane -ne $expectedLane
    }).Count

  $rows = @(
    [pscustomobject][ordered]@{ Metric = "Top Story narratives"; Report = $topStoryCount; Dashboard = $dashboardTop; Utilization = "narratives:$rowTop; article_candidate_groups:$rowTopArticleNarratives; articles:$rowTopArticles; candidate_reconciliation:$reconciliationTop; integrity:$integrityTopStoryCount; raw_integrity:$rawIntegrityTopStoryCount"; Match = ($topStoryCount -eq $dashboardTop -and $topStoryCount -eq $rowTop -and $topStoryCount -eq $integrityTopStoryCount) },
    [pscustomobject][ordered]@{ Metric = "Other Notable narratives"; Report = $otherNotableCount; Dashboard = $dashboardOther; Utilization = "articles:$rowOther; candidate_reconciliation:$reconciliationOther"; Match = ($otherNotableCount -eq $dashboardOther) },
    [pscustomobject][ordered]@{ Metric = "Emerging Signal narratives"; Report = $emergingSignalCount; Dashboard = $dashboardEmerging; Utilization = "articles:$rowEmerging; candidate_reconciliation:$reconciliationEmerging"; Match = ($emergingSignalCount -eq $dashboardEmerging) },
    [pscustomobject][ordered]@{ Metric = "Near-Miss candidates"; Report = $reconciliationNearMiss; Dashboard = $reconciliationNearMiss; Utilization = "articles:$rowNearMiss"; Match = $true },
    [pscustomobject][ordered]@{ Metric = "Rejected candidates"; Report = $reconciliationRejected; Dashboard = $reconciliationRejected; Utilization = "articles:$rowRejected"; Match = $true },
    [pscustomobject][ordered]@{ Metric = "Allowed narrative_lane enum"; Report = "enum"; Dashboard = "enum"; Utilization = "invalid:$invalidNarrativeLaneCount"; Match = ($invalidNarrativeLaneCount -eq 0) },
    [pscustomobject][ordered]@{ Metric = "No Top Story article when no Top Story narrative"; Report = $topStoryCount; Dashboard = $dashboardTop; Utilization = "top_story_articles:$rowTopArticles"; Match = ($topStoryCount -gt 0 -or $rowTopArticles -eq 0) },
    [pscustomobject][ordered]@{ Metric = "Narrative lane field consistency"; Report = "canonical"; Dashboard = "canonical"; Utilization = "mismatches:$rowCanonicalMismatch"; Match = ($rowCanonicalMismatch -eq 0) },
    [pscustomobject][ordered]@{ Metric = "Supporting Evidence articles"; Report = "article lane"; Dashboard = "article lane"; Utilization = "articles:$rowSupportingEvidence"; Match = $true },
    [pscustomobject][ordered]@{ Metric = "Evidence summary rows"; Report = "summary"; Dashboard = "summary"; Utilization = "top:$($evidenceSummary.used_in_validated_stories)/$rowTopArticles other:$($evidenceSummary.used_in_other_notable)/$rowOther emerging:$($evidenceSummary.used_in_emerging_signals)/$rowEmerging near:$($evidenceSummary.used_in_near_miss_narratives)/$rowNearMiss support:$($evidenceSummary.supporting_evidence)/$rowSupportingEvidence orphan:$($evidenceSummary.orphan_monitoring)/$rowOrphan rejected:$($evidenceSummary.rejected_after_validation)/$rowRejected"; Match = ([int]$evidenceSummary.used_in_validated_stories -eq $rowTopArticles -and [int]$evidenceSummary.used_in_other_notable -eq $rowOther -and [int]$evidenceSummary.used_in_emerging_signals -eq $rowEmerging -and [int]$evidenceSummary.used_in_near_miss_narratives -eq $rowNearMiss -and [int]$evidenceSummary.supporting_evidence -eq $rowSupportingEvidence -and [int]$evidenceSummary.orphan_monitoring -eq $rowOrphan -and [int]$evidenceSummary.rejected_after_validation -eq $rowRejected) }
  )
  $mismatches = @($rows | Where-Object { -not [bool](Get-ObjectValue -Object $_ -Name "Match") } | ForEach-Object { "$((Get-ObjectValue -Object $_ -Name 'Metric')) mismatch: report=$((Get-ObjectValue -Object $_ -Name 'Report')); dashboard=$((Get-ObjectValue -Object $_ -Name 'Dashboard')); utilization=$((Get-ObjectValue -Object $_ -Name 'Utilization'))" })

  return [pscustomobject][ordered]@{
    counts_match = (@($mismatches).Count -eq 0)
    rows = @($rows)
    mismatches = @($mismatches)
  }
}

function Test-PromotionMetadataLeakageTitle {
  param(
    [AllowNull()][string] $Title,
    [AllowNull()][string] $Url = ""
  )

  $titleText = ([string]$Title).Trim()
  $urlText = ([string]$Url).Trim()
  if ([string]::IsNullOrWhiteSpace($titleText)) { return $true }

  if ($titleText -match "(?i)^\s*(additionalTaxonomy|NBC News|Bloomberg|Untitled|null|none|metadata|homepage|newsletter|subscribe|cookie settings)\s*$") { return $true }
  if ($titleText -match "(?i)\b(cookie settings|subscribe to continue|newsletter signup|homepage|additionalTaxonomy)\b") { return $true }
  if ($urlText -match "(?i)/(newsletter|subscribe|cookies?|privacy|terms|account|help)(/|$)") { return $true }
  return $false
}

function Test-WatchlistHighImpactEvent {
  param([AllowNull()][string] $Text)

  return ([string]$Text -match "(?i)\b(earthquake|tsunami|hurricane|flood|wildfire|terror attack|missile strike|drone strike|nato incident|border clash|ceasefire breakdown|assassination|mass casualty|airstrike|military jet|warship|spy|spying|espionage|deadlocked negotiations|ceasefire talks)\b")
}

function Get-WatchlistEventType {
  param([AllowNull()][string] $Text)

  $value = [string]$Text
  if ($value -match "(?i)earthquake|tsunami|hurricane|flood|wildfire") { return "Disaster / Civil Protection" }
  if ($value -match "(?i)terror attack|assassination|mass casualty") { return "Mass-Casualty / Security Event" }
  if ($value -match "(?i)missile strike|drone strike|airstrike|nato incident|border clash|military jet|warship") { return "Military / Security Incident" }
  if ($value -match "(?i)ceasefire breakdown|ceasefire talks|deadlocked negotiations|negotiations deadlocked|talks") { return "Diplomatic / Ceasefire Pressure" }
  if ($value -match "(?i)spying|espionage|pentagon|intelligence") { return "Intelligence / National Security" }
  if ($value -match "(?i)oil|gas|opec|hormuz|shipping|energy") { return "Energy / Market Risk" }
  return "General Monitoring Signal"
}

function Test-WatchlistHighQualitySource {
  param([AllowNull()][object] $Row)

  $source = [string](Get-ObjectValue -Object $Row -Name "source")
  $role = [string](Get-ObjectValue -Object $Row -Name "source_role")
  if ($role -match "(?i)primary_grounding") { return $true }
  return ($source -match "(?i)Reuters|AP News|Associated Press|BBC News|France24|CNN|NBC News|CNBC|Al Jazeera|Financial Times|Bloomberg|Wall Street Journal|Politico|Axios")
}

function Get-WatchlistArticleMap {
  param([object[]] $WatchlistNarratives = @())

  $map = @{}
  foreach ($item in @($WatchlistNarratives)) {
    foreach ($support in @(Get-ObjectValue -Object $item -Name "supporting_articles")) {
      $title = [string](Get-ObjectValue -Object $support -Name "title")
      if (-not $title) { $title = [string](Get-ObjectValue -Object $support -Name "headline") }
      $key = Get-NormalizedRecordTitleKey -Title $title
      if ($key -and -not $map.ContainsKey($key)) { $map[$key] = $item }
    }
  }
  return $map
}

function Get-WatchlistNeededForPromotion {
  param(
    [string] $Blocker,
    [bool] $HighImpactEvent = $false
  )

  switch -Regex ($Blocker) {
    "single-source|insufficient corroboration" { return "Needs one additional corroborating source." }
    "weak source overlap" { return "Needs one more record from a second source group." }
    "category confidence" { if ($HighImpactEvent) { return "Needs override validation for high-impact disaster/security event." } return "Needs stronger category validation or a corrected category label." }
    "topic/entity mismatch" { return "Needs stronger entity overlap with the candidate narrative." }
    "metadata-only" { return "Needs full-text article evidence instead of metadata-only snippet." }
    "stale" { return "Needs a fresher article inside the current report window." }
    "insufficient relevance" { return "Needs higher-relevance evidence or additional corroborating context." }
    "title identity" { return "Needs title identity validation from matching entities or event terms." }
    "cluster contamination" { return "Needs cleaner cluster membership and fewer mismatched articles." }
    default { return "Needs additional corroborating evidence before promotion." }
  }
}

# Review high-quality watchlist candidates before they remain hidden from the report.
function New-EvidencePromotionWatchlist {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @(),
    [object[]] $NarrativeCandidateRows = @(),
    [object[]] $EvidenceUtilizationRows = @(),
    [int] $Limit = 5
  )

  if ($ArticleDispositionRows.Count -eq 0) { $ArticleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson) }
  if ($NarrativeCandidateRows.Count -eq 0) { $NarrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows @($ArticleDispositionRows) -AnalysisJson $AnalysisJson) }
  if ($EvidenceUtilizationRows.Count -eq 0) { $EvidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows @($ArticleDispositionRows) -NarrativeCandidateRows @($NarrativeCandidateRows)) }

  $dispositionByTitle = @{}
  foreach ($row in @($ArticleDispositionRows)) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $row -Name "title"))
    if ($key -and -not $dispositionByTitle.ContainsKey($key)) { $dispositionByTitle[$key] = $row }
  }

  $candidateLookup = @{}
  foreach ($candidate in @($NarrativeCandidateRows)) {
    $candidateName = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $candidateName), (Get-NormalizedRecordTitleKey -Title $candidateName))) {
      if ($key -and -not $candidateLookup.ContainsKey($key)) { $candidateLookup[$key] = $candidate }
    }
  }

  $eligibleRows = @(
    foreach ($row in @($EvidenceUtilizationRows)) {
      $lane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
      if ($lane -notin @("Emerging Signal", "Near-Miss", "Orphan Monitoring", "Rejected")) { continue }
      $title = [string](Get-ObjectValue -Object $row -Name "article_title")
      if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
      $decision = [string](Get-ObjectValue -Object $row -Name "final_decision")
      $reasonText = "$((Get-ObjectValue -Object $row -Name 'primary_reason')) $((Get-ObjectValue -Object $row -Name 'evidence_lane_reason')) $((Get-ObjectValue -Object $row -Name 'reason_not_used'))"
      if ($decision -match "(?i)Hard Junk|Boilerplate|Duplicate|Low Relevance" -or $reasonText -match "(?i)hard junk|boilerplate|duplicate|sports|entertainment|celebrity|lifestyle|newsletter|homepage|additionalTaxonomy") { continue }
      $row
    }
  )

  $items = New-Object System.Collections.Generic.List[object]
  foreach ($group in @($eligibleRows | Group-Object {
        $candidateName = [string](Get-ObjectValue -Object $_ -Name "candidate_narrative")
        if ([string]::IsNullOrWhiteSpace($candidateName)) { $candidateName = [string](Get-ObjectValue -Object $_ -Name "category") }
        if ([string]::IsNullOrWhiteSpace($candidateName)) { $candidateName = [string](Get-ObjectValue -Object $_ -Name "article_title") }
        $candidateName
      })) {
    $rows = @($group.Group)
    if ($rows.Count -eq 0) { continue }
    $candidateTitle = [string]$group.Name
    if (Test-PromotionMetadataLeakageTitle -Title $candidateTitle) { continue }
    if ($candidateTitle -match "(?i)low-confidence|miscellaneous|general intelligence") { continue }

    $sources = @($rows | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "source") } | Where-Object { $_ } | Select-Object -Unique)
    $sourceGroups = @($rows | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "source_group") } | Where-Object { $_ } | Select-Object -Unique)
    $avgScore = if ($rows.Count -gt 0) { [Math]::Round((@($rows | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }) | Measure-Object -Average).Average, 1) } else { 0.0 }
    $categoryConfValues = @($rows | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("category_confidence")) } | Where-Object { $_ -gt 0 })
    $avgCategoryConfidence = if ($categoryConfValues.Count -gt 0) { [Math]::Round(($categoryConfValues | Measure-Object -Average).Average, 1) } else { 0.0 }
    $metadataOnlyCount = @($rows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $allMetadataOnly = ($rows.Count -gt 0 -and $metadataOnlyCount -eq $rows.Count)
    $highQualitySingle = ($rows.Count -eq 1 -and (Test-WatchlistHighQualitySource -Row $rows[0]) -and $avgScore -ge 30)

    $entityValues = @(@(
      foreach ($row in @($rows)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $row -Name "shared_entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Select-Object -Unique)
    $countries = @(@(
      foreach ($row in @($rows)) {
        foreach ($country in @(([string](Get-ObjectValue -Object $row -Name "shared_countries")) -split ";|,")) {
          $clean = ([string]$country).Trim()
          if ($clean) { $clean }
        }
      }
      foreach ($country in @((Get-EvidenceUtilizationCountryText -EntityText "$candidateTitle $($entityValues -join ' ')") -split ";|,")) {
        $clean = ([string]$country).Trim()
        if ($clean) { $clean }
      }
    ) | Select-Object -Unique)

    $eventText = "$candidateTitle $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'article_title' }) $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'category' }) $($entityValues -join ' ')"
    $highImpact = Test-WatchlistHighImpactEvent -Text $eventText
    $eventType = Get-WatchlistEventType -Text $eventText

    $candidate = $null
    foreach ($key in @((Get-NormalizedClassificationLabel -Category $candidateTitle), (Get-NormalizedRecordTitleKey -Title $candidateTitle))) {
      if ($key -and $candidateLookup.ContainsKey($key)) { $candidate = $candidateLookup[$key]; break }
    }
    $candidateStatus = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Status") } else { "" }
    $candidateReason = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Reason") } else { "" }
    $candidateMissing = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Missing Requirement") } else { "" }
    $candidateAction = if ($candidate) { [string](Get-ObjectValue -Object $candidate -Name "Recommended Action") } else { "" }

    $score = 0.0
    if ($entityValues.Count -ge 2) { $score += 25 } elseif ($entityValues.Count -eq 1) { $score += 12 }
    if ($countries.Count -gt 0) { $score += 20 }
    if ($sources.Count -ge 2 -or $sourceGroups.Count -ge 2) { $score += 20 } elseif ($highQualitySingle) { $score += 8 }
    if ($avgScore -ge 30) { $score += 15 } elseif ($avgScore -ge 20) { $score += 8 }
    if ($highImpact) { $score += 10 }
    $continuity = [string](Get-ObjectValue -Object $AnalysisJson -Name "daily_change_comparison")
    if ($continuity -and $continuity -match [regex]::Escape($candidateTitle)) { $score += 10 }

    $blockers = New-Object System.Collections.Generic.List[string]
    if ($sources.Count -lt 2) { $blockers.Add("single-source only") }
    if ($sources.Count -lt 2) { $blockers.Add("insufficient corroboration") }
    if ($sourceGroups.Count -lt 2) { $blockers.Add("weak source overlap") }
    if ($avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70) { $blockers.Add("category confidence failure") }
    if ("$candidateReason $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'primary_reason' }) $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'reason_not_used' })" -match "(?i)topic|entity|mismatch") { $blockers.Add("topic/entity mismatch") }
    if ($allMetadataOnly) { $blockers.Add("metadata-only evidence") }
    if ("$candidateReason $($rows | ForEach-Object { Get-ObjectValue -Object $_ -Name 'primary_reason' })" -match "(?i)stale") { $blockers.Add("stale article") }
    if ($avgScore -lt 30) { $blockers.Add("insufficient relevance") }
    if ("$candidateReason $candidateStatus" -match "(?i)title identity") { $blockers.Add("title identity failed") }
    if ("$candidateReason $candidateStatus" -match "(?i)contamination") { $blockers.Add("cluster contamination too high") }

    if ($sources.Count -lt 2) { $score -= 25 }
    if ($avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70) { $score -= 20 }
    if (@($blockers.ToArray() | Where-Object { $_ -eq "topic/entity mismatch" }).Count -gt 0) { $score -= 20 }
    if ("$candidateReason" -match "(?i)stale") { $score -= 15 }
    if ($allMetadataOnly) { $score -= 15 }
    if ("$candidateReason $candidateStatus" -match "(?i)hard junk|entertainment|sports|lifestyle|celebrity") { $score -= 30 }

    if ($highImpact -and $avgScore -ge 30) { $score = [Math]::Max($score, 45) }
    if ($highQualitySingle) { $score = [Math]::Max($score, 45) }
    if ($sources.Count -ge 2 -or $sourceGroups.Count -ge 2) { $score = [Math]::Max($score, 60) }
    $score = [Math]::Max(0, [Math]::Min(100, [Math]::Round($score, 1)))

    $status = if ($score -ge 80) { "Near Promotion" } elseif ($score -ge 60) { "Watchlist" } elseif ($score -ge 40) { "Monitor" } else { "Rejected" }
    if ($status -eq "Rejected" -and -not $highImpact) { continue }
    $primaryBlocker = if ($blockers.Count -gt 0) { [string]$blockers[0] } else { if ($candidateMissing) { $candidateMissing } else { "insufficient corroboration" } }
    $needed = if ($candidateMissing -and $candidateMissing -notmatch "Already visible") { $candidateMissing } else { Get-WatchlistNeededForPromotion -Blocker $primaryBlocker -HighImpactEvent $highImpact }
    if ($highImpact -and $avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70) { $needed = "Needs override validation for high-impact disaster/security event." }
    $recommended = if ($candidateAction) { $candidateAction } elseif ($status -eq "Near Promotion") { "Seek one corroborating source and re-run validation." } elseif ($status -eq "Watchlist") { "Monitor for corroboration from another source group." } elseif ($status -eq "Monitor") { "Keep visible as monitored signal; do not promote yet." } else { "Suppress unless new evidence arrives." }

    $supportingArticles = @(
      foreach ($row in @($rows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true } | Select-Object -First 4)) {
        $title = [string](Get-ObjectValue -Object $row -Name "article_title")
        if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
        $key = Get-NormalizedRecordTitleKey -Title $title
        $disposition = if ($key -and $dispositionByTitle.ContainsKey($key)) { $dispositionByTitle[$key] } else { $null }
        [pscustomobject][ordered]@{
          title = $title
          headline = $title
          source = Get-ObjectValue -Object $row -Name "source"
          relevance_score = Get-ObjectValue -Object $row -Name "relevance_score"
          current_lane = Get-ObjectValue -Object $row -Name "final_lane"
          reason = Get-ObjectValue -Object $row -Name "evidence_lane_reason"
          link = if ($disposition) { Get-ObjectValue -Object $disposition -Name "url" } else { "" }
        }
      }
    )
    if ($supportingArticles.Count -eq 0) { continue }

    $currentLane = @($rows | Group-Object { [string](Get-ObjectValue -Object $_ -Name "final_lane") } | Sort-Object Count -Descending | Select-Object -First 1).Name
    $items.Add([pscustomobject][ordered]@{
        watchlist_id = "W0"
        candidate_title = $candidateTitle
        status = $status
        promotion_readiness_score = $score
        source_count = $sources.Count
        article_count = $rows.Count
        source_group_count = $sourceGroups.Count
        primary_entities = @($entityValues | Select-Object -First 8)
        countries = @($countries | Select-Object -First 6)
        event_type = $eventType
        current_lane = $currentLane
        promotion_blocker = $primaryBlocker
        promotion_blockers = @($blockers.ToArray() | Select-Object -Unique)
        needed_for_promotion = $needed
        recommended_next_action = $recommended
        supporting_articles = @($supportingArticles)
        appears_in_report = $false
        appears_in_dashboard = $true
        requires_override_validation = [bool]($highImpact -and $avgCategoryConfidence -gt 0 -and $avgCategoryConfidence -lt 70)
      })
  }

  $sorted = @($items.ToArray() | Sort-Object @{ Expression = { [double](Get-ObjectValue -Object $_ -Name "promotion_readiness_score") }; Descending = $true }, candidate_title)
  $index = 1
  foreach ($item in @($sorted)) {
    $item.watchlist_id = "W$index"
    if ($index -le $Limit -and [string](Get-ObjectValue -Object $item -Name "status") -ne "Rejected") {
      $item.appears_in_report = $true
    }
    $index++
  }

  return @($sorted | Select-Object -First ([Math]::Max($Limit, $sorted.Count)))
}

function Get-EvidencePromotionSummary {
  param(
    [object[]] $WatchlistNarratives = @(),
    [object[]] $EvidenceUtilizationRows = @()
  )

  $items = @($WatchlistNarratives | Where-Object { $null -ne $_ })
  $shown = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "status") -ne "Rejected" })
  $near = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "status") -eq "Near Promotion" })
  $blockers = @(
    foreach ($item in @($items)) {
      foreach ($blocker in @(Get-ObjectValue -Object $item -Name "promotion_blockers")) {
        if ($blocker) { [string]$blocker }
      }
      $primary = [string](Get-ObjectValue -Object $item -Name "promotion_blocker")
      if ($primary) { $primary }
    }
  )
  $blockerRows = @($blockers | Group-Object | Sort-Object Count -Descending | ForEach-Object { [pscustomobject][ordered]@{ promotion_blocker = $_.Name; count = $_.Count } })
  $missingReasonCount = @($shown | Where-Object { [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $_ -Name "promotion_blocker")) -or [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $_ -Name "needed_for_promotion")) }).Count
  $meaningfulRows = @($EvidenceUtilizationRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "final_lane") -in @("Near-Miss Narrative", "Orphan Monitoring", "Rejected After Validation") -and [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) -ge 30 })
  $transparencyScore = if ($meaningfulRows.Count -eq 0 -and $shown.Count -eq 0) { 100.0 } elseif ($shown.Count -eq 0) { 0.0 } elseif ($missingReasonCount -eq 0) { 100.0 } elseif ($missingReasonCount -lt $shown.Count) { 70.0 } else { 30.0 }

  return [pscustomobject][ordered]@{
    watchlist_candidate_count = $shown.Count
    near_promotion_count = $near.Count
    average_promotion_readiness = if ($shown.Count -gt 0) { [Math]::Round((@($shown | ForEach-Object { [double](Get-ObjectValue -Object $_ -Name "promotion_readiness_score") }) | Measure-Object -Average).Average, 1) } else { 0.0 }
    promotion_blocker_count = $blockers.Count
    blocker_summary = @($blockerRows)
    items_requiring_corroboration = @($shown | Where-Object { [string](Get-ObjectValue -Object $_ -Name "promotion_blocker") -match "single-source|corroboration|source overlap" }).Count
    items_requiring_category_override = @($shown | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "requires_override_validation") }).Count
    evidence_promotion_transparency_score = [Math]::Round($transparencyScore, 1)
  }
}

function Add-WatchlistFieldsToArticleDispositionRows {
  param(
    [object[]] $Rows = @(),
    [object[]] $WatchlistNarratives = @()
  )

  $watchlistMap = Get-WatchlistArticleMap -WatchlistNarratives @($WatchlistNarratives)
  foreach ($row in @($Rows)) {
    $key = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $row -Name "title"))
    $watch = $null
    if ($key -and $watchlistMap.ContainsKey($key)) { $watch = $watchlistMap[$key] }
    $score = ""
    $blocker = ""
    $needed = ""
    $status = ""
    if ($null -ne $watch) {
      $score = Get-ObjectValue -Object $watch -Name "promotion_readiness_score"
      $blocker = Get-ObjectValue -Object $watch -Name "promotion_blocker"
      $needed = Get-ObjectValue -Object $watch -Name "needed_for_promotion"
      $status = Get-ObjectValue -Object $watch -Name "status"
    }
    $row | Add-Member -NotePropertyName "promotion_readiness_score" -NotePropertyValue $score -Force
    $row | Add-Member -NotePropertyName "promotion_blocker" -NotePropertyValue $blocker -Force
    $row | Add-Member -NotePropertyName "needed_for_promotion" -NotePropertyValue $needed -Force
    $row | Add-Member -NotePropertyName "watchlist_candidate_true_false" -NotePropertyValue ([bool]($null -ne $watch)) -Force
    $row | Add-Member -NotePropertyName "watchlist_status" -NotePropertyValue $status -Force
  }
  return @($Rows)
}
