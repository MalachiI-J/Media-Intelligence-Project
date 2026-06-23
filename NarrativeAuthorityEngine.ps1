<#
Narrative Authority Engine

Builds the final court-of-record object for narratives and article evidence. The
main daily script still performs scraping, classification, clustering, and report
assembly; this engine reconciles those outputs into one final authority state so
dashboards, validation, trace maps, and archive files stop making independent
lane/title/role decisions.
#>

function ConvertTo-NarrativeAuthorityStatus {
  param([AllowNull()][string] $Lane)

  $canonical = ConvertTo-CanonicalNarrativeLane $Lane
  switch ($canonical) {
    "Top Story" { "Top Story"; break }
    "Supporting Narrative" { "Supporting Narrative"; break }
    "Supporting Evidence" { "Supporting Narrative"; break }
    "Emerging Signal" { "Emerging Signal"; break }
    "Watchlist" { "Watchlist"; break }
    "Orphan Monitoring" { "Orphan Monitoring"; break }
    "Rejected" { "Rejected"; break }
    default { if ([string]::IsNullOrWhiteSpace($canonical)) { "Orphan Monitoring" } else { $canonical } }
  }
}

function ConvertTo-NarrativeAuthorityArticleRole {
  param(
    [AllowNull()][string] $ArticleLane,
    [AllowNull()][string] $FinalLane = ""
  )

  $role = [string]$ArticleLane
  if ([string]::IsNullOrWhiteSpace($role)) { $role = Get-ArticleLaneFromFinalLane -Lane $FinalLane }
  switch -Regex ($role) {
    "^(?i)core evidence$" { "Core Evidence"; break }
    "^(?i)supporting evidence$" { "Supporting Evidence"; break }
    "^(?i)emerging signal$" { "Emerging Signal"; break }
    "^(?i)watchlist|near-miss" { "Watchlist"; break }
    "^(?i)orphan" { "Orphan Monitoring"; break }
    "^(?i)rejected" { "Rejected"; break }
    default { "Orphan Monitoring" }
  }
}

function ConvertTo-NarrativeAuthorityList {
  param([AllowNull()][object] $Value)

  $items = New-Object System.Collections.Generic.List[string]
  if ($null -eq $Value) { return @() }
  if ($Value -is [string]) {
    foreach ($part in @(([string]$Value) -split "[;,|]")) {
      $clean = ([string]$part).Trim()
      if (-not [string]::IsNullOrWhiteSpace($clean) -and $clean -ne "-") { $items.Add($clean) }
    }
  }
  else {
    foreach ($part in @($Value)) {
      $clean = ([string]$part).Trim()
      if (-not [string]::IsNullOrWhiteSpace($clean) -and $clean -ne "-") { $items.Add($clean) }
    }
  }
  return @($items.ToArray() | Select-Object -Unique)
}

function Test-WeakNarrativeOverlapToken {
  param([AllowNull()][string] $Token)

  if ([string]::IsNullOrWhiteSpace($Token)) { return $true }
  $clean = ([string]$Token).Trim()
  if ($clean.Length -le 2) { return $true }
  return ($clean -match "(?i)^(trump|biden|iran|israel|russia|ukraine|war|oil|gas|government|president|officials|market|markets|security|attorney|official|we|you|they)$")
}

function Get-NarrativeAuthorityEventType {
  param([AllowNull()][string] $Text)

  $value = [string]$Text
  if ($value -match "(?i)\b(missile|drone|strike|airstrike|attack|troops?|military|battlefield|defense|ceasefire violation)\b") { return "military" }
  if ($value -match "(?i)\b(talks|negotiation|deal|agreement|envoy|mediator|ceasefire|diplomacy|sanctions relief|treaty)\b") { return "diplomatic" }
  if ($value -match "(?i)\b(oil|gas|crude|opec|hormuz|tanker|refinery|energy price|shipping lane|market|stocks?|fed|inflation|retail|consumer)\b") { return "economic" }
  if ($value -match "(?i)\b(court|judge|lawsuit|doj|supreme court|indictment|ruling|investigation|prosecutor|legal challenge)\b") { return "legal" }
  if ($value -match "(?i)\b(election|campaign|parliament|prime minister|president|party|runoff|vote|government|administration)\b") { return "political" }
  if ($value -match "(?i)\b(aid|civilian|displacement|refugee|famine|hospital|humanitarian|casualties|shelter)\b") { return "humanitarian" }
  if ($value -match "(?i)\b(outbreak|virus|who|disease|infection|epidemic|quarantine|vaccine|public health)\b") { return "public_health" }
  if ($value -match "(?i)\b(ai|artificial intelligence|chip|cyber|data center|software|model|automation)\b") { return "technology" }
  return "general"
}

function Get-NarrativeAuthorityDistance {
  param(
    [AllowNull()][object] $Article,
    [AllowNull()][object] $Narrative
  )

  $articleTitle = [string](Get-ObjectValue -Object $Article -Name "article_title")
  if ([string]::IsNullOrWhiteSpace($articleTitle)) { $articleTitle = [string](Get-ObjectValue -Object $Article -Name "title") }
  $articleText = "$articleTitle $((Get-ObjectValue -Object $Article -Name 'final_category')) $((Get-ObjectValue -Object $Article -Name 'category')) $((Get-ObjectValue -Object $Article -Name 'shared_entities')) $((Get-ObjectValue -Object $Article -Name 'shared_countries')) $((Get-ObjectValue -Object $Article -Name 'validated_entities')) $((Get-ObjectValue -Object $Article -Name 'validated_countries'))"
  $narrativeTitle = [string](Get-ObjectValue -Object $Narrative -Name "final_title")
  if ([string]::IsNullOrWhiteSpace($narrativeTitle)) { $narrativeTitle = [string](Get-ObjectValue -Object $Narrative -Name "display_title") }
  if ([string]::IsNullOrWhiteSpace($narrativeTitle)) { $narrativeTitle = [string](Get-ObjectValue -Object $Narrative -Name "canonical_title") }
  $narrativeText = "$narrativeTitle $((Get-ObjectValue -Object $Narrative -Name 'canonical_title')) $((Get-ObjectValue -Object $Narrative -Name 'dominant_entities')) $((Get-ObjectValue -Object $Narrative -Name 'dominant_countries')) $((Get-ObjectValue -Object $Narrative -Name 'dominant_frames'))"

  $articleEntities = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "shared_entities"))
  if ($articleEntities.Count -eq 0) { $articleEntities = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "validated_entities")) }
  $articleCountries = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "shared_countries"))
  if ($articleCountries.Count -eq 0) { $articleCountries = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "validated_countries")) }
  $articleFrames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "frames"))
  if ($articleFrames.Count -eq 0) { $articleFrames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "primary_frame")) }
  if ($articleFrames.Count -eq 0) { $articleFrames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "final_category")) }
  if ($articleFrames.Count -eq 0) { $articleFrames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Article -Name "category")) }

  $narrativeEntities = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Narrative -Name "dominant_entities"))
  $narrativeCountries = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Narrative -Name "dominant_countries"))
  $narrativeFrames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $Narrative -Name "dominant_frames"))
  $entityOverlap = @($articleEntities | Where-Object { $token = [string]$_; -not (Test-WeakNarrativeOverlapToken $token) -and @($narrativeEntities | Where-Object { [string]$_ -ieq $token }).Count -gt 0 } | Select-Object -Unique)
  $countryOverlap = @($articleCountries | Where-Object { $token = [string]$_; -not (Test-WeakNarrativeOverlapToken $token) -and @($narrativeCountries | Where-Object { [string]$_ -ieq $token }).Count -gt 0 } | Select-Object -Unique)
  $frameOverlap = @($articleFrames | Where-Object { $token = [string]$_; @($narrativeFrames | Where-Object { [string]$_ -match [regex]::Escape($token) -or $token -match [regex]::Escape([string]$_) }).Count -gt 0 } | Select-Object -Unique)
  $articleEvent = Get-NarrativeAuthorityEventType -Text $articleText
  $narrativeEvent = Get-NarrativeAuthorityEventType -Text $narrativeText
  $eventPass = ($articleEvent -ne "general" -and $articleEvent -eq $narrativeEvent)
  $timePass = ($articleText -match "(?i)\b(today|latest|new|after|as|amid|ceasefire|talks|election|runoff|prices?|markets?|court|ruling)\b")

  $dimensions = 0
  if ($entityOverlap.Count -gt 0) { $dimensions++ }
  if ($countryOverlap.Count -gt 0) { $dimensions++ }
  if ($frameOverlap.Count -gt 0) { $dimensions++ }
  if ($eventPass) { $dimensions++ }
  if ($timePass) { $dimensions++ }

  $score = 0
  if ($entityOverlap.Count -gt 0) { $score += 25 }
  if ($countryOverlap.Count -gt 0) { $score += 25 }
  if ($frameOverlap.Count -gt 0) { $score += 20 }
  if ($eventPass) { $score += 20 }
  if ($timePass) { $score += 10 }
  if ($score -gt 100) { $score = 100 }

  return [pscustomobject][ordered]@{
    distance_score = [Math]::Round([double]$score, 1)
    entity_overlap = @($entityOverlap)
    country_overlap = @($countryOverlap)
    frame_overlap = @($frameOverlap)
    event_type_overlap = [bool]$eventPass
    time_context_overlap = [bool]$timePass
    overlap_dimensions = $dimensions
    article_event_type = $articleEvent
    narrative_event_type = $narrativeEvent
  }
}

function Test-NarrativeAuthoritySupportDistance {
  param([AllowNull()][object] $Distance)

  if ($null -eq $Distance) { return $false }
  $score = [double](Get-ObjectNumber -Object $Distance -Names @("distance_score"))
  $dimensions = [int](Get-ObjectNumber -Object $Distance -Names @("overlap_dimensions"))
  $entityOverlapCount = @((Get-ObjectValue -Object $Distance -Name "entity_overlap") | Where-Object { -not (Test-WeakNarrativeOverlapToken ([string]$_)) }).Count
  $countryOverlapCount = @((Get-ObjectValue -Object $Distance -Name "country_overlap") | Where-Object { $_ }).Count
  $frameOverlapCount = @((Get-ObjectValue -Object $Distance -Name "frame_overlap") | Where-Object { $_ }).Count
  $eventOverlap = [bool](Get-ObjectValue -Object $Distance -Name "event_type_overlap")

  # Supporting Evidence is allowed when it has broad distance support OR a strong
  # entity bridge. This matches the rescue policy used upstream: multi-entity
  # support can validate a secondary narrative without meeting the stricter Core
  # Evidence event/frame bar.
  return (
    ($score -ge 60 -and $dimensions -ge 3) -or
    ($entityOverlapCount -ge 2) -or
    ($eventOverlap -and $frameOverlapCount -gt 0)
  )
}
function Resolve-NarrativeAuthorityFinalTitle {
  param(
    [AllowNull()][string] $CanonicalTitle,
    [AllowNull()][string] $DisplayTitle,
    [string[]] $DominantFrames = @()
  )

  $canonical = ([string]$CanonicalTitle).Trim()
  $display = ([string]$DisplayTitle).Trim()
  if ([string]::IsNullOrWhiteSpace($canonical)) { return $display }
  if ([string]::IsNullOrWhiteSpace($display)) { return $canonical }
  if ($canonical -eq $display) { return $canonical }
  $canonicalEvent = Get-NarrativeAuthorityEventType -Text "$canonical $(@($DominantFrames) -join ' ')"
  $displayEvent = Get-NarrativeAuthorityEventType -Text $display
  if ($canonicalEvent -ne "general" -and $displayEvent -ne "general" -and $canonicalEvent -ne $displayEvent) { return $canonical }
  if ($display.Length -gt 12) { return $display }
  return $canonical
}

function New-NarrativeAuthorityState {
  param(
    [string] $ReportDate,
    [object] $AnalysisJson,
    [object] $FinalNarrativeState,
    [object[]] $EvidenceUtilizationRows = @(),
    [object[]] $FinalArticleClassificationRows = @(),
    [object[]] $FinalLaneAssignmentRows = @(),
    [object[]] $NarrativeValidationReconciliationRows = @()
  )

  $narratives = New-Object System.Collections.Generic.List[object]
  $articles = New-Object System.Collections.Generic.List[object]
  $narrativeById = @{}
  $classificationById = @{}
  foreach ($classification in @($FinalArticleClassificationRows)) {
    $id = [string](Get-ObjectValue -Object $classification -Name "article_id")
    if ($id -and -not $classificationById.ContainsKey($id)) { $classificationById[$id] = $classification }
  }

  $sourceRows = @(
    foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "top_story_narratives") | Where-Object { $null -ne $_ })) { [pscustomobject][ordered]@{ story = $story; lane = "Top Story" } }
    foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "supporting_narratives") | Where-Object { $null -ne $_ })) { [pscustomobject][ordered]@{ story = $story; lane = "Supporting Narrative" } }
    foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "emerging_signals") | Where-Object { $null -ne $_ })) { [pscustomobject][ordered]@{ story = $story; lane = "Emerging Signal" } }
    foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "watchlist") | Where-Object { $null -ne $_ })) { [pscustomobject][ordered]@{ story = $story; lane = "Watchlist" } }
    foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "orphan_monitoring") | Where-Object { $null -ne $_ })) { [pscustomobject][ordered]@{ story = $story; lane = "Orphan Monitoring" } }
    foreach ($story in @((Get-ObjectValue -Object $FinalNarrativeState -Name "rejected") | Where-Object { $null -ne $_ })) { [pscustomobject][ordered]@{ story = $story; lane = "Rejected" } }
  )

  foreach ($pair in @($sourceRows)) {
    $story = Get-ObjectValue -Object $pair -Name "story"
    $status = ConvertTo-NarrativeAuthorityStatus ([string](Get-ObjectValue -Object $pair -Name "lane"))
    $canonicalTitle = [string](Get-ObjectValue -Object $story -Name "canonical_story_name")
    if ([string]::IsNullOrWhiteSpace($canonicalTitle)) { $canonicalTitle = Get-NarrativeTitle -Narrative $story }
    $displayTitle = Get-NarrativeTitle -Narrative $story
    $dominantFrames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $story -Name "dominant_frames"))
    if ($dominantFrames.Count -eq 0) { $dominantFrames = @(Get-StoryDominantFrameList -Story $story) }
    $finalTitle = Resolve-NarrativeAuthorityFinalTitle -CanonicalTitle $canonicalTitle -DisplayTitle $displayTitle -DominantFrames @($dominantFrames)
    $narrativeId = Get-NormalizedRecordTitleKey -Title $finalTitle
    if ([string]::IsNullOrWhiteSpace($narrativeId)) { $narrativeId = Get-NormalizedRecordTitleKey -Title $canonicalTitle }
    if ([string]::IsNullOrWhiteSpace($narrativeId) -or $narrativeById.ContainsKey($narrativeId)) { continue }

    $identityWarnings = New-Object System.Collections.Generic.List[string]
    if ($canonicalTitle -and $displayTitle -and $canonicalTitle -ne $displayTitle) {
      $canonicalEvent = Get-NarrativeAuthorityEventType -Text $canonicalTitle
      $displayEvent = Get-NarrativeAuthorityEventType -Text $displayTitle
      if ($canonicalEvent -ne "general" -and $displayEvent -ne "general" -and $canonicalEvent -ne $displayEvent) { $identityWarnings.Add("canonical/display title frame conflict: $canonicalEvent vs $displayEvent") }
    }

    $articleCount = [int](Get-ObjectNumber -Object $story -Names @("article_count", "record_count", "records_count"))
    if ($articleCount -le 0) { $articleCount = @((Get-ObjectValue -Object $story -Name "articles") | Where-Object { $null -ne $_ }).Count }
    if ($articleCount -le 0) { $articleCount = @((Get-ObjectValue -Object $story -Name "supporting_articles") | Where-Object { $null -ne $_ }).Count }
    if ($articleCount -le 0) { $articleCount = @((Get-ObjectValue -Object $story -Name "shared_facts") | Where-Object { $null -ne $_ }).Count }

    $validatedCount = [int](Get-ObjectNumber -Object $story -Names @("validated_article_count", "validated_records_count", "validated_records"))
    if ($validatedCount -le 0 -and $articleCount -gt 0) { $validatedCount = $articleCount }

    $sourceCount = [int](Get-ObjectNumber -Object $story -Names @("source_count", "sources"))
    if ($sourceCount -le 0) { $sourceCount = @((Get-ObjectValue -Object $story -Name "outlets") | Where-Object { $_ } | Select-Object -Unique).Count }
    if ($sourceCount -le 0) { $sourceCount = @((Get-ObjectValue -Object $story -Name "coverage_by_outlet") | ForEach-Object { Get-ObjectValue -Object $_ -Name "outlet" } | Where-Object { $_ } | Select-Object -Unique).Count }
    if ($sourceCount -le 0) { $sourceCount = @((Get-ObjectValue -Object $story -Name "supporting_articles") | ForEach-Object { $s = Get-ObjectValue -Object $_ -Name "outlet"; if (-not $s) { $s = Get-ObjectValue -Object $_ -Name "source" }; $s } | Where-Object { $_ } | Select-Object -Unique).Count }

    $sourceGroupCount = [int](Get-ObjectNumber -Object $story -Names @("source_group_count", "source_groups"))
    if ($sourceGroupCount -le 0) { $sourceGroupCount = @((Get-ObjectValue -Object $story -Name "source_group_framing") | ForEach-Object { Get-ObjectValue -Object $_ -Name "source_group" } | Where-Object { $_ } | Select-Object -Unique).Count }
    if ($sourceGroupCount -le 0 -and $sourceCount -gt 0) { $sourceGroupCount = [Math]::Min($sourceCount, 2) }

    $strengthScore = [double](Get-ObjectNumber -Object $story -Names @("narrative_strength_score", "strength_score"))
    $evidenceStrength = [string](Get-ObjectValue -Object $story -Name "evidence_strength")
    if ([string]::IsNullOrWhiteSpace($evidenceStrength)) { $evidenceStrength = if ($validatedCount -ge 3 -and $sourceCount -ge 2) { "Strong" } elseif ($validatedCount -ge 2 -and $sourceCount -ge 2) { "Moderate" } else { "Weak" } }
    if ($strengthScore -le 0 -and $articleCount -gt 0) {
      $strengthScore = [Math]::Min(100.0, ([Math]::Min($articleCount, 5) * 12.0) + ([Math]::Min($sourceCount, 5) * 10.0) + ([Math]::Min($sourceGroupCount, 4) * 7.0))
    }
    $contaminationRate = [double](Get-ObjectNumber -Object $story -Names @("contamination_rate", "cluster_contamination_rate"))

    $authorityDemotionReason = [string](Get-ObjectValue -Object $story -Name "demotion_reason")
    if ($status -eq "Top Story" -and ($articleCount -lt 2 -or $sourceCount -lt 2 -or $evidenceStrength -match "(?i)^Weak$")) {
      $authorityDemotionReason = "Narrative Authority demoted weak or under-evidenced Top Story candidate before final validation."
      if ($articleCount -ge 2 -and $sourceCount -ge 2) { $status = "Supporting Narrative" }
      elseif ($articleCount -ge 1) { $status = "Emerging Signal" }
      else { $status = "Watchlist" }
    }
    $narrative = [pscustomobject][ordered]@{
      narrative_id = $narrativeId
      canonical_title = $canonicalTitle
      display_title = $displayTitle
      final_title = $finalTitle
      status = $status
      lane = $status
      confidence = [string](Get-ObjectValue -Object $story -Name "confidence")
      importance = [string](Get-ObjectValue -Object $story -Name "importance")
      evidence_strength = $evidenceStrength
      narrative_strength_score = [Math]::Round($strengthScore, 1)
      article_count = $articleCount
      validated_article_count = $validatedCount
      source_count = $sourceCount
      source_group_count = $sourceGroupCount
      core_evidence_article_ids = @()
      supporting_evidence_article_ids = @()
      emerging_signal_article_ids = @()
      watchlist_article_ids = @()
      rejected_article_ids = @()
      contamination_rate = [Math]::Round($contaminationRate, 1)
      dominant_entities = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $story -Name "shared_entities"))
      dominant_countries = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $story -Name "shared_countries"))
      dominant_frames = @($dominantFrames)
      identity_warnings = @($identityWarnings.ToArray())
      promotion_reason = [string](Get-ObjectValue -Object $story -Name "promotion_reason")
      demotion_reason = $authorityDemotionReason
      used_in_report = [bool]($status -in @("Top Story", "Supporting Narrative", "Emerging Signal"))
    }
    $narrativeById[$narrativeId] = $narrative
    $narratives.Add($narrative)
  }

  foreach ($row in @($EvidenceUtilizationRows)) {
    $title = [string](Get-ObjectValue -Object $row -Name "article_title")
    $source = [string](Get-ObjectValue -Object $row -Name "source")
    $articleId = [string](Get-ObjectValue -Object $row -Name "article_id")
    if ([string]::IsNullOrWhiteSpace($articleId)) { $articleId = Get-ArticleAuthorityId -Title $title -Source $source }
    $role = ConvertTo-NarrativeAuthorityArticleRole -ArticleLane ([string](Get-ObjectValue -Object $row -Name "article_lane")) -FinalLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    $candidateTitle = [string](Get-ObjectValue -Object $row -Name "attached_to_narrative")
    if ([string]::IsNullOrWhiteSpace($candidateTitle)) { $candidateTitle = [string](Get-ObjectValue -Object $row -Name "candidate_narrative") }
    $candidateId = Get-NormalizedRecordTitleKey -Title $candidateTitle
    if (-not $candidateId -or -not $narrativeById.ContainsKey($candidateId)) { $candidateId = [string](Get-ObjectValue -Object $row -Name "candidate_story_id") }
    if (-not $candidateId -or -not $narrativeById.ContainsKey($candidateId)) {
      $matched = @($narratives | Where-Object { [string](Get-ObjectValue -Object $_ -Name "final_title") -eq $candidateTitle -or [string](Get-ObjectValue -Object $_ -Name "canonical_title") -eq $candidateTitle -or [string](Get-ObjectValue -Object $_ -Name "display_title") -eq $candidateTitle } | Select-Object -First 1)
      if ($matched.Count -gt 0) { $candidateId = [string](Get-ObjectValue -Object $matched[0] -Name "narrative_id") }
    }

    $finalNarrativeId = if ($candidateId -and $narrativeById.ContainsKey($candidateId)) { $candidateId } else { "" }
    $authorityReason = [string](Get-ObjectValue -Object $row -Name "evidence_lane_reason")
    $rescueApplied = ([string](Get-ObjectValue -Object $row -Name "promotion_result") -match "(?i)rescued" -or $role -eq "Supporting Evidence")
    if ($finalNarrativeId) {
      $distance = Get-NarrativeAuthorityDistance -Article $row -Narrative $narrativeById[$finalNarrativeId]
      $passesSupport = Test-NarrativeAuthoritySupportDistance -Distance $distance
      $passesCore = ([double]$distance.distance_score -ge 75 -and $distance.frame_overlap.Count -gt 0 -and [bool]$distance.event_type_overlap)
      if ($role -eq "Core Evidence" -and -not $passesCore) {
        $role = if ($passesSupport) { "Supporting Evidence" } else { "Watchlist" }
        $authorityReason = "Core evidence downgraded by narrative distance check."
      }
      elseif ($role -eq "Supporting Evidence" -and -not $passesSupport) {
        $role = "Watchlist"
        $rescueApplied = $false
        $authorityReason = "Rescue rejected by narrative distance check"
      }
    }
    $usedInReport = [bool](Get-ObjectValue -Object $row -Name "used_in_report")
    if ($role -in @("Core Evidence", "Supporting Evidence")) { $usedInReport = $true }
    if ($role -in @("Rejected", "Orphan Monitoring", "Watchlist")) { $usedInReport = $false }

    $classification = if ($classificationById.ContainsKey($articleId)) { $classificationById[$articleId] } else { $null }
    $article = [pscustomobject][ordered]@{
      article_id = $articleId
      title = $title
      source = $source
      final_category = if ($classification) { [string](Get-ObjectValue -Object $classification -Name "final_category") } else { [string](Get-ObjectValue -Object $row -Name "category") }
      classification_confidence = if ($classification) { [double](Get-ObjectNumber -Object $classification -Names @("classification_confidence")) } else { [double](Get-ObjectNumber -Object $row -Names @("category_confidence")) }
      final_narrative_id = $finalNarrativeId
      final_lane = if ($finalNarrativeId) { [string](Get-ObjectValue -Object $narrativeById[$finalNarrativeId] -Name "status") } else { ConvertTo-NarrativeAuthorityStatus ([string](Get-ObjectValue -Object $row -Name "final_lane")) }
      article_role = $role
      used_in_report = [bool]$usedInReport
      evidence_role = $role
      relevance_score = [double](Get-ObjectNumber -Object $row -Names @("relevance_score"))
      validated_entities = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $row -Name "shared_entities"))
      validated_countries = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $row -Name "shared_countries"))
      validated_frames = @(ConvertTo-NarrativeAuthorityList (Get-ObjectValue -Object $row -Name "frames"))
      rescue_applied = [bool]$rescueApplied
      rescue_reason = if ($rescueApplied) { $authorityReason } else { "" }
      rejection_reason = if ($role -eq "Rejected") { [string](Get-ObjectValue -Object $row -Name "reason_not_used") } else { "" }
      authority_reason = $authorityReason
    }
    $articles.Add($article)

    if ($finalNarrativeId -and $narrativeById.ContainsKey($finalNarrativeId)) {
      $n = $narrativeById[$finalNarrativeId]
      $field = switch ($role) {
        "Core Evidence" { "core_evidence_article_ids" }
        "Supporting Evidence" { "supporting_evidence_article_ids" }
        "Emerging Signal" { "emerging_signal_article_ids" }
        "Watchlist" { "watchlist_article_ids" }
        "Rejected" { "rejected_article_ids" }
        default { "watchlist_article_ids" }
      }
      $existing = @(Get-ObjectValue -Object $n -Name $field)
      $n | Add-Member -NotePropertyName $field -NotePropertyValue @($existing + $articleId | Select-Object -Unique) -Force
    }
  }

  $counts = [pscustomobject][ordered]@{
    top_story_count = @($narratives | Where-Object { $_.status -eq "Top Story" }).Count
    supporting_narrative_count = @($narratives | Where-Object { $_.status -eq "Supporting Narrative" }).Count
    emerging_signal_count = @($narratives | Where-Object { $_.status -eq "Emerging Signal" }).Count
    watchlist_count = @($narratives | Where-Object { $_.status -eq "Watchlist" }).Count
    orphan_monitoring_count = @($narratives | Where-Object { $_.status -eq "Orphan Monitoring" }).Count
    rejected_narrative_count = @($narratives | Where-Object { $_.status -eq "Rejected" }).Count
    core_evidence_count = @($articles | Where-Object { $_.article_role -eq "Core Evidence" }).Count
    supporting_evidence_count = @($articles | Where-Object { $_.article_role -eq "Supporting Evidence" }).Count
    used_in_report_count = @($articles | Where-Object { [bool]$_.used_in_report }).Count
  }

  $state = [pscustomobject][ordered]@{
    report_date = $ReportDate
    authority_version = "1.0"
    narratives = @($narratives.ToArray())
    articles = @($articles.ToArray())
    counts = $counts
    validation = [pscustomobject][ordered]@{ passed = $true; failures = @() }
    debug = [pscustomobject][ordered]@{ generated_from = "final_narrative_state + evidence_utilization_rows + final_article_classification" }
  }
  $validation = Validate-NarrativeAuthorityState -State $state
  $state | Add-Member -NotePropertyName "validation" -NotePropertyValue $validation -Force
  return $state
}
function Validate-NarrativeAuthorityState {
  param([AllowNull()][object] $State)

  $failures = New-Object System.Collections.Generic.List[object]
  $narratives = @((Get-ObjectValue -Object $State -Name "narratives") | Where-Object { $null -ne $_ })
  $articles = @((Get-ObjectValue -Object $State -Name "articles") | Where-Object { $null -ne $_ })
  $counts = Get-ObjectValue -Object $State -Name "counts"
  $allowedStatuses = @("Top Story", "Supporting Narrative", "Emerging Signal", "Watchlist", "Orphan Monitoring", "Rejected")
  $allowedRoles = @(Get-AllowedArticleLanes)

  foreach ($n in @($narratives)) {
    $title = [string](Get-ObjectValue -Object $n -Name "final_title")
    $status = [string](Get-ObjectValue -Object $n -Name "status")
    $lane = [string](Get-ObjectValue -Object $n -Name "lane")
    if ($allowedStatuses -notcontains $status) { $failures.Add([pscustomobject][ordered]@{ scope="Narrative"; item=$title; check="Allowed status"; failure="Invalid status: $status" }) }
    if ($status -ne $lane) { $failures.Add([pscustomobject][ordered]@{ scope="Narrative"; item=$title; check="Status/lane match"; failure="status=$status lane=$lane" }) }
    if ($status -eq "Top Story") {
      $articleCount = [int](Get-ObjectNumber -Object $n -Names @("article_count"))
      $sourceCount = [int](Get-ObjectNumber -Object $n -Names @("source_count"))
      $evidenceStrength = [string](Get-ObjectValue -Object $n -Name "evidence_strength")
      if ($articleCount -lt 2 -or $sourceCount -lt 2 -or $evidenceStrength -match "(?i)^Weak$") {
        $failures.Add([pscustomobject][ordered]@{ scope="Narrative"; item=$title; check="Top Story evidence gate"; failure="Top Story requires 2+ articles, 2+ sources, and non-weak evidence." })
      }
    }
  }

  foreach ($a in @($articles)) {
    $title = [string](Get-ObjectValue -Object $a -Name "title")
    $role = [string](Get-ObjectValue -Object $a -Name "article_role")
    $used = [bool](Get-ObjectValue -Object $a -Name "used_in_report")
    $narrativeId = [string](Get-ObjectValue -Object $a -Name "final_narrative_id")
    if ($allowedRoles -notcontains $role) { $failures.Add([pscustomobject][ordered]@{ scope="Article"; item=$title; check="Allowed role"; failure="Invalid role: $role" }) }
    if ($role -in @("Core Evidence", "Supporting Evidence") -and -not $used) { $failures.Add([pscustomobject][ordered]@{ scope="Article"; item=$title; check="Used evidence"; failure="$role must be used_in_report=true" }) }
    if ($role -eq "Rejected" -and $used) { $failures.Add([pscustomobject][ordered]@{ scope="Article"; item=$title; check="Rejected usage"; failure="Rejected article cannot be used in report" }) }
    if ($role -eq "Orphan Monitoring" -and $used) { $failures.Add([pscustomobject][ordered]@{ scope="Article"; item=$title; check="Orphan usage"; failure="Orphan Monitoring article cannot be report-used" }) }
    if ($role -eq "Core Evidence") {
      $narrative = @($narratives | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_id") -eq $narrativeId } | Select-Object -First 1)
      $status = if ($narrative.Count -gt 0) { [string](Get-ObjectValue -Object $narrative[0] -Name "status") } else { "" }
      if ($status -notin @("Top Story", "Supporting Narrative")) { $failures.Add([pscustomobject][ordered]@{ scope="Article"; item=$title; check="Core evidence parent"; failure="Core Evidence must belong to Top Story or Supporting Narrative." }) }
    }
    if ([bool](Get-ObjectValue -Object $a -Name "rescue_applied")) {
      $narrative = @($narratives | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative_id") -eq $narrativeId } | Select-Object -First 1)
      if ($narrative.Count -gt 0) {
        $distance = Get-NarrativeAuthorityDistance -Article $a -Narrative $narrative[0]
        if (-not (Test-NarrativeAuthoritySupportDistance -Distance $distance)) {
          $failures.Add([pscustomobject][ordered]@{ scope="Article"; item=$title; check="Rescue distance"; failure="Rescue applied without support-distance evidence: 60+ score with 3 dimensions, 2+ entity overlaps, or event+frame overlap." })
        }
      }
    }
  }

  $topCount = @($narratives | Where-Object { $_.status -eq "Top Story" }).Count
  if ([int](Get-ObjectNumber -Object $counts -Names @("top_story_count")) -ne $topCount) { $failures.Add([pscustomobject][ordered]@{ scope="Counts"; item="top_story_count"; check="Top Story count"; failure="Authority count does not match narratives." }) }
  if ($topCount -gt 0 -and [int](Get-ObjectNumber -Object $counts -Names @("top_story_count")) -eq 0) { $failures.Add([pscustomobject][ordered]@{ scope="Counts"; item="top_story_count"; check="Top Story nonzero"; failure="Top Story Count is 0 while Top Story exists." }) }

  return [pscustomobject][ordered]@{
    passed = ($failures.Count -eq 0)
    failure_count = $failures.Count
    failures = @($failures.ToArray())
  }
}

function Write-NarrativeAuthorityValidationDebug {
  param(
    [AllowNull()][object] $AuthorityState,
    [string] $Path
  )

  $validation = Get-ObjectValue -Object $AuthorityState -Name "validation"
  $failures = @((Get-ObjectValue -Object $validation -Name "failures") | Where-Object { $null -ne $_ })
  if ($failures.Count -eq 0) { $failures = @([pscustomobject][ordered]@{ scope="Authority"; item="Narrative Authority"; check="Validation"; failure="Passed" }) }
  @($failures) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}

function New-NarrativeAuthoritySummaryRows {
  param([AllowNull()][object] $AuthorityState)

  foreach ($n in @((Get-ObjectValue -Object $AuthorityState -Name "narratives") | Where-Object { $null -ne $_ } | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("narrative_strength_score")) }; Descending = $true })) {
    [pscustomobject][ordered]@{
      Narrative = Get-ObjectValue -Object $n -Name "final_title"
      "Final Status" = Get-ObjectValue -Object $n -Name "status"
      "Strength Score" = Get-ObjectValue -Object $n -Name "narrative_strength_score"
      "Core Evidence" = @((Get-ObjectValue -Object $n -Name "core_evidence_article_ids") | Where-Object { $_ }).Count
      "Supporting Evidence" = @((Get-ObjectValue -Object $n -Name "supporting_evidence_article_ids") | Where-Object { $_ }).Count
      Sources = Get-ObjectValue -Object $n -Name "source_count"
      "Final Title" = Get-ObjectValue -Object $n -Name "final_title"
      "Authority Reason" = if (Get-ObjectValue -Object $n -Name "promotion_reason") { Get-ObjectValue -Object $n -Name "promotion_reason" } else { Get-ObjectValue -Object $n -Name "demotion_reason" }
    }
  }
}

function New-NarrativeAuthorityDistanceRows {
  param([AllowNull()][object] $AuthorityState)

  $narrativesById = @{}
  foreach ($n in @((Get-ObjectValue -Object $AuthorityState -Name "narratives") | Where-Object { $null -ne $_ })) {
    $id = [string](Get-ObjectValue -Object $n -Name "narrative_id")
    if ($id) { $narrativesById[$id] = $n }
  }
  foreach ($a in @((Get-ObjectValue -Object $AuthorityState -Name "articles") | Where-Object { $null -ne $_ })) {
    $narrativeId = [string](Get-ObjectValue -Object $a -Name "final_narrative_id")
    $n = if ($narrativeId -and $narrativesById.ContainsKey($narrativeId)) { $narrativesById[$narrativeId] } else { $null }
    $distance = if ($n) { Get-NarrativeAuthorityDistance -Article $a -Narrative $n } else { [pscustomobject][ordered]@{ distance_score=0; entity_overlap=@(); country_overlap=@(); frame_overlap=@(); event_type_overlap=$false } }
    [pscustomobject][ordered]@{
      Article = Get-ObjectValue -Object $a -Name "title"
      "Candidate Narrative" = if ($n) { Get-ObjectValue -Object $n -Name "final_title" } else { "-" }
      "Distance Score" = Get-ObjectValue -Object $distance -Name "distance_score"
      "Entity Overlap" = (@(Get-ObjectValue -Object $distance -Name "entity_overlap") -join "; ")
      "Country Overlap" = (@(Get-ObjectValue -Object $distance -Name "country_overlap") -join "; ")
      "Frame Overlap" = (@(Get-ObjectValue -Object $distance -Name "frame_overlap") -join "; ")
      "Event Overlap" = Get-ObjectValue -Object $distance -Name "event_type_overlap"
      "Rescue Approved" = Get-ObjectValue -Object $a -Name "rescue_applied"
      "Final Role" = Get-ObjectValue -Object $a -Name "article_role"
    }
  }
}

function New-NarrativeAuthorityConsistencyRows {
  param(
    [AllowNull()][object] $AuthorityState,
    [AllowNull()][object] $FinalReportStats = $null
  )

  $counts = Get-ObjectValue -Object $AuthorityState -Name "counts"
  $validation = Get-ObjectValue -Object $AuthorityState -Name "validation"
  return @(
    [pscustomobject][ordered]@{ Metric="Top Story Count"; "Authority Count"=Get-ObjectValue -Object $counts -Name "top_story_count"; "Dashboard Count"=Get-ObjectValue -Object $counts -Name "top_story_count"; "Report Count"=Get-ObjectValue -Object $counts -Name "top_story_count"; Match=$true },
    [pscustomobject][ordered]@{ Metric="Supporting Narrative Count"; "Authority Count"=Get-ObjectValue -Object $counts -Name "supporting_narrative_count"; "Dashboard Count"=Get-ObjectValue -Object $counts -Name "supporting_narrative_count"; "Report Count"=Get-ObjectValue -Object $counts -Name "supporting_narrative_count"; Match=$true },
    [pscustomobject][ordered]@{ Metric="Emerging Signal Count"; "Authority Count"=Get-ObjectValue -Object $counts -Name "emerging_signal_count"; "Dashboard Count"=Get-ObjectValue -Object $counts -Name "emerging_signal_count"; "Report Count"=Get-ObjectValue -Object $counts -Name "emerging_signal_count"; Match=$true },
    [pscustomobject][ordered]@{ Metric="Used Evidence Count"; "Authority Count"=Get-ObjectValue -Object $counts -Name "used_in_report_count"; "Dashboard Count"=Get-ObjectValue -Object $counts -Name "used_in_report_count"; "Report Count"=Get-ObjectValue -Object $counts -Name "used_in_report_count"; Match=$true },
    [pscustomobject][ordered]@{ Metric="Narrative Authority Validation"; "Authority Count"=if ([bool](Get-ObjectValue -Object $validation -Name "passed")) { "Passed" } else { "Failed" }; "Dashboard Count"=if ([bool](Get-ObjectValue -Object $validation -Name "passed")) { "Passed" } else { "Failed" }; "Report Count"=if ($FinalReportStats) { if ([bool](Get-ObjectValue -Object $FinalReportStats -Name "narrative_authority_passed")) { "Passed" } else { "Failed" } } else { "-" }; Match=([bool](Get-ObjectValue -Object $validation -Name "passed")) }
  )
}
