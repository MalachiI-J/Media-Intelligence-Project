<#
Report Assembly Engine

This module owns deterministic Markdown assembly and final report validation helpers.
It merges AI-written analysis with programmatic sections, repairs required report
sections, removes rejected story leakage, and measures final Markdown completeness.
It should not scrape sources or make new evidence-promotion decisions.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function New-EvidenceTraceMapMarkdown {
  param([object] $AnalysisJson)

  $rows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_trace_map") | Where-Object { $null -ne $_ })
  if ($rows.Count -eq 0) { $rows = @(New-EvidenceTraceMapRows -AnalysisJson $AnalysisJson) }
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("## Evidence Trace Map")
  $lines.Add("")
  $lines.Add("This programmatic audit trail links report claims to validated supporting articles or to the story-level evidence set. It is generated from retained evidence, not from local-AI prose.")
  $lines.Add("")
  $lines.Add("| Story | Report Element | Claim | Evidence Source | Supporting Article | Trace |")
  $lines.Add("| --- | --- | --- | --- | --- | --- |")
  $displayRows = @($rows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "trace_status") -notmatch "(?i)^No direct" } | Select-Object -First 28)
  if ($displayRows.Count -eq 0) {
    $lines.Add("| No validated trace rows | - | - | - | - | Evidence trace map needs validated story evidence. |")
  }
  else {
    foreach ($row in @($displayRows)) {
      $claim = Format-ReportText -Text ([string](Get-ObjectValue -Object $row -Name "report_claim")) -MaxChars 170
      $article = Get-ObjectValue -Object $row -Name "evidence_article"
      if (-not $article) { $article = Get-ObjectValue -Object $row -Name "trace_note" }
      $source = Get-ObjectValue -Object $row -Name "evidence_outlet"
      if (-not $source) { $source = "Story evidence set" }
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'story')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'report_element')) | $(ConvertTo-MarkdownCell $claim) | $(ConvertTo-MarkdownCell $source) | $(ConvertTo-MarkdownCell $article) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'trace_status')) |")
    }
  }
  return ($lines.ToArray() -join "`n")
}

# Build the deterministic non-AI report sections from structured JSON.
function New-ProgrammaticTablesMarkdown {
  param([object] $AnalysisJson)

  $lines = New-Object System.Collections.Generic.List[string]
  $historicalBehavior = Get-ObjectValue -Object $AnalysisJson -Name "historical_source_behavior"
  $historicalRows = @(Get-ObjectValue -Object $historicalBehavior -Name "comparisons")
  $lookbackDays = Get-ObjectValue -Object $historicalBehavior -Name "lookback_days"
  if (-not $lookbackDays) { $lookbackDays = "30" }
  $targetDays = Get-ObjectValue -Object $historicalBehavior -Name "target_days"
  if (-not $targetDays) { $targetDays = 90 }
  $maturityPercent = 0
  try { $maturityPercent = [Math]::Min(100, [Math]::Round(([double]$lookbackDays / [double]$targetDays) * 100, 0)) } catch {}
  $overallBaselineConfidence = if ([double]$lookbackDays -ge 60) { "Moderate" } elseif ([double]$lookbackDays -ge 30) { "Preliminary" } else { "Early" }

  $lines.Add("# 6. Historical Source Behavior Comparison")
  $lines.Add("")
  if ($historicalBehavior -and [bool](Get-ObjectValue -Object $historicalBehavior -Name "available") -and $historicalRows.Count -gt 0) {
    $lines.Add("These metrics compare today's source-level frame distribution against the stored $lookbackDays-day behavior baseline. They describe observed framing and source-selection patterns, not motive or ideology.")
    $lines.Add("")
    $lines.Add("Archive Maturity: Archive Days $lookbackDays; Target Days $targetDays; Maturity $maturityPercent%; Baseline Confidence $overallBaselineConfidence. Historical baselines are useful but still preliminary. Confidence should improve as the archive grows toward $targetDays days.")
    $lines.Add("")
    $lines.Add("| Source | $lookbackDays-Day Dominant Emphasis | Today's Dominant Emphasis | Deviation | Score | Interpretation |")
    $lines.Add("| --- | --- | --- | --- | ---: | --- |")
    foreach ($item in @($historicalRows | Select-Object -First 12)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'source')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'baseline_dominant_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'today_dominant_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'deviation')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'deviation_score')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'interpretation')) |")
    }
    $lines.Add("")
    $lines.Add("## Baseline Confidence by Source")
    $lines.Add("")
    $lines.Add("| Source | Archive Articles | Days Represented | Baseline Confidence |")
    $lines.Add("| --- | ---: | ---: | --- |")
    foreach ($item in @($historicalRows | Select-Object -First 12)) {
      $confidence = Get-ObjectValue -Object $item -Name "baseline_confidence"
      if (-not $confidence) { $confidence = "Low" }
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'source')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'archive_articles')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'days_represented')) | $(ConvertTo-MarkdownCell $confidence) |")
    }
    $lines.Add("")
    $lines.Add("## Source Emphasis Profiles")
    $lines.Add("")
    $lines.Add("These baseline percentages summarize what each represented source has emphasized across the stored archive window. They help separate routine editorial emphasis from unusual daily shifts.")
    $lines.Add("")
    $lines.Add("| Source | Institutional | Security | Humanitarian | Economic | Political | Dominant Baseline |")
    $lines.Add("| --- | ---: | ---: | ---: | ---: | ---: | --- |")
    foreach ($item in @($historicalRows | Select-Object -First 12)) {
      $distribution = Get-ObjectValue -Object $item -Name "baseline_frame_distribution"
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'source')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Institutional')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Security')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Humanitarian')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Economic')) | $(Format-PercentCell (Get-FrameBucketValue -Distribution $distribution -Bucket 'Political')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $item -Name 'baseline_dominant_frame')) |")
    }
    $lines.Add("")
    $lines.Add("The current $lookbackDays-day archive describes observed emphasis, not motive. These values are useful for daily comparison now and should become more stable as the archive grows.")
    $lines.Add("")
    $lines.Add("## Historical Consistency Score")
    $lines.Add("")
    $lines.Add("| Source | Consistency Score | Interpretation |")
    $lines.Add("| --- | ---: | --- |")
    foreach ($item in @($historicalRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('deviation_score') }; Descending = $true } | Select-Object -First 12)) {
      $source = Get-ObjectValue -Object $item -Name "source"
      $score = [Math]::Max(0, [Math]::Round(100.0 - (Get-ObjectNumber -Object $item -Names @("deviation_score")), 0))
      $todayFrame = Get-ObjectValue -Object $item -Name "today_dominant_frame"
      $interpretation = if ($score -ge 80) { "Close to recent baseline." } elseif ($score -ge 50) { "Moderate deviation toward $todayFrame today." } else { "Major deviation toward $todayFrame today." }
      $lines.Add("| $(ConvertTo-MarkdownCell $source) | $score | $(ConvertTo-MarkdownCell $interpretation) |")
    }
    $lines.Add("")
    $lines.Add("## Story-Level Historical Behavior")
    $lines.Add("")
    $lines.Add("| Story | Source Group | $lookbackDays-Day Baseline | Today's Story Frame | Deviation | Interpretation |")
    $lines.Add("| --- | --- | --- | --- | --- | --- |")
    $narrativesForBehavior = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
    if ($narrativesForBehavior.Count -eq 0) { $narrativesForBehavior = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }
    if ($narrativesForBehavior.Count -eq 0) {
      $lines.Add("| No story-level behavior data | - | - | - | - | - |")
    }
    else {
      foreach ($narrative in @($narrativesForBehavior | Select-Object -First 5)) {
        $story = Get-NarrativeTitle -Narrative $narrative
        foreach ($group in @(Get-ObjectValue -Object $narrative -Name "source_group_framing")) {
          $sourceGroup = Get-ObjectValue -Object $group -Name "source_group"
          if (-not $sourceGroup) { continue }
          $todayFrame = @((Get-ObjectValue -Object $group -Name "dominant_frames") | Select-Object -First 1)
          if ($todayFrame.Count -eq 0 -or -not $todayFrame[0]) { $todayFrame = @("Unclassified") }
          $baselineFrame = Get-GroupBaselineFrame -HistoricalRows $historicalRows -SourceGroup $sourceGroup
          $deviation = Get-StoryFrameDeviation -BaselineFrame $baselineFrame -TodayFrame ([string]$todayFrame[0])
          $groupBaselineConfidence = @(
            foreach ($row in @($historicalRows)) {
              if ((Get-BehaviorSourceGroup -Source (Get-ObjectValue -Object $row -Name "source")) -eq $sourceGroup) {
                Get-ObjectValue -Object $row -Name "baseline_confidence"
              }
            }
          ) | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 1
          $confidenceText = if ($groupBaselineConfidence) { [string]$groupBaselineConfidence.Name } else { "Low" }
          $interpretation = if ($confidenceText -eq "Low") { "Baseline too thin for strong conclusions." } elseif ($deviation -eq "High") { "$sourceGroup was more $($todayFrame[0])-focused than its baseline for this story." } elseif ($deviation -eq "Moderate") { "$sourceGroup retained a related baseline emphasis with a noticeable $($todayFrame[0]) shift." } elseif ($deviation -eq "Low") { "$sourceGroup tracked close to its recent baseline." } else { "Baseline data is too thin for a confident comparison." }
          $lines.Add("| $(ConvertTo-MarkdownCell $story) | $(ConvertTo-MarkdownCell $sourceGroup) | $(ConvertTo-MarkdownCell $baselineFrame) | $(ConvertTo-MarkdownCell ([string]$todayFrame[0])) | $(ConvertTo-MarkdownCell $deviation) | $(ConvertTo-MarkdownCell $interpretation) |")
        }
      }
    }
    $similarityRows = @(Get-ObjectValue -Object $historicalBehavior -Name "source_similarity")
    if ($similarityRows.Count -gt 0) {
      $lines.Add("")
      $lines.Add("## Source Similarity Snapshot")
      $lines.Add("")
      $lines.Add("| Source | Most Similar To | Similarity | Confidence | Why |")
      $lines.Add("| --- | --- | ---: | --- | --- |")
      $seenSources = New-Object System.Collections.Generic.HashSet[string]
      foreach ($row in @($similarityRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('similarity_score') }; Descending = $true })) {
        $sourceA = Get-ObjectValue -Object $row -Name "source_a"
        $sourceB = Get-ObjectValue -Object $row -Name "source_b"
        $score = Get-ObjectValue -Object $row -Name "similarity_score"
        if (-not $sourceA -or -not $sourceB -or $seenSources.Contains([string]$sourceA)) { continue }
        if (-not (Test-SourceSimilarityShown -Row $row)) { continue }
        [void]$seenSources.Add([string]$sourceA)
        $confidence = Get-SourceSimilarityConfidence -Row $row
        $lines.Add("| $(ConvertTo-MarkdownCell $sourceA) | $(ConvertTo-MarkdownCell $sourceB) | $(ConvertTo-MarkdownCell $score) | $(ConvertTo-MarkdownCell $confidence) | $(ConvertTo-MarkdownCell (Get-SourceSimilarityWhy -SourceA $sourceA -SourceB $sourceB)) |")
        if ($seenSources.Count -ge 8) { break }
      }
      if ($seenSources.Count -eq 0) {
        $lines.Add("| Similarity pairs omitted | - | - | Low | Archive sample is still too thin for reliable source-pair similarity claims. |")
      }
    }
  }
  else {
    $note = Get-ObjectValue -Object $historicalBehavior -Name "note"
    if (-not $note) { $note = "Historical source behavior baseline was not available for this run." }
    $lines.Add($note)
  }

  $lines.Add("")
  $lines.Add("## Framing Bias & Meaning Assessment")
  $lines.Add("")
  if ($historicalBehavior -and [bool](Get-ObjectValue -Object $historicalBehavior -Name "available") -and $historicalRows.Count -gt 0) {
    $lines.Add("Bias here means observable emphasis, not motive. The comparison below distinguishes routine source behavior from unusual shifts in framing.")
    $lines.Add("")
    $lines.Add("| Source | Historical Pattern | Today's Meaning | Bias / Emphasis Assessment |")
    $lines.Add("| --- | --- | --- | --- |")
    foreach ($item in @($historicalRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('deviation_score') }; Descending = $true } | Select-Object -First 10)) {
      $source = Get-ObjectValue -Object $item -Name "source"
      $baselineFrame = Get-ObjectValue -Object $item -Name "baseline_dominant_frame"
      $todayFrame = Get-ObjectValue -Object $item -Name "today_dominant_frame"
      $deviation = Get-ObjectValue -Object $item -Name "deviation"
      $score = Get-ObjectValue -Object $item -Name "deviation_score"
      $assessment = if ([string]$deviation -eq "High") {
        "Unusual emphasis shift; interpret today's $todayFrame framing as event-driven rather than automatically typical for the source."
      }
      elseif ([string]$deviation -eq "Moderate") {
        "Noticeable emphasis shift; today's frame should be read against a historical $baselineFrame baseline."
      }
      else {
        "Broadly normal for the source; today's framing is consistent with its recent source-emphasis profile."
      }
      $lines.Add("| $(ConvertTo-MarkdownCell $source) | $(ConvertTo-MarkdownCell "$lookbackDays-day baseline: $baselineFrame") | $(ConvertTo-MarkdownCell "Today: $todayFrame; deviation $deviation ($score)") | $(ConvertTo-MarkdownCell $assessment) |")
    }
    $lines.Add("")
    $lines.Add("## Historical Framing Deviation")
    $lines.Add("")
    $lines.Add("| Source | Deviation | Interpretation | Why This Matters |")
    $lines.Add("| --- | --- | --- | --- |")
    foreach ($item in @($historicalRows | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @('deviation_score') }; Descending = $true } | Select-Object -First 10)) {
      $source = Get-ObjectValue -Object $item -Name "source"
      $baselineFrame = Get-ObjectValue -Object $item -Name "baseline_dominant_frame"
      $todayFrame = Get-ObjectValue -Object $item -Name "today_dominant_frame"
      $deviation = Get-ObjectValue -Object $item -Name "deviation"
      $score = Get-ObjectValue -Object $item -Name "deviation_score"
      $interpretation = Get-ObjectValue -Object $item -Name "interpretation"
      $why = Get-FrameMeaningText -Source $source -TodayFrame $todayFrame -BaselineFrame $baselineFrame -Deviation $deviation
      $lines.Add("| $(ConvertTo-MarkdownCell $source) | $(ConvertTo-MarkdownCell "$deviation ($score)") | $(ConvertTo-MarkdownCell $interpretation) | $(ConvertTo-MarkdownCell $why) |")
    }
    $lines.Add("")
    $lines.Add("## Story-Level Reader Impact")
    $lines.Add("")
    $lines.Add("| Story | Source Group | Bias / Emphasis Pattern | Historical Consistency | Reader Impact |")
    $lines.Add("| --- | --- | --- | --- | --- |")
    $narrativesForImpact = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
    if ($narrativesForImpact.Count -eq 0) { $narrativesForImpact = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }
    if ($narrativesForImpact.Count -eq 0) {
      $lines.Add("| No story-level framing data | - | - | - | - |")
    }
    else {
      foreach ($narrative in @($narrativesForImpact | Select-Object -First 5)) {
        $story = Get-NarrativeTitle -Narrative $narrative
        foreach ($group in @(Get-ObjectValue -Object $narrative -Name "source_group_framing")) {
          $sourceGroup = Get-ObjectValue -Object $group -Name "source_group"
          if (-not $sourceGroup) { continue }
          $todayFrame = @((Get-ObjectValue -Object $group -Name "dominant_frames") | Select-Object -First 1)
          if ($todayFrame.Count -eq 0 -or -not $todayFrame[0]) { $todayFrame = @("Unclassified") }
          $baselineFrame = Get-GroupBaselineFrame -HistoricalRows $historicalRows -SourceGroup $sourceGroup
          $deviation = Get-StoryFrameDeviation -BaselineFrame $baselineFrame -TodayFrame ([string]$todayFrame[0])
          $groupBaselineConfidence = @(
            foreach ($row in @($historicalRows)) {
              if ((Get-BehaviorSourceGroup -Source (Get-ObjectValue -Object $row -Name "source")) -eq $sourceGroup) {
                Get-ObjectValue -Object $row -Name "baseline_confidence"
              }
            }
          ) | Where-Object { $_ } | Group-Object | Sort-Object Count -Descending | Select-Object -First 1
          $confidenceText = if ($groupBaselineConfidence) { [string]$groupBaselineConfidence.Name } else { "Low" }
          $consistency = if ($confidenceText -eq "Low") { "Baseline too thin for strong conclusions" } elseif ($deviation -eq "Low") { "Consistent with baseline" } elseif ($deviation -eq "Moderate") { "Moderate shift from $baselineFrame" } elseif ($deviation -eq "High") { "Major shift from $baselineFrame" } else { "Insufficient baseline" }
          $impact = if ($confidenceText -eq "Low") { "Reader-impact interpretation is limited because the source group's historical baseline is still thin." } else { Get-FrameMeaningText -Source $sourceGroup -TodayFrame ([string]$todayFrame[0]) -BaselineFrame $baselineFrame -Deviation $deviation }
          $lines.Add("| $(ConvertTo-MarkdownCell $story) | $(ConvertTo-MarkdownCell $sourceGroup) | $(ConvertTo-MarkdownCell (Get-BiasPatternLabel -Frame ([string]$todayFrame[0]))) | $(ConvertTo-MarkdownCell $consistency) | $(ConvertTo-MarkdownCell $impact) |")
        }
      }
    }
  }
  else {
    $lines.Add("Historical framing baseline was unavailable, so this run cannot assess whether today's source framing was normal or unusual compared with recent behavior.")
  }

  $lines.Add("")
  $lines.Add("# 7. Coverage Gaps & Evidence Confidence")
  $lines.Add("")
  $lines.Add("## Coverage Density Table")
  $lines.Add("")
  $lines.Add("| Story | Reuters | AP | CNN | Fox | NBC | BBC | AJ | CNBC | FT/Bloomberg/WSJ | Total |")
  $lines.Add("| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |")

  $densityRows = @(Get-ObjectValue -Object $AnalysisJson -Name "coverage_density")
  if ($densityRows.Count -eq 0) {
    $lines.Add("| No coverage-density data | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |")
  }
  else {
    foreach ($item in @($densityRows | Select-Object -First 5)) {
      $story = ConvertTo-MarkdownCell -Value (Get-ObjectValue -Object $item -Name "narrative")
      $total = Get-ObjectValue -Object $item -Name "total"
      if (-not $total) { $total = "0" }
      $lines.Add("| $story | $(Get-CoverageCell -DensityItem $item -SourceNames @('Reuters')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('AP News', 'AP')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('CNN')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('Fox News', 'Fox')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('NBC News', 'NBC')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('BBC News', 'BBC')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('Al Jazeera', 'AJ')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('CNBC')) | $(Get-CoverageCell -DensityItem $item -SourceNames @('Financial Times', 'Bloomberg', 'Wall Street Journal', 'WSJ')) | $(ConvertTo-MarkdownCell -Value $total) |")
    }
  }

  $lines.Add("")
  $lines.Add("## Coverage Gap Analysis")
  $lines.Add("")
    $lines.Add("| Story | Covered By | Limited Representation |")
    $lines.Add("| --- | --- | --- |")
  $narrativesForGaps = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  if ($narrativesForGaps.Count -eq 0) { $narrativesForGaps = @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") }
  if ($narrativesForGaps.Count -eq 0) {
    $lines.Add("| No narrative gap data | - | - |")
  }
  else {
    foreach ($narrative in @($narrativesForGaps | Select-Object -First 5)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-NarrativeTitle -Narrative $narrative)) | $(ConvertTo-MarkdownCell (Get-NarrativeCoveredByText -Narrative $narrative)) | $(ConvertTo-MarkdownCell (Get-NarrativeLimitedCoverageText -Narrative $narrative)) |")
    }
  }

  $lines.Add("")
  $evidenceConfidenceMarkdown = New-CoverageNotesMarkdown -AnalysisJson $AnalysisJson
  if (-not [string]::IsNullOrWhiteSpace($evidenceConfidenceMarkdown)) {
    $lines.Add($evidenceConfidenceMarkdown)
    $lines.Add("")
  }
  $evidenceTraceMapMarkdown = New-EvidenceTraceMapMarkdown -AnalysisJson $AnalysisJson
  if (-not [string]::IsNullOrWhiteSpace($evidenceTraceMapMarkdown)) {
    $lines.Add($evidenceTraceMapMarkdown)
    $lines.Add("")
  }
  $lines.Add("## Source Role Table")
  $lines.Add("")
  $lines.Add("| Source | Role | Strongest Contribution | Limitation |")
  $lines.Add("| --- | --- | --- | --- |")
  foreach ($source in @(Get-ObjectValue -Object $AnalysisJson -Name "source_coverage")) {
    $outlet = [string](Get-ObjectValue -Object $source -Name "outlet")
    if (-not $outlet) { continue }
    $topics = @(
      @(
        foreach ($topicObject in @(Get-ObjectValue -Object $source -Name "primary_topics")) {
          $topicName = Get-ObjectValue -Object $topicObject -Name "topic"
          if ($topicName) { [string]$topicName }
        }
      ) | Select-Object -First 2
    )
    $contribution = if ($topics.Count -gt 0) { $topics -join ", " } else { Get-ObjectValue -Object $source -Name "access_note" }
    if (-not $contribution) { $contribution = ConvertTo-DisplayValue -Value ([string](Get-ObjectValue -Object $source -Name "source_category")) }
    $fullText = Get-ObjectNumber -Object $source -Names @("full_text_records")
    $metadata = Get-ObjectNumber -Object $source -Names @("metadata_only_records")
    $used = Get-ObjectNumber -Object $source -Names @("records_used_for_analysis")
    $limitation = if ($metadata -gt 0 -and $fullText -eq 0) { "Metadata/snippet signal only" } elseif ($used -eq 0) { "No retained intelligence records" } else { "Limited to current dataset" }
    $lines.Add("| $(ConvertTo-MarkdownCell $outlet) | $(ConvertTo-MarkdownCell (Get-SourceRoleDescription -Source $outlet)) | $(ConvertTo-MarkdownCell $contribution) | $(ConvertTo-MarkdownCell $limitation) |")
  }

  $lines.Add("")
  $lines.Add("# 8. Topic and Entity Intelligence")
  $lines.Add("")
  $lines.Add("## Topic Intelligence")
  $lines.Add("")
  $lines.Add("| Topic | Presence | Momentum | Evidence Strength | Validated Records | Sources | Source Groups | Primary Entities | Countries | Organizations | Dominant Frames | Notes |")
  $lines.Add("| --- | --- | --- | --- | ---: | ---: | ---: | --- | --- | --- | --- | --- |")
  $topicProfiles = @((Get-ObjectValue -Object $AnalysisJson -Name "topic_profiles") | Where-Object { $null -ne $_ })
  $topicRows = @((Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence") | Where-Object { $null -ne $_ })
  if ($topicProfiles.Count -gt 0) {
    foreach ($item in @($topicProfiles | Select-Object -First 10)) {
      $topic = Get-ObjectValue -Object $item -Name "topic"
      $presence = Get-ObjectValue -Object $item -Name "presence"
      $momentum = Get-ObjectValue -Object $item -Name "momentum"
      $primaryEntities = @((Get-ObjectValue -Object $item -Name "primary_entities") | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity ([string]$_)) } | Select-Object -Unique -First 5)
      $countries = @((Get-ObjectValue -Object $item -Name "countries") | Where-Object { $_ } | Select-Object -Unique -First 5)
      $organizations = @((Get-ObjectValue -Object $item -Name "organizations") | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity ([string]$_)) } | Select-Object -Unique -First 5)
      $frames = @((Get-ObjectValue -Object $item -Name "dominant_frames") | Where-Object { $_ } | Select-Object -Unique -First 4)
      $evidenceStrength = Get-ObjectValue -Object $item -Name "evidence_strength"
      $validatedRecords = Get-ObjectValue -Object $item -Name "validated_records"
      $sources = Get-ObjectValue -Object $item -Name "sources"
      $sourceGroups = Get-ObjectValue -Object $item -Name "source_groups"
      $notes = Get-ObjectValue -Object $item -Name "notes"
      if (-not $notes) { $notes = "Validated topic/entity lane from retained narrative records." }
      $lines.Add("| $(ConvertTo-MarkdownCell $topic) | $(ConvertTo-MarkdownCell $presence) | $(ConvertTo-MarkdownCell $momentum) | $(ConvertTo-MarkdownCell $evidenceStrength) | $(ConvertTo-MarkdownCell $validatedRecords) | $(ConvertTo-MarkdownCell $sources) | $(ConvertTo-MarkdownCell $sourceGroups) | $(ConvertTo-MarkdownCell (@($primaryEntities) -join ', ')) | $(ConvertTo-MarkdownCell (@($countries) -join ', ')) | $(ConvertTo-MarkdownCell (@($organizations) -join ', ')) | $(ConvertTo-MarkdownCell (@($frames) -join ', ')) | $(ConvertTo-MarkdownCell $notes) |")
    }
  }
  elseif ($topicRows.Count -eq 0) {
    $lines.Add("| No topic-intelligence data | Low | Not assessed | - | - | - | Insufficient | Structured analyzer did not produce topic rows |")
  }
  else {
    $entityCategoryMap = @{}
    $countryNames = @("Iran", "Israel", "Lebanon", "Kuwait", "Gaza", "Ukraine", "Russia", "United States", "Hungary", "Colombia", "China", "Mexico", "France", "Germany", "United Kingdom", "Saudi Arabia", "Qatar", "Turkey", "India", "Pakistan")
    foreach ($categoryObject in @(Get-ObjectValue -Object (Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence") -Name "categories")) {
      $categoryName = [string](Get-ObjectValue -Object $categoryObject -Name "category")
      foreach ($item in @(Get-ObjectValue -Object $categoryObject -Name "items")) {
        $name = Get-ObjectValue -Object $item -Name "Name"
        if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
        if ($name) { $entityCategoryMap[[string]$name] = $categoryName }
      }
    }
    foreach ($item in @($topicRows | Select-Object -First 10)) {
      $topic = Get-ObjectValue -Object $item -Name "topic"
      $presence = Get-ObjectValue -Object $item -Name "presence"
      $momentum = Get-ObjectValue -Object $item -Name "momentum"
      $validEntities = @(
        foreach ($entity in @(Get-ObjectValue -Object $item -Name "key_entities")) {
          $entityText = [string]$entity
          if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
          if (Test-MetadataEntityName -Entity $entityText) { continue }
          if ($entityText -match "(?i)^(with|is trump|article|report|story|news|today)$") { continue }
          if (Test-TopicEntityMatch -Topic ([string]$topic) -Entity $entityText) { $entityText }
        }
      ) | Select-Object -Unique
      $countries = @(
        foreach ($entity in @($validEntities)) {
          $categoryName = if ($entityCategoryMap.ContainsKey([string]$entity)) { [string]$entityCategoryMap[[string]$entity] } else { "" }
          if ($categoryName -match "(?i)countries|regions" -or $countryNames -contains [string]$entity) { [string]$entity }
        }
      ) | Select-Object -Unique -First 5
      $organizations = @(
        foreach ($entity in @($validEntities)) {
          $categoryName = if ($entityCategoryMap.ContainsKey([string]$entity)) { [string]$entityCategoryMap[[string]$entity] } else { "" }
          if ($categoryName -match "(?i)organizations|institutions|companies|military|parties") { [string]$entity }
        }
      ) | Select-Object -Unique -First 5
      $frames = @(
        foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
          $storyText = "$(Get-NarrativeTitle -Narrative $story) $(Get-NarrativeEvidenceText -Narrative $story)"
          if ($topic -and $storyText -match "(?i)$([regex]::Escape([string]$topic))") {
            foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing")) {
              foreach ($frame in @(Get-ObjectValue -Object $group -Name "dominant_frames")) {
                if ($frame) { [string]$frame }
              }
            }
          }
        }
      ) | Select-Object -Unique -First 4
      if (@($frames).Count -eq 0) {
        $frames = @((Get-ObjectValue -Object $item -Name "dominant_frames") | Where-Object { $_ } | Select-Object -First 4)
      }
      $notes = Get-ObjectValue -Object $item -Name "notes"
      if (-not $notes) { $notes = "Validated topic/entity lane from retained narratives." }
      $evidenceStrength = "Moderate"
      $lines.Add("| $(ConvertTo-MarkdownCell $topic) | $(ConvertTo-MarkdownCell $presence) | $(ConvertTo-MarkdownCell $momentum) | $(ConvertTo-MarkdownCell (@($validEntities | Select-Object -First 5) -join ', ')) | $(ConvertTo-MarkdownCell (@($countries) -join ', ')) | $(ConvertTo-MarkdownCell (@($organizations) -join ', ')) | $(ConvertTo-MarkdownCell (@($frames) -join ', ')) | $(ConvertTo-MarkdownCell $evidenceStrength) | $(ConvertTo-MarkdownCell $notes) |")
    }
  }

  $lines.Add("")
  $lines.Add("## Entity Intelligence")
  foreach ($table in @(
      [pscustomobject]@{ Heading = "Countries / Regions"; Categories = @("Countries") },
      [pscustomobject]@{ Heading = "Organizations / Institutions"; Categories = @("Organizations", "Companies", "Military Groups", "Parties") },
      [pscustomobject]@{ Heading = "People"; Categories = @("People") }
    )) {
    $lines.Add("")
    $lines.Add("### $($table.Heading)")
    $lines.Add("")
    $lines.Add("| Entity | Mentions | Connected Story |")
    $lines.Add("| --- | ---: | --- |")
    $entityRows = @(Get-EntityRowsByCategory -AnalysisJson $AnalysisJson -Categories $table.Categories -Limit 8)
    if ($entityRows.Count -eq 0) {
      $lines.Add("| None detected | 0 | - |")
    }
    else {
      foreach ($row in $entityRows) {
        $lines.Add("| $(ConvertTo-MarkdownCell $row.entity) | $(ConvertTo-MarkdownCell $row.mentions) | $(ConvertTo-MarkdownCell $row.story) |")
      }
    }
  }

  $lines.Add("")
  return ($lines -join "`n")
}

function Remove-GeneratedAppendixSection {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return $Text
  }

  $match = [regex]::Match($Text, "(?im)^\s*#\s*(?:(?:7|9|10)\.\s*)?Appendix\b")
  if (-not $match.Success) {
    return $Text
  }

  return $Text.Substring(0, $match.Index).TrimEnd()
}

function Remove-GeneratedReportSection {
  param(
    [string] $Markdown,
    [string] $SectionNumber
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) {
    return $Markdown
  }

  $pattern = "(?im)^[ \t]*#[ \t]*$([regex]::Escape($SectionNumber))\.[ \t]+.*$"
  $match = [regex]::Match($Markdown, $pattern)
  if (-not $match.Success) {
    return $Markdown
  }

  $searchStart = $match.Index + $match.Length
  $next = [regex]::Match($Markdown.Substring($searchStart), "(?im)^[ \t]*#[ \t]*\d+\.[ \t]+")
  if ($next.Success) {
    $endIndex = $searchStart + $next.Index
    return ($Markdown.Substring(0, $match.Index).TrimEnd() + "`n`n" + $Markdown.Substring($endIndex).TrimStart()).Trim()
  }

  return $Markdown.Substring(0, $match.Index).TrimEnd()
}

function Insert-MarkdownAfterNumberedSection {
  param(
    [AllowNull()][string] $Markdown,
    [string] $SectionNumber,
    [AllowNull()][string] $InsertMarkdown
  )

  if ([string]::IsNullOrWhiteSpace($InsertMarkdown)) { return $Markdown }
  $insert = $InsertMarkdown.Trim()
  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $insert }

  $pattern = "(?im)^[ \t]*#[ \t]*$([regex]::Escape($SectionNumber))\.[ \t]+.*$"
  $match = [regex]::Match($Markdown, $pattern)
  if (-not $match.Success) {
    return ($Markdown.TrimEnd() + "`n`n" + $insert).Trim()
  }

  $searchStart = $match.Index + $match.Length
  $next = [regex]::Match($Markdown.Substring($searchStart), "(?im)^[ \t]*#[ \t]*\d+\.[ \t]+")
  if ($next.Success) {
    $endIndex = $searchStart + $next.Index
    return ($Markdown.Substring(0, $endIndex).TrimEnd() + "`n`n" + $insert + "`n`n" + $Markdown.Substring($endIndex).TrimStart()).Trim()
  }

  return ($Markdown.TrimEnd() + "`n`n" + $insert).Trim()
}

function Remove-UnnumberedReportSection {
  param(
    [string] $Markdown,
    [string] $HeadingText
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or [string]::IsNullOrWhiteSpace($HeadingText)) {
    return $Markdown
  }

  $headingPattern = [regex]::Escape($HeadingText).Replace("\ ", "[ \t]+")
  $pattern = "(?im)^[ \t]*#[ \t]*$headingPattern[ \t]*$"
  $match = [regex]::Match($Markdown, $pattern)
  if (-not $match.Success) { return $Markdown }

  $searchStart = $match.Index + $match.Length
  $next = [regex]::Match($Markdown.Substring($searchStart), "(?im)^[ \t]*#[ \t]+")
  if ($next.Success) {
    $endIndex = $searchStart + $next.Index
    return ($Markdown.Substring(0, $match.Index).TrimEnd() + "`n`n" + $Markdown.Substring($endIndex).TrimStart()).Trim()
  }

  return $Markdown.Substring(0, $match.Index).TrimEnd()
}

# Merge the local-AI analysis body with deterministic tables while stripping AI-generated duplicates.
function Merge-FinalReportMarkdown {
  param(
    [string] $AiMarkdown,
    [string] $ProgrammaticTablesMarkdown
  )

  $cleanAi = if ($AiMarkdown) { $AiMarkdown.Trim() } else { "" }
  $cleanAi = [regex]::Replace($cleanAi, "(?is)^\s*```(?:markdown)?\s*", "")
  $cleanAi = [regex]::Replace($cleanAi, "(?is)\s*```\s*$", "")
  $cleanAi = Remove-GeneratedAppendixSection -Text $cleanAi
  $cleanAi = Remove-UnnumberedReportSection -Markdown $cleanAi -HeadingText "Other Notable Developments"
  $cleanAi = Remove-UnnumberedReportSection -Markdown $cleanAi -HeadingText "Emerging Signals"
  $cleanAi = Remove-UnnumberedReportSection -Markdown $cleanAi -HeadingText "Watchlist: Near-Promotion Narratives"

  $crossSourceHeading = [regex]::new("(?im)^[ \t]*#[ \t]*(?:3|5)\.[ \t]*Cross-Source Framing & Narrative Analysis\b.*$")
  $cleanAi = $crossSourceHeading.Replace($cleanAi, "# 5. Cross-Source Framing & Narrative Analysis", 1)
  $neutralHeading = [regex]::new("(?im)^[ \t]*#[ \t]*(?:6|8|9)\.[ \t]*Neutral Combined Summary\b.*$")
  $cleanAi = $neutralHeading.Replace($cleanAi, "# 9. Neutral Combined Summary", 1)

  foreach ($sectionNumber in @("6", "7", "8", "10")) {
    $cleanAi = Remove-GeneratedReportSection -Markdown $cleanAi -SectionNumber $sectionNumber
  }

  $neutralMatch = [regex]::Match($cleanAi, "(?im)^\s*#\s*9\.\s*Neutral Combined Summary\b")
  if ($neutralMatch.Success) {
    return ($cleanAi.Substring(0, $neutralMatch.Index).TrimEnd() + "`n`n" + $ProgrammaticTablesMarkdown.Trim() + "`n`n" + $cleanAi.Substring($neutralMatch.Index).TrimStart()).Trim()
  }

  return ($cleanAi.TrimEnd() + "`n`n" + $ProgrammaticTablesMarkdown.Trim()).Trim()
}

function Get-AppendixRecordCountFromMarkdown {
  param([string] $Markdown)

  $appendixMatch = [regex]::Match($Markdown, "(?im)^\s*#\s*10\.\s*Appendix\b")
  if (-not $appendixMatch.Success) {
    return 0
  }

  $appendixText = $Markdown.Substring($appendixMatch.Index)
  return @([regex]::Matches($appendixText, "(?im)^\s*##\s+")).Count
}

# Inspect the final Markdown for required sections, bad starts, truncation, and appendix balance.
function New-FinalReportStats {
  param(
    [string] $AiOutput,
    [string] $FinalMarkdown,
    [int] $AppendixRecordCount
  )

  $required = [ordered]@{
    has_executive_summary = "(?im)^\s*#\s*1\.\s*Executive Summary\b"
    has_top_stories = "(?im)^\s*#\s*2\.\s*Top (?:(?:\d+\s+)?Stories|Story) Today\b"
    has_secondary_developments = "(?im)^\s*#\s*3\.\s*Secondary Developments Worth Monitoring\b"
    has_daily_change_comparison = "(?im)^\s*#\s*4\.\s*What Changed Since Yesterday\b"
    has_cross_source_analysis = "(?im)^\s*#\s*5\.\s*Cross-Source Framing & Narrative Analysis\b"
    has_historical_source_behavior = "(?im)^\s*#\s*6\.\s*Historical Source Behavior Comparison\b"
    has_coverage_confidence = "(?im)^\s*#\s*7\.\s*Coverage Gaps & Evidence Confidence\b"
    has_topic_intelligence = "(?im)^\s*#\s*8\.\s*Topic and Entity Intelligence\b"
    has_neutral_combined_summary = "(?im)^\s*#\s*9\.\s*Neutral Combined Summary\b"
    has_appendix = "(?im)^\s*#\s*10\.\s*Appendix\b"
  }

  $stats = [ordered]@{
    ai_output_chars = if ($AiOutput) { $AiOutput.Length } else { 0 }
    ai_output_lines = if ($AiOutput) { @($AiOutput -split "\r?\n").Count } else { 0 }
    final_report_chars = if ($FinalMarkdown) { $FinalMarkdown.Length } else { 0 }
    final_report_lines = if ($FinalMarkdown) { @($FinalMarkdown -split "\r?\n").Count } else { 0 }
  }

  $missing = New-Object System.Collections.Generic.List[string]
  $sectionIndexes = [ordered]@{}
  foreach ($item in $required.GetEnumerator()) {
    $match = [regex]::Match($FinalMarkdown, $item.Value)
    $present = $match.Success
    $stats[$item.Key] = $present
    if (-not $present) { $missing.Add($item.Key) }
    else { $sectionIndexes[$item.Key] = $match.Index }
  }

  $badStart = $false
  if ($FinalMarkdown -match "(?is)^\s*(the provided text appears|the document outlines|this appears to be|here is a summary of the guidelines)") {
    $badStart = $true
  }

  $firstNumberedHeading = [regex]::Match($FinalMarkdown, "(?im)^\s*#\s*(\d+)\.\s+")
  $startsWithExpectedSection = ($firstNumberedHeading.Success -and $firstNumberedHeading.Groups[1].Value -eq "1")

  $sectionOrderValid = $true
  $lastIndex = -1
  foreach ($key in @($required.Keys)) {
    if (-not $sectionIndexes.Contains($key)) {
      $sectionOrderValid = $false
      break
    }
    if ($sectionIndexes[$key] -le $lastIndex) {
      $sectionOrderValid = $false
      break
    }
    $lastIndex = $sectionIndexes[$key]
  }

  $stats["appendix_record_count"] = $AppendixRecordCount
  $executiveSummaryLength = Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "1")
  $topStoriesLength = Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "2")
  $stats["executive_summary_content_chars"] = $executiveSummaryLength
  $stats["top_stories_content_chars"] = $topStoriesLength
  $stats["has_executive_summary_content"] = ($executiveSummaryLength -ge 120)
  $stats["has_top_stories_content"] = ($topStoriesLength -ge 120)
  $stats["final_report_has_boilerplate"] = Test-EvidenceBoilerplateText -Text $FinalMarkdown
  $stats["bad_instruction_summary_start"] = $badStart
  $stats["starts_with_expected_section"] = $startsWithExpectedSection
  $stats["section_order_valid"] = $sectionOrderValid
  $stats["possible_truncation"] = ($missing.Count -gt 0 -or $badStart -or -not $startsWithExpectedSection -or -not $sectionOrderValid -or $executiveSummaryLength -lt 120 -or $topStoriesLength -lt 120)
  $stats["missing_sections"] = @($missing.ToArray())

  return [pscustomobject]$stats
}

function Test-RejectedNarrativeMentionAllowed {
  param(
    [string] $Markdown,
    [string] $NarrativeName
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or [string]::IsNullOrWhiteSpace($NarrativeName)) {
    return $true
  }

  $matches = [regex]::Matches($Markdown, [regex]::Escape($NarrativeName), [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
  if ($matches.Count -eq 0) {
    return $true
  }

  foreach ($match in $matches) {
    $start = [Math]::Max(0, $match.Index - 260)
    $end = [Math]::Min($Markdown.Length, $match.Index + $match.Length + 260)
    $context = $Markdown.Substring($start, $end - $start)

    $allowedHistoricalContext = $context -match "(?is)(declining\s*/\s*not\s+retained|fading\s*/?\s*not\s+retained|not\s+retained\s+(?:as|by|today|in)|present\s+in\s+(?:the\s+)?(?:latest\s+)?prior\s+archive|previous\s+archived?\s+report|prior\s+archive|narrative\s+lifecycle|narrative\s+movement|what\s+changed\s+since\s+yesterday|dropped)"
    if (-not $allowedHistoricalContext) {
      return $false
    }
  }

  return $true
}

# Validate that rejected or ungrounded narratives did not leak into the final Markdown.
function Test-FinalNarrativeIntegrity {
  param(
    [object] $AnalysisJson,
    [string] $FinalMarkdown,
    [string] $KeyDevelopmentDebugPath = "",
    [string] $TopicIntelligenceDebugPath = "",
    [string] $CategoryValidationDebugPath = "",
    [AllowNull()][object] $PipelineConsistencyCheck = $null
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $storyRows = @(Get-ObjectValue -Object $summary -Name "story_rows")
  $failures = New-Object System.Collections.Generic.List[string]

  $activeZeroRecords = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $count = Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")
      if ($count -le 0) { Get-NarrativeTitle -Narrative $story }
    }
  )
  if (@($activeZeroRecords).Count -gt 0) {
    $failures.Add("zero-record active story detected: $($activeZeroRecords -join ', ')")
  }

  if (-not [string]::IsNullOrWhiteSpace($FinalMarkdown)) {
    $appendixMatch = [regex]::Match($FinalMarkdown, "(?im)^\s*#\s*10\.\s*Appendix\b")
    $analysisMarkdown = if ($appendixMatch.Success) { $FinalMarkdown.Substring(0, $appendixMatch.Index) } else { $FinalMarkdown }
    $appendixMarkdown = if ($appendixMatch.Success) { $FinalMarkdown.Substring($appendixMatch.Index) } else { "" }
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ([string]::IsNullOrWhiteSpace($name)) { continue }
      if (-not (Test-RejectedNarrativeMentionAllowed -Markdown $analysisMarkdown -NarrativeName $name)) {
        $failures.Add("rejected story appears in final markdown: $name")
      }
      elseif ($appendixMarkdown -match "(?im)^\s*##\s*$([regex]::Escape($name))\s*$") {
        $failures.Add("rejected story appears as appendix evidence heading: $name")
      }
    }
  }

  $topStoriesMarkdownForValidation = if (-not [string]::IsNullOrWhiteSpace($FinalMarkdown)) { Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "2" } else { "" }
  $finalKeyDevelopmentBulletCount = 0
  foreach ($blockMatch in @([regex]::Matches($topStoriesMarkdownForValidation, "(?is)Key Developments:\s*(.*?)(?:\r?\n\s*Why It Matters:|\z)"))) {
    $finalKeyDevelopmentBulletCount += @([regex]::Matches($blockMatch.Groups[1].Value, "(?im)^\s*-\s+\S")).Count
  }
  $debugInvalidKeyDevelopmentCandidateCount = 0
  $finalInvalidKeyDevelopmentCount = 0

  if (-not [string]::IsNullOrWhiteSpace($FinalMarkdown) -and (Test-EvidenceBoilerplateText -Text $FinalMarkdown)) {
    $failures.Add("author-bio or publisher boilerplate still appears in final markdown")
  }
  if ((Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "1")) -lt 120) {
    $failures.Add("Executive Summary section is blank or too short after final cleanup")
  }
  if ((Get-MarkdownBodyContentLength -Body (Get-MarkdownNumberedSectionBody -Markdown $FinalMarkdown -SectionNumber "2")) -lt 120) {
    $failures.Add("Top Stories section is blank or too short after final cleanup")
  }

  foreach ($storyObject in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
    $story = Get-NarrativeTitle -Narrative $storyObject
    $confidence = [string](Get-ObjectValue -Object $storyObject -Name "cluster_confidence")
    if (-not $confidence) { $confidence = [string](Get-ObjectValue -Object $storyObject -Name "confidence") }
    $contamination = [double](Get-ObjectNumber -Object $storyObject -Names @("contamination_rate"))
    $validatedCount = [double](Get-ObjectNumber -Object $storyObject -Names @("validated_records_count", "record_count", "records_count"))
    if ($contamination -gt 30 -and $validatedCount -lt 2) {
      $failures.Add("story '$story' contamination exceeds 30% with fewer than two validated records")
    }
    if ($confidence -eq "Low") {
      $failures.Add("top story '$story' is low confidence")
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($KeyDevelopmentDebugPath) -and (Test-Path -LiteralPath $KeyDevelopmentDebugPath -PathType Leaf)) {
    try {
      $keyRows = @(Import-Csv -LiteralPath $KeyDevelopmentDebugPath)
      # The debug CSV keeps rejected candidate bullets for auditability. Only fail
      # when a rejected candidate still appears in the final Top Story Markdown.
      $debugInvalidKeyDevelopmentCandidateCount = @($keyRows | Where-Object { $_.validated_true_false -match "(?i)^(false|0|no)$" }).Count
      $invalidKeyRows = @($keyRows | Where-Object {
          $_.validated_true_false -match "(?i)^(false|0|no)$" -and
          (
            [string]::IsNullOrWhiteSpace($topStoriesMarkdownForValidation) -or
            (
              -not [string]::IsNullOrWhiteSpace([string]$_.key_development) -and
              $topStoriesMarkdownForValidation -match [regex]::Escape([string]$_.key_development)
            ) -or
            (
              -not [string]::IsNullOrWhiteSpace([string]$_.source_article) -and
              $topStoriesMarkdownForValidation -match [regex]::Escape([string]$_.source_article)
            )
          )
        })
      $finalInvalidKeyDevelopmentCount = $invalidKeyRows.Count
      if ($finalInvalidKeyDevelopmentCount -gt 0) {
        $failures.Add("$finalInvalidKeyDevelopmentCount key development(s) lack a validated source article")
      }
    }
    catch {}
  }

  if (-not [string]::IsNullOrWhiteSpace($TopicIntelligenceDebugPath) -and (Test-Path -LiteralPath $TopicIntelligenceDebugPath -PathType Leaf)) {
    try {
      $topicRows = @(Import-Csv -LiteralPath $TopicIntelligenceDebugPath)
      $invalidIncluded = @($topicRows | Where-Object {
          $_.included_true_false -match "(?i)^(true|1|yes)$" -and
          $_.entity -match "(?i)(correspondent|reporter|editor|producer|writer|news digital|platforms editor)"
        })
      if ($invalidIncluded.Count -gt 0) {
        $failures.Add("$($invalidIncluded.Count) topic/entity validation issue(s) detected")
      }
    }
    catch {}
  }

  if (-not [string]::IsNullOrWhiteSpace($CategoryValidationDebugPath) -and (Test-Path -LiteralPath $CategoryValidationDebugPath -PathType Leaf)) {
    try {
      $categoryRows = @(Import-Csv -LiteralPath $CategoryValidationDebugPath)
      $impossibleRows = @($categoryRows | Where-Object {
          $isImpossible = $_.impossible_category_violation -match "(?i)^(true|1|yes)$"
          $isExcluded = $_.excluded_true_false -match "(?i)^(true|1|yes)$"
          $wasCorrected = $_.final_decision -match "(?i)corrected to alternate category" -and
            $_.final_category -and
            $_.final_category -notmatch "(?i)^low-confidence"
          $isImpossible -and -not $isExcluded -and -not $wasCorrected
        })
      if ($impossibleRows.Count -gt 0) {
        $failures.Add("$($impossibleRows.Count) impossible category mismatch(es) remain active")
      }
    }
    catch {}
  }

  foreach ($row in @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })) {
    $assemblyStrength = [string](Get-ObjectValue -Object $row -Name "assembly_evidence_strength")
    $proposedPromotion = [string](Get-ObjectValue -Object $row -Name "proposed_promotion")
    $finalLane = [string](Get-ObjectValue -Object $row -Name "final_validation_lane")
    $appears = [bool](Get-ObjectValue -Object $row -Name "appears_in_report")
    $hardFailure = [string](Get-ObjectValue -Object $row -Name "validation_reject_reason")
    if ($assemblyStrength -in @("Strong", "Very Strong") -and $proposedPromotion -match "(?i)Top Story Candidate" -and -not $appears -and [string]::IsNullOrWhiteSpace($hardFailure)) {
      $candidateTitle = [string](Get-ObjectValue -Object $row -Name "candidate_title")
      $failures.Add("strong assembly candidate disappeared without hard failure reason: $candidateTitle")
    }
    if ($assemblyStrength -in @("Strong", "Very Strong") -and $proposedPromotion -match "(?i)Top Story Candidate" -and $finalLane -eq "Rejected" -and [string]::IsNullOrWhiteSpace($hardFailure)) {
      $candidateTitle = [string](Get-ObjectValue -Object $row -Name "candidate_title")
      $failures.Add("strong assembly candidate rejected without hard failure reason: $candidateTitle")
    }
  }

  if ($PipelineConsistencyCheck -and -not [bool](Get-ObjectValue -Object $PipelineConsistencyCheck -Name "counts_match")) {
    foreach ($mismatch in @((Get-ObjectValue -Object $PipelineConsistencyCheck -Name "mismatches") | Where-Object { $_ })) {
      $failures.Add("Pipeline consistency mismatch: $mismatch")
    }
  }

  $boilerplateRemaining = [int](Get-ObjectNumber -Object $summary -Names @("boilerplate_remaining_count"))
  if ($boilerplateRemaining -gt 0) {
    $failures.Add("$boilerplateRemaining boilerplate item(s) remained or were excluded during cleanup")
  }

  $finalValidKeyDevelopmentCount = [Math]::Max(0, $finalKeyDevelopmentBulletCount - $finalInvalidKeyDevelopmentCount)
  $finalKeyDevelopmentValidationRate = if ($finalKeyDevelopmentBulletCount -gt 0) {
    [Math]::Round(($finalValidKeyDevelopmentCount / [double]$finalKeyDevelopmentBulletCount) * 100, 1)
  }
  elseif ($finalInvalidKeyDevelopmentCount -eq 0) {
    100.0
  }
  else {
    0.0
  }

  return [pscustomobject][ordered]@{
    passed = ($failures.Count -eq 0)
    failures = @($failures.ToArray())
    final_key_development_count = $finalKeyDevelopmentBulletCount
    final_invalid_key_development_count = $finalInvalidKeyDevelopmentCount
    final_key_development_validation_rate = $finalKeyDevelopmentValidationRate
    debug_invalid_key_development_candidate_count = $debugInvalidKeyDevelopmentCandidateCount
  }
}

function Remove-InvalidAiStoryBlocks {
  param(
    [AllowNull()][string] $Markdown,
    [string[]] $AllowedStoryNames
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $allowedKeys = New-Object System.Collections.Generic.HashSet[string]
  foreach ($name in @($AllowedStoryNames)) {
    $key = Get-NormalizedRecordTitleKey -Title $name
    if ($key) { [void]$allowedKeys.Add($key) }
  }
  if ($allowedKeys.Count -eq 0) { return $Markdown }

  $matches = @([regex]::Matches($Markdown, "(?im)^\s*##\s*Story\s+\d+\s*:\s*(.+?)\s*$"))
  if ($matches.Count -eq 0) { return $Markdown }

  $removeRanges = New-Object System.Collections.Generic.List[object]
  for ($i = 0; $i -lt $matches.Count; $i++) {
    $match = $matches[$i]
    $title = $match.Groups[1].Value.Trim()
    $titleKey = Get-NormalizedRecordTitleKey -Title $title
    $allowed = $false
    foreach ($allowedKey in @($allowedKeys)) {
      if ($titleKey -and ($titleKey -eq $allowedKey -or $titleKey.Contains($allowedKey) -or $allowedKey.Contains($titleKey))) {
        $allowed = $true
        break
      }
    }
    if ($allowed) { continue }

    $start = $match.Index
    $end = $Markdown.Length
    if ($i + 1 -lt $matches.Count) {
      $end = $matches[$i + 1].Index
    }
    else {
      $nextSection = [regex]::Match($Markdown.Substring($match.Index + $match.Length), "(?im)^\s*#\s*\d+\.\s+")
      if ($nextSection.Success) { $end = $match.Index + $match.Length + $nextSection.Index }
    }
    $removeRanges.Add([pscustomobject]@{ Start = $start; End = $end })
  }

  if ($removeRanges.Count -eq 0) { return $Markdown }
  $result = [string]$Markdown
  foreach ($range in @($removeRanges.ToArray() | Sort-Object Start -Descending)) {
    $length = [int]$range.End - [int]$range.Start
    if ($length -gt 0) {
      $result = $result.Remove([int]$range.Start, $length)
    }
  }

  return [regex]::Replace($result, "\n{3,}", "`n`n").Trim()
}

function Get-InvalidAiStoryNames {
  param(
    [AllowNull()][string] $Markdown,
    [string[]] $AllowedStoryNames
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return @() }
  $allowedKeys = New-Object System.Collections.Generic.HashSet[string]
  foreach ($name in @($AllowedStoryNames)) {
    $key = Get-NormalizedRecordTitleKey -Title $name
    if ($key) { [void]$allowedKeys.Add($key) }
  }
  if ($allowedKeys.Count -eq 0) { return @() }

  $invalidNames = New-Object System.Collections.Generic.List[string]
  foreach ($match in @([regex]::Matches($Markdown, "(?im)^\s*##\s*Story\s+\d+\s*:\s*(.+?)\s*$"))) {
    $title = $match.Groups[1].Value.Trim()
    $titleKey = Get-NormalizedRecordTitleKey -Title $title
    $allowed = $false
    foreach ($allowedKey in @($allowedKeys)) {
      if ($titleKey -and ($titleKey -eq $allowedKey -or $titleKey.Contains($allowedKey) -or $allowedKey.Contains($titleKey))) {
        $allowed = $true
        break
      }
    }
    if (-not $allowed -and $title) { $invalidNames.Add($title) }
  }

  return @($invalidNames.ToArray() | Select-Object -Unique)
}

function Remove-RejectedStoryReferences {
  param(
    [AllowNull()][string] $Markdown,
    [string[]] $RejectedStoryNames
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or @($RejectedStoryNames).Count -eq 0) {
    return $Markdown
  }

  $lines = New-Object System.Collections.Generic.List[string]
  foreach ($line in @([string]$Markdown -split "\r?\n")) {
    $skip = $false
    foreach ($name in @($RejectedStoryNames)) {
      if ([string]::IsNullOrWhiteSpace($name)) { continue }
      if ($line -match "(?i)$([regex]::Escape($name))") {
        $skip = $true
        break
      }
    }
    if (-not $skip) { $lines.Add($line) }
  }

  return [regex]::Replace(($lines.ToArray() -join "`n"), "\n{3,}", "`n`n").Trim()
}

function Get-MarkdownNumberedSectionBody {
  param(
    [AllowNull()][string] $Markdown,
    [string] $SectionNumber
  )

  if ([string]::IsNullOrWhiteSpace($Markdown) -or [string]::IsNullOrWhiteSpace($SectionNumber)) {
    return ""
  }

  $match = [regex]::Match($Markdown, "(?im)^\s*#\s*$([regex]::Escape($SectionNumber))\.\s+.*$")
  if (-not $match.Success) { return "" }

  $bodyStart = $match.Index + $match.Length
  $tail = $Markdown.Substring($bodyStart)
  $next = [regex]::Match($tail, "(?im)^\s*#\s*\d+\.\s+")
  if ($next.Success) {
    return $tail.Substring(0, $next.Index).Trim()
  }

  return $tail.Trim()
}

function Get-MarkdownBodyContentLength {
  param([AllowNull()][string] $Body)

  if ([string]::IsNullOrWhiteSpace($Body)) { return 0 }
  $clean = [regex]::Replace([string]$Body, "(?im)^\s*#+\s+.*$", " ")
  $clean = [regex]::Replace($clean, "(?m)^\s*\|?[\s:\-\|]+\|?\s*$", " ")
  $clean = [regex]::Replace($clean, "[#*_`\|\-\s]+", " ").Trim()
  return $clean.Length
}

function Set-MarkdownNumberedSectionBody {
  param(
    [AllowNull()][string] $Markdown,
    [string] $SectionNumber,
    [string] $Heading,
    [AllowNull()][string] $Body
  )

  $bodyText = if ($Body) { $Body.Trim() } else { "" }
  $replacement = "# $SectionNumber. $Heading`n`n$bodyText".TrimEnd()
  if ([string]::IsNullOrWhiteSpace($Markdown)) {
    return $replacement
  }

  $match = [regex]::Match($Markdown, "(?im)^\s*#\s*$([regex]::Escape($SectionNumber))\.\s+.*$")
  if (-not $match.Success) {
    return ($Markdown.TrimEnd() + "`n`n" + $replacement).Trim()
  }

  $bodyStart = $match.Index + $match.Length
  $tail = $Markdown.Substring($bodyStart)
  $next = [regex]::Match($tail, "(?im)^\s*#\s*\d+\.\s+")
  $end = if ($next.Success) { $bodyStart + $next.Index } else { $Markdown.Length }

  return ($Markdown.Substring(0, $match.Index).TrimEnd() + "`n`n" + $replacement + "`n`n" + $Markdown.Substring($end).TrimStart()).Trim()
}

function New-FallbackExecutiveSummaryMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $stories = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")
  if ($stories.Count -eq 0) { $stories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") }
  $otherStories = @((Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") | Where-Object { $null -ne $_ })
  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  $signals = @()
  if ($summary) { $signals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ }) }

  $items = New-Object System.Collections.Generic.List[object]
  $seen = @{}
  foreach ($story in @($stories | Select-Object -First 7)) {
    $title = Get-NarrativeTitle -Narrative $story
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }

    $summaryText = [string](Get-ObjectValue -Object $story -Name "summary")
    if ([string]::IsNullOrWhiteSpace($summaryText)) {
      $facts = @(
        foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
          if ($fact) { [string]$fact }
        }
        foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
          $headline = Get-ObjectValue -Object $support -Name "headline"
          if ($headline) { [string]$headline }
        }
      ) | Select-Object -Unique -First 4
      if ($facts.Count -gt 0) { $summaryText = $facts -join "; " }
    }
    if ([string]::IsNullOrWhiteSpace($summaryText)) { $summaryText = "This was one of the clearest developments in the current source set." }
    $whyText = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    if ([string]::IsNullOrWhiteSpace($whyText)) { $whyText = [string](Get-ObjectValue -Object $story -Name "confidence_reason") }
    $items.Add([pscustomobject][ordered]@{
        Title = $title
        Text = (Format-ReportText -Text $summaryText -MaxChars 650)
        Why = (Format-ReportText -Text $whyText -MaxChars 420)
        Kind = "Lead"
      })
  }

  foreach ($story in @($otherStories | Select-Object -First 5)) {
    $title = Get-NarrativeTitle -Narrative $story
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $summaryText = [string](Get-ObjectValue -Object $story -Name "summary")
    if ([string]::IsNullOrWhiteSpace($summaryText)) { $summaryText = [string](Get-ObjectValue -Object $story -Name "summary_signal") }
    if ([string]::IsNullOrWhiteSpace($summaryText)) { $summaryText = "This remained visible as a secondary development for the day." }
    $whyText = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    $items.Add([pscustomobject][ordered]@{
        Title = $title
        Text = (Format-ReportText -Text $summaryText -MaxChars 460)
        Why = (Format-ReportText -Text $whyText -MaxChars 260)
        Kind = "Secondary"
      })
  }

  foreach ($signal in @($signals | Select-Object -First 5)) {
    $title = [string](Get-ObjectValue -Object $signal -Name "candidate_group")
    if ([string]::IsNullOrWhiteSpace($title)) { $title = [string](Get-ObjectValue -Object $signal -Name "title") }
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $signalText = [string](Get-ObjectValue -Object $signal -Name "why_it_may_matter")
    if ([string]::IsNullOrWhiteSpace($signalText)) { $signalText = [string](Get-ObjectValue -Object $signal -Name "title") }
    if ([string]::IsNullOrWhiteSpace($signalText)) { $signalText = "This is a lower-confidence development worth monitoring." }
    $items.Add([pscustomobject][ordered]@{
        Title = $title
        Text = (Format-ReportText -Text $signalText -MaxChars 340)
        Why = ""
        Kind = "Monitor"
      })
  }

  if ($items.Count -eq 0) {
    return "Today's available source set did not produce a clear lead story. The material points to scattered developments, but there was not enough corroborated detail to write a broad event rundown without overstating what the source set actually contained. The rest of the report should be read as a compact monitoring brief rather than a complete account of the day."
  }

  $lead = $items[0]
  $paragraphs = New-Object System.Collections.Generic.List[string]
  $leadParagraph = "Today's brief opens with $($lead.Title). $($lead.Text)"
  if (-not [string]::IsNullOrWhiteSpace([string]$lead.Why)) { $leadParagraph = "$leadParagraph $($lead.Why)" }
  $paragraphs.Add($leadParagraph)

  $nextStories = @($items | Where-Object { $_.Kind -eq "Lead" } | Select-Object -Skip 1 -First 3)
  if ($nextStories.Count -gt 0) {
    $sentences = @(
      foreach ($item in $nextStories) {
        $sentence = "$($item.Title) was another major item: $($item.Text)"
        if (-not [string]::IsNullOrWhiteSpace([string]$item.Why)) { $sentence = "$sentence $($item.Why)" }
        $sentence
      }
    )
    $paragraphs.Add(($sentences -join " "))
  }

  $secondary = @($items | Where-Object { $_.Kind -eq "Secondary" } | Select-Object -First 4)
  if ($secondary.Count -gt 0) {
    $sentences = @(
      foreach ($item in $secondary) {
        $sentence = "$($item.Title) also stood out in the secondary file: $($item.Text)"
        if (-not [string]::IsNullOrWhiteSpace([string]$item.Why)) { $sentence = "$sentence $($item.Why)" }
        $sentence
      }
    )
    $paragraphs.Add(($sentences -join " "))
  }

  $watchItems = @($items | Where-Object { $_.Kind -eq "Monitor" } | Select-Object -First 5)
  if ($watchItems.Count -gt 0) {
    $sentences = @(
      foreach ($item in $watchItems) {
        "$($item.Title) remained worth monitoring: $($item.Text)"
      }
    )
    $paragraphs.Add(($sentences -join " "))
  }

  $paragraphs.Add("Taken together, the day's source set gives a practical overview of the main news movement before the report turns to deeper analysis. The sections that follow break these same developments into story detail, source framing, historical behavior, evidence confidence, and appendix records; this opening section is meant to give the reader enough news context to understand the day before moving into those comparisons.")

  return ($paragraphs.ToArray() -join "`n`n")
}

function New-FallbackTopStoriesMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $stories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  if ($stories.Count -eq 0) {
    return "No validated top stories passed the evidence-integrity gates."
  }

  $blocks = New-Object System.Collections.Generic.List[string]
  $index = 1
  foreach ($story in @($stories | Select-Object -First 7)) {
    $title = Get-NarrativeTitle -Narrative $story
    $importance = [string](Get-ObjectValue -Object $story -Name "importance")
    if (-not $importance) { $importance = "High" }
    $confidence = [string](Get-ObjectValue -Object $story -Name "cluster_confidence")
    if (-not $confidence) { $confidence = [string](Get-ObjectValue -Object $story -Name "confidence") }
    if (-not $confidence) { $confidence = "Moderate" }
    $confidenceReason = [string](Get-ObjectValue -Object $story -Name "confidence_reason")
    if (-not $confidenceReason) {
      $confidenceReason = "validated against retained source evidence and narrative-integrity checks"
    }
    $summaryText = [string](Get-ObjectValue -Object $story -Name "summary")
    if (-not $summaryText) {
      $summaryText = "This narrative was retained because it had validated supporting records after filtering removed weak, mismatched, duplicate, or boilerplate material. The supporting evidence shows recurring entities and a coherent topic frame rather than a loose grouping of unrelated articles."
    }
    $why = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    if (-not $why) {
      $why = "This story anchors the report because it has the clearest evidence base in the current dataset. Its significance should be read through the validated source record rather than through unsupported extrapolation."
    }
    $bulletLines = @(Get-ValidatedStoryBulletLines -Story $story -AnalysisJson $AnalysisJson)

    $blocks.Add(@(
        "## Story $index`: $title"
        ""
        "Importance:"
        $importance
        ""
        "Confidence:"
        "$confidence - $confidenceReason."
        ""
        "Summary:"
        (Format-ReportText -Text $summaryText -MaxChars 900)
        ""
        "Key Developments:"
        ($bulletLines -join "`n")
        ""
        "Why It Matters:"
        (Format-ReportText -Text $why -MaxChars 700)
        ""
        "Sources Represented:"
        (Get-NarrativeCoveredByText -Narrative $story)
      ) -join "`n")
    $index++
  }

  return ($blocks.ToArray() -join "`n`n")
}

function Get-ValidatedStoryBulletLines {
  param(
    [AllowNull()][object] $Story,
    [AllowNull()][object] $AnalysisJson = $null
  )

  # Key developments are a reader-facing claim list. Build them from validated
  # supporting articles when structured analysis is available; fall back to
  # shared facts only in tiny unit-test fixtures that do not include AI-ready rows.
  $aiReadyRecords = @(
    if ($AnalysisJson) {
      Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records"
    }
  )
  $validatedFacts = New-Object System.Collections.Generic.List[string]

  foreach ($support in @(Get-ObjectValue -Object $Story -Name "supporting_articles")) {
    $headline = [string](Get-ObjectValue -Object $support -Name "headline")
    if ([string]::IsNullOrWhiteSpace($headline)) { continue }

    $matchedRecord = if ($aiReadyRecords.Count -gt 0) { Find-AiReadyRecordByTitle -AiReadyRecords @($aiReadyRecords) -Title $headline } else { $null }
    if ($AnalysisJson) {
      $validation = Get-SupportingArticleValidation -Narrative $Story -Support $support -MatchedRecord $matchedRecord
      if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }
    }

    $validatedFacts.Add($headline)
  }

  if ($validatedFacts.Count -eq 0 -and -not $AnalysisJson) {
    foreach ($fact in @(Get-ObjectValue -Object $Story -Name "shared_facts")) {
      if ($fact) { $validatedFacts.Add([string]$fact) }
    }
  }

  $bulletLines = @(
    foreach ($fact in @($validatedFacts.ToArray() | Select-Object -Unique -First 4)) {
      "- $fact"
    }
  )
  if ($bulletLines.Count -eq 0) { $bulletLines = @("- Validated source evidence was retained, but key-development text was limited.") }
  return @($bulletLines)
}

function Repair-AiTopStoryKeyDevelopments {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $storyMap = @{}
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
    $title = Get-NarrativeTitle -Narrative $story
    $key = Get-NormalizedRecordTitleKey -Title $title
    if ($key) { $storyMap[$key] = $story }
  }
  if ($storyMap.Count -eq 0) { return $Markdown }

  $matches = @([regex]::Matches($Markdown, "(?im)^\s*##\s*Story\s+\d+\s*:\s*(.+?)\s*$"))
  if ($matches.Count -eq 0) { return $Markdown }

  $result = [string]$Markdown
  for ($i = $matches.Count - 1; $i -ge 0; $i--) {
    $match = $matches[$i]
    $title = $match.Groups[1].Value.Trim()
    $titleKey = Get-NormalizedRecordTitleKey -Title $title
    $story = $null
    foreach ($key in @($storyMap.Keys)) {
      if ($titleKey -and ($titleKey -eq $key -or $titleKey.Contains($key) -or $key.Contains($titleKey))) {
        $story = $storyMap[$key]
        break
      }
    }
    if ($null -eq $story) { continue }

    $start = $match.Index
    $end = $result.Length
    if ($i + 1 -lt $matches.Count) {
      $end = $matches[$i + 1].Index
    }
    else {
      $nextSection = [regex]::Match($result.Substring($match.Index + $match.Length), "(?im)^\s*#\s*(?:Emerging Signals|3\.)")
      if ($nextSection.Success) { $end = $match.Index + $match.Length + $nextSection.Index }
    }
    if ($end -le $start) { continue }
    $block = $result.Substring($start, $end - $start)
    $bullets = (Get-ValidatedStoryBulletLines -Story $story -AnalysisJson $AnalysisJson) -join "`n"
    $updatedBlock = [regex]::Replace(
      $block,
      "(?is)(Key Developments:\s*)(.*?)(?=\r?\n\s*Why It Matters:)",
      "`${1}$bullets`n",
      1
    )
    $result = $result.Remove($start, $end - $start).Insert($start, $updatedBlock)
  }

  return [regex]::Replace($result, "\n{3,}", "`n`n").Trim()
}

function Ensure-AiBodyRequiredSections {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  $text = if ($Markdown) { [string]$Markdown } else { "" }
  $executiveBody = Get-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "1"
  if ((Get-MarkdownBodyContentLength -Body $executiveBody) -lt 120) {
    $text = Set-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "1" -Heading "Executive Summary" -Body (New-FallbackExecutiveSummaryMarkdown -AnalysisJson $AnalysisJson)
  }

  $topBody = Get-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "2"
  $expectedTopCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count
  $actualTopCount = Get-TopStoryCountFromMarkdown -Markdown $text
  if ((Get-MarkdownBodyContentLength -Body $topBody) -lt 120 -or ($expectedTopCount -eq 0 -and $actualTopCount -gt 0) -or ($expectedTopCount -gt 0 -and $actualTopCount -ne $expectedTopCount)) {
    $topHeading = if ($expectedTopCount -eq 1) { "Top Story Today" } else { "Top Stories Today" }
    $text = Set-MarkdownNumberedSectionBody -Markdown $text -SectionNumber "2" -Heading $topHeading -Body (New-FallbackTopStoriesMarkdown -AnalysisJson $AnalysisJson)
  }
  elseif ($expectedTopCount -eq 1) {
    $text = [regex]::Replace($text, "(?im)^(\s*#\s*2\.\s*)Top Stories Today\b", '${1}Top Story Today', 1)
  }

  return $text
}

function New-EmergingSignalsMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $signals = @(Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals")
  if ($signals.Count -eq 0) {
    $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
    if ($summary) { $signals = @(Get-ObjectValue -Object $summary -Name "emerging_signals") }
  }
  if ($signals.Count -eq 0) { return "" }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# Emerging Signals")
  $lines.Add("")
  foreach ($signal in @($signals | Select-Object -First 5)) {
    $title = Get-ObjectValue -Object $signal -Name "title"
    if (-not $title) { continue }
    $source = Get-ObjectValue -Object $signal -Name "source"
    $category = Get-ObjectValue -Object $signal -Name "category"
    $why = Get-ObjectValue -Object $signal -Name "why_it_may_matter"
    $status = Get-ObjectValue -Object $signal -Name "status"
    $lines.Add("- **$title**")
    if ($source) { $lines.Add("  Source: $source") }
    if ($category) { $lines.Add("  Category: $category") }
    if ($why) { $lines.Add("  Why it may matter: $why") }
    $needed = Get-ObjectValue -Object $signal -Name "needed_for_promotion"
    if (-not $needed) { $needed = "Needs one additional corroborating source or stronger entity overlap." }
    $lines.Add("  Needed for promotion: $needed")
    if ($status) { $lines.Add("  Status: $status") }
  }

  return ($lines.ToArray() -join "`n")
}

function Insert-EmergingSignalsMarkdown {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $cleanMarkdown = [regex]::Replace([string]$Markdown, "(?ims)^\s*#\s*Emerging Signals\b.*?(?=^\s*#\s*3\.|\z)", "").Trim()

  $signalsMarkdown = New-EmergingSignalsMarkdown -AnalysisJson $AnalysisJson
  if ([string]::IsNullOrWhiteSpace($signalsMarkdown)) { return [regex]::Replace($cleanMarkdown, "\n{3,}", "`n`n").Trim() }

  $sectionThree = [regex]::Match($cleanMarkdown, "(?im)^\s*#\s*3\.\s+")
  if ($sectionThree.Success) {
    return ($cleanMarkdown.Substring(0, $sectionThree.Index).TrimEnd() + "`n`n" + $signalsMarkdown.Trim() + "`n`n" + $cleanMarkdown.Substring($sectionThree.Index).TrimStart()).Trim()
  }

  return ($cleanMarkdown.TrimEnd() + "`n`n" + $signalsMarkdown.Trim()).Trim()
}

# Normalize and repair the AI body before deterministic sections and appendix are appended.
function Repair-AiBodyMarkdown {
  param(
    [AllowNull()][string] $AiMarkdown,
    [AllowNull()][object] $AnalysisJson
  )

  $text = if ($AiMarkdown) { [string]$AiMarkdown } else { "" }
  $allowedStoryNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique
  $rejectedStoryNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $invalidAiStoryNames = @(Get-InvalidAiStoryNames -Markdown $text -AllowedStoryNames @($allowedStoryNames))
  $text = Remove-InvalidAiStoryBlocks -Markdown $text -AllowedStoryNames @($allowedStoryNames)
  $text = Remove-RejectedStoryReferences -Markdown $text -RejectedStoryNames @(@($rejectedStoryNames) + @($invalidAiStoryNames))
  $text = Ensure-AiBodyRequiredSections -Markdown $text -AnalysisJson $AnalysisJson
  $text = Repair-AiTopStoryKeyDevelopments -Markdown $text -AnalysisJson $AnalysisJson
  return $text
}

function Get-TopStoryCountFromMarkdown {
  param([AllowNull()][string] $Markdown)

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return 0 }
  $sectionMatch = [regex]::Match($Markdown, "(?is)#\s*2\.\s*Top .*?Today(.*?)(?=^\s*#\s*3\.)", "Multiline")
  if (-not $sectionMatch.Success) { return 0 }
  $section = $sectionMatch.Groups[1].Value
  return @([regex]::Matches($section, "(?im)^\s*##\s*Story\s+\d+\s*:")).Count
}

function New-EvidencePromotionWatchlistMarkdown {
  param([AllowNull()][object] $AnalysisJson)

  $state = Get-ObjectValue -Object $AnalysisJson -Name "final_report_state"
  $items = @((Get-ObjectValue -Object $state -Name "watchlist_narratives") | Where-Object { $null -ne $_ })
  if ($items.Count -eq 0) { $items = @((Get-ObjectValue -Object $AnalysisJson -Name "watchlist_narratives") | Where-Object { $null -ne $_ }) }
  $items = @($items | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "appears_in_report") -and [string](Get-ObjectValue -Object $_ -Name "status") -ne "Rejected" } | Select-Object -First 5)
  if ($items.Count -eq 0) { return "" }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# Watchlist: Near-Promotion Narratives")
  $lines.Add("")
  foreach ($item in @($items)) {
    $title = [string](Get-ObjectValue -Object $item -Name "candidate_title")
    if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
    $status = Get-ObjectValue -Object $item -Name "status"
    $score = Get-ObjectValue -Object $item -Name "promotion_readiness_score"
    $articleCount = Get-ObjectValue -Object $item -Name "article_count"
    $sourceCount = Get-ObjectValue -Object $item -Name "source_count"
    $blocker = Get-ObjectValue -Object $item -Name "promotion_blocker"
    $needed = Get-ObjectValue -Object $item -Name "needed_for_promotion"
    $eventType = Get-ObjectValue -Object $item -Name "event_type"
    $entities = @((Get-ObjectValue -Object $item -Name "primary_entities") | Where-Object { $_ }) -join "; "
    $lines.Add("## $title")
    $lines.Add("Status: $status")
    $lines.Add("Promotion Readiness: $score%")
    $lines.Add("Current Evidence: $articleCount article(s); $sourceCount source(s); $eventType")
    if ($entities) { $lines.Add("Primary Signals: $entities") }
    $lines.Add("Why not promoted: $blocker")
    $lines.Add("Needed for promotion: $needed")
    $lines.Add("Supporting article:")
    foreach ($support in @((Get-ObjectValue -Object $item -Name "supporting_articles") | Select-Object -First 3)) {
      $supportTitle = Get-ObjectValue -Object $support -Name "title"
      if (-not $supportTitle) { $supportTitle = Get-ObjectValue -Object $support -Name "headline" }
      if (Test-PromotionMetadataLeakageTitle -Title ([string]$supportTitle)) { continue }
      $source = Get-ObjectValue -Object $support -Name "source"
      $lines.Add("- $source - $supportTitle")
    }
    $lines.Add("")
  }

  return ($lines.ToArray() -join "`n").Trim()
}

function Insert-WatchlistMarkdown {
  param(
    [AllowNull()][string] $Markdown,
    [AllowNull()][object] $AnalysisJson
  )

  if ([string]::IsNullOrWhiteSpace($Markdown)) { return $Markdown }
  $cleanMarkdown = [regex]::Replace([string]$Markdown, "(?ims)^\s*#\s*Watchlist:\s*Near-Promotion Narratives\b.*?(?=^\s*#\s*3\.|\z)", "").Trim()
  $watchlistMarkdown = New-EvidencePromotionWatchlistMarkdown -AnalysisJson $AnalysisJson
  if ([string]::IsNullOrWhiteSpace($watchlistMarkdown)) { return [regex]::Replace($cleanMarkdown, "\n{3,}", "`n`n").Trim() }

  $sectionThree = [regex]::Match($cleanMarkdown, "(?im)^\s*#\s*3\.\s+")
  if ($sectionThree.Success) {
    return ($cleanMarkdown.Substring(0, $sectionThree.Index).TrimEnd() + "`n`n" + $watchlistMarkdown.Trim() + "`n`n" + $cleanMarkdown.Substring($sectionThree.Index).TrimStart()).Trim()
  }

  return ($cleanMarkdown.TrimEnd() + "`n`n" + $watchlistMarkdown.Trim()).Trim()
}

# Summarize evidence confidence and coverage limits using final evidence-routing data.
function New-CoverageNotesMarkdown {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @()
  )

  $articleRows = @($ArticleDispositionRows | Where-Object { $null -ne $_ })
  $recordsEvaluated = $articleRows.Count
  if ($recordsEvaluated -eq 0) {
    $recordsEvaluated = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records").Count
  }
  $sourceCount = @($articleRows | ForEach-Object { $_.source } | Where-Object { $_ } | Select-Object -Unique).Count
  if ($sourceCount -eq 0) {
    $sourceCount = @((Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records") | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique).Count
  }
  $validatedStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories").Count
  if ($validatedStoryCount -eq 0) { $validatedStoryCount = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count }
  $emergingSignalCount = @($articleRows | Where-Object { $_.final_decision -eq "Used in Emerging Signal" }).Count
  if ($emergingSignalCount -eq 0) { $emergingSignalCount = @(Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals").Count }
  $rejectedCount = @($articleRows | Where-Object { $_.final_decision -match "^Rejected" }).Count
  $orphanCount = @($articleRows | Where-Object { $_.final_decision -eq "Orphan Candidate" }).Count
  $evidenceRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceRows.Count -eq 0) {
    $evidenceRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleRows)
  }
  $evidenceSummary = Get-EvidenceUtilizationSummary -Rows $evidenceRows
  $reconciliationRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_validation_reconciliation") | Where-Object { $null -ne $_ })
  $reconciledTopCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Top Story" }).Count
  $reconciledOtherCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Other Notable Development" }).Count
  $reconciledEmergingCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Emerging Signal" }).Count
  $reconciledNearMissCount = @($reconciliationRows | Where-Object { (Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_validation_lane"))) -eq "Near-Miss" }).Count
  if ($reconciliationRows.Count -gt 0) {
    $validatedStoryCount = $reconciledTopCount
    $emergingSignalCount = $reconciledEmergingCount
  }

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("## Evidence Confidence Notes")
  $lines.Add("")
  $lines.Add("- $recordsEvaluated records were evaluated across $sourceCount represented source(s).")
  if ($reconciliationRows.Count -gt 0) {
    if ($reconciledTopCount -eq 0) {
      $lines.Add("- No Top Story passed evidence-integrity gates today. The report retains supporting narratives and emerging signals for monitoring. $reconciledOtherCount narrative(s) were retained as Supporting Narrative, $reconciledEmergingCount signal(s) were retained for monitoring, and $reconciledNearMissCount watchlist narrative(s) stayed visible in diagnostics.")
    }
    else {
      $lines.Add("- $reconciledTopCount candidate narrative(s) entered the Top Story lane, $reconciledOtherCount entered Supporting Narrative, $reconciledEmergingCount entered Emerging Signal, and $reconciledNearMissCount remained in Watchlist monitoring.")
    }
  }
  else {
    $lines.Add("- $validatedStoryCount story/stories met full validation requirements and $emergingSignalCount emerging signal(s) were retained for monitoring.")
  }
  $lines.Add("- Evidence utilization: $((Get-ObjectValue -Object $evidenceSummary -Name "utilization_rate"))% of retained evidence was routed into Top Story, Supporting Narrative, Emerging Signal, or Watchlist lanes.")
  if ($rejectedCount -gt 0 -or $orphanCount -gt 0) {
    $lines.Add("- $rejectedCount record(s) were rejected and $orphanCount retained record(s) stayed in orphan monitoring because they lacked enough source overlap, failed category confidence checks, appeared stale/duplicative, or did not form a validated narrative.")
  }
  $lines.Add("- The report prioritizes validated evidence over broad article inclusion; full article-level disposition details are available in the quality dashboard.")

  return ($lines.ToArray() -join "`n")
}
