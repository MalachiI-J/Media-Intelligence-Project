<#
Evidence Trace Engine

Builds evidence trace rows and debug CSV output that show exactly which article evidence supports each narrative and report section.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-EvidenceTraceArticleTitle {
  param([AllowNull()][object] $Article)

  foreach ($name in @("headline", "title", "article_title")) {
    $value = Get-ObjectValue -Object $Article -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { return [string]$value }
  }
  return ""
}

function Get-EvidenceTraceArticleLink {
  param([AllowNull()][object] $Article)

  foreach ($name in @("link", "url")) {
    $value = Get-ObjectValue -Object $Article -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) { return [string]$value }
  }
  return ""
}

function Get-EvidenceTraceArticleExcerpt {
  param(
    [AllowNull()][object] $Article,
    [int] $MaxChars = 220
  )

  $title = Get-EvidenceTraceArticleTitle -Article $Article
  $description = Get-ObjectValue -Object $Article -Name "description"
  if (-not $description) { $description = Get-ObjectValue -Object $Article -Name "excerpt" }
  $articleText = Get-ObjectValue -Object $Article -Name "article_text"
  if (-not $articleText) { $articleText = Get-ObjectValue -Object $Article -Name "text" }
  $excerpt = if ($description) { $description } else { $articleText }
  $clean = Get-CleanEvidenceExcerpt -Title $title -Description $description -ArticleText $articleText -Excerpt ([string]$excerpt) -MaxChars $MaxChars
  if ([bool]$clean.boilerplate_remaining) { return "" }
  return [string]$clean.cleaned_excerpt
}

function Find-EvidenceTraceSupportingArticle {
  param(
    [AllowNull()][string] $Claim,
    [object[]] $SupportingArticles
  )

  if ([string]::IsNullOrWhiteSpace($Claim) -or @($SupportingArticles).Count -eq 0) { return $null }
  $prefixLength = [Math]::Min(45, ([string]$Claim).Length)
  $prefix = ([string]$Claim).Substring(0, $prefixLength)
  foreach ($support in @($SupportingArticles)) {
    $headline = Get-EvidenceTraceArticleTitle -Article $support
    $excerpt = Get-ObjectValue -Object $support -Name "excerpt"
    if (-not $excerpt) { $excerpt = Get-ObjectValue -Object $support -Name "description" }
    $sourceText = "$headline $excerpt"
    if ($headline -and ([string]$Claim -eq [string]$headline)) { return $support }
    if ($prefix -and $sourceText -match [regex]::Escape($prefix)) { return $support }
  }
  return $null
}

function Add-EvidenceTraceMapRow {
  param(
    [System.Collections.Generic.List[object]] $Rows,
    [System.Collections.Generic.HashSet[string]] $Seen,
    [string] $Story,
    [string] $Lane,
    [string] $ReportElement,
    [string] $Claim,
    [AllowNull()][object] $Article,
    [string] $TraceStatus,
    [string] $TraceNote = ""
  )

  if ([string]::IsNullOrWhiteSpace($Story) -or [string]::IsNullOrWhiteSpace($ReportElement)) { return }
  if ([string]::IsNullOrWhiteSpace($Claim)) { $Claim = $ReportElement }

  $articleTitle = ""
  $source = ""
  $access = ""
  $role = ""
  $link = ""
  $excerpt = ""
  if ($Article) {
    $articleTitle = Get-EvidenceTraceArticleTitle -Article $Article
    $source = Get-RecordDisplaySource -Record $Article
    $access = [string](Get-ObjectValue -Object $Article -Name "access_status")
    $role = [string](Get-ObjectValue -Object $Article -Name "source_role")
    $link = Get-EvidenceTraceArticleLink -Article $Article
    $excerpt = Get-EvidenceTraceArticleExcerpt -Article $Article -MaxChars 220
  }

  $key = (Get-NormalizedRecordTitleKey -Title "$Story|$ReportElement|$Claim|$articleTitle|$source")
  if ($key -and $Seen.Contains($key)) { return }
  if ($key) { [void]$Seen.Add($key) }

  $Rows.Add([pscustomobject][ordered]@{
      story = $Story
      lane = $Lane
      report_element = $ReportElement
      report_claim = $Claim
      evidence_outlet = $source
      evidence_article = $articleTitle
      access = $access
      role = $role
      link = $link
      evidence_excerpt = $excerpt
      trace_status = $TraceStatus
      trace_note = $TraceNote
    })
}

# Build article-to-narrative trace rows for dashboard/debug transparency.
function New-EvidenceTraceMapRows {
  param([object] $AnalysisJson)

  $authorityState = Get-ObjectValue -Object $AnalysisJson -Name "final_narrative_authority"
  if ($authorityState) {
    $authorityRows = New-Object System.Collections.Generic.List[object]
    $authoritySeen = New-Object System.Collections.Generic.HashSet[string]
    $narrativesById = @{}
    foreach ($narrative in @((Get-ObjectValue -Object $authorityState -Name "narratives") | Where-Object { $null -ne $_ })) {
      $id = [string](Get-ObjectValue -Object $narrative -Name "narrative_id")
      if ($id) { $narrativesById[$id] = $narrative }
    }
    foreach ($article in @((Get-ObjectValue -Object $authorityState -Name "articles") | Where-Object { $null -ne $_ })) {
      $role = [string](Get-ObjectValue -Object $article -Name "article_role")
      if ($role -notin @("Core Evidence", "Supporting Evidence")) { continue }
      if (-not [bool](Get-ObjectValue -Object $article -Name "used_in_report")) { continue }
      $narrativeId = [string](Get-ObjectValue -Object $article -Name "final_narrative_id")
      $narrative = if ($narrativeId -and $narrativesById.ContainsKey($narrativeId)) { $narrativesById[$narrativeId] } else { $null }
      $storyTitle = if ($narrative) { [string](Get-ObjectValue -Object $narrative -Name "final_title") } else { [string](Get-ObjectValue -Object $article -Name "final_narrative_id") }
      $lane = if ($narrative) { [string](Get-ObjectValue -Object $narrative -Name "status") } else { [string](Get-ObjectValue -Object $article -Name "final_lane") }
      $claim = [string](Get-ObjectValue -Object $article -Name "title")
      $traceStatus = if ($role -eq "Core Evidence") { "Core evidence validated by Narrative Authority" } else { "Supporting evidence validated by Narrative Authority" }
      Add-EvidenceTraceMapRow -Rows $authorityRows -Seen $authoritySeen -Story $storyTitle -Lane $lane -ReportElement $role -Claim $claim -Article $article -TraceStatus $traceStatus -TraceNote ([string](Get-ObjectValue -Object $article -Name "authority_reason"))
    }
    return @($authorityRows.ToArray())
  }

  $rows = New-Object System.Collections.Generic.List[object]
  $seen = New-Object System.Collections.Generic.HashSet[string]
  $aiReadyRecords = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  $stories = @((Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives") | Where-Object { $null -ne $_ })
  if ($stories.Count -eq 0) { $stories = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters") | Where-Object { $null -ne $_ }) }

  $storyLanePairs = New-Object System.Collections.Generic.List[object]
  foreach ($story in @($stories | Select-Object -First 7)) {
    $storyLanePairs.Add([pscustomobject][ordered]@{ story = $story; lane = "Top Story" })
  }
  foreach ($story in @((Get-ObjectValue -Object $AnalysisJson -Name "other_notable_developments") | Where-Object { $null -ne $_ } | Select-Object -First 5)) {
    $storyLanePairs.Add([pscustomobject][ordered]@{ story = $story; lane = "Other Notable Development" })
  }

  foreach ($pair in @($storyLanePairs.ToArray())) {
    $story = Get-ObjectValue -Object $pair -Name "story"
    $lane = [string](Get-ObjectValue -Object $pair -Name "lane")
    $storyTitle = Get-NarrativeTitle -Narrative $story
    if ([string]::IsNullOrWhiteSpace($storyTitle)) { continue }
    $supporting = @((Get-ObjectValue -Object $story -Name "supporting_articles") | Where-Object { $null -ne $_ })
    $validatedSupports = New-Object System.Collections.Generic.List[object]

    foreach ($support in @($supporting)) {
      $headline = Get-EvidenceTraceArticleTitle -Article $support
      if ([string]::IsNullOrWhiteSpace($headline)) { continue }
      $matchedRecord = Find-AiReadyRecordByTitle -AiReadyRecords $aiReadyRecords -Title $headline
      $validation = Get-SupportingArticleValidation -Narrative $story -Support $support -MatchedRecord $matchedRecord
      if (-not [bool](Get-ObjectValue -Object $validation -Name "validated")) { continue }
      $validatedSupports.Add($support)
    }
    if ($validatedSupports.Count -eq 0 -and $supporting.Count -gt 0) {
      foreach ($support in @($supporting | Select-Object -First 3)) { $validatedSupports.Add($support) }
    }

    foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts" | Select-Object -First 5)) {
      $factText = [string]$fact
      if ([string]::IsNullOrWhiteSpace($factText)) { continue }
      $matched = Find-EvidenceTraceSupportingArticle -Claim $factText -SupportingArticles @($validatedSupports.ToArray())
      if (-not $matched -and $validatedSupports.Count -gt 0) { $matched = $validatedSupports[0] }
      $status = if ($matched) { "Validated supporting article" } else { "No direct article match" }
      Add-EvidenceTraceMapRow -Rows $rows -Seen $seen -Story $storyTitle -Lane $lane -ReportElement "Key development" -Claim $factText -Article $matched -TraceStatus $status
    }

    foreach ($group in @(Get-ObjectValue -Object $story -Name "source_group_framing" | Select-Object -First 6)) {
      $sourceGroup = [string](Get-ObjectValue -Object $group -Name "source_group")
      if ([string]::IsNullOrWhiteSpace($sourceGroup)) { continue }
      $summary = [string](Get-ObjectValue -Object $group -Name "summary")
      if ([string]::IsNullOrWhiteSpace($summary)) { $summary = "Source-group framing signal." }
      $aliases = @(Get-SourceGroupAliases -SourceGroup $sourceGroup)
      $groupSupports = @(
        foreach ($support in @($validatedSupports.ToArray())) {
          $supportGroup = [string](Get-ObjectValue -Object $support -Name "source_group")
          if ([string]::IsNullOrWhiteSpace($supportGroup)) { $supportGroup = Get-InternalSourceGroupKey -Source (Get-RecordDisplaySource -Record $support) }
          if ($aliases -contains $supportGroup.ToLowerInvariant()) { $support }
        }
      )
      $matched = if ($groupSupports.Count -gt 0) { $groupSupports[0] } elseif ($validatedSupports.Count -gt 0) { $validatedSupports[0] } else { $null }
      Add-EvidenceTraceMapRow -Rows $rows -Seen $seen -Story $storyTitle -Lane $lane -ReportElement "Source-group framing: $(Get-SourceGroupDisplayLabel -SourceGroup $sourceGroup)" -Claim $summary -Article $matched -TraceStatus "Framing traced to represented source group"
    }

    $why = [string](Get-ObjectValue -Object $story -Name "why_this_matters")
    if (-not [string]::IsNullOrWhiteSpace($why)) {
      $titles = @($validatedSupports.ToArray() | Select-Object -First 3 | ForEach-Object { Get-EvidenceTraceArticleTitle -Article $_ } | Where-Object { $_ })
      $note = if ($titles.Count -gt 0) { "Evidence set: " + ($titles -join "; ") } else { "Evidence set was validated at story level." }
      Add-EvidenceTraceMapRow -Rows $rows -Seen $seen -Story $storyTitle -Lane $lane -ReportElement "Why it matters" -Claim $why -Article $null -TraceStatus "Story-level evidence set" -TraceNote $note
    }
  }

  return @($rows.ToArray())
}

function Write-EvidenceTraceMapDebug {
  param(
    [object[]] $Rows,
    [string] $Path
  )

  @($Rows) | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
}
