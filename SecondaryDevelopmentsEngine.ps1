<#
Secondary Developments Engine

This module renders monitored developments that are useful but do not meet Top Story
evidence gates. It keeps secondary, emerging, watchlist, and near-miss material visible
without weakening the stricter top-story promotion rules.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-SecondaryDevelopmentKey {
  param([AllowNull()][string] $Value)

  if ([string]::IsNullOrWhiteSpace($Value)) { return "" }
  $key = Get-NormalizedRecordTitleKey -Title $Value
  if ([string]::IsNullOrWhiteSpace($key)) { $key = Get-NormalizedClassificationLabel -Category $Value }
  return $key
}

function Get-SecondaryDevelopmentSources {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null
  )

  return @(@(
      foreach ($row in @($Rows | Where-Object { $null -ne $_ })) {
        $source = [string](Get-ObjectValue -Object $row -Name "source")
        if (-not [string]::IsNullOrWhiteSpace($source)) { $source.Trim() }
      }
      foreach ($source in @(([string](Get-ObjectValue -Object $CandidateRow -Name "Sources")) -split ",")) {
        if (-not [string]::IsNullOrWhiteSpace($source)) { $source.Trim() }
      }
      $directSource = [string](Get-ObjectValue -Object $CandidateRow -Name "source")
      if (-not [string]::IsNullOrWhiteSpace($directSource)) { $directSource.Trim() }
    ) | Where-Object { $_ } | Select-Object -Unique)
}

# Find final evidence rows that support a monitored secondary development.
function Get-SecondaryDevelopmentEvidenceRows {
  param(
    [object[]] $EvidenceRows = @(),
    [AllowNull()][string] $Candidate = "",
    [switch] $SortByScore
  )

  $candidateKey = Get-SecondaryDevelopmentKey $Candidate
  if ([string]::IsNullOrWhiteSpace($candidateKey)) { return @() }
  $matches = @($EvidenceRows | Where-Object {
      $rowCandidate = [string](Get-ObjectValue -Object $_ -Name "candidate_narrative")
      $rowCandidate -eq $Candidate -or (Get-SecondaryDevelopmentKey $rowCandidate) -eq $candidateKey
    })
  if ($SortByScore) {
    return @($matches | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true })
  }
  return @($matches)
}

function Get-SecondaryDevelopmentSignals {
  param(
    [object[]] $Signals = @(),
    [AllowNull()][string] $Candidate = ""
  )

  $candidateKey = Get-SecondaryDevelopmentKey $Candidate
  if ([string]::IsNullOrWhiteSpace($candidateKey)) { return @() }
  return @($Signals | Where-Object {
      $candidateGroup = [string](Get-ObjectValue -Object $_ -Name "candidate_group")
      $candidateGroup -eq $Candidate -or (Get-SecondaryDevelopmentKey $candidateGroup) -eq $candidateKey
    })
}

function Get-SecondaryDevelopmentEvidenceLabel {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [AllowNull()][string] $Lane = ""
  )

  $rows = @($Rows | Where-Object { $null -ne $_ })
  $articleCount = $rows.Count
  if ($articleCount -eq 0 -and $CandidateRow) { $articleCount = [int](Get-ObjectNumber -Object $CandidateRow -Names @("Articles")) }
  $sources = @(Get-SecondaryDevelopmentSources -Rows @($rows) -CandidateRow $CandidateRow)
  $metadataOnlyCount = @($rows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "access_status") -match "(?i)metadata_only|headline|blocked" }).Count
  if ($articleCount -gt 0 -and $metadataOnlyCount -ge $articleCount) { return "Metadata-only" }
  if ($sources.Count -ge 2) { return "Multi-source" }
  if ($sources.Count -eq 1) { return "Single-source" }
  return "Needs corroboration"
}

function Get-SecondaryDevelopmentSourceText {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [int] $Limit = 3
  )

  $sources = @(Get-SecondaryDevelopmentSources -Rows @($Rows) -CandidateRow $CandidateRow)
  if ($sources.Count -eq 0) { return "source signal" }
  $shown = @($sources | Select-Object -First $Limit)
  $extra = $sources.Count - $shown.Count
  if ($extra -gt 0) { return "$($shown -join ', ') +$extra" }
  return ($shown -join ", ")
}

function Get-SecondaryDevelopmentDetailText {
  param(
    [object[]] $Rows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [AllowNull()][object] $Signal = $null,
    [AllowNull()][string] $Lane = ""
  )

  $rows = @($Rows | Where-Object { $null -ne $_ })
  $firstRow = if ($rows.Count -gt 0) { $rows[0] } else { $null }
  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($value in @(
      (Get-ObjectValue -Object $Signal -Name "why_it_may_matter"),
      (Get-ObjectValue -Object $firstRow -Name "evidence_lane_reason"),
      (Get-ObjectValue -Object $CandidateRow -Name "Reason"),
      (Get-ObjectValue -Object $CandidateRow -Name "Missing Requirement"),
      (Get-ObjectValue -Object $Signal -Name "needed_for_promotion"),
      (Get-ObjectValue -Object $CandidateRow -Name "Recommended Action")
    )) {
    $part = [string]$value
    if (-not [string]::IsNullOrWhiteSpace($part) -and -not $parts.Contains($part)) { $parts.Add($part.Trim()) }
  }
  $headline = [string](Get-ObjectValue -Object $firstRow -Name "article_title")
  if (-not [string]::IsNullOrWhiteSpace($headline) -and -not (Test-PromotionMetadataLeakageTitle -Title $headline)) {
    $parts.Insert(0, "Key signal: $headline")
  }
  if ($parts.Count -eq 0) {
    $laneText = Normalize-NarrativeLane $Lane
    if ($laneText -eq "Other Notable Development" -or $laneText -eq "Supporting Narrative") { $parts.Add("Validated secondary narrative evidence below the top-story bar.") }
    elseif ($laneText -eq "Emerging Signal") { $parts.Add("Retained as a monitored signal pending additional corroboration.") }
    else { $parts.Add("Useful retained evidence, but not strong enough for the Top Story lane.") }
  }
  return (Format-ReportText -Text (($parts.ToArray() | Select-Object -First 2) -join " ") -MaxChars 360)
}

# Add one concise report bullet explaining why a secondary item remains worth watching.
function Add-SecondaryDevelopmentMarkdownLine {
  param(
    [System.Collections.Generic.List[string]] $Lines,
    [string] $Candidate,
    [string] $Lane,
    [object[]] $EvidenceRows = @(),
    [AllowNull()][object] $CandidateRow = $null,
    [AllowNull()][object] $Signal = $null
  )

  $label = Get-SecondaryDevelopmentEvidenceLabel -Rows @($EvidenceRows) -CandidateRow $CandidateRow -Lane $Lane
  $sourceText = Get-SecondaryDevelopmentSourceText -Rows @($EvidenceRows) -CandidateRow $CandidateRow
  $detail = Get-SecondaryDevelopmentDetailText -Rows @($EvidenceRows) -CandidateRow $CandidateRow -Signal $Signal -Lane $Lane
  $Lines.Add("- **$Candidate** ($Lane, $label): $sourceText - $detail")
}

# Build the secondary-developments section from promoted watchlist and emerging-signal state.
function New-SecondaryDevelopmentsMarkdown {
  param(
    [object] $AnalysisJson,
    [object[]] $ArticleDispositionRows = @()
  )

  $articleRows = @($ArticleDispositionRows | Where-Object { $null -ne $_ })
  $evidenceRows = @((Get-ObjectValue -Object $AnalysisJson -Name "evidence_utilization_rows") | Where-Object { $null -ne $_ })
  if ($evidenceRows.Count -eq 0) {
    $evidenceRows = @(Get-EvidenceUtilizationRows -AnalysisJson $AnalysisJson -ArticleDispositionRows $articleRows)
  }
  $evidenceRows = @($evidenceRows | Where-Object {
      $lane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $_ -Name "final_lane"))
      $category = [string](Get-ObjectValue -Object $_ -Name "category")
      $title = [string](Get-ObjectValue -Object $_ -Name "article_title")
      $lane -in @("Other Notable Development", "Supporting Narrative", "Supporting Evidence", "Emerging Signal", "Near-Miss", "Orphan Monitoring", "Watchlist") -and
      $category -notmatch "(?i)low-confidence|miscellaneous" -and
      -not (Test-PromotionMetadataLeakageTitle -Title $title)
    })

  $emergingSignals = @((Get-ObjectValue -Object $AnalysisJson -Name "emerging_signals") | Where-Object { $null -ne $_ })
  if ($emergingSignals.Count -eq 0) {
    $summary = Get-ObjectValue -Object $AnalysisJson -Name "narrative_integrity"
    if ($summary) { $emergingSignals = @((Get-ObjectValue -Object $summary -Name "emerging_signals") | Where-Object { $null -ne $_ }) }
  }
  $candidateRows = @((Get-ObjectValue -Object $AnalysisJson -Name "narrative_candidates") | Where-Object { $null -ne $_ })
  $candidateRows = @($candidateRows | Where-Object {
      $status = [string](Get-ObjectValue -Object $_ -Name "Status")
      $score = [double](Get-ObjectNumber -Object $_ -Names @("Promotion Score"))
      $avgScore = [double](Get-ObjectNumber -Object $_ -Names @("Avg Score"))
      $status -notmatch "^Rejected" -and ($status -match "^Promoted" -or $score -ge 40 -or $avgScore -ge 30)
    } | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("Promotion Score")) }; Descending = $true })

  $maxDevelopments = 8
  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# 3. Secondary Developments Worth Monitoring")
  $lines.Add("")
  $seen = @{}
  $visibleDevelopmentCount = 0

  foreach ($candidateRow in @($candidateRows)) {
    if ($visibleDevelopmentCount -ge $maxDevelopments) { break }
    $candidate = [string](Get-ObjectValue -Object $candidateRow -Name "Candidate Narrative")
    $candidateKey = Get-SecondaryDevelopmentKey $candidate
    if ([string]::IsNullOrWhiteSpace($candidateKey) -or $seen.ContainsKey($candidateKey)) { continue }
    $matchingEvidenceRows = @(Get-SecondaryDevelopmentEvidenceRows -EvidenceRows @($evidenceRows) -Candidate $candidate -SortByScore)
    $matchingSignals = @(Get-SecondaryDevelopmentSignals -Signals @($emergingSignals) -Candidate $candidate)
    $status = [string](Get-ObjectValue -Object $candidateRow -Name "Status")
    if ($matchingEvidenceRows.Count -eq 0 -and $matchingSignals.Count -eq 0 -and $status -notmatch "^Promoted") { continue }

    $lane = if ($status -match "Other Notable") { "Supporting Narrative" } elseif ($status -match "Emerging") { "Emerging Signal" } elseif ($matchingEvidenceRows.Count -gt 0) { Normalize-NarrativeLane ([string](Get-ObjectValue -Object $matchingEvidenceRows[0] -Name "final_lane")) } else { "Watchlist" }
    $seen[$candidateKey] = $true
    $visibleDevelopmentCount++
    Add-SecondaryDevelopmentMarkdownLine -Lines $lines -Candidate $candidate -Lane $lane -EvidenceRows @($matchingEvidenceRows) -CandidateRow $candidateRow -Signal $(if ($matchingSignals.Count -gt 0) { $matchingSignals[0] } else { $null })
  }

  foreach ($signal in @($emergingSignals)) {
    if ($visibleDevelopmentCount -ge $maxDevelopments) { break }
    $candidate = [string](Get-ObjectValue -Object $signal -Name "candidate_group")
    if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $signal -Name "category") }
    if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $signal -Name "title") }
    $candidateKey = Get-SecondaryDevelopmentKey $candidate
    if ([string]::IsNullOrWhiteSpace($candidateKey) -or $seen.ContainsKey($candidateKey)) { continue }
    $matchingEvidenceRows = @(Get-SecondaryDevelopmentEvidenceRows -EvidenceRows @($evidenceRows) -Candidate $candidate)
    $seen[$candidateKey] = $true
    $visibleDevelopmentCount++
    Add-SecondaryDevelopmentMarkdownLine -Lines $lines -Candidate $candidate -Lane "Emerging Signal" -EvidenceRows @($matchingEvidenceRows) -CandidateRow $signal -Signal $signal
  }

  foreach ($row in @($evidenceRows | Sort-Object @{ Expression = { [double](Get-ObjectNumber -Object $_ -Names @("relevance_score")) }; Descending = $true })) {
    if ($visibleDevelopmentCount -ge $maxDevelopments) { break }
    $candidate = [string](Get-ObjectValue -Object $row -Name "candidate_narrative")
    if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $row -Name "article_title") }
    $candidateKey = Get-SecondaryDevelopmentKey $candidate
    if ([string]::IsNullOrWhiteSpace($candidateKey) -or $seen.ContainsKey($candidateKey)) { continue }
    $lane = Normalize-NarrativeLane ([string](Get-ObjectValue -Object $row -Name "final_lane"))
    if ([string]::IsNullOrWhiteSpace($lane)) { $lane = "Monitoring" }
    $matchingEvidenceRows = @(Get-SecondaryDevelopmentEvidenceRows -EvidenceRows @($evidenceRows) -Candidate $candidate)
    $seen[$candidateKey] = $true
    $visibleDevelopmentCount++
    Add-SecondaryDevelopmentMarkdownLine -Lines $lines -Candidate $candidate -Lane $lane -EvidenceRows @($matchingEvidenceRows)
  }

  if ($visibleDevelopmentCount -eq 0) {
    $lines.Add("No secondary developments passed monitoring gates today.")
  }

  return ($lines.ToArray() -join "`n")
}
