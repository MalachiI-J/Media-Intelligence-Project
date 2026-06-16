<#
Pre-AI Record Quality Engine

Scores, filters, limits, and annotates combined article records before the Python pre-AI analyzer and local AI receive them. It also keeps valid orphan/emerging material visible without weakening top-story gates.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-OrphanCandidateGroup {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $text = "$title $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-RecordEntityText -Record $Record)"
  if ($text -match "(?i)\b(ukraine|ukrainian|kyiv|zelensky|zelenskyy)\b" -and $text -match "(?i)\b(russia|russian|putin|moscow|crimea|st\.?\s*petersburg|nato)\b") {
    return "Ukraine-Russia Escalation and Western Pressure"
  }
  if ($text -match "(?i)\b(israel|israeli)\b" -and $text -match "(?i)\b(hezbollah|lebanon|lebanese|beirut)\b") {
    return "Israel-Hezbollah Ceasefire Breakdown and Lebanon Escalation Risk"
  }
  if ($text -match "(?i)\b(ice|immigration|migrant|asylum|border|deport|detainee|detention|refugee)\b") {
    return "Immigration Enforcement and Civil Rights"
  }
  if ($text -match "(?i)\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy prices?|supply shock|shipping lane)\b") {
    return "Energy and Oil Market Volatility"
  }

  $precise = Get-PreciseSignalCategory -Record $Record
  if ($precise -and $precise -ne "General Intelligence Signal") { return $precise }

  foreach ($name in @("article_category", "category_label", "primary_frame", "cluster_name", "topic")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value) -and [string]$value -notmatch "(?i)low-confidence|miscellaneous") {
      return [string]$value
    }
  }

  return "unclustered signal"
}

function Get-PreciseSignalCategory {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $text = "$title $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-ObjectValue -Object $Record -Name 'category_label') $(Get-ObjectValue -Object $Record -Name 'article_category') $(Get-ObjectValue -Object $Record -Name 'primary_frame') $(Get-ObjectValue -Object $Record -Name 'frames') $(Get-ObjectValue -Object $Record -Name 'url')"

  if ($text -match "(?i)\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b" -and $text -match "(?i)\b(lawsuit|regulation|regulator|court|policy|security|investment|market|economy)\b") { return "Technology / AI Regulation" }
  if ($text -match "(?i)\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|peak oil|shipping lane|supply disruption|gas prices)\b") { return "Energy / Oil Markets" }
  if ($text -match "(?i)\b(retail|consumer|spending|sales|shopper|stores?|earnings|quarter|outlook)\b") { return "Consumer Economy" }
  if ($text -match "(?i)\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee|anti-migrant)\b" -and $text -match "(?i)\b(medical neglect|civil rights|abuse|court|legal|lawsuit|humanitarian|violence|mob|flee|detention)\b") { return "Immigration / Civil Rights" }
  if ($text -match "(?i)\b(migrant|migration|anti-migrant|xenophobic|refugee|asylum|border|deportation)\b") { return "Immigration / Migration Pressure" }
  if ($text -match "(?i)\b(mob|riot|protest|unrest|violence|forced to flee|clashes|civil unrest)\b") { return "Civil Unrest" }
  if ($text -match "(?i)\b(humanitarian|civilian|aid|displacement|famine|medical neglect|human rights|civil rights|abuse|detainees)\b") { return "Humanitarian / Civil Rights" }
  if ($text -match "(?i)\b(ebola|outbreak|virus|who\b|disease|infection|public health|quarantine|cases|deaths|vaccine)\b") { return "Public Health" }
  if ($text -match "(?i)\b(court|lawsuit|judge|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b") { return "Legal / Judicial Conflict" }
  if ($text -match "(?i)\b(colombia|mexico|france|germany|uk|europe|africa|asia|latin america)\b" -and $text -match "(?i)\b(election|runoff|candidate|campaign|vote|presidency|parliament)\b") { return "International Election / Runoff" }
  if ($text -match "(?i)\b(primary|house primary|governor|senate|congress|campaign|election|candidate|party)\b") { return "Domestic Political Transition" }
  if ($text -match "(?i)\b(missile|drone|strike|airstrike|troops?|military|war|attack|hezbollah|irgc|idf|defense|ceasefire)\b") { return "Military Escalation" }
  if ($text -match "(?i)\b(gulf|kuwait|bahrain|lebanon|red sea|hormuz|nato|regional security|militia|proxy|security risk)\b") { return "Regional Security" }
  if ($text -match "(?i)\b(government|ministry|agency|regulator|institution|parliament|state control|governance|officials)\b") { return "Institutional Governance" }
  if ($text -match "(?i)\b(climate|wildfire|flood|drought|storm|hurricane|earthquake|disaster|extreme weather)\b") { return "Climate / Disaster" }
  if ($text -match "(?i)\b(lgbtq|education|gender|religion|race|speech|social policy|culture war|social conflict)\b") { return "Social Conflict" }

  return "General Intelligence Signal"
}

function Get-OrphanClassification {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $source = Get-RecordDisplaySource -Record $Record
  $relevance = Get-RecordRelevanceNumber -Record $Record
  $category = Get-PreciseSignalCategory -Record $Record
  if (-not $category -or $category -eq "General Intelligence Signal") { $category = [string](Get-ObjectValue -Object $Record -Name "article_category") }
  if (-not $category) { $category = [string](Get-ObjectValue -Object $Record -Name "category_label") }
  $primaryFrame = [string](Get-ObjectValue -Object $Record -Name "primary_frame")
  $categoryValidation = Get-CategoryValidationResult -Record $Record
  $categoryExcluded = [bool](Get-ObjectValue -Object $categoryValidation -Name "excluded_true_false")
  $confidence = Get-ObjectNumber -Object $categoryValidation -Names @("category_confidence")
  $clusterReject = [string](Get-ObjectValue -Object $Record -Name "cluster_reject_reason")
  $excludeFromNarrative = [bool](Get-ObjectValue -Object $Record -Name "exclude_from_narrative")
  $text = "$title $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-ObjectValue -Object $Record -Name 'url')"

  $reason = "no matching validated narrative"
  $status = "insufficient overlap"
  if ($text -match "(?i)(sports|entertainment|celebrity|lifestyle|travel|food|music|film|tv|viral|art auction|spelling bee)") {
    $reason = "rejected due to hard junk"
    $status = "not eligible"
  }
  elseif (Test-EvidenceBoilerplateText -Text $text) {
    $reason = "rejected due to boilerplate"
    $status = "not eligible"
  }
  elseif ($categoryExcluded -or ($confidence -gt 0 -and $confidence -lt 70)) {
    $reason = "low category confidence"
    $status = "not eligible"
  }
  elseif ($clusterReject) {
    $reason = $clusterReject
    $status = "weak semantic match"
  }
  elseif ($excludeFromNarrative) {
    $reason = "weak semantic match"
    $status = "insufficient overlap"
  }
  elseif ($relevance -ge 30) {
    $reason = "valid single-source signal"
    $status = "single-source / monitoring"
  }

  [pscustomobject][ordered]@{
    article_title = $title
    source = $source
    source_group = Get-InternalSourceGroupKey -Source $source
    source_role = [string](Get-ObjectValue -Object $Record -Name "source_role")
    access_status = [string](Get-ObjectValue -Object $Record -Name "access_status")
    content_weight = Get-ObjectValue -Object $Record -Name "content_weight"
    excerpt = Format-ReportText -Text "$((Get-ObjectValue -Object $Record -Name 'description')) $((Get-ObjectValue -Object $Record -Name 'excerpt'))" -MaxChars 260
    url = if (Get-ObjectValue -Object $Record -Name "url") { Get-ObjectValue -Object $Record -Name "url" } else { Get-ObjectValue -Object $Record -Name "link" }
    relevance_score = [Math]::Round($relevance, 1)
    category = $category
    primary_frame = $primaryFrame
    entities = Get-RecordEntityText -Record $Record
    reason_orphaned = $reason
    candidate_group = Get-OrphanCandidateGroup -Record $Record
    promoted_true_false = $false
    status = $status
  }
}

function Get-EmergingSignalsFromOrphans {
  param(
    [object[]] $OrphanRows,
    [int] $Limit = 5
  )

  $eligible = @(
    foreach ($row in @($OrphanRows)) {
      $score = Get-ObjectNumber -Object $row -Names @("relevance_score")
      $reason = [string](Get-ObjectValue -Object $row -Name "reason_orphaned")
      $title = [string](Get-ObjectValue -Object $row -Name "article_title")
      if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }
      if ($score -lt 30) { continue }
      if ($reason -match "(?i)hard junk|boilerplate|low category confidence|duplicate|stale") { continue }
      $row
    }
  )

  $groupCounts = @{}
  foreach ($group in @($eligible | Group-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_group") })) {
    $groupCounts[$group.Name] = $group.Count
  }

  $signals = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($eligible | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("relevance_score") }; Descending = $true } | Select-Object -First $Limit)) {
    $group = [string](Get-ObjectValue -Object $row -Name "candidate_group")
    $groupCount = if ($groupCounts.ContainsKey($group)) { [int]$groupCounts[$group] } else { 1 }
    $score = Get-ObjectNumber -Object $row -Names @("relevance_score")
    $category = [string](Get-ObjectValue -Object $row -Name "category")
    $promoted = ($groupCount -ge 2 -or $score -ge 55)
    $row | Add-Member -NotePropertyName "promoted_true_false" -NotePropertyValue ([bool]$promoted) -Force
    $status = if ($groupCount -ge 2) { "possible emerging story; $groupCount related retained records" } else { "single-source signal; monitoring" }
    $signals.Add([pscustomobject][ordered]@{
        title = Get-ObjectValue -Object $row -Name "article_title"
        source = Get-ObjectValue -Object $row -Name "source"
        relevance_score = [Math]::Round($score, 1)
        category = $category
        candidate_group = $group
        why_it_may_matter = if ($category) { "$category signal retained after quality filtering but lacking enough validated source overlap for a full narrative." } else { "High-signal retained article lacking enough validated source overlap for a full narrative." }
        needed_for_promotion = if ($groupCount -lt 2) { "Needs one additional corroborating source or stronger entity/topic overlap." } else { "Needs stronger validated article evidence and final story validation before Top Story promotion." }
        status = $status
        promoted_true_false = [bool]$promoted
      })
  }

  return @($signals.ToArray())
}

function New-SecondaryNarrativesFromOrphans {
  param(
    [object[]] $OrphanRows,
    [int] $Limit = 5
  )

  $eligible = @(
    foreach ($row in @($OrphanRows)) {
      $score = Get-ObjectNumber -Object $row -Names @("relevance_score")
      $reason = [string](Get-ObjectValue -Object $row -Name "reason_orphaned")
      $group = [string](Get-ObjectValue -Object $row -Name "candidate_group")
      if ($score -lt 30) { continue }
      if ([string]::IsNullOrWhiteSpace($group)) { continue }
      if ($group -match "(?i)low-confidence|miscellaneous|unclustered|general intelligence") { continue }
      if ($reason -match "(?i)hard junk|boilerplate|low category confidence|duplicate|stale") { continue }
      $row
    }
  )

  $rescued = New-Object System.Collections.Generic.List[object]
  foreach ($group in @($eligible | Group-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_group") })) {
    $items = @($group.Group)
    if ($items.Count -lt 2) { continue }
    $sources = @($items | ForEach-Object { Get-ObjectValue -Object $_ -Name "source" } | Where-Object { $_ } | Select-Object -Unique)
    if ($sources.Count -lt 2) { continue }
    $sourceGroups = @(@(
      foreach ($item in @($items)) {
        $sourceGroup = [string](Get-ObjectValue -Object $item -Name "source_group")
        if ([string]::IsNullOrWhiteSpace($sourceGroup)) {
          $sourceGroup = Get-InternalSourceGroupKey -Source ([string](Get-ObjectValue -Object $item -Name "source"))
        }
        if ($sourceGroup) { $sourceGroup }
      }
    ) | Select-Object -Unique)
    $avgScore = [Math]::Round((@($items | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }) | Measure-Object -Average).Average, 1)
    if ($avgScore -lt 30) { continue }
    $primaryGroundingCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "source_role") -match "(?i)primary_grounding" }).Count
    $metadataOnlyCount = @($items | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|blocked" }).Count
    $evidenceStrength = Get-StoryEvidenceStrength `
      -ValidatedRecordsCount $items.Count `
      -SourceGroupCount $sourceGroups.Count `
      -SourceCount $sources.Count `
      -PrimaryGroundingCount $primaryGroundingCount `
      -MetadataOnlyCount $metadataOnlyCount `
      -AverageRelevance $avgScore `
      -ContaminationRate 0.0
    $status = if ($items.Count -ge 3 -and $sourceGroups.Count -ge 2 -and $avgScore -ge 35) { "Promoted to Top Story" } else { "Promoted to Other Notable Development" }
    $targetConfidence = if ($status -eq "Promoted to Top Story") { "High" } else { "Moderate" }
    $confidence = Limit-StoryConfidenceByEvidenceStrength -Confidence $targetConfidence -EvidenceStrength $evidenceStrength
    $sharedEntities = @(@(
      foreach ($item in @($items)) {
        foreach ($entity in @(([string](Get-ObjectValue -Object $item -Name "entities")) -split ";|,")) {
          $clean = ([string]$entity).Trim()
          if ($clean -and -not (Test-MetadataEntityName -Entity $clean)) { $clean }
        }
      }
    ) | Group-Object | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { $_.Name })
    $supportingArticles = @(
      foreach ($item in @($items | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("relevance_score") }; Descending = $true })) {
        $headline = [string](Get-ObjectValue -Object $item -Name "article_title")
        if ([string]::IsNullOrWhiteSpace($headline)) { continue }
        [pscustomobject][ordered]@{
          headline = $headline
          source = Get-ObjectValue -Object $item -Name "source"
          excerpt = if (Get-ObjectValue -Object $item -Name "excerpt") { Get-ObjectValue -Object $item -Name "excerpt" } else { [string](Get-ObjectValue -Object $item -Name "reason_orphaned") }
          url = Get-ObjectValue -Object $item -Name "url"
        }
      }
    )
    if ($supportingArticles.Count -lt 2) { continue }

    $rescued.Add([pscustomobject][ordered]@{
        narrative = [string]$group.Name
        name = [string]$group.Name
        confidence = $confidence
        cluster_confidence = $confidence
        evidence_strength = $evidenceStrength
        status = $status
        importance = if ($status -eq "Promoted to Top Story") { "High" } else { "Moderate" }
        momentum = "Monitoring"
        record_count = $items.Count
        records_count = $items.Count
        validated_records_count = $items.Count
        source_count = $sources.Count
        source_group_count = $sourceGroups.Count
        primary_grounding_count = $primaryGroundingCount
        metadata_only_count = $metadataOnlyCount
        average_relevance = $avgScore
        contamination_rate = 0.0
        source = ($sources -join ", ")
        shared_entities = @($sharedEntities)
        shared_facts = @($supportingArticles | Select-Object -First 4 | ForEach-Object { Get-ObjectValue -Object $_ -Name "headline" })
        supporting_articles = @($supportingArticles)
        summary_signal = "Validated secondary narrative rescued from related orphan evidence."
        why_it_matters = "Related retained records formed a coherent secondary narrative after entity/source consolidation."
        rescue_reason = if ($status -eq "Promoted to Top Story") { "3+ related records, 2+ source groups, and average relevance >= 35." } else { "2+ related records, 2+ sources, and average relevance >= 30." }
      })
  }

  return @($rescued.ToArray() | Sort-Object @{ Expression = { Get-ObjectNumber -Object $_ -Names @("average_relevance") }; Descending = $true } | Select-Object -First $Limit)
}

function Get-NewsQualityProfile {
  param([object] $Row)

  $title = Get-RowValue -Row $Row -Name "title"
  $description = Get-RowValue -Row $Row -Name "description"
  $articleText = Get-RowValue -Row $Row -Name "article_text"
  $link = Get-RowValue -Row $Row -Name "link"
  if (-not $link) {
    $link = Get-RowValue -Row $Row -Name "url"
  }
  $category = Get-RowValue -Row $Row -Name "category"
  $sourceCategory = Get-RowValue -Row $Row -Name "source_category"
  $sourceRole = Get-RowValue -Row $Row -Name "source_role"
  $outlet = Get-RowValue -Row $Row -Name "outlet"

  $text = (($title, $description, $articleText, $link, $category, $sourceCategory) | Where-Object { $_ }) -join " "
  $signal = 0.0
  $noise = 0.0
  $reasons = New-Object System.Collections.Generic.List[string]

  if ($text -match "(?i)\b(iran|gaza|israel|ukraine|russia|china|houthi|red sea|hormuz|sanction|sanctions|ceasefire|war|conflict|embassy|foreign minister|military conflict|geopolitical conflict)\b") {
    $signal += 10
    $reasons.Add("geopolitical conflict")
  }
  if ($text -match "(?i)\b(military|missile|strike|drone|troops|pentagon|defense|navy|air force|nato|proxy|terror|militia|readiness|airstrike|warship|mobilization|operations)\b") {
    $signal += 10
    $reasons.Add("military/security")
  }
  if ($text -match "(?i)\b(economy|economic|market|markets|stocks|inflation|recession|tariff|tariffs|trade|fed|rates|budget|spending|jobs|earnings|supply chain|bond|treasury|currency)\b") {
    $signal += 8
    $reasons.Add("economic")
  }
  if ($text -match "(?i)\b(oil|crude|energy|opec|gas prices|shipping|strait of hormuz|hormuz|supply|reserve|spr)\b") {
    $signal += 8
    $reasons.Add("energy")
  }
  if ($text -match "(?i)\b(diplomacy|diplomatic|negotiation|negotiations|talks|ceasefire|truce|summit|treaty|deal|un\b|united nations|envoy|foreign ministry)\b") {
    $signal += 9
    $reasons.Add("diplomacy")
  }
  if ($text -match "(?i)\b(national security|homeland security|intelligence|cia|fbi|cyberattack|terrorism|border security|classified)\b") {
    $signal += 8
    $reasons.Add("national security")
  }
  if ($text -match "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|congress|senate|house|legislation|policy|regulation|election|primary|campaign|governor|administration)\b") {
    $signal += 7
    $reasons.Add("legal/government")
  }
  if ($text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|refugee)\b") {
    $signal += 7
    $reasons.Add("immigration/institutional")
  }
  if ($text -match "(?i)\b(outbreak|epidemic|pandemic|ebola|virus|measles|public health|cdc|who\b|humanitarian|famine|displacement|aid convoy|civilian casualties)\b") {
    $signal += 7
    $reasons.Add("public health/humanitarian")
  }

  if ($sourceRole -eq "primary_grounding") {
    $signal += 1
  }
  elseif ($sourceCategory -in @("international_geopolitical", "financial_economic", "policy_signal")) {
    $signal += 0.5
  }

  if ($text -match "(?i)(/sports/|/sport/|/football/|/soccer/|\bworld cup\b|\barsenal\b|\bnfl\b|\bnba\b|\bmlb\b|\bnhl\b|\bgolf\b|\btennis\b|\bplayer\b|\bcoach\b|\bfan debate\b)") {
    $noise += 10
    $reasons.Add("sports noise")
  }
  if ($text -match "(?i)(/entertainment/|\bpaul mccartney\b|\balbum\b|\bmusic\b|\bmovie\b|\bfilm\b|\btelevision\b|\btv\b|\bcomedy\b|\bcomedian\b|\bactor\b|\bactress\b|\bcelebrity\b|\binterview\b|\bspelling bee\b|\bnational spelling bee\b)") {
    $noise += 10
    $reasons.Add("entertainment noise")
  }
  if ($text -match "(?i)(/lifestyle/|/style/|\blifestyle\b|\bcruise ship\b|\bcruise\b|\btravel\b|\btourism\b|\bfashion\b|\bwellness\b|\bfitness\b|\bart auction\b|\bpainting auction\b|\blucian freud\b|\bbodybuilding\b|\bped\b|\bpeds\b|\bsteroid\b)") {
    $noise += 8
    $reasons.Add("lifestyle/travel noise")
  }
  if ($text -match "(?i)(/food/|/food-drink/|\bcheese\b|\brestaurant\b|\brecipe\b|\bcooking\b|\bchef\b|\bfood influencer\b)") {
    $noise += 6
    $reasons.Add("food noise")
  }
  if ($text -match "(?i)\b(influencer|tiktok|instagram|viral|social media personality|youtube star)\b") {
    $noise += 8
    $reasons.Add("influencer/viral noise")
  }
  if ($text -match "(?i)\b(human-interest|feel-good|heartwarming|wedding|relationship|family story|profile piece)\b") {
    $noise += 7
    $reasons.Add("human-interest noise")
  }
  if ($text -match "(?i)\b(apartment explosion|house explosion|minor explosion|local explosion|single-car crash|minor crash|local police|county sheriff)\b" -and $text -notmatch "(?i)\b(federal|national security|terror|terrorism|mass casualty|mass casualties|military|pipeline|chemical plant|infrastructure|critical infrastructure)\b") {
    $noise += 7
    $reasons.Add("isolated local incident noise")
  }
  if ($text -match "(?i)(cookie settings|privacy choices|subscription|sign in|skip to main content|publisher description|offers its audiences)") {
    $noise += 12
    $reasons.Add("boilerplate")
  }

  $score = [Math]::Round(($signal - $noise), 2)
  $reasonText = if ($reasons.Count -gt 0) { (@($reasons.ToArray()) | Select-Object -Unique) -join "; " } else { "general news signal" }

  [pscustomobject][ordered]@{
    score = $score
    signal = [Math]::Round($signal, 2)
    noise = [Math]::Round($noise, 2)
    reason = $reasonText
  }
}

function Add-NewsQualityColumns {
  param([object[]] $Rows)

  foreach ($row in $Rows) {
    $profile = Get-NewsQualityProfile -Row $row
    $row | Add-Member -NotePropertyName "news_quality_score" -NotePropertyValue ([string]$profile.score) -Force
    $row | Add-Member -NotePropertyName "news_quality_signal_score" -NotePropertyValue ([string]$profile.signal) -Force
    $row | Add-Member -NotePropertyName "news_quality_noise_score" -NotePropertyValue ([string]$profile.noise) -Force
    $row | Add-Member -NotePropertyName "news_quality_reason" -NotePropertyValue $profile.reason -Force
    $row | Add-Member -NotePropertyName "intelligence_relevance_score" -NotePropertyValue ([string]$profile.score) -Force
    $row | Add-Member -NotePropertyName "intelligence_relevance_reason" -NotePropertyValue $profile.reason -Force
  }

  return @($Rows)
}

# Remove low-value records before AI while preserving high-signal geopolitical/economic/security items.
function Apply-NewsQualityFilter {
  param(
    [object[]] $Rows,
    [double] $MinScore,
    [int] $MaxRecords
  )

  $scoredRows = @(Add-NewsQualityColumns -Rows $Rows)
  if ($DisableNewsQualityFilter) {
    return @($scoredRows)
  }

  $rankedRows = @(
    $scoredRows |
      Sort-Object `
        @{ Expression = { [double]$_.news_quality_score }; Descending = $true },
        @{ Expression = { if ($_.source_priority) { [int]$_.source_priority } else { 999 } } },
        @{ Expression = { if ($_.content_weight) { [double]$_.content_weight } else { 0 } }; Descending = $true },
        @{ Expression = { if ($_.text_length) { [int]$_.text_length } else { 0 } }; Descending = $true }
  )

  $kept = @($rankedRows | Where-Object { [double]$_.news_quality_score -ge $MinScore })
  if ($kept.Count -eq 0 -and $rankedRows.Count -gt 0) {
    $fallbackCount = [Math]::Min(10, $rankedRows.Count)
    $kept = @($rankedRows | Select-Object -First $fallbackCount)
    Write-Warning "News quality filter found no rows above score $MinScore; keeping the top $fallbackCount scored rows as a fallback."
  }

  if ($MaxRecords -gt 0 -and $kept.Count -gt $MaxRecords) {
    $kept = @($kept | Select-Object -First $MaxRecords)
  }

  return @($kept)
}

# Sort and cap retained records so quality beats raw quantity.
function Limit-CombinedRows {
  param(
    [object[]] $Rows,
    [int] $MaxCount
  )

  if ($MaxCount -le 0 -or $Rows.Count -le $MaxCount) {
    return @($Rows)
  }

  $groups = @(
    $Rows |
      Group-Object outlet |
      Sort-Object @{
        Expression = {
          $minPriority = ($_.Group | ForEach-Object {
              if ($_.source_priority) { [int]$_.source_priority } else { 999 }
            } | Measure-Object -Minimum).Minimum
          if ($null -eq $minPriority) { 999 } else { $minPriority }
        }
      }, Name
  )

  $groupQueues = @(
    foreach ($group in $groups) {
      [pscustomobject][ordered]@{
        name = $group.Name
        rows = @(
          $group.Group |
            Sort-Object `
              @{ Expression = { [double]($(if ($_.news_quality_score) { $_.news_quality_score } else { 0 })) }; Descending = $true },
              @{ Expression = { [double]($(if ($_.content_weight) { $_.content_weight } else { 0 })) }; Descending = $true },
              @{ Expression = { [int]($(if ($_.text_length) { $_.text_length } else { 0 })) }; Descending = $true }
        )
        index = 0
      }
    }
  )

  $selected = New-Object System.Collections.Generic.List[object]
  while ($selected.Count -lt $MaxCount) {
    $addedThisPass = $false
    foreach ($queue in $groupQueues) {
      if ($selected.Count -ge $MaxCount) {
        break
      }
      if ($queue.index -lt $queue.rows.Count) {
        $selected.Add($queue.rows[$queue.index])
        $queue.index++
        $addedThisPass = $true
      }
    }

    if (-not $addedThisPass) {
      break
    }
  }

  return @($selected.ToArray())
}

# Persist the pre-AI execution summary used for logs, debugging, and quality scoring.
function Write-PreAiSummary {
  param(
    [string] $Path,
    [string] $InputCsv,
    [string] $OutputJson,
    [string] $DebugCsv,
    [int] $RecordsLoaded = 0,
    [int] $RecordsRejected = 0,
    [int] $RecordsKept = 0,
    [int] $RecordsClustered = 0,
    [int] $RecordsSentToOllama = 0,
    [bool] $RanSuccessfully = $false,
    [AllowNull()][string] $ErrorMessage = $null
  )

  [pscustomobject][ordered]@{
    input_csv = $InputCsv
    records_loaded = $RecordsLoaded
    records_rejected = $RecordsRejected
    records_kept = $RecordsKept
    records_clustered = $RecordsClustered
    records_sent_to_ollama = $RecordsSentToOllama
    output_json = $OutputJson
    debug_csv = $DebugCsv
    ran_successfully = $RanSuccessfully
    error = $ErrorMessage
  } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $Path -Encoding UTF8
}
