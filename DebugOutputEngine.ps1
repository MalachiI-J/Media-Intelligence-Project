<#
Debug Output Engine

Writes CSV debug artifacts for clustering, key developments, topic/entity validation, similarity, contamination, boilerplate cleanup, classification, evidence utilization, and narrative reconciliation.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Write-ClusterAssignmentDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $records = @()
  $python = Get-ObjectValue -Object $AnalysisJson -Name "python_pre_ai_analysis"
  if ($python) {
    $records = @(Get-ObjectValue -Object $python -Name "records")
  }
  if ($records.Count -eq 0) {
    $records = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  }

  $rows = foreach ($record in @($records)) {
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $record -Name "title"
      source = $(if (Get-ObjectValue -Object $record -Name "source") { Get-ObjectValue -Object $record -Name "source" } else { Get-ObjectValue -Object $record -Name "outlet" })
      assigned_cluster = $(if (Get-ObjectValue -Object $record -Name "cluster_name") { Get-ObjectValue -Object $record -Name "cluster_name" } else { Get-ObjectValue -Object $record -Name "python_cluster_name" })
      cluster_confidence = Get-ObjectValue -Object $record -Name "cluster_confidence"
      matched_entities = (@(Get-ObjectValue -Object $record -Name "matched_entities") | Where-Object { $_ }) -join "; "
      matched_topics = (@(Get-ObjectValue -Object $record -Name "matched_topics") | Where-Object { $_ }) -join "; "
      matched_frames = (@(Get-ObjectValue -Object $record -Name "matched_frames") | Where-Object { $_ }) -join "; "
      semantic_similarity = Get-ObjectValue -Object $record -Name "semantic_similarity"
      kept_or_rejected = Get-ObjectValue -Object $record -Name "kept_or_rejected"
      reject_reason = $(if (Get-ObjectValue -Object $record -Name "cluster_reject_reason") { Get-ObjectValue -Object $record -Name "cluster_reject_reason" } else { Get-ObjectValue -Object $record -Name "reject_reason" })
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-StoryKeyDevelopmentDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $narratives = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  if ($narratives.Count -eq 0) { $narratives = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }

  $rows = foreach ($narrative in @($narratives | Select-Object -First 7)) {
    $story = Get-NarrativeTitle -Narrative $narrative
    $supporting = @(Get-ObjectValue -Object $narrative -Name "supporting_articles")
    foreach ($fact in @(Get-ObjectValue -Object $narrative -Name "shared_facts")) {
      $factText = [string]$fact
      if ([string]::IsNullOrWhiteSpace($factText)) { continue }
      $matchedArticle = @($supporting | Where-Object {
          $headline = Get-ObjectValue -Object $_ -Name "headline"
          $excerpt = Get-ObjectValue -Object $_ -Name "excerpt"
          $sourceText = "$headline $excerpt"
          $headline -and (
            $factText -eq [string]$headline -or
            ([string]$sourceText -match [regex]::Escape($factText.Substring(0, [Math]::Min(35, $factText.Length))))
          )
        } | Select-Object -First 1)
      $sourceArticle = if ($matchedArticle.Count -gt 0) { Get-ObjectValue -Object $matchedArticle[0] -Name "headline" } else { "" }
      $matchedEntities = @()
      $matchedTopics = @()
      $matchedFrames = @()
      $validated = $false
      $validationReason = "No supporting article available."
      if ($matchedArticle.Count -gt 0) {
        $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title $sourceArticle
        $validation = Get-SupportingArticleValidation -Narrative $narrative -Support $matchedArticle[0] -MatchedRecord $matchedRecord
        $matchedEntities = @(Get-ObjectValue -Object $validation -Name "matched_entities")
        $matchedTopics = @(Get-ObjectValue -Object $validation -Name "matched_topics")
        $matchedFrames = @(Get-ObjectValue -Object $validation -Name "matched_frames")
        $validated = [bool](Get-ObjectValue -Object $validation -Name "validated")
        $validationReason = if ($validated) { "Matched validated supporting article." } else { [string](Get-ObjectValue -Object $validation -Name "reject_reason") }
      }
      elseif ($supporting.Count -gt 0) {
        $validationReason = "No clear supporting article match for this key development."
      }
      [pscustomobject][ordered]@{
        story_name = $story
        key_development = $factText
        source_article = $sourceArticle
        matched_entities = (@($matchedEntities) | Where-Object { $_ }) -join "; "
        matched_topics = (@($matchedTopics) | Where-Object { $_ }) -join "; "
        matched_frames = (@($matchedFrames) | Where-Object { $_ }) -join "; "
        validated_true_false = $validated
        validation_reason = $validationReason
      }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-TopicIntelligenceDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = foreach ($topicRow in @(Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence")) {
    $topic = Get-ObjectValue -Object $topicRow -Name "topic"
    foreach ($entity in @(Get-ObjectValue -Object $topicRow -Name "key_entities")) {
      if (-not $entity) { continue }
      $included = Test-TopicEntityMatch -Topic ([string]$topic) -Entity ([string]$entity)
      [pscustomobject][ordered]@{
        topic = [string]$topic
        entity = [string]$entity
        entity_type = "topic_key_entity"
        included_true_false = [bool]$included
        validation_reason = if ($included) { "Entity matched topic keyword/entity rules." } else { "Entity removed from topic notes because it did not match the topic lane." }
      }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-SimilarityDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $historicalBehavior = Get-ObjectValue -Object $AnalysisJson -Name "historical_source_behavior"
  $rows = foreach ($row in @(Get-ObjectValue -Object $historicalBehavior -Name "source_similarity")) {
    $confidence = Get-SourceSimilarityConfidence -Row $row
    $shown = Test-SourceSimilarityShown -Row $row
    [pscustomobject][ordered]@{
      source_a = Get-ObjectValue -Object $row -Name "source_a"
      source_b = Get-ObjectValue -Object $row -Name "source_b"
      similarity_score = Get-ObjectValue -Object $row -Name "similarity_score"
      articles_a = Get-ObjectValue -Object $row -Name "articles_a"
      articles_b = Get-ObjectValue -Object $row -Name "articles_b"
      shared_topics = Get-ObjectValue -Object $row -Name "shared_topics"
      shared_entities = Get-ObjectValue -Object $row -Name "shared_entities"
      confidence = $confidence
      shown_in_report_true_false = [bool]$shown
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

# Write narrative validation lanes and reject reasons when debug files are kept.
function Write-NarrativeIntegrityDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    [pscustomobject][ordered]@{
      story_name = Get-ObjectValue -Object $row -Name "story"
      records_count = Get-ObjectValue -Object $row -Name "records_count"
      validated_records_count = Get-ObjectValue -Object $row -Name "validated_records_count"
      source_count = Get-ObjectValue -Object $row -Name "source_count"
      source_group_count = Get-ObjectValue -Object $row -Name "source_group_count"
      confidence = Get-ObjectValue -Object $row -Name "cluster_confidence"
      contamination_rate = Get-ObjectValue -Object $row -Name "contamination_rate"
      validated_true_false = Get-ObjectValue -Object $row -Name "validated"
      reject_reason = Get-ObjectValue -Object $row -Name "reject_reason"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClusterContaminationDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($story in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    $storyName = Get-ObjectValue -Object $story -Name "story"
    foreach ($evidence in @(Get-ObjectValue -Object $story -Name "evidence_rows")) {
      [pscustomobject][ordered]@{
        story_name = $storyName
        article_title = Get-ObjectValue -Object $evidence -Name "title"
        source = Get-ObjectValue -Object $evidence -Name "source"
        matched_entities = (@(Get-ObjectValue -Object $evidence -Name "matched_entities") | Where-Object { $_ }) -join "; "
        matched_topics = (@(Get-ObjectValue -Object $evidence -Name "matched_topics") | Where-Object { $_ }) -join "; "
        matched_frames = (@(Get-ObjectValue -Object $evidence -Name "matched_frames") | Where-Object { $_ }) -join "; "
        semantic_similarity = Get-ObjectValue -Object $evidence -Name "semantic_similarity"
        kept_or_rejected = if ([bool](Get-ObjectValue -Object $evidence -Name "validated")) { "kept" } else { "rejected" }
        reject_reason = Get-ObjectValue -Object $evidence -Name "reject_reason"
      }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ContaminationControlDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($story in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    $before = [int](Get-ObjectNumber -Object $story -Names @("records_count"))
    $after = [int](Get-ObjectNumber -Object $story -Names @("validated_records_count"))
    $contaminationBefore = [double](Get-ObjectNumber -Object $story -Names @("contamination_rate"))
    $contaminationAfter = if ($before -gt 0 -and $after -lt $before) {
      [Math]::Round([Math]::Max(0.0, (($before - $after) / [double]$before) * 100.0), 1)
    }
    else {
      0.0
    }
    $splitReason = [string](Get-ObjectValue -Object $story -Name "reject_reason")
    if ([string]::IsNullOrWhiteSpace($splitReason)) {
      $splitReason = if ($after -lt $before) { "Entity/geography/frame validation split weak or contaminated records." } else { "Entity/geography/frame validation retained coherent evidence." }
    }
    [pscustomobject][ordered]@{
      parent_candidate = Get-ObjectValue -Object $story -Name "story"
      articles_before = $before
      articles_after = $after
      split_reason = $splitReason
      contamination_before = $contaminationBefore
      contamination_after = $contaminationAfter
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-OrphanArticlesDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "orphan_articles")) {
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $row -Name "article_title"
      source = Get-ObjectValue -Object $row -Name "source"
      relevance_score = Get-ObjectValue -Object $row -Name "relevance_score"
      category = Get-ObjectValue -Object $row -Name "category"
      primary_frame = Get-ObjectValue -Object $row -Name "primary_frame"
      entities = Get-ObjectValue -Object $row -Name "entities"
      reason_orphaned = Get-ObjectValue -Object $row -Name "reason_orphaned"
      candidate_group = Get-ObjectValue -Object $row -Name "candidate_group"
      promoted_true_false = Get-ObjectValue -Object $row -Name "promoted_true_false"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-BoilerplateCleanupDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "boilerplate_cleanup_rows")) {
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $row -Name "article_title"
      source = Get-ObjectValue -Object $row -Name "source"
      boilerplate_detected = Get-ObjectValue -Object $row -Name "boilerplate_detected"
      boilerplate_removed = Get-ObjectValue -Object $row -Name "boilerplate_removed"
      cleaned_excerpt_length = Get-ObjectValue -Object $row -Name "cleaned_excerpt_length"
      final_action = Get-ObjectValue -Object $row -Name "final_action"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-StoryEvidenceDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $activeNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      Get-NarrativeTitle -Narrative $story
    }
  )

  $rows = foreach ($row in @(Get-ObjectValue -Object $summary -Name "story_rows")) {
    $storyName = [string](Get-ObjectValue -Object $row -Name "story")
    $active = ($activeNames -contains $storyName)
    [pscustomobject][ordered]@{
      story_name = $storyName
      status = Get-ObjectValue -Object $row -Name "status"
      validated_records_count = Get-ObjectValue -Object $row -Name "validated_records_count"
      source_count = Get-ObjectValue -Object $row -Name "source_count"
      source_group_count = Get-ObjectValue -Object $row -Name "source_group_count"
      confidence = Get-ObjectValue -Object $row -Name "cluster_confidence"
      contamination_rate = Get-ObjectValue -Object $row -Name "contamination_rate"
      included_in_pdf = [bool]$active
      included_in_ollama = [bool]$active
      reject_reason = Get-ObjectValue -Object $row -Name "reject_reason"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-CategoryValidationDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    Get-CategoryValidationResult -Record $record
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClassificationConfidenceDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    $classification = Resolve-ClassificationConfidence -Record $record
    [pscustomobject][ordered]@{
      article_title = Get-ObjectValue -Object $classification -Name "article_title"
      source = Get-ObjectValue -Object $classification -Name "source"
      assigned_category = Get-ObjectValue -Object $classification -Name "assigned_category"
      assigned_confidence = Get-ObjectValue -Object $classification -Name "assigned_confidence"
      alternate_category_1 = Get-ObjectValue -Object $classification -Name "alternate_category_1"
      alternate_confidence_1 = Get-ObjectValue -Object $classification -Name "alternate_confidence_1"
      alternate_category_2 = Get-ObjectValue -Object $classification -Name "alternate_category_2"
      alternate_confidence_2 = Get-ObjectValue -Object $classification -Name "alternate_confidence_2"
      final_category = Get-ObjectValue -Object $classification -Name "final_category"
      final_decision = Get-ObjectValue -Object $classification -Name "final_decision"
      reason = Get-ObjectValue -Object $classification -Name "reason"
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClassificationCorrectionsDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $rows = @(Get-ClassificationCorrectionRows -AnalysisJson $AnalysisJson)
  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ClassificationLeakageDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  @(Get-ClassificationLeakageRows -AnalysisJson $AnalysisJson) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-NarrativeTitleDebug {
  param(
    [object] $AnalysisJson,
    [string] $Path
  )

  $seen = @{}
  $rows = foreach ($story in @(@(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories") + @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") + @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters"))) {
    $newTitle = Get-NarrativeTitle -Narrative $story
    $profile = Get-NarrativeNamingProfile -Narrative $story
    $profileTitle = [string](Get-ObjectValue -Object $profile -Name "improved_title")
    if (-not [string]::IsNullOrWhiteSpace($profileTitle)) { $newTitle = $profileTitle }
    if (-not $newTitle) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $newTitle
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $oldTitle = Get-ObjectValue -Object $story -Name "original_narrative_name"
    if (-not $oldTitle) { $oldTitle = $newTitle }
    $evidence = Get-NarrativeEvidenceText -Narrative $story
    $topEntities = @((Get-ObjectValue -Object $story -Name "shared_entities") | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity ([string]$_)) } | Select-Object -First 8)
    $topArticleTitles = @(
      foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
        $title = Get-RecordDisplayTitle -Record $support
        if ($title) { $title }
      }
    ) | Select-Object -First 5
    $dominantFrame = @(
      foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing")) {
        foreach ($frame in @(Get-ObjectValue -Object $group -Name "dominant_frames")) {
          if ($frame) { [string]$frame }
        }
      }
    ) | Select-Object -First 1
    if (-not $dominantFrame) {
      $dominantFrame = @((Get-ObjectValue -Object $story -Name "frames") | Select-Object -First 1)
    }
    $countryTerms = @([regex]::Matches($evidence, "(?i)\b(Iran|Israel|Lebanon|Kuwait|Gaza|Ukraine|Russia|United States|Hungary|Colombia|China|Mexico|France|Germany)\b") | ForEach-Object { $_.Value } | Select-Object -Unique -First 8)

    $strategy = [string](Get-ObjectValue -Object $profile -Name "naming_strategy")
    $evidenceTerms = @((Get-ObjectValue -Object $profile -Name "evidence_terms"))
    [pscustomobject][ordered]@{
      old_title = $oldTitle
      new_title = $newTitle
      title_changed = [bool](Get-ObjectValue -Object $profile -Name "title_changed")
      generic_input_title = [bool](Get-ObjectValue -Object $profile -Name "generic_input_title")
      naming_strategy = $strategy
      naming_evidence_terms = (@($evidenceTerms) -join "; ")
      top_entities = (@($topEntities) -join "; ")
      top_countries = (@($countryTerms) -join "; ")
      dominant_frame = (@($dominantFrame) -join "; ")
      top_article_titles = (@($topArticleTitles) -join " | ")
      reason_for_title = if ($oldTitle -ne $newTitle) { "Rewritten from validated evidence: actors/geography/frame outweighed old cluster label." } elseif ($strategy -eq "unresolved_generic_title") { "Generic title could not be rewritten because retained evidence lacked clear title terms." } else { "Current title still matched validated evidence." }
    }
  }

  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-EvidenceUtilizationDebug {
  param(
    [object[]] $EvidenceRows,
    [string] $Path
  )

  $rows = @(
    foreach ($row in @($EvidenceRows)) {
      [pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $row -Name "article_title"
        source = Get-ObjectValue -Object $row -Name "source"
        relevance_score = Get-ObjectValue -Object $row -Name "relevance_score"
        final_lane = Get-ObjectValue -Object $row -Name "final_lane"
        narrative_lane = Get-ObjectValue -Object $row -Name "narrative_lane"
        article_lane = Get-ObjectValue -Object $row -Name "article_lane"
        candidate_narrative = Get-ObjectValue -Object $row -Name "candidate_narrative"
        attached_to_narrative = Get-ObjectValue -Object $row -Name "attached_to_narrative"
        attached_to_lane = Get-ObjectValue -Object $row -Name "attached_to_lane"
        shared_entities = Get-ObjectValue -Object $row -Name "shared_entities"
        shared_countries = Get-ObjectValue -Object $row -Name "shared_countries"
        rescue_shared_geography = Get-ObjectValue -Object $row -Name "rescue_shared_geography"
        promotion_attempted = Get-ObjectValue -Object $row -Name "promotion_attempted"
        promotion_result = Get-ObjectValue -Object $row -Name "promotion_result"
        used_in_report = Get-ObjectValue -Object $row -Name "used_in_report"
        reason_not_used = Get-ObjectValue -Object $row -Name "reason_not_used"
      }
    }
  )
  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-NarrativeValidationReconciliationDebug {
  param(
    [object[]] $Rows,
    [string] $Path
  )

  @($Rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-ArticleDispositionDebug {
  param(
    [object] $AnalysisJson,
    [string] $QualityDebugCsvPath,
    [string] $Path
  )

  $rows = @(Get-ArticleDispositionRows -AnalysisJson $AnalysisJson -QualityDebugCsvPath $QualityDebugCsvPath)
  @($rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function Write-NarrativeConsolidationDebug {
  param(
    [object[]] $DispositionRows,
    [object[]] $NarrativeCandidateRows,
    [string] $Path
  )

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($candidate in @($NarrativeCandidateRows)) {
    $candidateName = [string](Get-ObjectValue -Object $candidate -Name "Candidate Narrative")
    if ([string]::IsNullOrWhiteSpace($candidateName)) { continue }
    $matched = @($DispositionRows | Where-Object {
        [string](Get-ObjectValue -Object $_ -Name "candidate_group") -eq $candidateName -or
        [string](Get-ObjectValue -Object $_ -Name "category") -eq $candidateName
      })
    $dominantFrames = @($matched | ForEach-Object { Get-ObjectValue -Object $_ -Name "primary_frame" } | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 4 | ForEach-Object { $_.Name })
    $sharedEntities = @(@(
      foreach ($item in @($matched)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $item -Name "entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Group-Object | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { $_.Name })
    $rows.Add([pscustomobject][ordered]@{
        candidate_group = $candidateName
        articles = Get-ObjectValue -Object $candidate -Name "Articles"
        sources = Get-ObjectValue -Object $candidate -Name "Sources"
        source_groups = Get-ObjectValue -Object $candidate -Name "Source Groups"
        evidence_strength = Get-ObjectValue -Object $candidate -Name "Evidence Strength"
        shared_entities = if ($sharedEntities) { $sharedEntities -join "; " } else { "-" }
        dominant_frames = if ($dominantFrames) { $dominantFrames -join "; " } else { "-" }
        missing_requirement = Get-ObjectValue -Object $candidate -Name "Missing Requirement"
        recommended_action = Get-ObjectValue -Object $candidate -Name "Recommended Action"
        status = Get-ObjectValue -Object $candidate -Name "Status"
      })
  }

  @($rows.ToArray()) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}
