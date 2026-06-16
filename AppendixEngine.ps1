<#
Appendix Engine

This module owns final appendix selection and rendering. It only renders evidence that
has already survived filtering, category confidence, narrative validation, and lane checks.
It may clean excerpts for presentation, but it must not promote rejected evidence.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
# Explain why an appendix record is useful using concrete topic/source signals.
function Get-AppendixReason {
  param(
    [string] $Outlet,
    [string] $AccessStatus,
    [string] $TopicText
  )

  $text = if ($TopicText) { $TopicText } else { "" }

  if ($text -match "(?i)\b(ceasefire|nuclear talks|nuclear deal|diplomatic talks|negotiation|peace talks)\b") {
    return "Ceasefire negotiation signal"
  }
  if ($text -match "(?i)\b(internet shutdown|internet blackout|censorship|vpn|connectivity|online suppression|digital crackdown)\b") {
    return "Internet suppression signal"
  }
  if ($text -match "(?i)\b(strategic petroleum reserve|oil reserve|fuel reserve|supply reserve)\b") {
    return "Oil reserve pressure"
  }
  if ($text -match "(?i)\b(mobilization|troop movement|warship|missile launch|proxy attack|airstrike|military posture)\b") {
    return "Regional military mobilization"
  }
  if ($text -match "(?i)\b(oil|crude|energy|opec|gas prices|fuel|petroleum|tanker|shipping lane|strait of hormuz|hormuz)\b" -and $text -match "(?i)\b(market|markets|volatility|price|prices|supply|reserve|shipping|tanker|opec|hormuz|gulf|sanction|sanctions)\b") {
    return "Energy market volatility"
  }
  if ($text -match "(?i)\b(sanction|sanctions|export control|asset freeze|economic penalty)\b") {
    return "Sanctions escalation"
  }
  if ($text -match "(?i)\b(iran|israel|gaza|hamas|houthi|red sea|ukraine|russia|china|kuwait|nato|pentagon|troops?|militia|proxy|idf|hezbollah|irgc|defense ministry|military)\b" -and $text -match "(?i)\b(missile|strike|airstrike|drone|warship|troop movement|mobilization|military posture|defense|readiness|attack|proxy attack|deterrence|combat|operation|operations)\b") {
    return "Military escalation signal"
  }
  if ($text -match "(?i)\b(gaza|humanitarian|aid access|unrest|famine|displacement|civilian casualties|refugee)\b") {
    return "Humanitarian unrest"
  }
  if ($text -match "(?i)\b(ebola|outbreak|epidemic|pandemic|infectious disease|virus|disease spread|hemorrhagic fever|measles)\b" -and $text -match "(?i)\b(public health|health ministry|cdc|who\b|cases|infections|deaths|hospital|quarantine|regional spread|warning|alert)\b") {
    return "Epidemic warning"
  }
  if ($text -match "(?i)\b(nato|alliance|troop deployment|military alignment|defense pact|joint exercise|security alliance)\b") {
    return "NATO alignment shift"
  }
  if ($text -match "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|injunction|federal authority|legal challenge|appeals court)\b" -and $text -match "(?i)\b(congress|senate|house|election|redistricting|voting rights|immigration|deportation|policy|administration|federal|state|government|justice department)\b") {
    return "Judicial/political conflict"
  }
  if ($text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|removal flight)\b") {
    return "Immigration enforcement pressure"
  }
  if ($text -match "(?i)\b(election|primary|runoff|campaign|paxton|cornyn|trump-backed|maga|party realignment)\b") {
    return "Electoral power shift"
  }
  if ($text -match "(?i)\b(inflation|recession|market|stocks|fed|tariff|budget|spending|trade|jobs)\b") {
    return "Economic pressure signal"
  }

  if ($Outlet -match "(?i)financial times|bloomberg|wall street journal|wsj|yahoo finance" -and $AccessStatus -eq "metadata_only") {
    return "Financial metadata signal"
  }
  if ($Outlet -match "(?i)axios" -and $AccessStatus -eq "metadata_only") {
    return "Policy metadata signal"
  }
  if ($AccessStatus -eq "metadata_only") {
    return "Metadata/snippet signal"
  }

  return "Filtered source signal"
}

function Test-IsStaleNarrativeAppendixReason {
  param([AllowNull()][string] $Reason)

  if ([string]::IsNullOrWhiteSpace($Reason)) {
    return $true
  }

  $normalized = ([regex]::Replace(([string]$Reason).Trim().TrimEnd("."), "[^a-z0-9]+", " ")).Trim().ToLowerInvariant()
  if ([string]::IsNullOrWhiteSpace($normalized)) {
    return $true
  }

  $staleLabels = @(
    "consumer spending and retail outlook",
    "consumer spending and retail economy",
    "economic policy and markets",
    "regional military escalation",
    "general news",
    "miscellaneous developments",
    "various stories"
  )
  if ($staleLabels -contains $normalized) {
    return $true
  }

  return ($normalized -match "\b(narrative|cluster|story bucket|topic bucket)\b")
}

# Select appendix-eligible records from final AI-ready evidence and narrative state.
function Get-ValidatedAppendixRows {
  param([AllowNull()][object] $AnalysisJson)

  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $rows = New-Object System.Collections.Generic.List[object]
  $seen = @{}

  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
    foreach ($support in @(Get-ObjectValue -Object $story -Name "supporting_articles")) {
      $title = Get-RecordDisplayTitle -Record $support
      if ([string]::IsNullOrWhiteSpace($title)) { continue }
      $key = Get-NormalizedRecordTitleKey -Title $title
      if (-not $key -or $seen.ContainsKey($key)) { continue }

      $matched = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title $title
      $validation = Get-SupportingArticleValidation -Narrative $story -Support $support -MatchedRecord $matched
      if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }

      $categoryValidation = if ($matched) { Get-CategoryValidationResult -Record $matched } else { $null }
      if ($categoryValidation -and [bool](Get-ObjectValue -Object $categoryValidation -Name "excluded_true_false")) { continue }

      $cleanExcerpt = [string](Get-ObjectValue -Object $validation -Name "cleaned_excerpt")
      if ([string]::IsNullOrWhiteSpace($cleanExcerpt)) { continue }

      $outlet = Get-RecordDisplaySource -Record $support
      if (-not $outlet -and $matched) { $outlet = Get-RecordDisplaySource -Record $matched }
      $accessStatus = [string](Get-ObjectValue -Object $support -Name "access_status")
      if (-not $accessStatus -and $matched) { $accessStatus = [string](Get-ObjectValue -Object $matched -Name "access_status") }
      $sourceRole = [string](Get-ObjectValue -Object $support -Name "source_role")
      if (-not $sourceRole -and $matched) { $sourceRole = [string](Get-ObjectValue -Object $matched -Name "source_role") }
      $articleCategory = if ($categoryValidation) { [string](Get-ObjectValue -Object $categoryValidation -Name "final_category") } else { "" }
      if (-not $articleCategory -and $matched) { $articleCategory = [string](Get-ObjectValue -Object $matched -Name "article_category") }
      $relevance = if ($matched) { Get-RecordRelevanceNumber -Record $matched } else { Get-ObjectNumber -Object $validation -Names @("relevance_score") }
      $link = Get-ObjectValue -Object $support -Name "link"
      if (-not $link -and $matched) { $link = Get-ObjectValue -Object $matched -Name "url" }

      $rows.Add([pscustomobject][ordered]@{
          title = $title
          headline = $title
          outlet = $outlet
          source = $outlet
          access_status = $accessStatus
          source_role = $sourceRole
          source_category = Get-ObjectValue -Object $support -Name "source_category"
          article_category = $articleCategory
          article_category_confidence = if ($categoryValidation) { Get-ObjectValue -Object $categoryValidation -Name "category_confidence" } else { Get-ObjectValue -Object $matched -Name "article_category_confidence" }
          relevance_score = $relevance
          published_at = Get-ObjectValue -Object $support -Name "published_at"
          link = $link
          url = $link
          description = $cleanExcerpt
          excerpt = $cleanExcerpt
          article_text = $cleanExcerpt
          inclusion_reason = Get-AppendixReason -Outlet $outlet -AccessStatus $accessStatus -TopicText (($title, $cleanExcerpt, $articleCategory) -join " ")
          used_in_narrative = $true
          included_in_appendix = $true
          exclude_from_narrative = $false
          cluster_reject_reason = ""
        })
      $seen[$key] = $true
    }
  }

  return @($rows.ToArray())
}

# Render a compact appendix from already-approved evidence records.
function Add-CompactAppendix {
  param(
    [string] $Path,
    [object[]] $Rows,
    [int] $ExcerptChars,
    [int] $MaxRecords = 20
  )

  if ($Rows.Count -eq 0) { return }

  $lines = [System.Collections.Generic.List[string]]::new()
  foreach ($line in @("", "---", "", "# 10. Appendix", "")) { $lines.Add($line) }

  $index = 1
  $falsePattern = "(?i)^(false|0|no)$"
  $boilerplateRegex = "(?i)(fox news channel offers|newsletter signup|subscribe to continue|cookie settings|enable javascript|contributed reporting|contributed to this report|is\s+[^.]{0,90}nbc news['']?\s+senior white house correspondent|is nbc news.?s senior white house correspondent|is\s+(?:a|an|the)?\s*[^.]{0,90}\b(correspondent|reporter|editor|producer|writer)\b\s+(for|at|with)\s+(nbc news|cnn|fox news|ap|the associated press|bbc news|reuters)|platforms editor for nbc news|asia digital editor for nbc news|breaking news reporter for nbc news)"
  foreach ($row in $Rows) {
    if ($MaxRecords -gt 0 -and $index -gt $MaxRecords) { break }
    if (Test-IsNprRecord -Row $row) { continue }
    if ((Get-RowValue -Row $row -Name "kept_or_rejected") -match "(?i)rejected") { continue }
    if ((Get-RowValue -Row $row -Name "used_for_analysis") -match $falsePattern) { continue }
    if ((Get-RowValue -Row $row -Name "used_in_narrative") -match $falsePattern) { continue }
    if ((Get-RowValue -Row $row -Name "included_in_appendix") -match $falsePattern) { continue }
    if ((Get-RowValue -Row $row -Name "exclude_from_narrative") -match "(?i)^(true|1|yes)$") { continue }
    if (Get-RowValue -Row $row -Name "cluster_reject_reason") { continue }

    $outlet = Get-FirstRowValue -Row $row -Names @("outlet", "source", "canonical_outlet")
    $title = Get-FirstRowValue -Row $row -Names @("title", "headline")
    if (-not $title) { $title = "Untitled source record" }
    if (Test-PromotionMetadataLeakageTitle -Title $title) { continue }

    $accessStatus = Get-RowValue -Row $row -Name "access_status"
    $sourceRole = Get-RowValue -Row $row -Name "source_role"
    $sourceCategory = Get-RowValue -Row $row -Name "source_category"
    $articleCategory = Get-RowValue -Row $row -Name "article_category"
    if ($articleCategory -match "(?i)^Low-confidence miscellaneous article$") { continue }

    $categoryConfidence = Get-FirstRowValue -Row $row -Names @("article_category_confidence", "category_confidence")
    if ($categoryConfidence) { try { if ([double]$categoryConfidence -lt 70) { continue } } catch {} }

    $relevanceScore = Get-FirstRowValue -Row $row -Names @("relevance_score", "intelligence_relevance_score", "news_quality_score")
    $published = Get-RowValue -Row $row -Name "published_at"
    $link = Get-FirstRowValue -Row $row -Names @("link", "url")
    $description = Get-FirstRowValue -Row $row -Names @("description", "excerpt")
    $articleText = Get-FirstRowValue -Row $row -Names @("article_text", "text")
    $excerpt = if ($description) { $description } else { $articleText }
    $cleanExcerpt = Get-CleanEvidenceExcerpt -Title $title -Description $description -ArticleText $articleText -Excerpt $excerpt -MaxChars $ExcerptChars
    if ([bool]$cleanExcerpt.boilerplate_remaining -or [string]::IsNullOrWhiteSpace([string]$cleanExcerpt.cleaned_excerpt)) { continue }

    $excerpt = [string]$cleanExcerpt.cleaned_excerpt
    if ($excerpt -and $excerpt -match $boilerplateRegex) { $excerpt = if ($articleText -and $articleText -notmatch $boilerplateRegex) { $articleText } else { $description } }
    if (($title, $description, $articleText, $excerpt) -join " " -match $boilerplateRegex -and (-not $excerpt -or $excerpt -match $boilerplateRegex)) { continue }

    $computedWhyIncluded = Get-AppendixReason -Outlet $outlet -AccessStatus $accessStatus -TopicText (($title, $description, $articleText, $articleCategory) -join " ")
    $whyIncluded = Get-RowValue -Row $row -Name "inclusion_reason"
    if ((Test-IsStaleNarrativeAppendixReason -Reason $whyIncluded) -or ($whyIncluded -match "(?i)^consumer spending and retail outlook\.?$")) { $whyIncluded = $computedWhyIncluded }

    $lines.Add("## $title"); $lines.Add("")
    foreach ($entry in @(
        @("Outlet", $outlet),
        @("Access", $(if ($accessStatus) { ConvertTo-DisplayValue -Value $accessStatus })),
        @("Role", $(if ($sourceRole) { ConvertTo-DisplayValue -Value $sourceRole })),
        @("Category", $(if ($articleCategory) { $articleCategory } elseif ($sourceCategory) { ConvertTo-DisplayValue -Value $sourceCategory })),
        @("Relevance Score", $relevanceScore),
        @("Published", $published)
      )) {
      if ($entry[1]) { $lines.Add("- $($entry[0]): $($entry[1])") }
    }
    $lines.Add("- Why Included: $whyIncluded")
    if ($link) { $lines.Add("- Link: $link") }
    if ($excerpt) { $lines.Add("- Excerpt: $excerpt") }
    $lines.Add("")
    $index++
  }

  Add-Content -LiteralPath $Path -Value ($lines -join "`n") -Encoding UTF8
}
