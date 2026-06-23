<#
Narrative Identity Engine

Owns narrative naming, entity/topic/frame matching, evidence strength, canonical story metadata, narrative integrity, and story repair helpers. It decides whether a set of records actually belongs together.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-NarrativeCoverageTotals {
  param([AllowNull()][object] $Narrative)

  $full = 0.0
  $metadata = 0.0
  $blocked = 0.0
  $failed = 0.0
  $total = 0.0
  $weighted = 0.0
  $sourceNames = New-Object System.Collections.Generic.List[string]

  $counts = Get-ObjectValue -Object $Narrative -Name "exact_coverage_counts"
  if ($null -eq $counts) {
    $density = @(Get-ObjectValue -Object $Narrative -Name "coverage_density" | Select-Object -First 1)
    if ($density.Count -gt 0) { $counts = Get-ObjectValue -Object $density[0] -Name "exact_counts" }
  }

  if ($counts) {
    foreach ($property in @($counts.PSObject.Properties)) {
      $sourceCounts = $property.Value
      $sourceTotal = Get-ObjectNumber -Object $sourceCounts -Names @("total")
      $sourceFull = Get-ObjectNumber -Object $sourceCounts -Names @("full_text", "full")
      $sourceMetadata = Get-ObjectNumber -Object $sourceCounts -Names @("metadata_only", "metadata")
      $sourceBlocked = Get-ObjectNumber -Object $sourceCounts -Names @("blocked")
      $sourceFailed = Get-ObjectNumber -Object $sourceCounts -Names @("failed")
      $sourceWeighted = Get-ObjectNumber -Object $sourceCounts -Names @("weighted_total", "weighted_score")
      if ($sourceTotal -le 0) { $sourceTotal = $sourceFull + $sourceMetadata + $sourceBlocked + $sourceFailed }
      if ($sourceTotal -gt 0) { $sourceNames.Add($property.Name) }
      $full += $sourceFull
      $metadata += $sourceMetadata
      $blocked += $sourceBlocked
      $failed += $sourceFailed
      $total += $sourceTotal
      $weighted += $sourceWeighted
    }
  }

  return [pscustomobject][ordered]@{
    full_text = $full
    metadata_only = $metadata
    blocked = $blocked
    failed = $failed
    total = $total
    weighted_total = $weighted
    source_count = @($sourceNames.ToArray() | Select-Object -Unique).Count
  }
}

function Get-NarrativeKeywordTerms {
  param([AllowNull()][object] $Narrative)

  $title = Get-NarrativeTitle -Narrative $Narrative
  $termList = New-Object System.Collections.Generic.List[string]
  foreach ($raw in @($title -split "[^A-Za-z0-9]+")) {
    $term = ([string]$raw).Trim().ToLowerInvariant()
    if ($term.Length -ge 4 -and $term -notin @("story", "today", "pressure", "consequences", "development", "developments", "general", "regional", "economic", "political")) {
      $termList.Add($term)
    }
  }

  foreach ($topicObject in @(Get-ObjectValue -Object $Narrative -Name "dominant_topics")) {
    $topic = Get-ObjectValue -Object $topicObject -Name "topic"
    foreach ($raw in @([string]$topic -split "[^A-Za-z0-9]+")) {
      $term = ([string]$raw).Trim().ToLowerInvariant()
      if ($term.Length -ge 4) { $termList.Add($term) }
    }
  }

  return @($termList.ToArray() | Select-Object -Unique)
}

function Get-RecordFrameTerms {
  param([AllowNull()][object] $Record)

  $frames = New-Object System.Collections.Generic.List[string]
  foreach ($frame in @(Get-ObjectValue -Object $Record -Name "frames")) {
    if ($frame) { $frames.Add([string]$frame) }
  }
  $primaryFrame = Get-ObjectValue -Object $Record -Name "primary_frame"
  if ($primaryFrame) { $frames.Add([string]$primaryFrame) }
  return @($frames.ToArray() | Where-Object { $_ } | Select-Object -Unique)
}

function Get-StoryEntityMatchPattern {
  param([AllowNull()][string] $Entity)

  if ([string]::IsNullOrWhiteSpace($Entity)) { return "" }
  $entityText = ([string]$Entity).Trim()
  $entityLower = $entityText.ToLowerInvariant()

  switch -Regex ($entityLower) {
    "^united states$" { return "(?i)\b(united states|u\.s\.|america|american)\b" }
    "^israel$" { return "(?i)\b(israel|israeli)\b" }
    "^iran$" { return "(?i)\b(iran|iranian)\b" }
    "^lebanon$" { return "(?i)\b(lebanon|lebanese|beirut)\b" }
    "^ukraine$" { return "(?i)\b(ukraine|ukrainian|kyiv|zelensky)\b" }
    "^russia$" { return "(?i)\b(russia|russian|moscow|putin)\b" }
    "^gaza$" { return "(?i)\b(gaza|rafah|palestinian|palestinians)\b" }
    "^kuwait$" { return "(?i)\b(kuwait|kuwaiti)\b" }
    "^hungary$" { return "(?i)\b(hungary|hungarian|orban|magyar)\b" }
    "^colombia$" { return "(?i)\b(colombia|colombian)\b" }
    "^china$" { return "(?i)\b(china|chinese|beijing)\b" }
    "^financial times$" { return "" }
    "^associated press$" { return "" }
    "^ap news$" { return "" }
    "^nbc news$" { return "" }
    "^cnn$" { return "" }
    "^fox news$" { return "" }
  }

  $parts = @(
    foreach ($part in @([regex]::Split($entityText, "[^A-Za-z0-9]+"))) {
      $clean = ([string]$part).Trim()
      if ($clean.Length -gt 0) { [regex]::Escape($clean) }
    }
  )
  if ($parts.Count -eq 0) { return "" }
  return "(?i)\b$($parts -join '\s+')\b"
}

function Get-StoryEntityTerms {
  param([AllowNull()][object] $Narrative)

  return @(
    foreach ($entity in @(Get-ObjectValue -Object $Narrative -Name "shared_entities")) {
      $entityText = ([string]$entity).Trim()
      if ($entityText.Length -lt 3) { continue }
      if (Test-MetadataEntityName -Entity $entityText) { continue }
      $pattern = Get-StoryEntityMatchPattern -Entity $entityText
      if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
      [pscustomobject][ordered]@{
        entity = $entityText
        key = $entityText.ToLowerInvariant()
        pattern = $pattern
      }
    }
  )
}

function Get-StoryAnchorEntityTerms {
  param([AllowNull()][object] $Narrative)

  $titleParts = New-Object System.Collections.Generic.List[string]
  foreach ($name in @("display_title", "narrative", "name", "topic")) {
    $value = Get-ObjectValue -Object $Narrative -Name $name
    if ($value) { $titleParts.Add([string]$value) }
  }
  $titleText = ($titleParts.ToArray() -join " ")
  if ([string]::IsNullOrWhiteSpace($titleText)) { return @() }

  $knownEntities = @(
    "United States", "Israel", "Iran", "Lebanon", "Hezbollah", "Ukraine", "Russia",
    "Gaza", "Kuwait", "Hungary", "Colombia", "China", "France", "Germany",
    "United Kingdom", "Saudi Arabia", "Qatar", "Turkey", "Syria", "Iraq",
    "Hamas", "NATO", "OPEC", "European Union", "United Nations"
  )

  return @(
    foreach ($entityText in @($knownEntities)) {
      $pattern = Get-StoryEntityMatchPattern -Entity $entityText
      if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
      if ($titleText -match $pattern) {
        [pscustomobject][ordered]@{
          entity = $entityText
          key = $entityText.ToLowerInvariant()
          pattern = $pattern
        }
      }
    }
  ) | Group-Object key | ForEach-Object { $_.Group | Select-Object -First 1 }
}

function Get-MatchedStoryEntityTerms {
  param(
    [AllowNull()][object] $Narrative,
    [AllowNull()][string] $Text,
    [AllowNull()][object[]] $EntityTerms = $null
  )

  $textValue = if ($Text) { [string]$Text } else { "" }
  $terms = if ($null -ne $EntityTerms) { @($EntityTerms) } else { @(Get-StoryEntityTerms -Narrative $Narrative) }
  return @(
    foreach ($entityTerm in @($terms)) {
      $pattern = [string](Get-ObjectValue -Object $entityTerm -Name "pattern")
      if ($pattern -and $textValue -match $pattern) {
        [string](Get-ObjectValue -Object $entityTerm -Name "key")
      }
    }
  ) | Select-Object -Unique
}

function Test-MetadataEntityName {
  param([AllowNull()][string] $Entity)

  if ([string]::IsNullOrWhiteSpace($Entity)) {
    return $true
  }

  $text = [string]$Entity
  if ($text -match "(?i)(news digital|digital editor|platforms editor|correspondent|reporter|producer|writer|editor|associated press|the associated press|nbc news|fox news channel|newsletter|cookie settings)") {
    return $true
  }

  return $false
}

function Normalize-NarrativeLane {
  param([AllowNull()][string] $Lane)

  if ([string]::IsNullOrWhiteSpace($Lane)) { return "" }
  $text = ([string]$Lane).Trim()
  switch -Regex ($text) {
    "^(?i)(validated top story|top story|major narrative)$" { return "Top Story" }
    "^(?i)(other notable development|supporting narrative|validated secondary narrative)$" { return "Other Notable Development" }
    "^(?i)(emerging signal|emerging narrative|single-source monitored signal)$" { return "Emerging Signal" }
    "^(?i)(near-miss narrative|near-miss|watchlist)$" { return "Near-Miss" }
    "^(?i)(orphan monitoring|orphan)$" { return "Orphan Monitoring" }
    "^(?i)(supporting evidence)$" { return "Supporting Evidence" }
    "^(?i)(rejected after validation|rejected|rejected story)$" { return "Rejected" }
    default { return $text }
  }
}

function ConvertTo-CanonicalNarrativeLane {
  param([AllowNull()][string] $Lane)

  $legacyLane = Normalize-NarrativeLane $Lane
  switch ($legacyLane) {
    "Top Story" { return "Top Story" }
    "Other Notable Development" { return "Supporting Narrative" }
    "Emerging Signal" { return "Emerging Signal" }
    "Near-Miss" { return "Watchlist" }
    "Supporting Evidence" { return "Supporting Evidence" }
    "Orphan Monitoring" { return "Orphan Monitoring" }
    "Rejected" { return "Rejected" }
    default { return $legacyLane }
  }
}

function Get-NarrativeTierFromStrengthScore {
  param([double] $Score)

  if ($Score -ge 90) { return "Major Narrative" }
  if ($Score -ge 75) { return "Strong Supporting Narrative" }
  if ($Score -ge 60) { return "Emerging Narrative" }
  if ($Score -ge 40) { return "Watchlist" }
  return "Orphan / Reject"
}

function Get-NarrativeLaneFromTier {
  param([AllowNull()][string] $Tier)

  if ([string]::IsNullOrWhiteSpace($Tier)) { return "" }
  switch -Regex (([string]$Tier).Trim()) {
    "^(?i)(top story|major narrative|tier 1.*)$" { return "Top Story" }
    "^(?i)(supporting narrative|strong supporting narrative|tier 2.*)$" { return "Supporting Narrative" }
    "^(?i)(emerging signal|emerging narrative|tier 3.*)$" { return "Emerging Signal" }
    "^(?i)(watchlist|near-miss|tier 4.*)$" { return "Watchlist" }
    "^(?i)(orphan monitoring|orphan / reject|rejected|tier 5.*)$" { return "Orphan Monitoring" }
    default { return ConvertTo-CanonicalNarrativeLane $Tier }
  }
}

function Get-ArticleLaneFromFinalLane {
  param(
    [AllowNull()][string] $Lane,
    [AllowNull()][string] $Decision = ""
  )

  $legacyLane = Normalize-NarrativeLane $Lane
  if ($legacyLane -eq "Top Story" -and [string]$Decision -match "(?i)^Used in Validated Story$") { return "Core Evidence" }
  switch ($legacyLane) {
    "Top Story" { return "Core Evidence" }
    "Other Notable Development" { return "Supporting Evidence" }
    "Supporting Evidence" { return "Supporting Evidence" }
    "Emerging Signal" { return "Emerging Signal" }
    "Near-Miss" { return "Watchlist" }
    "Orphan Monitoring" { return "Orphan Monitoring" }
    "Rejected" { return "Rejected" }
    default { return ConvertTo-CanonicalNarrativeLane $legacyLane }
  }
}

function Set-CanonicalNarrativeLaneOnRows {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][string] $DefaultLane = ""
  )

  $updated = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($Rows)) {
    if ($null -eq $row) { continue }
    $lane = [string](Get-ObjectValue -Object $row -Name "narrative_lane")
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = [string](Get-ObjectValue -Object $row -Name "final_validation_lane") }
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = [string](Get-ObjectValue -Object $row -Name "validation_result") }
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = $DefaultLane }
    $canonicalLane = ConvertTo-CanonicalNarrativeLane $lane
    if (-not [string]::IsNullOrWhiteSpace($canonicalLane)) {
      try { $row | Add-Member -NotePropertyName "narrative_lane" -NotePropertyValue $canonicalLane -Force } catch {}
    }
    $updated.Add($row)
  }
  return @($updated.ToArray())
}

# Score narrative strength from article count, source diversity, evidence quality, and contamination.
function Get-NarrativeStrengthProfile {
  param(
    [int] $ArticleCount = 0,
    [int] $SourceCount = 0,
    [int] $SourceGroupCount = 0,
    [bool] $HasSharedSignal = $false,
    [string] $EvidenceStrength = "Weak",
    [double] $ContaminationRate = 0.0,
    [bool] $HasClassificationLeakage = $false,
    [bool] $TitleValidationPassed = $true,
    [bool] $HistoricalContinuity = $false,
    [int] $MetadataOnlyCount = 0
  )

  $score = 0.0
  $score += [Math]::Min(20.0, [double]$ArticleCount * 6.7)
  $score += [Math]::Min(20.0, [double]$SourceCount * 10.0)
  $score += [Math]::Min(20.0, [double]$SourceGroupCount * 10.0)
  if ($HasSharedSignal) { $score += 15.0 }
  if ($HistoricalContinuity) { $score += 10.0 }
  if ($ArticleCount -gt 0) { $score += 10.0 }
  if ($ContaminationRate -le 20) { $score += 5.0 } elseif ($ContaminationRate -le 25) { $score += 3.0 }

  if ($SourceCount -le 1) { $score -= 25.0 }
  if ($EvidenceStrength -match "(?i)^Weak$") { $score -= 20.0 }
  if ($MetadataOnlyCount -gt 0 -and $ArticleCount -gt 0) { $score -= [Math]::Min(10.0, ([double]$MetadataOnlyCount / [double]$ArticleCount) * 10.0) }
  if ($HasClassificationLeakage) { $score -= 20.0 }
  if ($ContaminationRate -gt 20) { $score -= 15.0 }
  if (-not $TitleValidationPassed) { $score -= 10.0 }

  $weakSingleSourceCapApplied = $false
  if ($ArticleCount -le 1 -and $SourceCount -le 1 -and $EvidenceStrength -match "(?i)^Weak$") {
    $score = [Math]::Min($score, 59.0)
    $weakSingleSourceCapApplied = $true
  }

  $score = [Math]::Round([Math]::Max(0.0, [Math]::Min(100.0, $score)), 1)
  $tier = Get-NarrativeTierFromStrengthScore -Score $score
  $narrativeLane = Get-NarrativeLaneFromTier -Tier $tier
  $reason = "articles=$ArticleCount; sources=$SourceCount; source_groups=$SourceGroupCount; evidence=$EvidenceStrength; contamination=$([Math]::Round($ContaminationRate, 1))%; shared_signal=$HasSharedSignal; metadata_only=$MetadataOnlyCount"
  if ($MetadataOnlyCount -gt 0) { $reason += "; metadata-only evidence penalty" }
  if ($weakSingleSourceCapApplied) { $reason += "; weak single-source cap applied" }
  if ($HasClassificationLeakage) { $reason += "; classification leakage penalty" }
  if (-not $TitleValidationPassed) { $reason += "; title validation warning" }

  return [pscustomobject][ordered]@{
    narrative_strength_score = $score
    narrative_tier = $tier
    narrative_lane = $narrativeLane
    narrative_strength_reason = $reason
  }
}

function Get-CanonicalStoryName {
  param([AllowNull()][object] $Story)

  foreach ($name in @("canonical_story_name", "original_narrative_name", "original_name", "cluster_name")) {
    $value = Get-ObjectValue -Object $Story -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }

  return Get-NarrativeTitle -Narrative $Story
}

function Get-DisplayStoryTitle {
  param([AllowNull()][object] $Story)

  $value = Get-ObjectValue -Object $Story -Name "display_title"
  if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
    return [string]$value
  }

  return Get-NarrativeTitle -Narrative $Story
}

function Get-StoryId {
  param([AllowNull()][string] $CanonicalName)

  if ([string]::IsNullOrWhiteSpace($CanonicalName)) { return "" }
  $key = ([regex]::Replace($CanonicalName.ToLowerInvariant(), "[^a-z0-9]+", "-")).Trim("-")
  if (-not $key) { return "" }
  return "story-$key"
}

function Get-StoryDominantFrameList {
  param([AllowNull()][object] $Story)

  $frames = New-Object System.Collections.Generic.List[string]
  foreach ($group in @(Get-ObjectValue -Object $Story -Name "source_group_framing")) {
    foreach ($frame in @(Get-ObjectValue -Object $group -Name "dominant_frames")) {
      if ($frame) { $frames.Add([string]$frame) }
    }
  }
  foreach ($frame in @(Get-ObjectValue -Object $Story -Name "frames")) {
    if ($frame) { $frames.Add([string]$frame) }
  }

  return @($frames.ToArray() | Where-Object { $_ } | Select-Object -Unique -First 6)
}

function Get-StoryEntityBuckets {
  param([AllowNull()][object] $Story)

  $countryNames = @("Iran", "Israel", "Lebanon", "Kuwait", "Gaza", "Ukraine", "Russia", "United States", "Hungary", "Colombia", "China", "Mexico", "France", "Germany", "United Kingdom", "Saudi Arabia", "Qatar", "Turkey", "India", "Pakistan", "Syria", "Iraq", "Albania", "Argentina")
  $organizationPattern = "(?i)\b(hezbollah|hamas|nato|un\b|united nations|eu\b|european union|opec|fed|federal reserve|cia|pentagon|doj|supreme court|senate|congress|parliament|guardian|reuters|associated press|ap news|cnn|nbc|cnbc|bloomberg)\b"
  $entities = @(
    foreach ($entity in @(Get-ObjectValue -Object $Story -Name "shared_entities")) {
      $text = ([string]$entity).Trim()
      if ([string]::IsNullOrWhiteSpace($text)) { continue }
      if (Test-MetadataEntityName -Entity $text) { continue }
      $text
    }
  ) | Select-Object -Unique

  $evidence = Get-NarrativeEvidenceText -Narrative $Story
  $countries = @(
    foreach ($country in $countryNames) {
      if (($entities -contains $country) -or ($evidence -match "(?i)\b$([regex]::Escape($country))\b")) { $country }
    }
  ) | Select-Object -Unique -First 6

  $organizations = @(
    foreach ($entity in $entities) {
      if ($entity -match $organizationPattern) { $entity }
    }
    foreach ($match in @([regex]::Matches($evidence, $organizationPattern))) {
      if ($match.Value) { [string]$match.Value }
    }
  ) | Select-Object -Unique -First 6

  return [pscustomobject][ordered]@{
    entities = @($entities | Select-Object -First 8)
    countries = @($countries)
    organizations = @($organizations)
  }
}

# Convert validated record/source counts into Weak, Moderate, or Strong story evidence.
function Get-StoryEvidenceStrength {
  param(
    [int] $ValidatedRecordsCount,
    [int] $SourceGroupCount,
    [int] $SourceCount = 0,
    [int] $PrimaryGroundingCount = 0,
    [int] $MetadataOnlyCount = 0,
    [double] $AverageRelevance = 0.0,
    [double] $ContaminationRate = 0.0
  )

  $fullTextCount = [Math]::Max(0, $ValidatedRecordsCount - $MetadataOnlyCount)
  if ($ValidatedRecordsCount -le 0) { return "Insufficient" }
  if ($ValidatedRecordsCount -eq 1 -or $SourceCount -le 1 -or ($MetadataOnlyCount -gt $fullTextCount)) { return "Weak" }
  if ($ContaminationRate -gt 30) { return "Weak" }
  if ($ValidatedRecordsCount -ge 7 -and $SourceGroupCount -ge 3 -and $PrimaryGroundingCount -ge 2) { return "Very Strong" }
  if ($ValidatedRecordsCount -ge 4 -and $ValidatedRecordsCount -le 6 -and $SourceGroupCount -ge 2 -and $ContaminationRate -le 20) { return "Strong" }
  if (($ValidatedRecordsCount -ge 2 -and $SourceCount -ge 2) -or ($PrimaryGroundingCount -ge 1 -and $AverageRelevance -ge 40)) { return "Moderate" }
  if ($ValidatedRecordsCount -ge 1) { return "Weak" }
  return "Insufficient"
}

function Get-MaxConfidenceForEvidenceStrength {
  param([AllowNull()][string] $EvidenceStrength)

  switch ([string]$EvidenceStrength) {
    "Very Strong" { return "High" }
    "Strong" { return "High" }
    "Moderate" { return "Moderate" }
    "Weak" { return "Moderate" }
    default { return "Low" }
  }
}

function Limit-StoryConfidenceByEvidenceStrength {
  param(
    [AllowNull()][string] $Confidence,
    [AllowNull()][string] $EvidenceStrength
  )

  $current = if ([string]::IsNullOrWhiteSpace($Confidence)) { "Low" } else { [string]$Confidence }
  $max = Get-MaxConfidenceForEvidenceStrength -EvidenceStrength $EvidenceStrength
  $rank = @{ Invalid = 0; Low = 1; Moderate = 2; High = 3 }
  if (-not $rank.ContainsKey($current)) { $current = "Low" }
  if (-not $rank.ContainsKey($max)) { $max = "Low" }
  if ([int]$rank[$current] -gt [int]$rank[$max]) { return $max }
  return $current
}

function Add-CanonicalStoryMetadata {
  param(
    [AllowNull()][object] $Story,
    [string] $CanonicalName = "",
    [string] $DisplayTitle = ""
  )

  if ($null -eq $Story) { return $Story }
  if ([string]::IsNullOrWhiteSpace($DisplayTitle)) { $DisplayTitle = Get-NarrativeTitle -Narrative $Story }
  if ([string]::IsNullOrWhiteSpace($CanonicalName)) { $CanonicalName = Get-CanonicalStoryName -Story $Story }
  if ([string]::IsNullOrWhiteSpace($CanonicalName)) { $CanonicalName = $DisplayTitle }
  $storyId = Get-StoryId -CanonicalName $CanonicalName

  $Story | Add-Member -NotePropertyName "story_id" -NotePropertyValue $storyId -Force
  $Story | Add-Member -NotePropertyName "canonical_story_name" -NotePropertyValue $CanonicalName -Force
  $Story | Add-Member -NotePropertyName "display_title" -NotePropertyValue $DisplayTitle -Force
  return $Story
}

function New-CanonicalStoryObjects {
  param(
    [AllowNull()][object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @()
  )

  $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
  if ($null -eq $summary) { $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson }
  $storyRows = @(Get-ObjectValue -Object $summary -Name "story_rows")
  $rows = New-Object System.Collections.Generic.List[object]
  $seen = @{}

  $collections = @(
    [pscustomobject]@{ Name = "top_story_narratives"; Type = "Top Story" },
    [pscustomobject]@{ Name = "other_notable_developments"; Type = "Other Notable Development" },
    [pscustomobject]@{ Name = "rejected_stories"; Type = "Rejected Story" }
  )

  foreach ($collectionInfo in $collections) {
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name $collectionInfo.Name)) {
      $displayTitle = Get-DisplayStoryTitle -Story $story
      if ([string]::IsNullOrWhiteSpace($displayTitle)) { continue }
      $canonicalName = Get-CanonicalStoryName -Story $story
      if ([string]::IsNullOrWhiteSpace($canonicalName)) { $canonicalName = $displayTitle }
      $storyId = Get-StoryId -CanonicalName $canonicalName
      if (-not $storyId) { continue }
      if ($seen.ContainsKey($storyId)) { continue }
      $seen[$storyId] = $true

      $matchingRows = @($storyRows | Where-Object {
          $_.story -eq $canonicalName -or
          $_.story -eq $displayTitle -or
          (Get-NormalizedRecordTitleKey -Title ([string]$_.story)) -eq (Get-NormalizedRecordTitleKey -Title $canonicalName) -or
          (Get-NormalizedRecordTitleKey -Title ([string]$_.story)) -eq (Get-NormalizedRecordTitleKey -Title $displayTitle)
        } | Select-Object -First 1)
      $row = if ($matchingRows.Count -gt 0) { $matchingRows[0] } else { $null }
      $validatedRecordsCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("validated_records_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")) }
      $sourceCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("source_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("source_count")) }
      $sourceGroupCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("source_group_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("source_group_count")) }
      $primaryGroundingCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("primary_grounding_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("primary_grounding_count")) }
      $metadataOnlyCount = if ($row) { [int](Get-ObjectNumber -Object $row -Names @("metadata_only_count")) } else { [int](Get-ObjectNumber -Object $story -Names @("metadata_only_count")) }
      $averageRelevance = if ($row) { [double](Get-ObjectNumber -Object $row -Names @("average_relevance")) } else { [double](Get-ObjectNumber -Object $story -Names @("average_relevance")) }
      $contaminationRate = if ($row) { [double](Get-ObjectNumber -Object $row -Names @("contamination_rate")) } else { [double](Get-ObjectNumber -Object $story -Names @("contamination_rate")) }
      $evidenceStrength = if ($row) { [string](Get-ObjectValue -Object $row -Name "evidence_strength") } else { [string](Get-ObjectValue -Object $story -Name "evidence_strength") }
      if ([string]::IsNullOrWhiteSpace($evidenceStrength)) {
        $evidenceStrength = Get-StoryEvidenceStrength `
          -ValidatedRecordsCount $validatedRecordsCount `
          -SourceGroupCount $sourceGroupCount `
          -SourceCount $sourceCount `
          -PrimaryGroundingCount $primaryGroundingCount `
          -MetadataOnlyCount $metadataOnlyCount `
          -AverageRelevance $averageRelevance `
          -ContaminationRate $contaminationRate
      }
      $entityBuckets = Get-StoryEntityBuckets -Story $story
      $status = if ($row) { [string](Get-ObjectValue -Object $row -Name "status") } elseif ($collectionInfo.Type -eq "Top Story") { "Valid Top Story" } elseif ($collectionInfo.Type -eq "Rejected Story") { "Rejected" } else { "Other Notable Development" }
      $included = ($collectionInfo.Type -ne "Rejected Story" -and $status -notmatch "(?i)^Rejected")
      $confidenceValue = if ($row) { Get-ObjectValue -Object $row -Name "cluster_confidence" } else { Get-ObjectValue -Object $story -Name "confidence" }
      $confidenceValue = Limit-StoryConfidenceByEvidenceStrength -Confidence $confidenceValue -EvidenceStrength $evidenceStrength

      $rows.Add([pscustomobject][ordered]@{
          story_id = $storyId
          canonical_story_name = $canonicalName
          display_title = $displayTitle
          story_type = $collectionInfo.Type
          status = $status
          validated_records = @(Get-ObjectValue -Object $story -Name "supporting_articles")
          validated_records_count = $validatedRecordsCount
          source_count = $sourceCount
          source_group_count = $sourceGroupCount
          confidence = $confidenceValue
          importance = Get-ObjectValue -Object $story -Name "importance"
          dominant_entities = @($entityBuckets.entities)
          dominant_countries = @($entityBuckets.countries)
          dominant_organizations = @($entityBuckets.organizations)
          dominant_frames = @(Get-StoryDominantFrameList -Story $story)
          narrative_name_strategy = Get-ObjectValue -Object $story -Name "narrative_name_strategy"
          narrative_name_evidence_terms = @((Get-ObjectValue -Object $story -Name "narrative_name_evidence_terms"))
          narrative_name_was_improved = [bool](Get-ObjectValue -Object $story -Name "narrative_name_was_improved")
          narrative_name_generic_input = [bool](Get-ObjectValue -Object $story -Name "narrative_name_generic_input")
          evidence_strength = $evidenceStrength
          contamination_rate = $contaminationRate
          included_in_report = [bool]$included
          included_in_dashboard = $true
          included_in_ollama = [bool]($collectionInfo.Type -eq "Top Story" -and $included)
          included_in_topic_intelligence = [bool]$included
        })
    }
  }

  return @($rows.ToArray())
}

function New-TopicProfiles {
  param([AllowNull()][object] $AnalysisJson)

  $canonicalStories = @((Get-ObjectValue -Object $AnalysisJson -Name "canonical_stories") | Where-Object { $null -ne $_ })
  if ($canonicalStories.Count -eq 0) {
    $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson)
  }
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($story in @($canonicalStories | Where-Object { [bool](Get-ObjectValue -Object $_ -Name "included_in_topic_intelligence") })) {
    $recordCount = [int](Get-ObjectNumber -Object $story -Names @("validated_records_count"))
    $sourceCount = [int](Get-ObjectNumber -Object $story -Names @("source_count"))
    $sourceGroupCount = [int](Get-ObjectNumber -Object $story -Names @("source_group_count"))
    $evidenceStrength = [string](Get-ObjectValue -Object $story -Name "evidence_strength")
    if ([string]::IsNullOrWhiteSpace($evidenceStrength)) {
      $evidenceStrength = Get-StoryEvidenceStrength `
        -ValidatedRecordsCount $recordCount `
        -SourceGroupCount $sourceGroupCount `
        -SourceCount $sourceCount `
        -PrimaryGroundingCount ([int](Get-ObjectNumber -Object $story -Names @("primary_grounding_count"))) `
        -MetadataOnlyCount ([int](Get-ObjectNumber -Object $story -Names @("metadata_only_count"))) `
        -AverageRelevance ([double](Get-ObjectNumber -Object $story -Names @("average_relevance"))) `
        -ContaminationRate ([double](Get-ObjectNumber -Object $story -Names @("contamination_rate")))
    }
    $presence = switch ($evidenceStrength) {
      "Very Strong" { "Very High"; break }
      "Strong" { "High"; break }
      "Moderate" { "Moderate"; break }
      default { "Low" }
    }
    $momentum = if ($recordCount -ge 3 -or $sourceGroupCount -ge 2) { "Rising" } elseif ($recordCount -ge 1) { "Monitoring" } else { "Not assessed" }
    $notes = if ($evidenceStrength -eq "Weak") { "Evidence-thin lane; monitor before treating as a high-confidence narrative." } else { "Validated topic/entity lane from retained narrative records." }

    $rows.Add([pscustomobject][ordered]@{
        topic = Get-ObjectValue -Object $story -Name "display_title"
        canonical_story_name = Get-ObjectValue -Object $story -Name "canonical_story_name"
        story_id = Get-ObjectValue -Object $story -Name "story_id"
        presence = $presence
        momentum = $momentum
        validated_records = $recordCount
        sources = $sourceCount
        source_groups = $sourceGroupCount
        primary_entities = @(Get-ObjectValue -Object $story -Name "dominant_entities")
        countries = @(Get-ObjectValue -Object $story -Name "dominant_countries")
        organizations = @(Get-ObjectValue -Object $story -Name "dominant_organizations")
        dominant_frames = @(Get-ObjectValue -Object $story -Name "dominant_frames")
        evidence_strength = $evidenceStrength
        notes = $notes
      })
  }
  return @($rows.ToArray())
}

function Find-AiReadyRecordByTitle {
  param(
    [AllowNull()][object[]] $AiReadyRecords,
    [AllowNull()][string] $Title
  )

  $titleKey = Get-NormalizedRecordTitleKey -Title $Title
  if (-not $titleKey) { return $null }

  foreach ($record in @($AiReadyRecords)) {
    $candidateKey = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $record)
    if ($candidateKey -and ($candidateKey -eq $titleKey -or $candidateKey.Contains($titleKey) -or $titleKey.Contains($candidateKey))) {
      return $record
    }
  }

  return $null
}

function Get-SupportingArticleValidation {
  param(
    [AllowNull()][object] $Narrative,
    [AllowNull()][object] $Support,
    [AllowNull()][object] $MatchedRecord
  )

  $storyTerms = @(Get-NarrativeKeywordTerms -Narrative $Narrative)
  $title = Get-RecordDisplayTitle -Record $Support
  if (-not $title -and $MatchedRecord) { $title = Get-RecordDisplayTitle -Record $MatchedRecord }
  $excerpt = Get-ObjectValue -Object $Support -Name "excerpt"
  $description = if ($MatchedRecord) { Get-ObjectValue -Object $MatchedRecord -Name "description" } else { "" }
  $articleText = if ($MatchedRecord) { Get-ObjectValue -Object $MatchedRecord -Name "article_text" } else { "" }
  $supportText = "$title $excerpt $description $articleText"
  $supportTextLower = $supportText.ToLowerInvariant()

  $matchedTerms = @(
    foreach ($term in $storyTerms) {
      if ($supportTextLower -match "\b$([regex]::Escape($term))\b") { $term }
    }
  ) | Select-Object -Unique

  $anchorEntityTerms = @(Get-StoryAnchorEntityTerms -Narrative $Narrative)
  $storyEntityTerms = @(
    if (@($anchorEntityTerms).Count -gt 0) {
      foreach ($term in @($anchorEntityTerms)) { $term }
    }
    else {
      foreach ($term in @(Get-StoryEntityTerms -Narrative $Narrative)) { $term }
    }
  )
  $matchedEntityTerms = @(Get-MatchedStoryEntityTerms -Narrative $Narrative -Text $supportText -EntityTerms $storyEntityTerms)

  $matchedFrames = @()
  if ($MatchedRecord) { $matchedFrames = @(Get-RecordFrameTerms -Record $MatchedRecord) }
  $excluded = if ($MatchedRecord) { [bool](Get-ObjectValue -Object $MatchedRecord -Name "exclude_from_narrative") } else { $false }
  $clusterRejectReason = if ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "cluster_reject_reason") } else { "" }
  $semanticSimilarity = if ($MatchedRecord) { Get-ObjectNumber -Object $MatchedRecord -Names @("semantic_similarity", "cluster_confidence") } else { 0.0 }
  $boilerplate = Get-CleanEvidenceExcerpt -Title $title -Description $description -ArticleText $articleText -Excerpt ([string]$excerpt) -MaxChars 360
  $categoryValidation = if ($MatchedRecord) { Get-CategoryValidationResult -Record $MatchedRecord } else { $null }
  $categoryConfidence = if ($categoryValidation) { Get-ObjectNumber -Object $categoryValidation -Names @("category_confidence") } elseif ($MatchedRecord) { Get-ObjectNumber -Object $MatchedRecord -Names @("article_category_confidence", "category_confidence") } else { 0.0 }
  $category = if ($categoryValidation) { [string](Get-ObjectValue -Object $categoryValidation -Name "final_category") } elseif ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "article_category") } else { "" }

  $validated = $true
  $reason = "Matched story evidence."
  if ([string]::IsNullOrWhiteSpace($title)) {
    $validated = $false
    $reason = "No source headline."
  }
  elseif ($excluded -or -not [string]::IsNullOrWhiteSpace($clusterRejectReason)) {
    $validated = $false
    $reason = if ($clusterRejectReason) { $clusterRejectReason } else { "Record excluded from narrative." }
  }
  elseif ($boilerplate.boilerplate_remaining) {
    $validated = $false
    $reason = "Boilerplate remained after cleanup."
  }
  elseif (-not [bool](Get-ObjectValue -Object $Support -Name "assembly_validated") -and $storyTerms.Count -gt 0 -and @($matchedTerms).Count -eq 0 -and $semanticSimilarity -lt 0.50) {
    $validated = $false
    $reason = "Entity/topic mismatch"
  }
  elseif (-not [bool](Get-ObjectValue -Object $Support -Name "assembly_validated") -and @($storyEntityTerms).Count -gt 0 -and @($matchedEntityTerms).Count -eq 0) {
    $validated = $false
    $reason = "Entity/topic mismatch"
  }
  elseif ($MatchedRecord -and $categoryConfidence -gt 0 -and $categoryConfidence -lt 70) {
    $validated = $false
    $reason = "Low category confidence."
  }
  elseif ($category -match "(?i)^Low-confidence miscellaneous article$") {
    $validated = $false
    $reason = "Low-confidence miscellaneous article."
  }
  elseif ($categoryValidation -and [bool](Get-ObjectValue -Object $categoryValidation -Name "excluded_true_false")) {
    $validated = $false
    $reason = [string](Get-ObjectValue -Object $categoryValidation -Name "reason")
    if ([string]::IsNullOrWhiteSpace($reason)) { $reason = "Category validation failed." }
  }

  return [pscustomobject][ordered]@{
    title = $title
    source = Get-RecordDisplaySource -Record $Support
    matched_entities = @(@($matchedEntityTerms) + @($matchedTerms) | Select-Object -Unique)
    matched_topics = @($matchedTerms)
    matched_frames = @($matchedFrames)
    semantic_similarity = $semanticSimilarity
    validated = [bool]$validated
    reject_reason = if ($validated) { "" } else { $reason }
    relevance_score = if ($MatchedRecord) { Get-RecordRelevanceNumber -Record $MatchedRecord } else { 0.0 }
    source_role = if ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "source_role") } else { [string](Get-ObjectValue -Object $Support -Name "source_role") }
    access_status = if ($MatchedRecord) { [string](Get-ObjectValue -Object $MatchedRecord -Name "access_status") } else { [string](Get-ObjectValue -Object $Support -Name "access_status") }
    content_weight = if ($MatchedRecord) { Get-RecordContentWeightNumber -Record $MatchedRecord } else { Get-RecordContentWeightNumber -Record $Support }
    boilerplate_detected = [bool]$boilerplate.boilerplate_detected
    boilerplate_removed = [bool]$boilerplate.boilerplate_removed
    boilerplate_remaining = [bool]$boilerplate.boilerplate_remaining
    cleaned_excerpt = [string]$boilerplate.cleaned_excerpt
    cleaned_excerpt_length = [int]$boilerplate.cleaned_excerpt_length
    final_action = [string]$boilerplate.final_action
  }
}

function Get-InternalSourceGroupKey {
  param([AllowNull()][string] $Source)

  if ([string]::IsNullOrWhiteSpace($Source)) { return "other" }
  if ($Source -match "(?i)^(AP News|AP|Reuters)$") { return "wire_institutional" }
  if ($Source -match "(?i)^(CNN|NBC News|NBC)$") { return "us_mainstream" }
  if ($Source -match "(?i)^Fox") { return "security_political" }
  if ($Source -match "(?i)^(BBC News|BBC|France24|France 24|The Guardian|Guardian|Deutsche Welle|DW)$") { return "international_governance" }
  if ($Source -match "(?i)^Al Jazeera") { return "regional_humanitarian" }
  if ($Source -match "(?i)^(CNBC|Bloomberg|Financial Times|Wall Street Journal|WSJ|Yahoo Finance)$") { return "financial_market" }
  if ($Source -match "(?i)^(Politico|Axios)$") { return "policy_signal" }
  return "other"
}

function Get-SourceGroupAliases {
  param([AllowNull()][string] $SourceGroup)

  $group = if ($SourceGroup) { ([string]$SourceGroup).Trim().ToLowerInvariant() } else { "" }
  switch ($group) {
    "wire_institutional" { return @("wire_institutional", "ap/reuters") }
    "ap/reuters" { return @("wire_institutional", "ap/reuters") }
    "us_mainstream" { return @("us_mainstream", "cnn/nbc") }
    "cnn/nbc" { return @("us_mainstream", "cnn/nbc") }
    "security_political" { return @("security_political", "fox") }
    "fox" { return @("security_political", "fox") }
    "international_governance" { return @("international_governance", "bbc/france24/guardian") }
    "bbc/france24/guardian" { return @("international_governance", "bbc/france24/guardian") }
    "regional_humanitarian" { return @("regional_humanitarian", "al jazeera") }
    "al jazeera" { return @("regional_humanitarian", "al jazeera") }
    "financial_market" { return @("financial_market", "cnbc/bloomberg/ft/wsj") }
    "cnbc/bloomberg/ft/wsj" { return @("financial_market", "cnbc/bloomberg/ft/wsj") }
    "policy_signal" { return @("policy_signal", "politico/axios") }
    "politico/axios" { return @("policy_signal", "politico/axios") }
    default { return @($group) }
  }
}

function Test-HeadlineMatchesCleanSupport {
  param(
    [AllowNull()][string] $Headline,
    [AllowNull()][object[]] $CleanSupporting
  )

  $headlineKey = Get-NormalizedRecordTitleKey -Title $Headline
  if (-not $headlineKey) { return $false }
  foreach ($support in @($CleanSupporting)) {
    $supportKey = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $support)
    if ($supportKey -and ($supportKey -eq $headlineKey -or $supportKey.Contains($headlineKey) -or $headlineKey.Contains($supportKey))) {
      return $true
    }
  }
  return $false
}

function Update-StoryFieldsFromCleanSupporting {
  param(
    [AllowNull()][object] $Story,
    [AllowNull()][object[]] $CleanSupporting,
    [AllowNull()][object[]] $AiReadyRecords
  )

  if ($null -eq $Story) { return $Story }
  $supports = @($CleanSupporting | Where-Object { $null -ne $_ })
  if ($supports.Count -eq 0) {
    $Story | Add-Member -NotePropertyName "source_group_framing" -NotePropertyValue @() -Force
    $Story | Add-Member -NotePropertyName "outlet_framing" -NotePropertyValue @() -Force
    $Story | Add-Member -NotePropertyName "framing_intensity" -NotePropertyValue ([pscustomobject][ordered]@{}) -Force
    $Story | Add-Member -NotePropertyName "exact_coverage_counts" -NotePropertyValue ([pscustomobject][ordered]@{}) -Force
    $Story | Add-Member -NotePropertyName "coverage_density" -NotePropertyValue @() -Force
    return $Story
  }

  $sourceCounts = [ordered]@{}
  $groupCounts = @{}
  $frameCounts = [ordered]@{}
  foreach ($support in @($supports)) {
    $source = Get-RecordDisplaySource -Record $support
    if ([string]::IsNullOrWhiteSpace($source)) { $source = "Unknown" }
    $matched = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
    $accessStatus = if ($matched) { [string](Get-ObjectValue -Object $matched -Name "access_status") } else { [string](Get-ObjectValue -Object $support -Name "access_status") }
    $weight = if ($matched) { Get-RecordContentWeightNumber -Record $matched } else { Get-RecordContentWeightNumber -Record $support }
    if (-not $sourceCounts.Contains($source)) {
      $sourceCounts[$source] = [pscustomobject][ordered]@{ total = 0; full_text = 0; metadata_only = 0; weighted_score = 0.0 }
    }
    $sourceCounts[$source].total = [int]$sourceCounts[$source].total + 1
    if ($accessStatus -match "(?i)metadata") {
      $sourceCounts[$source].metadata_only = [int]$sourceCounts[$source].metadata_only + 1
    }
    else {
      $sourceCounts[$source].full_text = [int]$sourceCounts[$source].full_text + 1
    }
    $sourceCounts[$source].weighted_score = [Math]::Round(([double]$sourceCounts[$source].weighted_score + [double]$weight), 2)

    $sourceGroup = if ($matched) { [string](Get-ObjectValue -Object $matched -Name "source_group") } else { [string](Get-ObjectValue -Object $support -Name "source_group") }
    if ([string]::IsNullOrWhiteSpace($sourceGroup)) { $sourceGroup = Get-InternalSourceGroupKey -Source $source }
    $sourceGroupKey = ([string]$sourceGroup).Trim().ToLowerInvariant()
    if (-not $groupCounts.ContainsKey($sourceGroupKey)) { $groupCounts[$sourceGroupKey] = 0 }
    $groupCounts[$sourceGroupKey] = [int]$groupCounts[$sourceGroupKey] + 1

    foreach ($frame in @(if ($matched) { Get-RecordFrameTerms -Record $matched } else { Get-RecordFrameTerms -Record $support })) {
      $frameText = [string]$frame
      if ([string]::IsNullOrWhiteSpace($frameText)) { continue }
      if (-not $frameCounts.Contains($frameText)) { $frameCounts[$frameText] = 0 }
      $frameCounts[$frameText] = [int]$frameCounts[$frameText] + 1
    }
  }

  $exactCounts = [pscustomobject]$sourceCounts
  $Story | Add-Member -NotePropertyName "exact_coverage_counts" -NotePropertyValue $exactCounts -Force
  $Story | Add-Member -NotePropertyName "coverage_density" -NotePropertyValue @($exactCounts) -Force
  $Story | Add-Member -NotePropertyName "framing_intensity" -NotePropertyValue ([pscustomobject]$frameCounts) -Force

  $cleanGroups = @(
    foreach ($group in @(Get-ObjectValue -Object $Story -Name "source_group_framing")) {
      $groupName = [string](Get-ObjectValue -Object $group -Name "source_group")
      if ([string]::IsNullOrWhiteSpace($groupName)) { continue }
      $aliases = @(Get-SourceGroupAliases -SourceGroup $groupName)
      $matchingCount = 0
      foreach ($alias in @($aliases)) {
        if ($groupCounts.ContainsKey($alias)) { $matchingCount += [int]$groupCounts[$alias] }
      }
      $examples = @(
        foreach ($headline in @(Get-ObjectValue -Object $group -Name "example_headlines")) {
          if (Test-HeadlineMatchesCleanSupport -Headline ([string]$headline) -CleanSupporting $supports) { [string]$headline }
        }
      ) | Select-Object -Unique -First 3
      if ($matchingCount -le 0 -and @($examples).Count -eq 0) { continue }
      $group | Add-Member -NotePropertyName "represented_count" -NotePropertyValue ([int][Math]::Max($matchingCount, @($examples).Count)) -Force
      $group | Add-Member -NotePropertyName "example_headlines" -NotePropertyValue @($examples) -Force
      $group
    }
  )
  $Story | Add-Member -NotePropertyName "source_group_framing" -NotePropertyValue @($cleanGroups) -Force

  $cleanOutletRows = @(
    foreach ($row in @(Get-ObjectValue -Object $Story -Name "outlet_framing")) {
      $outlet = [string](Get-ObjectValue -Object $row -Name "outlet")
      if ([string]::IsNullOrWhiteSpace($outlet)) { continue }
      $sourceMatchCount = @($supports | Where-Object { (Get-RecordDisplaySource -Record $_) -match "(?i)^$([regex]::Escape($outlet))$" }).Count
      $examples = @(
        foreach ($headline in @(Get-ObjectValue -Object $row -Name "example_headlines")) {
          if (Test-HeadlineMatchesCleanSupport -Headline ([string]$headline) -CleanSupporting $supports) { [string]$headline }
        }
      ) | Select-Object -Unique -First 3
      if ($sourceMatchCount -le 0 -and @($examples).Count -eq 0) { continue }
      $row | Add-Member -NotePropertyName "example_headlines" -NotePropertyValue @($examples) -Force
      $row
    }
  )
  $Story | Add-Member -NotePropertyName "outlet_framing" -NotePropertyValue @($cleanOutletRows) -Force
  return $Story
}

function Repair-StoryEvidenceForCurrentTitle {
  param(
    [AllowNull()][object] $Story,
    [AllowNull()][object[]] $AiReadyRecords
  )

  if ($null -eq $Story) { return $Story }
  $anchorTerms = @(Get-StoryAnchorEntityTerms -Narrative $Story)
  if ($anchorTerms.Count -eq 0) { return $Story }

  $supports = @(Get-ObjectValue -Object $Story -Name "supporting_articles")
  if ($supports.Count -eq 0) { return $Story }

  $validatedSupporting = New-Object System.Collections.Generic.List[object]
  $cleanEvidenceText = New-Object System.Text.StringBuilder
  foreach ($support in @($supports)) {
    $supportTitle = Get-RecordDisplayTitle -Record $support
    $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title $supportTitle
    $validation = Get-SupportingArticleValidation -Narrative $Story -Support $support -MatchedRecord $matchedRecord
    if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }

    $cleanExcerpt = [string](Get-ObjectValue -Object $validation -Name "cleaned_excerpt")
    if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) {
      $cleanExcerpt = [string](Get-ObjectValue -Object $support -Name "excerpt")
    }
    if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) { continue }

    $support | Add-Member -NotePropertyName "excerpt" -NotePropertyValue $cleanExcerpt -Force
    $validatedSupporting.Add($support)
    [void]$cleanEvidenceText.Append(" ")
    [void]$cleanEvidenceText.Append($supportTitle)
    [void]$cleanEvidenceText.Append(" ")
    [void]$cleanEvidenceText.Append($cleanExcerpt)
  }

  $cleanSupports = @($validatedSupporting.ToArray())
  $Story | Add-Member -NotePropertyName "supporting_articles" -NotePropertyValue @($cleanSupports) -Force
  $activeRecordCount = $cleanSupports.Count
  $Story | Add-Member -NotePropertyName "record_count" -NotePropertyValue $activeRecordCount -Force
  $Story | Add-Member -NotePropertyName "records_count" -NotePropertyValue $activeRecordCount -Force
  $Story | Add-Member -NotePropertyName "validated_records_count" -NotePropertyValue $activeRecordCount -Force
  if ($activeRecordCount -eq 0) {
    Update-StoryFieldsFromCleanSupporting -Story $Story -CleanSupporting @() -AiReadyRecords $AiReadyRecords | Out-Null
    $Story | Add-Member -NotePropertyName "shared_facts" -NotePropertyValue @() -Force
    $Story | Add-Member -NotePropertyName "shared_entities" -NotePropertyValue @() -Force
    return $Story
  }

  $sourceCount = @($cleanSupports | ForEach-Object { Get-RecordDisplaySource -Record $_ } | Where-Object { $_ } | Select-Object -Unique).Count
  $sourceGroups = @(
    foreach ($support in @($cleanSupports)) {
      $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
      $group = if ($matchedRecord) { [string](Get-ObjectValue -Object $matchedRecord -Name "source_group") } else { [string](Get-ObjectValue -Object $support -Name "source_group") }
      if ([string]::IsNullOrWhiteSpace($group)) { $group = Get-InternalSourceGroupKey -Source (Get-RecordDisplaySource -Record $support) }
      if ($group) { $group }
    }
  ) | Select-Object -Unique
  $sourceGroupCount = @($sourceGroups).Count
  $Story | Add-Member -NotePropertyName "source_count" -NotePropertyValue $sourceCount -Force
  $Story | Add-Member -NotePropertyName "source_group_count" -NotePropertyValue $sourceGroupCount -Force
  $primaryGroundingCount = @($cleanSupports | Where-Object { [string](Get-ObjectValue -Object $_ -Name "source_role") -match "(?i)primary_grounding" }).Count
  $metadataOnlyCount = @($cleanSupports | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only" }).Count
  $relevanceValues = @(
    foreach ($support in @($cleanSupports)) {
      $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $AiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
      $score = if ($matchedRecord) { Get-RecordRelevanceNumber -Record $matchedRecord } else { Get-RecordRelevanceNumber -Record $support }
      if ($score -gt 0) { [double]$score }
    }
  )
  $averageRelevance = if ($relevanceValues.Count -gt 0) { [Math]::Round(($relevanceValues | Measure-Object -Average).Average, 1) } else { 40.0 }
  $evidenceStrength = Get-StoryEvidenceStrength `
    -ValidatedRecordsCount $activeRecordCount `
    -SourceGroupCount $sourceGroupCount `
    -SourceCount $sourceCount `
    -PrimaryGroundingCount $primaryGroundingCount `
    -MetadataOnlyCount $metadataOnlyCount `
    -AverageRelevance $averageRelevance `
    -ContaminationRate 0.0
  $Story | Add-Member -NotePropertyName "primary_grounding_count" -NotePropertyValue $primaryGroundingCount -Force
  $Story | Add-Member -NotePropertyName "metadata_only_count" -NotePropertyValue $metadataOnlyCount -Force
  $Story | Add-Member -NotePropertyName "average_relevance" -NotePropertyValue $averageRelevance -Force
  $Story | Add-Member -NotePropertyName "evidence_strength" -NotePropertyValue $evidenceStrength -Force
  $Story | Add-Member -NotePropertyName "confidence" -NotePropertyValue (Limit-StoryConfidenceByEvidenceStrength -Confidence ([string](Get-ObjectValue -Object $Story -Name "confidence")) -EvidenceStrength $evidenceStrength) -Force

  $cleanSharedFacts = @(
    foreach ($support in @($cleanSupports)) {
      $headline = Get-ObjectValue -Object $support -Name "headline"
      if ($headline) { [string]$headline }
    }
  ) | Select-Object -Unique
  $Story | Add-Member -NotePropertyName "shared_facts" -NotePropertyValue @($cleanSharedFacts) -Force

  $cleanEvidenceString = $cleanEvidenceText.ToString()
  $cleanSharedEntities = @(
    foreach ($term in @($anchorTerms)) {
      $entity = [string](Get-ObjectValue -Object $term -Name "entity")
      $pattern = [string](Get-ObjectValue -Object $term -Name "pattern")
      if ($entity -and $pattern -and $cleanEvidenceString -match $pattern) { $entity }
    }
    foreach ($entity in @(Get-ObjectValue -Object $Story -Name "shared_entities")) {
      $entityText = [string]$entity
      if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
      if (Test-MetadataEntityName -Entity $entityText) { continue }
      $pattern = Get-StoryEntityMatchPattern -Entity $entityText
      if ($pattern -and $cleanEvidenceString -match $pattern) { $entityText }
    }
  ) | Select-Object -Unique
  $Story | Add-Member -NotePropertyName "shared_entities" -NotePropertyValue @($cleanSharedEntities) -Force

  Update-StoryFieldsFromCleanSupporting -Story $Story -CleanSupporting @($cleanSupports) -AiReadyRecords $AiReadyRecords | Out-Null
  return $Story
}

# Rebuild story validation status and orphan/emerging signal counts from final evidence.
function Get-NarrativeIntegritySummary {
  param([AllowNull()][object] $AnalysisJson)

  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $topStories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  $otherNotable = @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")
  $allNarratives = @($topStories + $otherNotable)

  $storyRows = New-Object System.Collections.Generic.List[object]
  $contaminationRows = New-Object System.Collections.Generic.List[object]
  $validatedTitles = New-Object System.Collections.Generic.HashSet[string]
  $boilerplateRows = New-Object System.Collections.Generic.List[object]

  foreach ($story in @($allNarratives)) {
    $storyName = Get-NarrativeTitle -Narrative $story
    $isTopStory = @(@($topStories) | Where-Object { [object]::ReferenceEquals($_, $story) }).Count -gt 0
    $supporting = @(Get-ObjectValue -Object $story -Name "supporting_articles")
    $coverage = Get-NarrativeCoverageTotals -Narrative $story
    $sourceGroups = @(
      foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing")) {
        $groupName = Get-ObjectValue -Object $group -Name "source_group"
        $represented = Get-ObjectNumber -Object $group -Names @("represented_count")
        if ($groupName -and ($represented -gt 0 -or @(Get-ObjectValue -Object $group -Name "example_headlines").Count -gt 0)) { [string]$groupName }
      }
    ) | Select-Object -Unique

    $evidenceRows = New-Object System.Collections.Generic.List[object]
    foreach ($support in @($supporting)) {
      $matched = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title (Get-RecordDisplayTitle -Record $support)
      $validation = Get-SupportingArticleValidation -Narrative $story -Support $support -MatchedRecord $matched
      $evidenceRows.Add($validation)
      if ($validation.boilerplate_detected -or $validation.boilerplate_removed -or $validation.boilerplate_remaining) {
        $boilerplateRows.Add([pscustomobject][ordered]@{
            article_title = $validation.title
            source = $validation.source
            boilerplate_detected = [bool]$validation.boilerplate_detected
            boilerplate_removed = [bool]$validation.boilerplate_removed
            boilerplate_remaining = [bool]$validation.boilerplate_remaining
            cleaned_excerpt_length = [int]$validation.cleaned_excerpt_length
            final_action = [string]$validation.final_action
          })
      }
    }

    $validEvidence = @($evidenceRows.ToArray() | Where-Object { [bool]$_.validated })
    foreach ($valid in @($validEvidence)) {
      $key = Get-NormalizedRecordTitleKey -Title ([string]$valid.title)
      if ($key) { [void]$validatedTitles.Add($key) }
    }
    $validSources = @(
      foreach ($valid in @($validEvidence)) {
        $source = [string](Get-ObjectValue -Object $valid -Name "source")
        if (-not [string]::IsNullOrWhiteSpace($source)) { $source }
      }
    ) | Select-Object -Unique
    if (@($validSources).Count -gt 0) {
      $sourceGroups = @(
        foreach ($source in @($validSources)) {
          Get-InternalSourceGroupKey -Source $source
        }
      ) | Select-Object -Unique
    }

    $validatedRecords = $validEvidence.Count
    $recordsCount = [int][Math]::Max([double]$supporting.Count, [double]$coverage.total)
    if ($recordsCount -le 0) {
      $recordsCount = [int](Get-ObjectNumber -Object $story -Names @("record_count", "records_count"))
    }
    if ($recordsCount -lt $supporting.Count) { $recordsCount = $supporting.Count }
    $rejectedRecords = [Math]::Max(0, $recordsCount - $validatedRecords)
    $contaminationRate = if ($recordsCount -gt 0) { [Math]::Round(($rejectedRecords / [double]$recordsCount) * 100, 1) } else { 100.0 }
    $sources = @($validSources)
    if (@($sources).Count -eq 0 -and $coverage.source_count -gt 0) {
      $sources = @(1..([int]$coverage.source_count) | ForEach-Object { "source$_" })
    }
    $sourceCount = @($sources).Count
    $primaryGroundingCount = @($evidenceRows.ToArray() | Where-Object { $_.source_role -match "(?i)primary_grounding" }).Count
    $metadataOnlyCount = @($evidenceRows.ToArray() | Where-Object { $_.access_status -match "(?i)metadata_only" }).Count
    $relevanceValues = @($evidenceRows.ToArray() | ForEach-Object { [double]$_.relevance_score } | Where-Object { $_ -gt 0 })
    $averageRelevance = if ($relevanceValues.Count -gt 0) { [Math]::Round(($relevanceValues | Measure-Object -Average).Average, 1) } else { if ($validatedRecords -gt 0) { 40.0 } else { 0.0 } }

    $confidence = "Invalid"
    $sourceGroupCount = @($sourceGroups).Count
    if ($validatedRecords -ge 3 -or ($sourceGroupCount -ge 2 -and $averageRelevance -ge 35)) { $confidence = "High" }
    elseif ($validatedRecords -ge 2 -or ($primaryGroundingCount -ge 1 -and $averageRelevance -ge 40)) { $confidence = "Moderate" }
    elseif ($validatedRecords -eq 1) { $confidence = "Low" }
    $evidenceStrength = Get-StoryEvidenceStrength `
      -ValidatedRecordsCount $validatedRecords `
      -SourceGroupCount $sourceGroupCount `
      -SourceCount $sourceCount `
      -PrimaryGroundingCount $primaryGroundingCount `
      -MetadataOnlyCount $metadataOnlyCount `
      -AverageRelevance $averageRelevance `
      -ContaminationRate $contaminationRate
    $confidence = Limit-StoryConfidenceByEvidenceStrength -Confidence $confidence -EvidenceStrength $evidenceStrength

    $status = if ($validatedRecords -eq 0) {
      "Rejected: zero records"
    }
    elseif ($contaminationRate -gt 30 -and $validatedRecords -lt 2) {
      "Rejected: contamination"
    }
    elseif ($confidence -eq "Low" -and $isTopStory -and -not [bool](Get-ObjectValue -Object $story -Name "strategically_significant")) {
      "Other Notable Development"
    }
    elseif ($evidenceStrength -eq "Weak" -and $isTopStory -and -not [bool](Get-ObjectValue -Object $story -Name "strategically_significant")) {
      "Other Notable Development"
    }
    elseif ($isTopStory) {
      "Valid Top Story"
    }
    else {
      "Other Notable Development"
    }

    $clusterAction = if ($validatedRecords -eq 0) { "Reject" } elseif ($contaminationRate -gt 30 -and $validatedRecords -lt 2) { "Reject/downgrade" } elseif ($contaminationRate -gt 30) { "Pruned contaminated article(s)" } elseif ($contaminationRate -gt 15) { "Warning" } else { "Good" }
    $row = [pscustomobject][ordered]@{
      story = $storyName
      records_count = $recordsCount
      validated_records_count = $validatedRecords
      source_count = $sourceCount
      source_group_count = $sourceGroupCount
      primary_grounding_count = $primaryGroundingCount
      metadata_only_count = $metadataOnlyCount
      average_relevance = $averageRelevance
      cluster_confidence = $confidence
      evidence_strength = $evidenceStrength
      contamination_rate = $contaminationRate
      status = $status
      validated = ($status -notmatch "^Rejected")
      reject_reason = if ($status -match "^Rejected:\s*(.+)$") { $Matches[1] } else { "" }
      is_top_story = [bool]$isTopStory
      total_cluster_articles = $recordsCount
      valid_cluster_articles = $validatedRecords
      rejected_cluster_articles = $rejectedRecords
      cluster_action = $clusterAction
      evidence_rows = @($evidenceRows.ToArray())
    }
    $storyRows.Add($row)
    $contaminationRows.Add([pscustomobject][ordered]@{
        Story = $storyName
        "Total Cluster Articles" = $recordsCount
        "Valid Articles" = $validatedRecords
        "Rejected Articles" = $rejectedRecords
        "Contamination Rate" = "$contaminationRate%"
        Action = $clusterAction
      })
  }

  $orphanRows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @($aiReadyRecords)) {
    $title = Get-RecordDisplayTitle -Record $record
    $key = Get-NormalizedRecordTitleKey -Title $title
    if (-not $key -or $validatedTitles.Contains($key)) { continue }
    $orphan = Get-OrphanClassification -Record $record
    $orphan | Add-Member -NotePropertyName "Article" -NotePropertyValue (Get-ObjectValue -Object $orphan -Name "article_title") -Force
    $orphan | Add-Member -NotePropertyName "Source" -NotePropertyValue (Get-ObjectValue -Object $orphan -Name "source") -Force
    $orphan | Add-Member -NotePropertyName "Relevance Score" -NotePropertyValue (Format-DashboardNumber (Get-ObjectValue -Object $orphan -Name "relevance_score")) -Force
    $orphan | Add-Member -NotePropertyName "Reason Orphaned" -NotePropertyValue (Get-ObjectValue -Object $orphan -Name "reason_orphaned") -Force
    $orphanRows.Add($orphan)
  }

  $topicRows = @(Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence")
  $topicTotal = 0
  $topicValid = 0
  foreach ($topicRow in @($topicRows)) {
    $topic = [string](Get-ObjectValue -Object $topicRow -Name "topic")
    foreach ($entity in @(Get-ObjectValue -Object $topicRow -Name "key_entities")) {
      if (-not $entity) { continue }
      $topicTotal++
      if (Test-TopicEntityMatch -Topic $topic -Entity ([string]$entity)) { $topicValid++ }
    }
  }
  $topicPassRate = if ($topicTotal -gt 0) { [Math]::Round(($topicValid / [double]$topicTotal) * 100, 1) } else { 100.0 }

  $keyDevelopmentTotal = 0
  $keyDevelopmentValid = 0
  foreach ($story in @($topStories)) {
    $supporting = @(Get-ObjectValue -Object $story -Name "supporting_articles")
    foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
      $factText = [string]$fact
      if ([string]::IsNullOrWhiteSpace($factText)) { continue }
      $keyDevelopmentTotal++
      $matchedArticle = @($supporting | Where-Object {
          $headline = Get-ObjectValue -Object $_ -Name "headline"
          $excerpt = Get-ObjectValue -Object $_ -Name "excerpt"
          $sourceText = "$headline $excerpt"
          $headline -and (
            $factText -eq [string]$headline -or
            ([string]$sourceText -match [regex]::Escape($factText.Substring(0, [Math]::Min(35, $factText.Length))))
          )
        } | Select-Object -First 1)
      if ($matchedArticle.Count -gt 0) {
        $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title (Get-ObjectValue -Object $matchedArticle[0] -Name "headline")
        $validation = Get-SupportingArticleValidation -Narrative $story -Support $matchedArticle[0] -MatchedRecord $matchedRecord
        if ([bool](Get-ObjectValue -Object $validation -Name "validated")) {
          $keyDevelopmentValid++
        }
      }
    }
  }
  $keyDevelopmentPassRate = if ($keyDevelopmentTotal -gt 0) { [Math]::Round(($keyDevelopmentValid / [double]$keyDevelopmentTotal) * 100, 1) } else { 100.0 }

  $boilerplateFlagged = @($boilerplateRows.ToArray() | Where-Object { [bool]$_.boilerplate_detected }).Count
  $boilerplateRemoved = @($boilerplateRows.ToArray() | Where-Object { [bool]$_.boilerplate_removed }).Count
  $boilerplateRemaining = @($boilerplateRows.ToArray() | Where-Object { [bool]$_.boilerplate_remaining }).Count
  $candidateClusterArticleMeasure = @($storyRows.ToArray()) | Measure-Object records_count -Sum
  $rejectedClusterArticleMeasure = @($storyRows.ToArray()) | Measure-Object rejected_cluster_articles -Sum
  $totalCandidateClusterArticles = [int](Get-ObjectNumber -Object $candidateClusterArticleMeasure -Names @("Sum"))
  $totalRejectedClusterArticles = [int](Get-ObjectNumber -Object $rejectedClusterArticleMeasure -Names @("Sum"))
  $canonicalContaminationRate = if ($totalCandidateClusterArticles -gt 0) { [Math]::Round(($totalRejectedClusterArticles / [double]$totalCandidateClusterArticles) * 100, 1) } else { 0.0 }
  $emergingSignals = @(Get-EmergingSignalsFromOrphans -OrphanRows @($orphanRows.ToArray()) -Limit 5)
  $secondaryNarratives = @(New-SecondaryNarrativesFromOrphans -OrphanRows @($orphanRows.ToArray()) -Limit 5)

  return [pscustomobject][ordered]@{
    story_rows = @($storyRows.ToArray())
    contamination_rows = @($contaminationRows.ToArray())
    orphan_articles = @($orphanRows.ToArray())
    emerging_signals = @($emergingSignals)
    secondary_narratives = @($secondaryNarratives)
    boilerplate_cleanup_rows = @($boilerplateRows.ToArray())
    stories_generated = @($allNarratives).Count
    stories_validated = @($storyRows.ToArray() | Where-Object { [bool]$_.validated }).Count
    stories_rejected = @($storyRows.ToArray() | Where-Object { -not [bool]$_.validated }).Count
    zero_record_stories = @($storyRows.ToArray() | Where-Object { [int]$_.validated_records_count -eq 0 }).Count
    orphan_article_count = @($orphanRows.ToArray()).Count
    cluster_contamination_rate = $canonicalContaminationRate
    total_candidate_cluster_articles = $totalCandidateClusterArticles
    total_rejected_cluster_articles = $totalRejectedClusterArticles
    contamination_metrics = [pscustomobject][ordered]@{
      total_candidate_cluster_articles = $totalCandidateClusterArticles
      total_rejected_cluster_articles = $totalRejectedClusterArticles
      cluster_contamination_rate = $canonicalContaminationRate
      formula = "total_rejected_cluster_articles / total_candidate_cluster_articles"
    }
    topic_validation_pass_rate = $topicPassRate
    key_development_validation_rate = $keyDevelopmentPassRate
    boilerplate_flagged_count = $boilerplateFlagged
    boilerplate_removed_count = $boilerplateRemoved
    boilerplate_remaining_count = $boilerplateRemaining
  }
}

function Set-NarrativeIntegrityFields {
  param([AllowNull()][object] $AnalysisJson)

  $previousRejectedStories = @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")
  $summary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  $storyRows = @(Get-ObjectValue -Object $summary -Name "story_rows")
  $validTopNames = @($storyRows | Where-Object { $_.is_top_story -and [bool]$_.validated -and $_.status -eq "Valid Top Story" } | Select-Object -ExpandProperty story)
  $invalidNames = @($storyRows | Where-Object { -not [bool]$_.validated } | Select-Object -ExpandProperty story)
  $originalTopStories = @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")

  foreach ($collectionName in @("top_story_narratives", "narrative_superclusters")) {
    $collection = @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)
    if ($collection.Count -eq 0) { continue }
    $filtered = New-Object System.Collections.Generic.List[object]
    foreach ($story in @($collection)) {
      $name = Get-NarrativeTitle -Narrative $story
      $integrity = @($storyRows | Where-Object { $_.story -eq $name } | Select-Object -First 1)
      if ($integrity.Count -gt 0) {
        $row = $integrity[0]
        $story | Add-Member -NotePropertyName "record_count" -NotePropertyValue ([int]$row.records_count) -Force
        $story | Add-Member -NotePropertyName "records_count" -NotePropertyValue ([int]$row.records_count) -Force
        $story | Add-Member -NotePropertyName "validated_records_count" -NotePropertyValue ([int]$row.validated_records_count) -Force
        $story | Add-Member -NotePropertyName "source_count" -NotePropertyValue ([int]$row.source_count) -Force
        $story | Add-Member -NotePropertyName "source_group_count" -NotePropertyValue ([int]$row.source_group_count) -Force
        $story | Add-Member -NotePropertyName "primary_grounding_count" -NotePropertyValue ([int]$row.primary_grounding_count) -Force
        $story | Add-Member -NotePropertyName "metadata_only_count" -NotePropertyValue ([int]$row.metadata_only_count) -Force
        $story | Add-Member -NotePropertyName "average_relevance" -NotePropertyValue ([double]$row.average_relevance) -Force
        $story | Add-Member -NotePropertyName "cluster_confidence" -NotePropertyValue ([string]$row.cluster_confidence) -Force
        $story | Add-Member -NotePropertyName "confidence" -NotePropertyValue ([string]$row.cluster_confidence) -Force
        $story | Add-Member -NotePropertyName "evidence_strength" -NotePropertyValue ([string](Get-ObjectValue -Object $row -Name "evidence_strength")) -Force
        $story | Add-Member -NotePropertyName "contamination_rate" -NotePropertyValue ([double]$row.contamination_rate) -Force
        $story | Add-Member -NotePropertyName "validated" -NotePropertyValue ([bool]$row.validated) -Force
        $story | Add-Member -NotePropertyName "reject_reason" -NotePropertyValue ([string]$row.reject_reason) -Force
        if ([bool]$row.validated -and ($collectionName -ne "top_story_narratives" -or $validTopNames -contains $name)) {
          $cleanSupporting = New-Object System.Collections.Generic.List[object]
          $cleanEvidenceText = New-Object System.Text.StringBuilder
          foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
            $supportTitle = Get-RecordDisplayTitle -Record $support
            $evidence = @((Get-ObjectValue -Object $row -Name "evidence_rows") | Where-Object {
                (Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $_ -Name "title"))) -eq (Get-NormalizedRecordTitleKey -Title $supportTitle)
              } | Select-Object -First 1)
            if ($evidence.Count -eq 0 -or -not [bool](Get-ObjectValue -Object $evidence[0] -Name "validated")) {
              continue
            }
            $cleanExcerpt = [string](Get-ObjectValue -Object $evidence[0] -Name "cleaned_excerpt")
            if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) {
              continue
            }
            $support | Add-Member -NotePropertyName "excerpt" -NotePropertyValue $cleanExcerpt -Force
            $cleanSupporting.Add($support)
            [void]$cleanEvidenceText.Append(" ")
            [void]$cleanEvidenceText.Append($supportTitle)
            [void]$cleanEvidenceText.Append(" ")
            [void]$cleanEvidenceText.Append($cleanExcerpt)
          }
          $story | Add-Member -NotePropertyName "supporting_articles" -NotePropertyValue @($cleanSupporting.ToArray()) -Force
          $activeRecordCount = @($cleanSupporting.ToArray()).Count
          $story | Add-Member -NotePropertyName "record_count" -NotePropertyValue $activeRecordCount -Force
          $story | Add-Member -NotePropertyName "records_count" -NotePropertyValue $activeRecordCount -Force
          $story | Add-Member -NotePropertyName "validated_records_count" -NotePropertyValue $activeRecordCount -Force
          $story | Add-Member -NotePropertyName "contamination_rate" -NotePropertyValue 0.0 -Force
          $cleanSharedFacts = @(
            foreach ($support in @($cleanSupporting.ToArray())) {
              $headline = Get-ObjectValue -Object $support -Name "headline"
              if ($headline) { [string]$headline }
            }
          ) | Select-Object -Unique
          if (@($cleanSharedFacts).Count -gt 0) {
            $story | Add-Member -NotePropertyName "shared_facts" -NotePropertyValue @($cleanSharedFacts) -Force
          }

          $cleanEvidenceString = $cleanEvidenceText.ToString()
          $cleanSharedEntities = @(
            foreach ($entity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
              $entityText = [string]$entity
              if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
              if (Test-MetadataEntityName -Entity $entityText) { continue }
              if (-not [string]::IsNullOrWhiteSpace($cleanEvidenceString) -and $cleanEvidenceString -notmatch "(?i)\b$([regex]::Escape($entityText))\b") { continue }
              $entityText
            }
          ) | Select-Object -Unique
          $story | Add-Member -NotePropertyName "shared_entities" -NotePropertyValue @($cleanSharedEntities) -Force
          Update-StoryFieldsFromCleanSupporting -Story $story -CleanSupporting @($cleanSupporting.ToArray()) -AiReadyRecords $aiReadyRecords | Out-Null

          $namingProfile = Get-NarrativeNamingProfile -Narrative $story
          $improvedName = [string](Get-ObjectValue -Object $namingProfile -Name "improved_title")
          if ([string]::IsNullOrWhiteSpace($improvedName)) { $improvedName = $name }
          if ($improvedName -and $improvedName -ne $name) {
            $story | Add-Member -NotePropertyName "original_narrative_name" -NotePropertyValue $name -Force
            $story | Add-Member -NotePropertyName "narrative" -NotePropertyValue $improvedName -Force
            $story | Add-Member -NotePropertyName "name" -NotePropertyValue $improvedName -Force
          }
          $story | Add-Member -NotePropertyName "narrative_name_strategy" -NotePropertyValue ([string](Get-ObjectValue -Object $namingProfile -Name "naming_strategy")) -Force
          $story | Add-Member -NotePropertyName "narrative_name_evidence_terms" -NotePropertyValue @((Get-ObjectValue -Object $namingProfile -Name "evidence_terms")) -Force
          $story | Add-Member -NotePropertyName "narrative_name_was_improved" -NotePropertyValue ([bool](Get-ObjectValue -Object $namingProfile -Name "title_changed")) -Force
          $story | Add-Member -NotePropertyName "narrative_name_generic_input" -NotePropertyValue ([bool](Get-ObjectValue -Object $namingProfile -Name "generic_input_title")) -Force

          Add-CanonicalStoryMetadata -Story $story -CanonicalName $name -DisplayTitle $improvedName | Out-Null
          Repair-StoryEvidenceForCurrentTitle -Story $story -AiReadyRecords $aiReadyRecords | Out-Null
          if ([int](Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")) -le 0) {
            continue
          }

          $filtered.Add($story)
        }
      }
      elseif ($invalidNames -notcontains $name) {
        $filtered.Add($story)
      }
    }
    $AnalysisJson | Add-Member -NotePropertyName $collectionName -NotePropertyValue @($filtered.ToArray()) -Force
  }

  $otherList = New-Object System.Collections.Generic.List[object]
  $seenOther = @{}
  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
    $name = Get-NarrativeTitle -Narrative $story
    $row = @($storyRows | Where-Object { $_.story -eq $name } | Select-Object -First 1)
    if ($row.Count -gt 0 -and -not [bool]$row[0].validated) { continue }
    if ($name -and -not $seenOther.ContainsKey($name)) {
      $seenOther[$name] = $true
      $otherList.Add($story)
    }
  }
  foreach ($story in @($originalTopStories)) {
    $name = Get-NarrativeTitle -Narrative $story
    $row = @($storyRows | Where-Object { $_.story -eq $name -and $_.status -eq "Other Notable Development" } | Select-Object -First 1)
    if ($row.Count -eq 0 -or $seenOther.ContainsKey($name)) { continue }
    $otherList.Add([pscustomobject][ordered]@{
        narrative = $name
        confidence = "Low"
        source = Get-NarrativeCoveredByText -Narrative $story
        summary_signal = "Valid but thin evidence base; demoted from Top Stories."
        why_it_matters = Get-ObjectValue -Object $story -Name "why_this_matters"
      })
    $seenOther[$name] = $true
  }
  $secondaryNarratives = @((Get-ObjectValue -Object $summary -Name "secondary_narratives") | Where-Object { $null -ne $_ })
  if ($secondaryNarratives.Count -gt 0) {
    $topList = New-Object System.Collections.Generic.List[object]
    $seenTop = @{}
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name -and -not $seenTop.ContainsKey($name)) {
        $seenTop[$name] = $true
        $topList.Add($story)
      }
    }
    $validatedList = New-Object System.Collections.Generic.List[object]
    $seenValidated = @{}
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name -and -not $seenValidated.ContainsKey($name)) {
        $seenValidated[$name] = $true
        $validatedList.Add($story)
      }
    }
    $superclusterList = New-Object System.Collections.Generic.List[object]
    $seenSupercluster = @{}
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name -and -not $seenSupercluster.ContainsKey($name)) {
        $seenSupercluster[$name] = $true
        $superclusterList.Add($story)
      }
    }

    foreach ($story in @($secondaryNarratives)) {
      $name = Get-NarrativeTitle -Narrative $story
      if ([string]::IsNullOrWhiteSpace($name)) { continue }
      $status = [string](Get-ObjectValue -Object $story -Name "status")
      if ($status -eq "Promoted to Top Story") {
        if (-not $seenTop.ContainsKey($name)) { $seenTop[$name] = $true; $topList.Add($story) }
        if (-not $seenValidated.ContainsKey($name)) { $seenValidated[$name] = $true; $validatedList.Add($story) }
        if (-not $seenSupercluster.ContainsKey($name)) { $seenSupercluster[$name] = $true; $superclusterList.Add($story) }
      }
      elseif ($status -eq "Promoted to Other Notable Development" -and -not $seenOther.ContainsKey($name)) {
        $seenOther[$name] = $true
        $otherList.Add($story)
      }
    }

    $AnalysisJson | Add-Member -NotePropertyName "top_story_narratives" -NotePropertyValue @($topList.ToArray()) -Force
    $AnalysisJson | Add-Member -NotePropertyName "validated_stories" -NotePropertyValue @($validatedList.ToArray()) -Force
    $AnalysisJson | Add-Member -NotePropertyName "narrative_superclusters" -NotePropertyValue @($superclusterList.ToArray()) -Force
  }
  $AnalysisJson | Add-Member -NotePropertyName "other_notable_developments" -NotePropertyValue @($otherList.ToArray()) -Force

  foreach ($collectionName in @("coverage_density", "topic_intelligence")) {
    $collection = @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)
    if ($collection.Count -eq 0 -or $invalidNames.Count -eq 0) { continue }
    $filtered = @(
      foreach ($item in @($collection)) {
        $name = [string](Get-ObjectValue -Object $item -Name "narrative")
        if (-not $name) { $name = [string](Get-ObjectValue -Object $item -Name "topic") }
        if ($name -and $invalidNames -contains $name) { continue }
        $item
      }
    )
    $AnalysisJson | Add-Member -NotePropertyName $collectionName -NotePropertyValue @($filtered) -Force
  }

  if (@(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters").Count -eq 0 -and @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count -eq 0) {
    $AnalysisJson | Add-Member -NotePropertyName "topic_intelligence" -NotePropertyValue @() -Force
  }
  else {
    $allowedEntities = New-Object System.Collections.Generic.HashSet[string]
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters")) {
      foreach ($entity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
        if ($entity -and -not (Test-MetadataEntityName -Entity ([string]$entity))) {
          [void]$allowedEntities.Add([string]$entity)
        }
      }
    }

    $cleanTopicRows = @(
      foreach ($topicRow in @(Get-ObjectValue -Object $AnalysisJson -Name "topic_intelligence")) {
        if ($null -eq $topicRow) { continue }
        $topic = [string](Get-ObjectValue -Object $topicRow -Name "topic")
        $cleanEntities = @(
          foreach ($entity in @(Get-ObjectValue -Object $topicRow -Name "key_entities")) {
            $entityText = [string]$entity
            if ([string]::IsNullOrWhiteSpace($entityText)) { continue }
            if (Test-MetadataEntityName -Entity $entityText) { continue }
            if ($allowedEntities.Count -gt 0 -and -not $allowedEntities.Contains($entityText)) { continue }
            if (-not (Test-TopicEntityMatch -Topic $topic -Entity $entityText)) { continue }
            $entityText
          }
        ) | Select-Object -Unique
        if (@($cleanEntities).Count -eq 0) {
          $topicRow | Add-Member -NotePropertyName "key_entities" -NotePropertyValue @() -Force
          $topicRow
          continue
        }
        $topicRow | Add-Member -NotePropertyName "key_entities" -NotePropertyValue @($cleanEntities) -Force
        $topicRow
      }
    )
    $AnalysisJson | Add-Member -NotePropertyName "topic_intelligence" -NotePropertyValue @($cleanTopicRows) -Force

    $entityIntelligence = Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence"
    if ($entityIntelligence) {
      $cleanCategories = @(
        foreach ($categoryObject in @(Get-ObjectValue -Object $entityIntelligence -Name "categories")) {
          $cleanItems = @(
            foreach ($item in @(Get-ObjectValue -Object $categoryObject -Name "items")) {
              $name = Get-ObjectValue -Object $item -Name "Name"
              if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
              if (-not $name) { continue }
              $entityName = [string]$name
              if (Test-MetadataEntityName -Entity $entityName) { continue }
              if ($allowedEntities.Count -gt 0 -and -not $allowedEntities.Contains($entityName)) { continue }
              $item
            }
          )
          if (@($cleanItems).Count -eq 0) { continue }
          $categoryObject | Add-Member -NotePropertyName "items" -NotePropertyValue @($cleanItems) -Force
          $categoryObject
        }
      )
      $entityIntelligence | Add-Member -NotePropertyName "categories" -NotePropertyValue @($cleanCategories) -Force
      $AnalysisJson | Add-Member -NotePropertyName "entity_intelligence" -NotePropertyValue $entityIntelligence -Force
    }
  }

  $validatedStories = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) { $story }
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
      $name = Get-NarrativeTitle -Narrative $story
      if (-not $name -or $invalidNames -contains $name) { continue }
      $story
    }
  )
  $rejectedStories = @(
    foreach ($story in @($previousRejectedStories)) {
      if ($story) { $story }
    }
    foreach ($row in @($storyRows | Where-Object { -not [bool]$_.validated })) {
      [pscustomobject][ordered]@{
        narrative = Get-ObjectValue -Object $row -Name "story"
        records_count = Get-ObjectValue -Object $row -Name "records_count"
        validated_records_count = Get-ObjectValue -Object $row -Name "validated_records_count"
        contamination_rate = Get-ObjectValue -Object $row -Name "contamination_rate"
        reject_reason = Get-ObjectValue -Object $row -Name "reject_reason"
        status = Get-ObjectValue -Object $row -Name "status"
      }
    }
  ) | Group-Object { Get-NarrativeTitle -Narrative $_ } | ForEach-Object { $_.Group | Select-Object -First 1 }
  $AnalysisJson | Add-Member -NotePropertyName "validated_stories" -NotePropertyValue @($validatedStories) -Force
  $AnalysisJson | Add-Member -NotePropertyName "rejected_stories" -NotePropertyValue @($rejectedStories) -Force
  $AnalysisJson | Add-Member -NotePropertyName "emerging_signals" -NotePropertyValue @(Get-ObjectValue -Object $summary -Name "emerging_signals") -Force
  $canonicalStories = @(New-CanonicalStoryObjects -AnalysisJson $AnalysisJson)
  $AnalysisJson | Add-Member -NotePropertyName "canonical_stories" -NotePropertyValue @($canonicalStories) -Force
  $topicProfiles = @(New-TopicProfiles -AnalysisJson $AnalysisJson)
  $AnalysisJson | Add-Member -NotePropertyName "topic_profiles" -NotePropertyValue @($topicProfiles) -Force
  $AnalysisJson | Add-Member -NotePropertyName "top_story_count" -NotePropertyValue (@(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives").Count) -Force
  $AnalysisJson | Add-Member -NotePropertyName "other_notable_count" -NotePropertyValue (@(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments").Count) -Force

  $refreshedSummary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  $refreshedStoryRows = @((Get-ObjectValue -Object $refreshedSummary -Name "story_rows") | Where-Object { $null -ne $_ })
  $validTopStoryKeys = New-Object System.Collections.Generic.HashSet[string]
  $validOtherStoryKeys = New-Object System.Collections.Generic.HashSet[string]
  foreach ($row in @($refreshedStoryRows)) {
    $storyKey = Get-NormalizedRecordTitleKey -Title ([string](Get-ObjectValue -Object $row -Name "story"))
    if (-not $storyKey -or -not [bool](Get-ObjectValue -Object $row -Name "validated")) { continue }
    $status = [string](Get-ObjectValue -Object $row -Name "status")
    if ($status -eq "Valid Top Story") { [void]$validTopStoryKeys.Add($storyKey) }
    elseif ($status -eq "Other Notable Development") { [void]$validOtherStoryKeys.Add($storyKey) }
  }

  foreach ($collectionName in @("top_story_narratives", "narrative_superclusters")) {
    $cleanCollection = @(
      foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)) {
        $storyKey = Get-NormalizedRecordTitleKey -Title (Get-NarrativeTitle -Narrative $story)
        if ($storyKey -and $validTopStoryKeys.Contains($storyKey)) { $story }
      }
    )
    $AnalysisJson | Add-Member -NotePropertyName $collectionName -NotePropertyValue @($cleanCollection) -Force
  }
  $cleanOtherNotable = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments")) {
      $storyKey = Get-NormalizedRecordTitleKey -Title (Get-NarrativeTitle -Narrative $story)
      if ($storyKey -and $validOtherStoryKeys.Contains($storyKey)) { $story }
    }
  )
  $AnalysisJson | Add-Member -NotePropertyName "other_notable_developments" -NotePropertyValue @($cleanOtherNotable) -Force
  $refreshedSummary = Get-NarrativeIntegritySummary -AnalysisJson $AnalysisJson
  $refreshedEmergingSignals = @((Get-ObjectValue -Object $refreshedSummary -Name "emerging_signals") | Where-Object { $null -ne $_ })
  if ($refreshedEmergingSignals.Count -eq 0) {
    $refreshedEmergingSignals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ })
  }
  $AnalysisJson | Add-Member -NotePropertyName "emerging_signals" -NotePropertyValue @($refreshedEmergingSignals) -Force

  $refreshedSummary | Add-Member -NotePropertyName "validated_story_count" -NotePropertyValue (@($validatedStories).Count) -Force
  $refreshedSummary | Add-Member -NotePropertyName "rejected_story_count" -NotePropertyValue (@($rejectedStories).Count) -Force

  $AnalysisJson | Add-Member -NotePropertyName "narrative_integrity" -NotePropertyValue $refreshedSummary -Force
  return $refreshedSummary
}

function Get-NarrativeTitle {
  param([object] $Narrative)

  foreach ($name in @("narrative", "name", "canonical_story_name", "display_title", "final_title", "narrative_label", "story_cluster", "cluster_name", "topic")) {
    $value = Get-ObjectValue -Object $Narrative -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }

  return "Untitled narrative"
}

function Get-NarrativeEvidenceText {
  param([AllowNull()][object] $Narrative)

  if ($null -eq $Narrative) { return "" }

  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($name in @("narrative", "name", "topic", "cluster_name", "summary", "why_this_matters", "confidence_reason")) {
    $value = Get-ObjectValue -Object $Narrative -Name $name
    if ($value) { $parts.Add([string]$value) }
  }
  foreach ($entity in @(Get-ObjectValue -Object $Narrative -Name "shared_entities")) {
    if ($entity) { $parts.Add([string]$entity) }
  }
  foreach ($frame in @(Get-ObjectValue -Object $Narrative -Name "frames")) {
    if ($frame) { $parts.Add([string]$frame) }
  }
  foreach ($fact in @(Get-ObjectValue -Object $Narrative -Name "shared_facts")) {
    if ($fact) { $parts.Add([string]$fact) }
  }
  foreach ($support in @(Get-ObjectValue -Object $Narrative -Name "supporting_articles")) {
    foreach ($name in @("headline", "title", "description", "excerpt", "article_text", "source")) {
      $value = Get-ObjectValue -Object $support -Name $name
      if ($value) { $parts.Add([string]$value) }
    }
  }

  return (@($parts.ToArray()) -join " ")
}

function Test-IsGenericNarrativeTitle {
  param([AllowNull()][string] $Title)

  if ([string]::IsNullOrWhiteSpace($Title)) { return $true }
  return ($Title -match "(?i)\b(general news|miscellaneous|various stories|regional military escalation|economic pressure|fiscal consequences|sanctions escalation and economic pressure|political developments|general intelligence signal|emerging signal|consumer outlook|energy volatility|regional conflict|middle east conflict|economic consequences|market pressure|diplomatic developments|security developments|global instability|policy developments|domestic developments|international developments|current developments|news development)\b")
}

function Get-NarrativeNamingEvidenceTerms {
  param([AllowNull()][object] $Narrative)

  $text = Get-NarrativeEvidenceText -Narrative $Narrative
  if ([string]::IsNullOrWhiteSpace($text)) { return @() }

  $patterns = [ordered]@{
    Iran = "\b(iran|iranian|tehran|irgc)\b"
    Israel = "\b(israel|israeli|idf)\b"
    Gaza = "\b(gaza|rafah|palestinian|hamas)\b"
    Lebanon = "\b(lebanon|beirut|hezbollah|litani)\b"
    Ukraine = "\b(ukraine|kyiv|zelensky)\b"
    Russia = "\b(russia|russian|moscow|putin)\b"
    Hungary = "\b(hungary|hungarian|orban|magyar)\b"
    Colombia = "\b(colombia|colombian)\b"
    Diplomacy = "\b(talks?|negotiation|deal|ceasefire|envoy|mediator|agreement|diplomacy|treaty)\b"
    Sanctions = "\b(sanction|sanctions|asset freeze|export control|sanctions relief)\b"
    Military = "\b(missile|drone|strike|airstrike|troops?|military|war|attack|bombing|defense)\b"
    Energy = "\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|shipping lane|supply disruption|gas prices)\b"
    Election = "\b(election|runoff|candidate|campaign|vote|presidency|parliament|primary)\b"
    Immigration = "\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee)\b"
    Legal = "\b(court|lawsuit|judge|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b"
    Humanitarian = "\b(humanitarian|civilian|aid|displacement|famine|medical neglect|human rights|civil rights|abuse|detainees)\b"
    ConsumerEconomy = "\b(retail|consumer|spending|sales|shopper|stores?|earnings|quarter|outlook|inflation|fed|federal reserve)\b"
    Technology = "\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b"
    PublicHealth = "\b(ebola|outbreak|virus|who\b|infection|disease|public health|quarantine|cases|deaths|vaccine)\b"
  }

  $terms = New-Object System.Collections.Generic.List[string]
  foreach ($key in $patterns.Keys) {
    if ($text -match "(?i)$($patterns[$key])") { $terms.Add([string]$key) }
  }
  return @($terms.ToArray() | Select-Object -Unique -First 12)
}

function Get-ImprovedNarrativeTitle {
  param([AllowNull()][object] $Narrative)

  $current = Get-NarrativeTitle -Narrative $Narrative
  $text = Get-NarrativeEvidenceText -Narrative $Narrative
  if ([string]::IsNullOrWhiteSpace($text)) { return $current }

  $hasMilitary = $text -match "(?i)\b(missile|drone|strike|airstrike|troops?|military|war|attack|hezbollah|irgc|idf|defense|ceasefire|bombing)\b"
  $hasDiplomacy = $text -match "(?i)\b(talks|negotiation|deal|ceasefire|envoy|mediator|agreement|sanctions relief|diplomacy|treaty)\b"
  $hasSanctions = $text -match "(?i)\b(sanction|sanctions|asset freeze|export control|sanctions relief)\b"
  $hasEnergy = $text -match "(?i)\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|shipping lane|supply disruption|gas prices)\b"
  $hasElection = $text -match "(?i)\b(election|runoff|candidate|campaign|vote|presidency|parliament|primary)\b"
  $hasImmigration = $text -match "(?i)\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee|anti-migrant)\b"
  $hasConsumer = $text -match "(?i)\b(retail|consumer|spending|sales|shopper|stores?|earnings|quarter|outlook)\b"
  $hasAi = $text -match "(?i)\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b"
  $hasLegal = $text -match "(?i)\b(court|lawsuit|judge|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b"
  $hasHumanitarian = $text -match "(?i)\b(humanitarian|civilian|aid|displacement|famine|medical neglect|human rights|civil rights|abuse|detainees)\b"

  if ($text -match "(?i)\b(russia|russian|moscow|putin)\b" -and $text -match "(?i)\b(oil|tanker|shadow fleet|shipping|sanction|sanctions|crude)\b") {
    return "Russian Oil Sanctions and Energy-Shipping Pressure"
  }

  if ($text -match "(?i)\b(lebanon|beirut|hezbollah|litani)\b" -and $text -match "(?i)\b(israel|israeli|idf|strike|bombing|airstrike|attack|ceasefire)\b") {
    if ($text -match "(?i)\b(ceasefire|truce|violation|breakdown|rejects?|collapsed?)\b") {
      return "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
    }
    return "Israel-Hezbollah Escalation in Lebanon"
  }
  if ($text -match "(?i)\b(iran|iranian|irgc)\b" -and $text -match "(?i)\b(kuwait|gulf|airport|missile|drone)\b" -and $hasMilitary) {
    return "Iranian Missile and Drone Attacks Expand Gulf Security Risk"
  }
  if ($text -match "(?i)\b(ukraine|russia|kyiv|moscow|zelensky|putin)\b" -and ($hasDiplomacy -or $hasSanctions)) {
    if ($hasMilitary) { return "Russia-Ukraine War Diplomacy and Security Pressure" }
    return "Ukraine Diplomacy and Sanctions Pressure"
  }
  if ($text -match "(?i)\b(iran|israel|kuwait|gulf|hormuz|lebanon|hezbollah)\b") {
    if ($hasDiplomacy -and $hasEnergy) { return "Iran Diplomacy and Gulf Energy Risk" }
    if ($hasDiplomacy -and $hasMilitary) { return "Iran-U.S. Diplomacy Strained by Regional Military Risk" }
    if ($hasDiplomacy -and $hasSanctions) { return "Iran Nuclear Diplomacy and Sanctions Pressure" }
    if ($hasEnergy) { return "Gulf Tensions Drive Oil and Energy Market Risk" }
    if ($hasMilitary) { return "Iran-Linked Regional Military Escalation" }
  }
  if ($text -match "(?i)\b(gaza|rafah|israel|palestinian|aid|displacement)\b" -and ($hasHumanitarian -or $hasMilitary)) {
    return "Gaza Humanitarian Pressure and Israeli Military Escalation"
  }
  if ($text -match "(?i)\b(hungary|orban|magyar)\b") {
    return "Hungarian Political Transition and Institutional Pressure"
  }
  if ($text -match "(?i)\b(colombia|presidency|runoff)\b" -and $hasElection) {
    return "Colombia Runoff Election and Political Transition"
  }
  if ($hasConsumer -and $text -match "(?i)\b(fed|federal reserve|inflation|interest rate|central bank|monetary)\b") { return "Consumer Spending, Inflation, and Monetary Policy" }
  if ($hasConsumer) { return "Retail Spending and Consumer Economy Outlook" }
  if ($hasImmigration -and $hasHumanitarian) { return "Immigration Enforcement and Civil-Rights Pressure" }
  if ($hasImmigration -and $hasLegal) { return "Immigration Enforcement and Legal Conflict" }
  if ($hasImmigration) { return "Immigration and Border Enforcement Pressure" }
  if ($hasAi -and ($hasLegal -or $text -match "(?i)\b(regulation|policy|security|investment|market)\b")) { return "AI Regulation and Technology Market Pressure" }
  if ($hasLegal -and $text -match "(?i)\b(trump|administration|congress|government|election|campaign)\b") { return "U.S. Legal and Domestic Governance Conflict" }
  if ($hasElection) { return "Election and Political Transition" }
  if ((Test-IsGenericNarrativeTitle -Title $current) -and $hasMilitary) { return "Military Escalation and Regional Security Risk" }
  if ((Test-IsGenericNarrativeTitle -Title $current) -and $hasEnergy) { return "Energy Market Volatility and Supply Risk" }

  return $current
}

function Get-NarrativeNamingProfile {
  param([AllowNull()][object] $Narrative)

  $current = Get-NarrativeTitle -Narrative $Narrative
  $improved = Get-ImprovedNarrativeTitle -Narrative $Narrative
  if ([string]::IsNullOrWhiteSpace($improved)) { $improved = $current }
  $generic = Test-IsGenericNarrativeTitle -Title $current
  $changed = (-not [string]::IsNullOrWhiteSpace($improved)) -and ($improved -ne $current)
  $terms = @(Get-NarrativeNamingEvidenceTerms -Narrative $Narrative)
  $strategy = if ($changed) {
    "evidence_rule_rewrite"
  }
  elseif (-not $generic) {
    "validated_existing_title"
  }
  elseif ($terms.Count -gt 0) {
    "generic_title_retained_with_evidence_terms"
  }
  else {
    "unresolved_generic_title"
  }

  return [pscustomobject][ordered]@{
    original_title = $current
    improved_title = $improved
    title_changed = [bool]$changed
    generic_input_title = [bool]$generic
    naming_strategy = $strategy
    evidence_terms = @($terms)
  }
}

function Get-CandidateEntityText {
  param(
    [AllowNull()][object[]] $Items,
    [int] $Limit = 8
  )

  $values = @(
    foreach ($item in @($Items)) {
      $text = ""
      if ($item -is [string]) { $text = [string]$item }
      if (-not $text) { $text = Get-ObjectValue -Object $item -Name "text" }
      if (-not $text) { $text = Get-ObjectValue -Object $item -Name "Name" }
      if (-not $text) { $text = Get-ObjectValue -Object $item -Name "name" }
      if ($text -and -not (Test-MetadataEntityName -Entity ([string]$text))) { [string]$text }
    }
  ) | Select-Object -Unique -First $Limit

  return @($values)
}

function Get-CandidateMatchedRecords {
  param(
    [AllowNull()][object] $Candidate,
    [object[]] $AiReadyRecords = @()
  )

  $records = New-Object System.Collections.Generic.List[object]
  $seen = @{}
  $candidateTitles = New-Object System.Collections.Generic.List[string]
  foreach ($article in @(Get-ObjectValue -Object $Candidate -Name "articles")) {
    $title = [string](Get-RecordDisplayTitle -Record $article)
    if (-not [string]::IsNullOrWhiteSpace($title)) { $candidateTitles.Add($title) }
  }
  foreach ($article in @(Get-ObjectValue -Object $Candidate -Name "supporting_articles")) {
    $title = [string](Get-RecordDisplayTitle -Record $article)
    if (-not [string]::IsNullOrWhiteSpace($title)) { $candidateTitles.Add($title) }
  }
  foreach ($titleValue in @(Get-ObjectValue -Object $Candidate -Name "article_titles")) {
    if ($titleValue -is [string]) { $title = [string]$titleValue }
    else { $title = [string](Get-RecordDisplayTitle -Record $titleValue) }
    if (-not [string]::IsNullOrWhiteSpace($title)) { $candidateTitles.Add($title) }
  }

  foreach ($title in @($candidateTitles.ToArray() | Select-Object -Unique)) {
    if ([string]::IsNullOrWhiteSpace($title)) { continue }
    $matched = Find-AiReadyRecordByTitle -AiReadyRecords @($AiReadyRecords) -Title $title
    if ($null -eq $matched) { continue }
    $key = Get-NormalizedRecordTitleKey -Title (Get-RecordDisplayTitle -Record $matched)
    if (-not $key) { $key = [string](Get-ObjectValue -Object $matched -Name "id") }
    if ($key -and $seen.ContainsKey($key)) { continue }
    if ($key) { $seen[$key] = $true }
    $records.Add($matched)
  }

  return @($records.ToArray())
}

function Test-IsCandidateRecordValidAfterPruning {
  param([AllowNull()][object] $Record)

  if ($null -eq $Record) { return $false }
  if ($Record.PSObject.Properties["exclude_from_narrative"] -and [bool](Get-ObjectValue -Object $Record -Name "exclude_from_narrative")) { return $false }
  if ($Record.PSObject.Properties["cluster_reject_reason"] -and -not [string]::IsNullOrWhiteSpace([string](Get-ObjectValue -Object $Record -Name "cluster_reject_reason"))) { return $false }
  if ($Record.PSObject.Properties["kept_or_rejected"] -and [string](Get-ObjectValue -Object $Record -Name "kept_or_rejected") -match "(?i)rejected") { return $false }
  if (Test-EvidenceBoilerplateText -Text ([string](Get-ObjectValue -Object $Record -Name "article_text"))) { return $false }
  if (Test-EvidenceBoilerplateText -Text ([string](Get-ObjectValue -Object $Record -Name "excerpt"))) { return $false }
  return $true
}

function Get-RecomputedEvidenceStrength {
  param(
    [int] $ValidatedArticleCount,
    [int] $SourceCount,
    [int] $SourceGroupCount,
    [int] $MetadataOnlyCount,
    [double] $AverageRelevance,
    [double] $ContaminationRate,
    [bool] $HasSharedSignal
  )

  if ($ValidatedArticleCount -le 0) { return "Weak" }
  if ($ValidatedArticleCount -ge 5 -and $SourceGroupCount -ge 3 -and $HasSharedSignal) { return "Very Strong" }
  if ($ValidatedArticleCount -ge 3 -and $SourceGroupCount -ge 2 -and $HasSharedSignal) { return "Strong" }
  if ($ValidatedArticleCount -ge 2 -and $SourceCount -ge 2 -and $HasSharedSignal) { return "Moderate" }
  return "Weak"
}

function New-StoryFromAssemblyCandidate {
  param(
    [object] $Candidate,
    [object[]] $ValidatedRecords,
    [string] $Lane,
    [string] $EvidenceStrength,
    [double] $ContaminationRate,
    [int] $SourceCount,
    [int] $SourceGroupCount,
    [string] $DemotionReason = "",
    [AllowNull()][object] $StrengthProfile = $null
  )

  $title = [string](Get-ObjectValue -Object $Candidate -Name "display_title")
  if ([string]::IsNullOrWhiteSpace($title)) { $title = [string](Get-ObjectValue -Object $Candidate -Name "canonical_story_name") }
  if ([string]::IsNullOrWhiteSpace($title)) { $title = "Validated Assembly Narrative" }
  $identityCategory = [string](Get-ObjectValue -Object $Candidate -Name "identity_category")
  $identityConfidence = [string](Get-ObjectValue -Object $Candidate -Name "identity_confidence")
  $identityWarnings = @(Get-ObjectValue -Object $Candidate -Name "identity_warning_flags")
  $titleValidationPassed = Get-ObjectValue -Object $Candidate -Name "title_validation_passed"
  if ($null -eq $titleValidationPassed -or [string]::IsNullOrWhiteSpace([string]$titleValidationPassed)) { $titleValidationPassed = $true }
  $titleValidationPassedBool = ([string]$titleValidationPassed -notmatch "(?i)^(false|0|no)$")
  $canonicalLane = Normalize-NarrativeLane $Lane
  if ($null -eq $StrengthProfile) {
    $StrengthProfile = Get-NarrativeStrengthProfile `
      -ArticleCount @($ValidatedRecords).Count `
      -SourceCount $SourceCount `
      -SourceGroupCount $SourceGroupCount `
      -HasSharedSignal $true `
      -EvidenceStrength $EvidenceStrength `
      -ContaminationRate $ContaminationRate `
      -TitleValidationPassed $titleValidationPassedBool
  }
  $narrativeStrengthScore = [double](Get-ObjectNumber -Object $StrengthProfile -Names @("narrative_strength_score"))
  $narrativeTier = [string](Get-ObjectValue -Object $StrengthProfile -Name "narrative_tier")
  $narrativeStrengthReason = [string](Get-ObjectValue -Object $StrengthProfile -Name "narrative_strength_reason")
  if ([string]::IsNullOrWhiteSpace($narrativeTier)) { $narrativeTier = Get-NarrativeTierFromStrengthScore -Score $narrativeStrengthScore }
  $narrativeLane = [string](Get-ObjectValue -Object $StrengthProfile -Name "narrative_lane")
  if ([string]::IsNullOrWhiteSpace($narrativeLane)) { $narrativeLane = Get-NarrativeLaneFromTier -Tier $narrativeTier }
  if (-not [string]::IsNullOrWhiteSpace($canonicalLane)) { $narrativeLane = ConvertTo-CanonicalNarrativeLane $canonicalLane }
  $sharedEntities = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $Candidate -Name "shared_entities") -Limit 10
  $sharedCountries = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $Candidate -Name "shared_countries") -Limit 8
  $dominantFrames = @(
    foreach ($frameItem in @(Get-ObjectValue -Object $Candidate -Name "dominant_frames")) {
      $frame = Get-ObjectValue -Object $frameItem -Name "frame"
      if ($frame) { [string]$frame }
    }
  ) | Select-Object -Unique -First 6
  $supporting = @(
    foreach ($record in @($ValidatedRecords | Select-Object -First 10)) {
      [pscustomobject][ordered]@{
        outlet = Get-ObjectValue -Object $record -Name "canonical_outlet"
        source_role = Get-ObjectValue -Object $record -Name "source_role"
        source_category = Get-ObjectValue -Object $record -Name "source_category"
        access_status = Get-ObjectValue -Object $record -Name "access_status"
        content_weight = Get-ObjectValue -Object $record -Name "content_weight"
        headline = Get-RecordDisplayTitle -Record $record
        published_at = Get-ObjectValue -Object $record -Name "published_at"
        excerpt = Get-ObjectValue -Object $record -Name "excerpt"
        link = if (Get-ObjectValue -Object $record -Name "link") { Get-ObjectValue -Object $record -Name "link" } else { Get-ObjectValue -Object $record -Name "url" }
        assembly_validated = $true
        validation_origin = "narrative_assembly_pruned_record"
      }
    }
  )
  $sharedFacts = @($supporting | ForEach-Object { Get-ObjectValue -Object $_ -Name "headline" } | Where-Object { $_ } | Select-Object -Unique -First 5)
  $importance = if ($canonicalLane -eq "Top Story") { "High" } elseif ($canonicalLane -eq "Other Notable Development") { "Moderate" } else { "Low" }
  $rawConfidence = if ($EvidenceStrength -in @("Strong", "Very Strong")) { "High" } elseif ($EvidenceStrength -eq "Moderate") { "Moderate" } else { "Low" }
  $confidence = Limit-StoryConfidenceByEvidenceStrength -Confidence $rawConfidence -EvidenceStrength $EvidenceStrength
  $why = if ($canonicalLane -eq "Top Story") {
    "This narrative was promoted by the Narrative Assembly Engine because it retained multiple validated articles across more than one source group after pruning contaminated evidence."
  }
  elseif ($DemotionReason) {
    "This narrative was retained below the Top Story lane because $DemotionReason"
  }
  else {
    "This narrative was retained as a secondary development because it had enough shared evidence to monitor but not enough validated strength for the Top Story lane."
  }

  $story = [pscustomobject][ordered]@{
    narrative = $title
    canonical_story_name = $title
    display_title = $title
    story_cluster = $title
    importance = $importance
    confidence = $confidence
    cluster_confidence = $confidence
    confidence_reason = "Validated by narrative assembly reconciliation."
    momentum = "Monitoring"
    record_count = @($ValidatedRecords).Count
    records_count = @($ValidatedRecords).Count
    validated_records_count = @($ValidatedRecords).Count
    source_count = $SourceCount
    source_group_count = $SourceGroupCount
    shared_entities = @($sharedEntities + $sharedCountries | Select-Object -Unique)
    dominant_frames = @($dominantFrames)
    shared_facts = @($sharedFacts)
    supporting_articles = @($supporting)
    evidence_strength = $EvidenceStrength
    contamination_rate = $ContaminationRate
    narrative_strength_score = $narrativeStrengthScore
    narrative_tier = $narrativeTier
    narrative_lane = $narrativeLane
    narrative_strength_reason = $narrativeStrengthReason
    final_validation_lane = $canonicalLane
    validation_result = $canonicalLane
    validation_reject_reason = ""
    demotion_reason = $DemotionReason
    promotion_blocker = $DemotionReason
    appears_in_report = $true
    appears_in_dashboard = $true
    assembly_candidate_id = Get-ObjectValue -Object $Candidate -Name "candidate_id"
    identity_category = $identityCategory
    identity_confidence = $identityConfidence
    identity_warning_flags = @($identityWarnings)
    title_supported_terms_count = Get-ObjectNumber -Object $Candidate -Names @("title_supported_terms_count")
    title_unsupported_terms_count = Get-ObjectNumber -Object $Candidate -Names @("title_unsupported_terms_count")
    title_validation_passed = [bool]$titleValidationPassedBool
    why_this_matters = $why
  }

  return Add-CanonicalStoryMetadata -Story $story -CanonicalName $title -DisplayTitle $title
}

function Add-UniqueStoryToAnalysis {
  param(
    [object] $AnalysisJson,
    [string] $CollectionName,
    [object] $Story
  )

  $storyTitle = Get-NarrativeTitle -Narrative $Story
  $storyKey = Get-NormalizedRecordTitleKey -Title $storyTitle
  $collection = New-Object System.Collections.Generic.List[object]
  $exists = $false
  foreach ($existing in @(Get-ObjectValue -Object $AnalysisJson -Name $CollectionName)) {
    $existingTitle = Get-NarrativeTitle -Narrative $existing
    $existingKey = Get-NormalizedRecordTitleKey -Title $existingTitle
    if ($storyKey -and $existingKey -eq $storyKey) { $exists = $true }
    $collection.Add($existing)
  }
  if (-not $exists) { $collection.Add($Story) }
  $AnalysisJson | Add-Member -NotePropertyName $CollectionName -NotePropertyValue @($collection.ToArray()) -Force
}

# Reconcile assembled candidates with narrative validation so lanes stay consistent.
function Invoke-NarrativeValidationReconciliation {
  param([object] $AnalysisJson)

  $assembly = Get-ObjectValue -Object $AnalysisJson -Name "narrative_assembly"
  if ($null -eq $assembly) {
    $pythonPreAi = Get-ObjectValue -Object $AnalysisJson -Name "python_pre_ai_analysis"
    $assembly = Get-ObjectValue -Object $pythonPreAi -Name "narrative_assembly"
  }
  $candidates = @((Get-ObjectValue -Object $assembly -Name "candidate_narratives") | Where-Object { $null -ne $_ })
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $rows = New-Object System.Collections.Generic.List[object]

  foreach ($candidate in @($candidates)) {
    $candidateId = [string](Get-ObjectValue -Object $candidate -Name "candidate_id")
    $title = [string](Get-ObjectValue -Object $candidate -Name "display_title")
    if ([string]::IsNullOrWhiteSpace($title)) { $title = [string](Get-ObjectValue -Object $candidate -Name "canonical_story_name") }
    $articleCount = [int](Get-ObjectNumber -Object $candidate -Names @("article_count"))
    if ($articleCount -le 0) { $articleCount = @(Get-ObjectValue -Object $candidate -Name "articles").Count }
    $sourceCount = [int](Get-ObjectNumber -Object $candidate -Names @("source_count"))
    $sourceGroupCount = [int](Get-ObjectNumber -Object $candidate -Names @("source_group_count"))
    $assemblyStrength = [string](Get-ObjectValue -Object $candidate -Name "evidence_strength")
    if ([string]::IsNullOrWhiteSpace($assemblyStrength)) { $assemblyStrength = "Weak" }
    $proposedPromotion = [string](Get-ObjectValue -Object $candidate -Name "promotion_status")
    $identityCategory = [string](Get-ObjectValue -Object $candidate -Name "identity_category")
    $identityConfidence = [string](Get-ObjectValue -Object $candidate -Name "identity_confidence")
    $identityRejectReason = [string](Get-ObjectValue -Object $candidate -Name "identity_reject_reason")
    $titleValidationPassedRaw = Get-ObjectValue -Object $candidate -Name "title_validation_passed"
    $titleValidationPassed = if ($null -eq $titleValidationPassedRaw -or [string]::IsNullOrWhiteSpace([string]$titleValidationPassedRaw)) { $true } else { ([string]$titleValidationPassedRaw -notmatch "(?i)^(false|0|no)$") }
    $contaminationBefore = [double](Get-ObjectNumber -Object $candidate -Names @("contamination_rate"))
    $matchedRecords = @(Get-CandidateMatchedRecords -Candidate $candidate -AiReadyRecords @($aiReadyRecords))
    $validRecords = @($matchedRecords | Where-Object { Test-IsCandidateRecordValidAfterPruning -Record $_ })
    $articlesPruned = [Math]::Max(0, $articleCount - @($validRecords).Count)
    $sourcesAfter = @($validRecords | ForEach-Object { Get-RecordDisplaySource -Record $_ } | Where-Object { $_ } | Select-Object -Unique)
    $sourceGroupsAfter = @($validRecords | ForEach-Object {
        $group = Get-ObjectValue -Object $_ -Name "source_group"
        if (-not $group) { $group = Get-InternalSourceGroupKey -Source (Get-RecordDisplaySource -Record $_) }
        if ($group) { [string]$group }
      } | Select-Object -Unique)
    $metadataOnlyAfter = @($validRecords | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $avgRelevanceAfter = if (@($validRecords).Count -gt 0) { [Math]::Round((@($validRecords | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("intelligence_relevance_score", "relevance_score", "news_quality_score")) }) | Measure-Object -Average).Average, 1) } else { 0.0 }
    $contaminationAfter = if ($articleCount -gt 0) { [Math]::Round(($articlesPruned / [double]$articleCount) * 100, 1) } else { 100.0 }
    $sharedEntities = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $candidate -Name "shared_entities") -Limit 12
    $sharedCountries = Get-CandidateEntityText -Items @(Get-ObjectValue -Object $candidate -Name "shared_countries") -Limit 8
    $hasSharedSignal = (@($sharedEntities + $sharedCountries).Count -gt 0)
    $strengthAfter = Get-RecomputedEvidenceStrength `
      -ValidatedArticleCount @($validRecords).Count `
      -SourceCount @($sourcesAfter).Count `
      -SourceGroupCount @($sourceGroupsAfter).Count `
      -MetadataOnlyCount $metadataOnlyAfter `
      -AverageRelevance $avgRelevanceAfter `
      -ContaminationRate $contaminationAfter `
      -HasSharedSignal $hasSharedSignal
    $classificationLeakageAfter = @(
      foreach ($record in @($validRecords)) {
        $resolvedClassification = Resolve-ClassificationConfidence -Record $record
        $actionTaken = [string](Get-ObjectValue -Object $resolvedClassification -Name "action_taken")
        if ([bool](Get-ObjectValue -Object $resolvedClassification -Name "leakage_detected") -and $actionTaken -notmatch "(?i)corrected|low-confidence|excluded|downgraded") { $record }
      }
    ).Count -gt 0
    $strengthProfile = Get-NarrativeStrengthProfile `
      -ArticleCount @($validRecords).Count `
      -SourceCount @($sourcesAfter).Count `
      -SourceGroupCount @($sourceGroupsAfter).Count `
      -HasSharedSignal $hasSharedSignal `
      -EvidenceStrength $strengthAfter `
      -ContaminationRate $contaminationAfter `
      -HasClassificationLeakage $classificationLeakageAfter `
      -TitleValidationPassed $titleValidationPassed `
      -MetadataOnlyCount $metadataOnlyAfter
    $strengthScore = [double](Get-ObjectNumber -Object $strengthProfile -Names @("narrative_strength_score"))
    $strengthTier = [string](Get-ObjectValue -Object $strengthProfile -Name "narrative_tier")
    if ([string]::IsNullOrWhiteSpace($strengthTier)) { $strengthTier = Get-NarrativeTierFromStrengthScore -Score $strengthScore }
    $strengthLane = [string](Get-ObjectValue -Object $strengthProfile -Name "narrative_lane")
    if ([string]::IsNullOrWhiteSpace($strengthLane)) { $strengthLane = Get-NarrativeLaneFromTier -Tier $strengthTier }
    $hardFailure = ""
    if (@($validRecords).Count -le 0) { $hardFailure = "no valid source article remains" }
    elseif (@($sourcesAfter).Count -le 0) { $hardFailure = "source count is zero after pruning" }
    elseif (-not $hasSharedSignal) { $hardFailure = "no shared entities after final validation" }
    elseif ($metadataOnlyAfter -ge @($validRecords).Count) { $hardFailure = "all records metadata-only" }
    elseif ($identityConfidence -match "(?i)^Invalid$") { $hardFailure = if ($identityRejectReason) { $identityRejectReason } else { "invalid narrative identity" } }
    elseif (-not $titleValidationPassed -and $identityConfidence -match "(?i)^Low$") { $hardFailure = "narrative identity title validation failed" }

    $lane = "Rejected"
    $demotionReason = ""
    $promotionBlocker = ""
    $rejectionReason = ""

    if ($hardFailure) {
      $rejectionReason = $hardFailure
    }
    elseif ($strengthTier -eq "Major Narrative" -and $strengthScore -ge 85 -and $strengthAfter -in @("Strong", "Very Strong") -and @($validRecords).Count -ge 3 -and @($sourcesAfter).Count -ge 2 -and @($sourceGroupsAfter).Count -ge 2 -and $contaminationAfter -le 35) {
      $lane = "Top Story"
    }
    elseif ($strengthTier -eq "Strong Supporting Narrative" -and @($validRecords).Count -ge 2 -and @($sourcesAfter).Count -ge 2 -and $contaminationAfter -le 45) {
      $lane = "Other Notable Development"
      $demotionReason = "strength profile met the secondary narrative bar but not the Tier 1 Major Narrative bar"
      $promotionBlocker = $demotionReason
    }
    elseif ($strengthTier -eq "Strong Supporting Narrative") {
      $lane = "Emerging Signal"
      $demotionReason = "strength profile was notable but source overlap was too thin for a Tier 2 lane"
      $promotionBlocker = $demotionReason
    }
    elseif ($strengthTier -eq "Emerging Narrative") {
      $lane = "Emerging Signal"
      $demotionReason = "emerging narrative strength; monitoring below top-story and secondary narrative bars"
      $promotionBlocker = $demotionReason
    }
    elseif ($strengthTier -eq "Watchlist" -and @($validRecords).Count -gt 0) {
      $lane = "Near-Miss"
      $demotionReason = "watchlist-strength evidence survived pruning but missed promotion thresholds"
      $promotionBlocker = $demotionReason
    }
    elseif (@($validRecords).Count -gt 0) {
      $rejectionReason = "orphan/reject strength tier after final validation"
    }
    else {
      $rejectionReason = "no valid source article remains"
    }

    if ($lane -eq "Top Story" -and $identityConfidence -match "(?i)^Low$") {
      $lane = "Emerging Signal"
      $demotionReason = "low narrative identity confidence; monitoring only"
      $promotionBlocker = $demotionReason
    }
    elseif ($lane -eq "Top Story" -and -not $titleValidationPassed) {
      $lane = "Other Notable Development"
      $demotionReason = "title validation did not fully pass after identity correction"
      $promotionBlocker = $demotionReason
    }
    $lane = Normalize-NarrativeLane $lane

    $appearsInReport = $lane -in @("Top Story", "Other Notable Development", "Emerging Signal", "Near-Miss")
    if ($lane -eq "Top Story") {
      $story = New-StoryFromAssemblyCandidate -Candidate $candidate -ValidatedRecords @($validRecords) -Lane $lane -EvidenceStrength $strengthAfter -ContaminationRate $contaminationAfter -SourceCount @($sourcesAfter).Count -SourceGroupCount @($sourceGroupsAfter).Count -StrengthProfile $strengthProfile
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "top_story_narratives" -Story $story
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "narrative_superclusters" -Story $story
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "validated_stories" -Story $story
    }
    elseif ($lane -eq "Other Notable Development") {
      $story = New-StoryFromAssemblyCandidate -Candidate $candidate -ValidatedRecords @($validRecords) -Lane $lane -EvidenceStrength $strengthAfter -ContaminationRate $contaminationAfter -SourceCount @($sourcesAfter).Count -SourceGroupCount @($sourceGroupsAfter).Count -StrengthProfile $strengthProfile -DemotionReason $demotionReason
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "other_notable_developments" -Story $story
      Add-UniqueStoryToAnalysis -AnalysisJson $AnalysisJson -CollectionName "validated_stories" -Story $story
    }

    $rows.Add([pscustomobject][ordered]@{
        candidate_id = $candidateId
        candidate_title = $title
        article_count = $articleCount
        source_count = $sourceCount
        source_group_count = $sourceGroupCount
        assembly_evidence_strength = $assemblyStrength
        proposed_promotion = $proposedPromotion
        identity_category = $identityCategory
        identity_confidence = $identityConfidence
        title_validation_passed = [bool]$titleValidationPassed
        contamination_before_pruning = $contaminationBefore
        articles_pruned = $articlesPruned
        contamination_after_pruning = $contaminationAfter
        evidence_strength_after_pruning = $strengthAfter
        narrative_strength_score = $strengthScore
        narrative_tier = $strengthTier
        narrative_lane = if ($lane -eq "Rejected") { "Rejected" } else { ConvertTo-CanonicalNarrativeLane $lane }
        narrative_strength_reason = Get-ObjectValue -Object $strengthProfile -Name "narrative_strength_reason"
        classification_leakage_detected = [bool]$classificationLeakageAfter
        validation_lane = $lane
        final_validation_lane = $lane
        validation_result = $lane
        promotion_blocker = $promotionBlocker
        demotion_reason = $demotionReason
        rejection_reason = $rejectionReason
        validation_reject_reason = $rejectionReason
        appears_in_report = [bool]$appearsInReport
        appears_in_dashboard = $true
      })
  }

  $AnalysisJson | Add-Member -NotePropertyName "narrative_validation_reconciliation" -NotePropertyValue @($rows.ToArray()) -Force
  return @($rows.ToArray())
}
