<#
Historical Behavior Engine

Builds daily-change, source-behavior, historical baseline, framing-deviation, source-similarity, and report context helpers from NewsArchive and behavior_output data.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-CoverageCell {
  param(
    [object] $DensityItem,
    [string[]] $SourceNames
  )

  if ($SourceNames.Count -eq 1) {
    $direct = Get-ObjectValue -Object $DensityItem -Name $SourceNames[0]
    if ($null -ne $direct -and -not [string]::IsNullOrWhiteSpace([string]$direct)) {
      return ConvertTo-MarkdownCell -Value $direct
    }
  }

  $counts = Get-ObjectValue -Object $DensityItem -Name "exact_counts"
  if ($null -eq $counts) {
    $countsWrapper = Get-ObjectValue -Object $DensityItem -Name "counts"
    if ($null -ne $countsWrapper) { $counts = $countsWrapper }
  }

  $full = 0.0
  $metadata = 0.0
  $blocked = 0.0
  $failed = 0.0
  $total = 0.0

  foreach ($sourceName in $SourceNames) {
    $sourceCounts = Get-ObjectValue -Object $counts -Name $sourceName
    if ($null -eq $sourceCounts) {
      continue
    }

    $full += Get-ObjectNumber -Object $sourceCounts -Names @("full_text", "full")
    $metadata += Get-ObjectNumber -Object $sourceCounts -Names @("metadata_only", "metadata")
    $blocked += Get-ObjectNumber -Object $sourceCounts -Names @("blocked")
    $failed += Get-ObjectNumber -Object $sourceCounts -Names @("failed")
    $total += Get-ObjectNumber -Object $sourceCounts -Names @("total")
  }

  if ($total -le 0) {
    $total = $full + $metadata + $blocked + $failed
  }

  if ($total -le 0) {
    return "0"
  }

  $parts = New-Object System.Collections.Generic.List[string]
  if ($full -gt 0) { $parts.Add("$([int]$full) full") }
  if ($metadata -gt 0) { $parts.Add("$([int]$metadata) metadata") }
  if ($blocked -gt 0) { $parts.Add("$([int]$blocked) blocked") }
  if ($failed -gt 0) { $parts.Add("$([int]$failed) failed") }
  if ($parts.Count -eq 0) { return "$([int]$total)" }

  return ($parts -join " / ")
}

function Get-SourceRoleDescription {
  param([string] $Source)

  if ($Source -match "(?i)^Reuters$") { return "Operational/institutional grounding" }
  if ($Source -match "(?i)^AP News$|Associated Press") { return "Neutral factual baseline" }
  if ($Source -match "(?i)^CNN$|^NBC News$") { return "U.S. mainstream framing" }
  if ($Source -match "(?i)^Fox News$") { return "Security/political framing" }
  if ($Source -match "(?i)BBC|France24|Guardian|Deutsche Welle") { return "International framing" }
  if ($Source -match "(?i)Al Jazeera") { return "Regional/humanitarian framing" }
  if ($Source -match "(?i)CNBC|Bloomberg|Financial Times|Wall Street Journal|Yahoo Finance") { return "Financial/economic signal" }
  if ($Source -match "(?i)Politico|Axios") { return "Policy signal" }

  return "Supporting source"
}

function Get-ConnectedStoryForEntity {
  param(
    [object] $AnalysisJson,
    [string] $Entity
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) {
    return "-"
  }

  foreach ($cluster in @(Get-ObjectValue -Object $AnalysisJson -Name "narrative_superclusters")) {
    foreach ($sharedEntity in @(Get-ObjectValue -Object $cluster -Name "shared_entities")) {
      if ([string]$sharedEntity -eq $Entity) {
        return [string](Get-ObjectValue -Object $cluster -Name "narrative")
      }
    }
  }

  foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_stories")) {
    foreach ($sharedEntity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
      if ([string]$sharedEntity -eq $Entity) {
        return [string](Get-ObjectValue -Object $story -Name "story_cluster")
      }
    }
  }

  return "-"
}

function Get-EntityRowsByCategory {
  param(
    [object] $AnalysisJson,
    [string[]] $Categories,
    [int] $Limit = 8
  )

  $rows = New-Object System.Collections.Generic.List[object]
  $entityIntelligence = Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence"
  $categoryObjects = @(Get-ObjectValue -Object $entityIntelligence -Name "categories")

  foreach ($categoryObject in $categoryObjects) {
    $categoryName = [string](Get-ObjectValue -Object $categoryObject -Name "category")
    if ($Categories -notcontains $categoryName) {
      continue
    }

    foreach ($item in @(Get-ObjectValue -Object $categoryObject -Name "items")) {
      $name = Get-ObjectValue -Object $item -Name "Name"
      if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
      if (-not $name) { continue }
      $count = Get-ObjectValue -Object $item -Name "Count"
      if (-not $count) { $count = Get-ObjectValue -Object $item -Name "count" }
      if (-not (Test-EntityMatchesDisplayCategory -Entity ([string]$name) -Categories $Categories)) {
        continue
      }
      $rows.Add([pscustomobject][ordered]@{
          entity = [string]$name
          mentions = if ($count) { [string]$count } else { "1" }
          story = Get-ConnectedStoryForEntity -AnalysisJson $AnalysisJson -Entity ([string]$name)
        })
    }
  }

  return @($rows.ToArray() | Select-Object -First $Limit)
}

function Test-EntityMatchesDisplayCategory {
  param(
    [string] $Entity,
    [string[]] $Categories
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) {
    return $false
  }

  $entityText = [string]$Entity
  $countryPattern = "(?i)^(iran|israel|hungary|united states|u\.s\.|us|kuwait|colombia|ukraine|russia|gaza|palestine|palestinian territories|lebanon|china|taiwan|france|germany|united kingdom|uk|britain|saudi arabia|qatar|egypt|syria|iraq|yemen|mexico|canada|brazil|venezuela|congo|drc|uganda|ethiopia|ghana|pakistan|india|japan|south korea|north korea|europe|middle east|red sea|hormuz)$"
  $knownPeoplePattern = "(?i)\b(viktor orban|orban|peter magyar|magyar|donald trump|trump|jerome powell|powell|josh shapiro|shapiro|netanyahu|benjamin netanyahu|macron|biden|zelensky|putin)\b"
  $knownOrgPattern = "(?i)\b(un|united nations|nato|eu|european union|hezbollah|hamas|irgc|opec|federal reserve|fed|doj|supreme court|nbc news|cnn|reuters|associated press|ap|cnbc|bbc)\b"

  if ($Categories -contains "Countries") {
    return ($entityText -match $countryPattern -and $entityText -notmatch $knownPeoplePattern)
  }

  if ($Categories -contains "People") {
    return ($entityText -notmatch $countryPattern -and $entityText -notmatch $knownOrgPattern)
  }

  if ($Categories -contains "Organizations" -or $Categories -contains "Companies" -or $Categories -contains "Military Groups" -or $Categories -contains "Parties") {
    return ($entityText -notmatch $countryPattern -and $entityText -notmatch $knownPeoplePattern)
  }

  return $true
}

function Test-TopicEntityMatch {
  param(
    [string] $Topic,
    [string] $Entity
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) { return $false }
  if ([string]::IsNullOrWhiteSpace($Topic)) { return $true }

  $topicText = [string]$Topic
  $entityText = [string]$Entity

  if ($topicText -match "(?i)humanitarian|gaza|displacement|palestinian") {
    return ($entityText -match "(?i)\b(gaza|israel|palestine|palestinian|hamas|un|unrwa|red cross|egypt|jordan|lebanon)\b")
  }
  if ($topicText -match "(?i)epidemic|public health|health|outbreak|ebola") {
    return ($entityText -match "(?i)\b(ebola|who|cdc|congo|drc|uganda|health ministry|africa|virus|disease)\b")
  }
  if ($topicText -match "(?i)immigration|asylum|border|deport") {
    return ($entityText -match "(?i)\b(ice|dhs|homeland security|border|mexico|migrant|asylum|immigration|refugee|visa)\b")
  }
  if ($topicText -match "(?i)energy|oil|hormuz|market volatility") {
    return ($entityText -match "(?i)\b(opec|hormuz|iran|saudi|qatar|kuwait|red sea|oil|gas|energy|cnbc|bloomberg|financial times)\b")
  }
  if ($topicText -match "(?i)colombian|colombia") {
    return ($entityText -match "(?i)\b(colombia|colombian|abelardo|espriella|ivan cepeda|cepeda|gustavo petro|petro)\b")
  }
  if ($topicText -match "(?i)regional military|military escalation|security") {
    return ($entityText -match "(?i)\b(iran|iranian|israel|israeli|kuwait|lebanon|hezbollah|houthi|red sea|space force|pentagon|u\.s\.|us|united states|nato|irgc)\b")
  }
  if ($topicText -match "(?i)consumer|retail|economic|fiscal|inflation|trade") {
    return ($entityText -match "(?i)\b(federal reserve|fed|jerome powell|treasury|commerce|cnbc|retail|walmart|target|united states|u\.s\.|us)\b")
  }
  if ($topicText -match "(?i)election|political|governance|transition|legal|judicial") {
    return ($entityText -match "(?i)\b(colombia|hungary|orban|magyar|trump|congress|parliament|supreme court|doj|court|president|prime minister|government|party)\b")
  }

  return $true
}

function Get-BehaviorSourceName {
  param([object] $Record)

  foreach ($name in @("canonical_outlet", "outlet", "source", "source_name")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      $text = [string]$value
      if ($text -match "(?i)^associated press$|^ap$|ap news|apnews") { return "AP News" }
      if ($text -match "(?i)reuters") { return "Reuters" }
      if ($text -match "(?i)cnn") { return "CNN" }
      if ($text -match "(?i)nbc") { return "NBC News" }
      if ($text -match "(?i)fox") { return "Fox News" }
      if ($text -match "(?i)bbc") { return "BBC News" }
      if ($text -match "(?i)al jazeera") { return "Al Jazeera" }
      if ($text -match "(?i)france ?24") { return "France24" }
      if ($text -match "(?i)guardian") { return "The Guardian" }
      if ($text -match "(?i)cnbc") { return "CNBC" }
      if ($text -match "(?i)bloomberg") { return "Bloomberg" }
      if ($text -match "(?i)financial times|ft\.com") { return "Financial Times" }
      if ($text -match "(?i)wall street journal|\bwsj\b") { return "Wall Street Journal" }
      if ($text -match "(?i)yahoo finance") { return "Yahoo Finance" }
      if ($text -match "(?i)politico") { return "Politico" }
      if ($text -match "(?i)axios") { return "Axios" }
      return $text
    }
  }

  return ""
}

function Get-RecordFrameNames {
  param([object] $Record)

  $frames = New-Object System.Collections.Generic.List[string]
  $rawFrames = Get-ObjectValue -Object $Record -Name "frames"
  foreach ($frame in @($rawFrames)) {
    if ($frame -and -not [string]::IsNullOrWhiteSpace([string]$frame)) {
      $text = [string]$frame
      if ($text -ne "Low-confidence") { $frames.Add($text) }
    }
  }

  if ($frames.Count -eq 0) {
    $primary = Get-ObjectValue -Object $Record -Name "primary_frame"
    if ($primary -and [string]$primary -ne "Low-confidence") {
      $frames.Add([string]$primary)
    }
  }

  return @($frames.ToArray() | Select-Object -Unique)
}

function ConvertTo-NumberMap {
  param([AllowNull()][object] $Object)

  $map = @{}
  if ($null -eq $Object) { return $map }

  foreach ($property in @($Object.PSObject.Properties)) {
    try {
      $map[$property.Name] = [double]$property.Value
    }
    catch {
      $map[$property.Name] = 0.0
    }
  }

  return $map
}

function Get-DominantFrameFromMap {
  param([hashtable] $Map)

  if ($null -eq $Map -or $Map.Count -eq 0) {
    return "Unclassified"
  }

  $top = @(
    foreach ($key in @($Map.Keys)) {
      [pscustomobject]@{ frame = [string]$key; value = [double]$Map[$key] }
    }
  ) | Sort-Object @{ Expression = "value"; Descending = $true }, frame | Select-Object -First 1

  if ($top) { return [string]$top.frame }
  return "Unclassified"
}

function Get-PreviousDailyArchiveJsonPath {
  param(
    [string] $ArchiveRoot,
    [datetime] $ReportDate,
    [int] $LookbackDays = 7
  )

  if ([string]::IsNullOrWhiteSpace($ArchiveRoot) -or -not (Test-Path -LiteralPath $ArchiveRoot)) {
    return $null
  }

  for ($offset = 1; $offset -le $LookbackDays; $offset++) {
    $candidateDate = $ReportDate.Date.AddDays(-1 * $offset)
    $datePart = $candidateDate.ToString("yyyy-MM-dd")
    $candidate = Join-Path -Path (Join-Path -Path $ArchiveRoot -ChildPath $datePart) -ChildPath "daily_news_intelligence_$datePart.json"
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
      return [pscustomobject][ordered]@{
        path = $candidate
        date = $datePart
        exact_yesterday = ($offset -eq 1)
        day_gap = $offset
      }
    }
  }

  return $null
}

function Get-DailyArchiveJsonInfos {
  param(
    [string] $ArchiveRoot,
    [datetime] $ReportDate,
    [int] $LookbackDays = 30
  )

  if ([string]::IsNullOrWhiteSpace($ArchiveRoot) -or -not (Test-Path -LiteralPath $ArchiveRoot)) {
    return @()
  }

  $infos = New-Object System.Collections.Generic.List[object]
  for ($offset = 1; $offset -le $LookbackDays; $offset++) {
    $candidateDate = $ReportDate.Date.AddDays(-1 * $offset)
    $datePart = $candidateDate.ToString("yyyy-MM-dd")
    $candidate = Join-Path -Path (Join-Path -Path $ArchiveRoot -ChildPath $datePart) -ChildPath "daily_news_intelligence_$datePart.json"
    if (Test-Path -LiteralPath $candidate -PathType Leaf) {
      $infos.Add([pscustomobject][ordered]@{
          path = $candidate
          date = $datePart
          day_gap = $offset
        })
    }
  }

  return @($infos.ToArray() | Sort-Object date)
}

function Get-ComparisonKeywords {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) { return @() }
  $stopwords = @(
    "and", "or", "the", "a", "an", "of", "to", "in", "on", "for", "with", "by",
    "today", "daily", "story", "stories", "risk", "pressure", "conflict", "update"
  )
  return @(
    foreach ($match in [regex]::Matches($Text.ToLowerInvariant(), "[a-z0-9]{3,}")) {
      $word = $match.Value
      if ($stopwords -contains $word) { continue }
      $word
    }
  ) | Select-Object -Unique
}

function Get-KeywordSimilarity {
  param(
    [string[]] $Left,
    [string[]] $Right
  )

  $leftSet = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($Left)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$word)) { [void]$leftSet.Add([string]$word) }
  }
  $rightSet = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($Right)) {
    if (-not [string]::IsNullOrWhiteSpace([string]$word)) { [void]$rightSet.Add([string]$word) }
  }
  if ($leftSet.Count -eq 0 -or $rightSet.Count -eq 0) { return 0.0 }
  $intersection = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($leftSet)) { [void]$intersection.Add([string]$word) }
  $intersection.IntersectWith($rightSet)
  $union = New-Object System.Collections.Generic.HashSet[string]
  foreach ($word in @($leftSet)) { [void]$union.Add([string]$word) }
  $union.UnionWith($rightSet)
  if ($union.Count -eq 0) { return 0.0 }
  return [Math]::Round($intersection.Count / [double]$union.Count, 4)
}

function Get-AnalysisNarrativeProfiles {
  param([AllowNull()][object] $AnalysisJson)

  $stories = New-Object System.Collections.Generic.List[object]
  foreach ($collectionName in @("top_story_narratives", "validated_stories", "other_notable_developments", "emerging_signals", "narrative_superclusters")) {
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name $collectionName)) {
      $title = Get-NarrativeTitle -Narrative $story
      if ([string]::IsNullOrWhiteSpace($title) -or $title -eq "Untitled narrative") {
        $title = Get-ObjectValue -Object $story -Name "title"
      }
      if ([string]::IsNullOrWhiteSpace($title)) { continue }
      $keywords = New-Object System.Collections.Generic.List[string]
      foreach ($word in @(Get-ComparisonKeywords -Text $title)) { $keywords.Add($word) }
      foreach ($entity in @(Get-ObjectValue -Object $story -Name "shared_entities")) {
        foreach ($word in @(Get-ComparisonKeywords -Text ([string]$entity))) { $keywords.Add($word) }
      }
      foreach ($topic in @(Get-ObjectValue -Object $story -Name "dominant_topics")) {
        foreach ($word in @(Get-ComparisonKeywords -Text ([string]$topic))) { $keywords.Add($word) }
      }
      foreach ($fact in @(Get-ObjectValue -Object $story -Name "shared_facts")) {
        foreach ($word in @(Get-ComparisonKeywords -Text ([string]$fact))) { $keywords.Add($word) }
      }
      $stories.Add([pscustomobject][ordered]@{
          title = [string]$title
          source_collection = $collectionName
          confidence = Get-ObjectValue -Object $story -Name "cluster_confidence"
          record_count = [int](Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count"))
          keywords = @($keywords.ToArray() | Select-Object -Unique)
        })
    }
  }

  return @(
    $stories.ToArray() |
      Group-Object { ([string]$_.title).ToLowerInvariant() } |
      ForEach-Object { $_.Group | Sort-Object @{ Expression = "record_count"; Descending = $true } | Select-Object -First 1 }
  )
}

function Find-MatchingNarrativeProfile {
  param(
    [object] $Profile,
    [object[]] $Candidates,
    [double] $Threshold = 0.34
  )

  $best = $null
  $bestScore = 0.0
  foreach ($candidate in @($Candidates)) {
    $score = Get-KeywordSimilarity -Left @($Profile.keywords) -Right @($candidate.keywords)
    if ($score -gt $bestScore) {
      $best = $candidate
      $bestScore = $score
    }
  }

  if ($best -and ($bestScore -ge $Threshold -or ([string]$Profile.title).ToLowerInvariant() -eq ([string]$best.title).ToLowerInvariant())) {
    return [pscustomobject][ordered]@{ profile = $best; score = $bestScore }
  }

  return $null
}

function Get-AnalysisRecordSet {
  param([AllowNull()][object] $AnalysisJson)

  foreach ($name in @("ai_ready_records", "used_records", "records")) {
    $records = @(Get-ObjectValue -Object $AnalysisJson -Name $name)
    if ($records.Count -gt 0) { return $records }
  }

  return @()
}

function Get-SourceDominantFrameRows {
  param([AllowNull()][object] $AnalysisJson)

  $sourceFrames = @{}
  foreach ($record in @(Get-AnalysisRecordSet -AnalysisJson $AnalysisJson)) {
    $source = Get-BehaviorSourceName -Record $record
    if ([string]::IsNullOrWhiteSpace($source)) { continue }
    $frames = @(Get-RecordFrameNames -Record $record)
    if ($frames.Count -eq 0) { continue }
    $weight = Get-ObjectNumber -Object $record -Names @("content_weight")
    if ($weight -le 0) { $weight = 1.0 }
    if (-not $sourceFrames.ContainsKey($source)) { $sourceFrames[$source] = @{} }
    foreach ($frame in $frames) {
      if (-not $sourceFrames[$source].ContainsKey($frame)) { $sourceFrames[$source][$frame] = 0.0 }
      $sourceFrames[$source][$frame] = [Math]::Round(([double]$sourceFrames[$source][$frame] + $weight), 4)
    }
  }

  return @(
    foreach ($source in @($sourceFrames.Keys | Sort-Object)) {
      $dominant = Get-DominantFrameFromMap -Map $sourceFrames[$source]
      $total = 0.0
      foreach ($value in @($sourceFrames[$source].Values)) { $total += [double]$value }
      [pscustomobject][ordered]@{
        source = $source
        dominant_frame = $dominant
        total_weight = [Math]::Round($total, 2)
      }
    }
  )
}

function Get-EntityCountMap {
  param([AllowNull()][object] $AnalysisJson)

  $map = @{}
  $entityIntelligence = Get-ObjectValue -Object $AnalysisJson -Name "entity_intelligence"
  foreach ($item in @(Get-ObjectValue -Object $entityIntelligence -Name "top_entities")) {
    $name = Get-ObjectValue -Object $item -Name "Name"
    if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
    if ([string]::IsNullOrWhiteSpace([string]$name) -or (Test-MetadataEntityName -Entity ([string]$name))) { continue }
    $count = Get-ObjectNumber -Object $item -Names @("Count", "count", "Mentions", "mentions")
    if ($count -le 0) { $count = 1.0 }
    $map[[string]$name] = [Math]::Round($count, 2)
  }

  foreach ($category in @(Get-ObjectValue -Object $entityIntelligence -Name "categories")) {
    foreach ($item in @(Get-ObjectValue -Object $category -Name "items")) {
      $name = Get-ObjectValue -Object $item -Name "Name"
      if (-not $name) { $name = Get-ObjectValue -Object $item -Name "name" }
      if ([string]::IsNullOrWhiteSpace([string]$name) -or (Test-MetadataEntityName -Entity ([string]$name))) { continue }
      $count = Get-ObjectNumber -Object $item -Names @("Count", "count", "Mentions", "mentions")
      if ($count -le 0) { $count = 1.0 }
      if (-not $map.ContainsKey([string]$name) -or [double]$map[[string]$name] -lt $count) {
        $map[[string]$name] = [Math]::Round($count, 2)
      }
    }
  }

  if ($map.Count -eq 0) {
    foreach ($record in @(Get-AnalysisRecordSet -AnalysisJson $AnalysisJson)) {
      foreach ($entity in @(Get-ObjectValue -Object $record -Name "entities")) {
        $name = Get-ObjectValue -Object $entity -Name "text"
        if (-not $name) { $name = Get-ObjectValue -Object $entity -Name "Name" }
        if ([string]::IsNullOrWhiteSpace([string]$name) -or (Test-MetadataEntityName -Entity ([string]$name))) { continue }
        if (-not $map.ContainsKey([string]$name)) { $map[[string]$name] = 0.0 }
        $map[[string]$name] = [Math]::Round(([double]$map[[string]$name] + 1.0), 2)
      }
    }
  }

  return $map
}

function New-NarrativeLifecycleTracking {
  param(
    [object] $AnalysisJson,
    [datetime] $ReportDate,
    [string] $ArchiveRoot,
    [int] $LookbackDays = 30
  )

  $currentProfiles = @(Get-AnalysisNarrativeProfiles -AnalysisJson $AnalysisJson)
  $archiveInfos = @(Get-DailyArchiveJsonInfos -ArchiveRoot $ArchiveRoot -ReportDate $ReportDate -LookbackDays $LookbackDays)
  if ($currentProfiles.Count -eq 0 -or $archiveInfos.Count -eq 0) {
    return [pscustomobject][ordered]@{
      available = $false
      lookback_days = $LookbackDays
      archive_days_available = $archiveInfos.Count
      note = "Narrative lifecycle tracking needs current narratives and at least one archived daily report."
      rows = @()
      new_narratives = @()
      continuing_narratives = @()
      escalating_narratives = @()
      reappearing_narratives = @()
      fading_narratives = @()
    }
  }

  $snapshots = New-Object System.Collections.Generic.List[object]
  foreach ($info in @($archiveInfos)) {
    try {
      $archiveJson = Get-Content -LiteralPath ([string]$info.path) -Raw | ConvertFrom-Json
      $profiles = @(Get-AnalysisNarrativeProfiles -AnalysisJson $archiveJson)
      if ($profiles.Count -gt 0) {
        $snapshots.Add([pscustomobject][ordered]@{
            date = [string]$info.date
            path = [string]$info.path
            day_gap = [int]$info.day_gap
            profiles = @($profiles)
          })
      }
    }
    catch {
      continue
    }
  }

  if ($snapshots.Count -eq 0) {
    return [pscustomobject][ordered]@{
      available = $false
      lookback_days = $LookbackDays
      archive_days_available = 0
      note = "Archived daily reports were found but did not contain comparable narrative profiles."
      rows = @()
      new_narratives = @()
      continuing_narratives = @()
      escalating_narratives = @()
      reappearing_narratives = @()
      fading_narratives = @()
    }
  }

  $latestSnapshot = @($snapshots.ToArray() | Sort-Object date -Descending | Select-Object -First 1)
  $latestDate = if ($latestSnapshot.Count -gt 0) { [string]$latestSnapshot[0].date } else { "" }
  $rows = New-Object System.Collections.Generic.List[object]
  $matchedLatestTitles = New-Object System.Collections.Generic.HashSet[string]

  foreach ($current in @($currentProfiles)) {
    $matches = New-Object System.Collections.Generic.List[object]
    foreach ($snapshot in @($snapshots.ToArray())) {
      $match = Find-MatchingNarrativeProfile -Profile $current -Candidates @($snapshot.profiles)
      if ($match) {
        $matchedProfile = Get-ObjectValue -Object $match -Name "profile"
        $matches.Add([pscustomobject][ordered]@{
            date = [string]$snapshot.date
            score = [double](Get-ObjectNumber -Object $match -Names @("score"))
            title = [string](Get-ObjectValue -Object $matchedProfile -Name "title")
            record_count = [double](Get-ObjectNumber -Object $matchedProfile -Names @("record_count"))
          })
      }
    }

    $currentCount = [double](Get-ObjectNumber -Object $current -Names @("record_count"))
    if ($currentCount -le 0) { $currentCount = 1.0 }
    $priorCounts = @($matches.ToArray() | ForEach-Object { [double](Get-ObjectNumber -Object $_ -Names @("record_count")) } | Where-Object { $_ -gt 0 })
    $priorAverage = if ($priorCounts.Count -gt 0) { [Math]::Round(($priorCounts | Measure-Object -Average).Average, 2) } else { 0.0 }
    $latestMatch = @($matches.ToArray() | Where-Object { [string]$_.date -eq $latestDate } | Select-Object -First 1)
    if ($latestMatch.Count -gt 0) { [void]$matchedLatestTitles.Add(([string]$latestMatch[0].title).ToLowerInvariant()) }

    $status = "New"
    $interpretation = "Newly promoted or newly visible in the retained narrative set."
    if ($matches.Count -eq 0) {
      $status = "New"
    }
    elseif ($latestMatch.Count -eq 0) {
      $status = "Reappearing"
      $interpretation = "Seen earlier in the archive window, absent from the latest prior archive, and visible again today."
    }
    elseif ($priorAverage -gt 0 -and $currentCount -ge [Math]::Max(2.0, $priorAverage * 1.5) -and $currentCount -gt [double]$latestMatch[0].record_count) {
      $status = "Escalating"
      $interpretation = "Coverage intensity is materially above its recent archived level."
    }
    else {
      $status = "Continuing"
      $interpretation = "Matched the latest prior archive with overlapping entities, topics, or framing."
    }

    $firstSeen = if ($matches.Count -gt 0) { @($matches.ToArray() | Sort-Object date | Select-Object -First 1)[0].date } else { $ReportDate.ToString("yyyy-MM-dd") }
    $lastSeenPrior = if ($matches.Count -gt 0) { @($matches.ToArray() | Sort-Object date -Descending | Select-Object -First 1)[0].date } else { "" }
    $rows.Add([pscustomobject][ordered]@{
        narrative = [string](Get-ObjectValue -Object $current -Name "title")
        lifecycle_status = $status
        first_seen_date = [string]$firstSeen
        last_seen_prior_date = [string]$lastSeenPrior
        current_date = $ReportDate.ToString("yyyy-MM-dd")
        days_observed = [int]$matches.Count + 1
        current_record_count = [Math]::Round($currentCount, 2)
        recent_average_records = $priorAverage
        latest_prior_records = if ($latestMatch.Count -gt 0) { [Math]::Round([double]$latestMatch[0].record_count, 2) } else { 0.0 }
        best_similarity = if ($matches.Count -gt 0) { [Math]::Round((@($matches.ToArray() | Measure-Object score -Maximum).Maximum), 3) } else { 0.0 }
        interpretation = $interpretation
      })
  }

  if ($latestSnapshot.Count -gt 0) {
    foreach ($previous in @($latestSnapshot[0].profiles)) {
      $previousTitle = [string](Get-ObjectValue -Object $previous -Name "title")
      if ([string]::IsNullOrWhiteSpace($previousTitle)) { continue }
      if ($matchedLatestTitles.Contains($previousTitle.ToLowerInvariant())) { continue }
      $match = Find-MatchingNarrativeProfile -Profile $previous -Candidates $currentProfiles
      if ($match) { continue }
      $rows.Add([pscustomobject][ordered]@{
          narrative = $previousTitle
          lifecycle_status = "Fading / not retained"
          first_seen_date = [string]$latestSnapshot[0].date
          last_seen_prior_date = [string]$latestSnapshot[0].date
          current_date = $ReportDate.ToString("yyyy-MM-dd")
          days_observed = 1
          current_record_count = 0.0
          recent_average_records = [double](Get-ObjectNumber -Object $previous -Names @("record_count"))
          latest_prior_records = [double](Get-ObjectNumber -Object $previous -Names @("record_count"))
          best_similarity = 0.0
          interpretation = "Present in the latest prior archive but not retained by today's validated narrative gates."
        })
    }
  }

  $allRows = @($rows.ToArray())
  return [pscustomobject][ordered]@{
    available = $true
    lookback_days = $LookbackDays
    archive_days_available = $snapshots.Count
    latest_prior_date = $latestDate
    note = "Narrative lifecycle compares today's retained narratives with archived daily reports across the last $LookbackDays days."
    rows = @($allRows | Sort-Object @{ Expression = { switch ([string]$_.lifecycle_status) { "Escalating" { 1 } "New" { 2 } "Reappearing" { 3 } "Continuing" { 4 } "Fading / not retained" { 5 } default { 6 } } } }, narrative)
    new_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "New" } | Select-Object -First 8)
    continuing_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Continuing" } | Select-Object -First 8)
    escalating_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Escalating" } | Select-Object -First 8)
    reappearing_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Reappearing" } | Select-Object -First 8)
    fading_narratives = @($allRows | Where-Object { $_.lifecycle_status -eq "Fading / not retained" } | Select-Object -First 8)
  }
}

# Compare today's final narratives against yesterday's archived structured report.
function New-DailyChangeComparison {
  param(
    [object] $AnalysisJson,
    [datetime] $ReportDate,
    [string] $ArchiveRoot
  )

  $narrativeLifecycle = New-NarrativeLifecycleTracking -AnalysisJson $AnalysisJson -ReportDate $ReportDate -ArchiveRoot $ArchiveRoot -LookbackDays 30
  $previousInfo = Get-PreviousDailyArchiveJsonPath -ArchiveRoot $ArchiveRoot -ReportDate $ReportDate -LookbackDays 7
  if (-not $previousInfo) {
    return [pscustomobject][ordered]@{
      available = $false
      current_date = $ReportDate.ToString("yyyy-MM-dd")
      previous_date = $null
      previous_json_path = $null
      note = "No prior daily archive was available for yesterday-vs-today comparison."
      new_narratives = @()
      continuing_narratives = @()
      declining_narratives = @()
      source_behavior_changes = @()
      entity_changes = @()
      narrative_lifecycle = $narrativeLifecycle
    }
  }

  try {
    $previousJson = Get-Content -LiteralPath ([string]$previousInfo.path) -Raw | ConvertFrom-Json
  }
  catch {
    return [pscustomobject][ordered]@{
      available = $false
      current_date = $ReportDate.ToString("yyyy-MM-dd")
      previous_date = [string]$previousInfo.date
      previous_json_path = [string]$previousInfo.path
      note = "Prior daily archive existed but could not be parsed: $($_.Exception.Message)"
      new_narratives = @()
      continuing_narratives = @()
      declining_narratives = @()
      source_behavior_changes = @()
      entity_changes = @()
      narrative_lifecycle = $narrativeLifecycle
    }
  }

  $currentNarratives = @(Get-AnalysisNarrativeProfiles -AnalysisJson $AnalysisJson)
  $previousNarratives = @(Get-AnalysisNarrativeProfiles -AnalysisJson $previousJson)
  $newNarratives = New-Object System.Collections.Generic.List[object]
  $continuingNarratives = New-Object System.Collections.Generic.List[object]
  $matchedPrevious = New-Object System.Collections.Generic.HashSet[string]

  foreach ($current in @($currentNarratives)) {
    $match = Find-MatchingNarrativeProfile -Profile $current -Candidates $previousNarratives
    if ($match) {
      $previousTitle = [string](Get-ObjectValue -Object (Get-ObjectValue -Object $match -Name "profile") -Name "title")
      [void]$matchedPrevious.Add($previousTitle.ToLowerInvariant())
      $continuingNarratives.Add([pscustomobject][ordered]@{
          narrative = $current.title
          previous_narrative = $previousTitle
          similarity = Get-ObjectValue -Object $match -Name "score"
          note = "Continues from the prior archived report with overlapping entities/topics."
        })
    }
    else {
      $newNarratives.Add([pscustomobject][ordered]@{
          narrative = $current.title
          note = "New or newly promoted in today's validated/emerging narrative set."
        })
    }
  }

  $decliningNarratives = New-Object System.Collections.Generic.List[object]
  foreach ($previous in @($previousNarratives)) {
    if ($matchedPrevious.Contains(([string]$previous.title).ToLowerInvariant())) { continue }
    $match = Find-MatchingNarrativeProfile -Profile $previous -Candidates $currentNarratives
    if ($match) { continue }
    $decliningNarratives.Add([pscustomobject][ordered]@{
        narrative = $previous.title
        note = "Present in the prior archive but not retained as a validated/emerging narrative today."
      })
  }

  $currentSourceFrames = @(Get-SourceDominantFrameRows -AnalysisJson $AnalysisJson)
  $previousSourceFrames = @(Get-SourceDominantFrameRows -AnalysisJson $previousJson)
  $sourceChanges = New-Object System.Collections.Generic.List[object]
  foreach ($currentSource in @($currentSourceFrames)) {
    $source = [string]$currentSource.source
    $previousSource = @($previousSourceFrames | Where-Object { [string]$_.source -eq $source } | Select-Object -First 1)
    if ($previousSource.Count -eq 0) { continue }
    $previousFrame = [string]$previousSource[0].dominant_frame
    $todayFrame = [string]$currentSource.dominant_frame
    if ($previousFrame -eq $todayFrame) { continue }
    $sourceChanges.Add([pscustomobject][ordered]@{
        source = $source
        yesterday_frame = $previousFrame
        today_frame = $todayFrame
        interpretation = "$source shifted from $previousFrame emphasis yesterday to $todayFrame emphasis today within retained records."
      })
  }

  $currentEntities = Get-EntityCountMap -AnalysisJson $AnalysisJson
  $previousEntities = Get-EntityCountMap -AnalysisJson $previousJson
  $entityChanges = New-Object System.Collections.Generic.List[object]
  $entityNames = New-Object System.Collections.Generic.HashSet[string]
  foreach ($key in @($currentEntities.Keys)) { [void]$entityNames.Add([string]$key) }
  foreach ($key in @($previousEntities.Keys)) { [void]$entityNames.Add([string]$key) }
  foreach ($entity in @($entityNames)) {
    $today = if ($currentEntities.ContainsKey($entity)) { [double]$currentEntities[$entity] } else { 0.0 }
    $yesterday = if ($previousEntities.ContainsKey($entity)) { [double]$previousEntities[$entity] } else { 0.0 }
    if ($today -eq 0 -and $yesterday -eq 0) { continue }
    $delta = [Math]::Round($today - $yesterday, 2)
    if ([Math]::Abs($delta) -lt 1.0 -and -not ($today -gt 0 -and $yesterday -eq 0) -and -not ($today -eq 0 -and $yesterday -gt 0)) { continue }
    $direction = if ($yesterday -eq 0 -and $today -gt 0) { "New" } elseif ($today -eq 0 -and $yesterday -gt 0) { "Dropped" } elseif ($delta -gt 0) { "Rising" } elseif ($delta -lt 0) { "Declining" } else { "Stable" }
    $entityChanges.Add([pscustomobject][ordered]@{
        entity = $entity
        yesterday = $yesterday
        today = $today
        delta = $delta
        direction = $direction
      })
  }

  return [pscustomobject][ordered]@{
    available = $true
    current_date = $ReportDate.ToString("yyyy-MM-dd")
    previous_date = [string]$previousInfo.date
    previous_json_path = [string]$previousInfo.path
    exact_yesterday = [bool]$previousInfo.exact_yesterday
    day_gap = [int]$previousInfo.day_gap
    note = if ([bool]$previousInfo.exact_yesterday) { "Compared with yesterday's archived daily intelligence JSON." } else { "Yesterday's archive was unavailable; compared with the latest prior archive within 7 days." }
    new_narratives = @($newNarratives.ToArray() | Select-Object -First 8)
    continuing_narratives = @($continuingNarratives.ToArray() | Select-Object -First 8)
    declining_narratives = @($decliningNarratives.ToArray() | Select-Object -First 8)
    source_behavior_changes = @($sourceChanges.ToArray() | Select-Object -First 8)
    entity_changes = @($entityChanges.ToArray() | Sort-Object @{ Expression = { [Math]::Abs([double]$_.delta) }; Descending = $true } | Select-Object -First 12)
    narrative_lifecycle = $narrativeLifecycle
    escalating_narratives = @((Get-ObjectValue -Object $narrativeLifecycle -Name "escalating_narratives") | Select-Object -First 8)
    reappearing_narratives = @((Get-ObjectValue -Object $narrativeLifecycle -Name "reappearing_narratives") | Select-Object -First 8)
    fading_narratives = @((Get-ObjectValue -Object $narrativeLifecycle -Name "fading_narratives") | Select-Object -First 8)
  }
}

function New-DailyChangeMarkdown {
  param([AllowNull()][object] $DailyChange)

  $lines = New-Object System.Collections.Generic.List[string]
  $lines.Add("# 4. What Changed Since Yesterday")
  $lines.Add("")
  if (-not $DailyChange -or -not [bool](Get-ObjectValue -Object $DailyChange -Name "available")) {
    $note = Get-ObjectValue -Object $DailyChange -Name "note"
    if (-not $note) { $note = "No prior daily archive was available for comparison." }
    $lines.Add($note)
    return ($lines.ToArray() -join "`n")
  }

  $previousDate = Get-ObjectValue -Object $DailyChange -Name "previous_date"
  $currentDate = Get-ObjectValue -Object $DailyChange -Name "current_date"
  $note = Get-ObjectValue -Object $DailyChange -Name "note"
  $lines.Add("Comparison basis: $previousDate to $currentDate. $note")
  $lines.Add("")
  $newRows = @(Get-ObjectValue -Object $DailyChange -Name "new_narratives")
  $continuingRows = @(Get-ObjectValue -Object $DailyChange -Name "continuing_narratives")
  $decliningRows = @(Get-ObjectValue -Object $DailyChange -Name "declining_narratives")
  $sourceRows = @(Get-ObjectValue -Object $DailyChange -Name "source_behavior_changes")
  $entityRows = @(Get-ObjectValue -Object $DailyChange -Name "entity_changes")
  $lifecycle = Get-ObjectValue -Object $DailyChange -Name "narrative_lifecycle"
  $lifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "rows")
  $escalatingLifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "escalating_narratives")
  $reappearingLifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "reappearing_narratives")
  $fadingLifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "fading_narratives")

  $newText = if ($newRows.Count -gt 0) { (@($newRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" }) -join "; ") } else { "No newly promoted narratives." }
  $continuingText = if ($continuingRows.Count -gt 0) { (@($continuingRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" }) -join "; ") } else { "No continuing narratives were strongly matched by the current quality gates." }
  $decliningText = if ($decliningRows.Count -gt 0) { (@($decliningRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" }) -join "; ") } else { "No prior narratives clearly dropped from the retained set." }
  $sourceText = if ($sourceRows.Count -gt 0) {
    $first = $sourceRows[0]
    "$(Get-ObjectValue -Object $first -Name 'source') shifted from $(Get-ObjectValue -Object $first -Name 'yesterday_frame') to $(Get-ObjectValue -Object $first -Name 'today_frame')."
  } else { "No major source-frame shift detected." }
  $entityText = if ($entityRows.Count -gt 0) {
    (@($entityRows | Select-Object -First 3 | ForEach-Object { "$(Get-ObjectValue -Object $_ -Name 'entity') ($(Get-ObjectValue -Object $_ -Name 'direction'))" }) -join "; ")
  } else { "No major entity movement detected." }
  $lifecycleText = if ($escalatingLifecycleRows.Count -gt 0) {
    "Escalating: " + ((@($escalatingLifecycleRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" })) -join "; ")
  }
  elseif ($reappearingLifecycleRows.Count -gt 0) {
    "Reappearing: " + ((@($reappearingLifecycleRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" })) -join "; ")
  }
  elseif ($fadingLifecycleRows.Count -gt 0) {
    "Fading/not retained: " + ((@($fadingLifecycleRows | Select-Object -First 2 | ForEach-Object { Get-ObjectValue -Object $_ -Name "narrative" })) -join "; ")
  }
  else {
    "No major lifecycle alert detected."
  }

  $lines.Add("### Key Changes")
  $lines.Add("")
  $lines.Add("- New / promoted narratives: $newText")
  $lines.Add("- Continuing narratives: $continuingText")
  $lines.Add("- Declining / not retained narratives: $decliningText")
  $lines.Add("- Source framing shift: $sourceText")
  $lines.Add("- Entity movement: $entityText")
  $lines.Add("- Narrative lifecycle alert: $lifecycleText")
  $lines.Add("")
  $lines.Add("### Narrative Movement")
  $lines.Add("")
  $lines.Add("| Type | Narrative | Note |")
  $lines.Add("| --- | --- | --- |")
  $movementRows = New-Object System.Collections.Generic.List[object]
  foreach ($row in @($newRows)) {
    $movementRows.Add([pscustomobject]@{ Type = "New / promoted"; Narrative = Get-ObjectValue -Object $row -Name "narrative"; Note = Get-ObjectValue -Object $row -Name "note" })
  }
  foreach ($row in @($continuingRows)) {
    $movementRows.Add([pscustomobject]@{ Type = "Continuing"; Narrative = Get-ObjectValue -Object $row -Name "narrative"; Note = Get-ObjectValue -Object $row -Name "note" })
  }
  foreach ($row in @($decliningRows)) {
    $movementRows.Add([pscustomobject]@{ Type = "Declining / not retained"; Narrative = Get-ObjectValue -Object $row -Name "narrative"; Note = Get-ObjectValue -Object $row -Name "note" })
  }
  if ($movementRows.Count -eq 0) {
    $lines.Add("| No clear movement | - | Today's retained narratives broadly matched the prior archive. |")
  }
  else {
    foreach ($row in @($movementRows.ToArray() | Select-Object -First 12)) {
      $lines.Add("| $(ConvertTo-MarkdownCell $row.Type) | $(ConvertTo-MarkdownCell $row.Narrative) | $(ConvertTo-MarkdownCell $row.Note) |")
    }
  }

  $lines.Add("")
  $lines.Add("")
  $lines.Add("### Narrative Lifecycle")
  $lines.Add("")
  if ($lifecycle -and [bool](Get-ObjectValue -Object $lifecycle -Name "available")) {
    $archiveDays = Get-ObjectValue -Object $lifecycle -Name "archive_days_available"
    $lookbackDays = Get-ObjectValue -Object $lifecycle -Name "lookback_days"
    $lines.Add("Lifecycle basis: $archiveDays archived day(s) available in the last $lookbackDays days.")
    $lines.Add("")
    $lines.Add("| Narrative | Lifecycle | First Seen | Last Prior | Current Records | Recent Avg | Interpretation |")
    $lines.Add("| --- | --- | --- | --- | ---: | ---: | --- |")
    if ($lifecycleRows.Count -eq 0) {
      $lines.Add("| No lifecycle movement detected | - | - | - | 0 | 0 | Today's validated narratives did not produce a comparable lifecycle signal. |")
    }
    else {
      foreach ($row in @($lifecycleRows | Select-Object -First 12)) {
        $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'narrative')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'lifecycle_status')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'first_seen_date')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'last_seen_prior_date')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'current_record_count')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'recent_average_records')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'interpretation')) |")
      }
    }
  }
  else {
    $lifecycleNote = Get-ObjectValue -Object $lifecycle -Name "note"
    if (-not $lifecycleNote) { $lifecycleNote = "Narrative lifecycle tracking needs archived daily intelligence JSON files." }
    $lines.Add($lifecycleNote)
  }
  $lines.Add("")
  $lines.Add("### Source Framing Shifts")
  $lines.Add("")
  $lines.Add("| Source | Yesterday | Today | Interpretation |")
  $lines.Add("| --- | --- | --- | --- |")
  if ($sourceRows.Count -eq 0) {
    $lines.Add("| No major source-frame shift detected | - | - | Retained source framing was broadly similar to the previous archive. |")
  }
  else {
    foreach ($row in @($sourceRows | Select-Object -First 8)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'source')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'yesterday_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'today_frame')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'interpretation')) |")
    }
  }

  $lines.Add("")
  $lines.Add("### Entity Movement")
  $lines.Add("")
  $lines.Add("| Entity | Yesterday | Today | Direction |")
  $lines.Add("| --- | ---: | ---: | --- |")
  if ($entityRows.Count -eq 0) {
    $lines.Add("| No major entity movement detected | 0 | 0 | Stable |")
  }
  else {
    foreach ($row in @($entityRows | Select-Object -First 10)) {
      $lines.Add("| $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'entity')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'yesterday')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'today')) | $(ConvertTo-MarkdownCell (Get-ObjectValue -Object $row -Name 'direction')) |")
    }
  }

  return ($lines.ToArray() -join "`n")
}

# Compare today's source framing against the available behavior baseline.
function New-SourceBehaviorComparison {
  param(
    [object] $AnalysisJson,
    [string] $BaselinePath,
    [bool] $Disabled
  )

  if ($Disabled) {
    return [pscustomobject][ordered]@{
      available = $false
      note = "Historical source behavior comparison disabled for this run."
      baseline_path = $BaselinePath
      comparisons = @()
    }
  }

  if ([string]::IsNullOrWhiteSpace($BaselinePath) -or -not (Test-Path -LiteralPath $BaselinePath -PathType Leaf)) {
    return [pscustomobject][ordered]@{
      available = $false
      note = "No daily_report_baseline_export.json was found. Build it with: uv run media-behavior-engine --input-dir NewsArchive --lookback-days 30 --output-dir behavior_output"
      baseline_path = $BaselinePath
      comparisons = @()
    }
  }

  $baseline = Get-Content -LiteralPath $BaselinePath -Raw | ConvertFrom-Json
  $records = @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")
  if ($records.Count -eq 0) { $records = @(Get-ObjectValue -Object $AnalysisJson -Name "used_records") }
  if ($records.Count -eq 0) { $records = @(Get-ObjectValue -Object $AnalysisJson -Name "records") }

  $sourceFrameWeights = @{}
  foreach ($record in @($records)) {
    $source = Get-BehaviorSourceName -Record $record
    if ([string]::IsNullOrWhiteSpace($source)) { continue }
    $frames = @(Get-RecordFrameNames -Record $record)
    if ($frames.Count -eq 0) { continue }
    $weight = Get-ObjectNumber -Object $record -Names @("content_weight")
    if ($weight -le 0) { $weight = 1.0 }

    if (-not $sourceFrameWeights.ContainsKey($source)) {
      $sourceFrameWeights[$source] = @{}
    }
    foreach ($frame in $frames) {
      if (-not $sourceFrameWeights[$source].ContainsKey($frame)) {
        $sourceFrameWeights[$source][$frame] = 0.0
      }
      $sourceFrameWeights[$source][$frame] = [Math]::Round(([double]$sourceFrameWeights[$source][$frame] + $weight), 4)
    }
  }

  $baselineProfiles = Get-ObjectValue -Object $baseline -Name "source_profiles"
  $comparisons = New-Object System.Collections.Generic.List[object]

  foreach ($source in @($sourceFrameWeights.Keys | Sort-Object)) {
    $todayRaw = $sourceFrameWeights[$source]
    $todayTotal = 0.0
    foreach ($frame in @($todayRaw.Keys)) { $todayTotal += [double]$todayRaw[$frame] }
    if ($todayTotal -le 0) { continue }

    $todayDist = @{}
    foreach ($frame in @($todayRaw.Keys)) {
      $todayDist[$frame] = [Math]::Round(([double]$todayRaw[$frame] / $todayTotal) * 100.0, 2)
    }

    $baselineProfile = Get-ObjectValue -Object $baselineProfiles -Name $source
    if ($null -eq $baselineProfile) { continue }
    $baselineDist = ConvertTo-NumberMap -Object (Get-ObjectValue -Object $baselineProfile -Name "frame_distribution")
    $archiveArticles = [int](Get-ObjectNumber -Object $baselineProfile -Names @("article_count", "archive_articles"))
    $daysRepresented = [int](Get-ObjectNumber -Object $baselineProfile -Names @("days_represented", "archive_days"))
    $baselineConfidence = Get-ObjectValue -Object $baselineProfile -Name "baseline_confidence"
    if (-not $baselineConfidence) {
      $baselineConfidence = if ($archiveArticles -ge 60 -and $daysRepresented -ge 45) { "High" } elseif ($archiveArticles -ge 25 -and $daysRepresented -ge 20) { "Moderate" } else { "Low" }
    }

    $allFrames = @(@($todayDist.Keys) + @($baselineDist.Keys) | Select-Object -Unique)
    $diffTotal = 0.0
    foreach ($frame in $allFrames) {
      $todayValue = if ($todayDist.ContainsKey($frame)) { [double]$todayDist[$frame] } else { 0.0 }
      $baselineValue = if ($baselineDist.ContainsKey($frame)) { [double]$baselineDist[$frame] } else { 0.0 }
      $diffTotal += [Math]::Abs($todayValue - $baselineValue)
    }
    $deviationScore = [Math]::Round($diffTotal / 2.0, 2)
    $deviation = if ($deviationScore -ge 35) { "High" } elseif ($deviationScore -ge 18) { "Moderate" } else { "Low" }
    $baselineDominant = Get-ObjectValue -Object $baselineProfile -Name "dominant_frame"
    if (-not $baselineDominant) { $baselineDominant = Get-DominantFrameFromMap -Map $baselineDist }
    $todayDominant = Get-DominantFrameFromMap -Map $todayDist
    $interpretation = if ($deviation -eq "Low") {
      "$source remained close to its historical $baselineDominant emphasis; today's $todayDominant framing looks broadly normal for this source."
    }
    elseif ($deviation -eq "Moderate") {
      "$source moved toward $todayDominant framing today, a moderate shift from its historical $baselineDominant baseline."
    }
    else {
      "$source showed an unusually strong $todayDominant emphasis today compared with its historical $baselineDominant baseline."
    }
    if ($baselineConfidence -eq "Low") {
      $interpretation = "$interpretation Baseline too thin for strong conclusions."
    }

    $comparisons.Add([pscustomobject][ordered]@{
        source = $source
        archive_articles = $archiveArticles
        days_represented = $daysRepresented
        baseline_confidence = [string]$baselineConfidence
        baseline_dominant_frame = [string]$baselineDominant
        today_dominant_frame = [string]$todayDominant
        deviation = $deviation
        deviation_score = $deviationScore
        interpretation = $interpretation
        baseline_frame_distribution = [pscustomobject]$baselineDist
        today_frame_distribution = [pscustomobject]$todayDist
      })
  }

  return [pscustomobject][ordered]@{
    available = ($comparisons.Count -gt 0)
    generated_at = (Get-Date).ToString("o")
    baseline_path = $BaselinePath
    baseline_generated_at = Get-ObjectValue -Object $baseline -Name "generated_at"
    lookback_days = Get-ObjectValue -Object $baseline -Name "lookback_days"
    target_days = 90
    methodology_note = Get-ObjectValue -Object $baseline -Name "methodology_note"
    source_similarity = @(Get-ObjectValue -Object $baseline -Name "source_similarity")
    comparisons = @($comparisons.ToArray())
  }
}

# Attach historical behavior context to the analysis JSON before report assembly.
function Add-HistoricalBehaviorContextToJson {
  param(
    [string] $JsonPath,
    [string] $BaselinePath,
    [bool] $Disabled
  )

  if (-not (Test-Path -LiteralPath $JsonPath -PathType Leaf)) {
    return $null
  }

  $analysisJson = Get-Content -LiteralPath $JsonPath -Raw | ConvertFrom-Json
  $comparison = New-SourceBehaviorComparison -AnalysisJson $analysisJson -BaselinePath $BaselinePath -Disabled $Disabled
  $analysisJson | Add-Member -NotePropertyName "historical_source_behavior" -NotePropertyValue $comparison -Force
  $analysisJson | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $JsonPath -Encoding UTF8

  return $comparison
}

function Get-FrameBucketValue {
  param(
    [AllowNull()][object] $Distribution,
    [string] $Bucket
  )

  $map = ConvertTo-NumberMap -Object $Distribution
  if ($map.Count -eq 0) { return 0.0 }

  $frameNames = switch ($Bucket) {
    "Institutional" { @("Institutional", "Diplomatic") }
    "Security" { @("Security", "Military", "Regional Stability") }
    "Humanitarian" { @("Humanitarian", "Public Health") }
    "Economic" { @("Economic", "Market", "Energy", "Climate") }
    "Political" { @("Political", "Political Process", "Domestic Governance", "Legal", "Immigration", "Culture / Social Issues") }
    default { @($Bucket) }
  }

  $total = 0.0
  foreach ($frame in $frameNames) {
    if ($map.ContainsKey($frame)) {
      $total += [double]$map[$frame]
    }
  }

  return [Math]::Round($total, 1)
}

function Format-PercentCell {
  param([double] $Value)

  if ($Value -le 0) { return "0%" }
  if ([Math]::Abs($Value - [Math]::Round($Value, 0)) -lt 0.05) {
    return "$([Math]::Round($Value, 0))%"
  }
  return "$([Math]::Round($Value, 1))%"
}

function Get-FrameMeaningText {
  param(
    [string] $Source,
    [string] $TodayFrame,
    [string] $BaselineFrame,
    [string] $Deviation
  )

  $frame = if ($TodayFrame) { $TodayFrame } else { "Unclassified" }
  $meaning = if ($frame -match "(?i)diplomatic") {
    "Readers are pushed toward negotiations, statecraft, official bargaining, and possible off-ramps."
  }
  elseif ($frame -match "(?i)security|military|regional stability") {
    "Readers are pushed toward escalation risk, force posture, deterrence, and immediate security consequences."
  }
  elseif ($frame -match "(?i)economic|market|energy") {
    "Readers are pushed toward prices, markets, corporate exposure, supply chains, and financial consequences."
  }
  elseif ($frame -match "(?i)humanitarian|public health") {
    "Readers are pushed toward civilian impact, aid pressure, displacement, health risk, and human consequences."
  }
  elseif ($frame -match "(?i)legal|political|governance|election") {
    "Readers are pushed toward institutions, elections, courts, domestic power, and political consequences."
  }
  elseif ($frame -match "(?i)technology") {
    "Readers are pushed toward infrastructure, platforms, cyber capability, and technology-policy consequences."
  }
  else {
    "The current dataset does not provide enough frame evidence for a precise reader-impact assessment."
  }

  if ($Deviation -eq "High") {
    return "$meaning Because this is a high deviation from the $BaselineFrame baseline, treat it as an event-driven emphasis shift."
  }
  if ($Deviation -eq "Moderate") {
    return "$meaning Because this is a moderate deviation from the $BaselineFrame baseline, the emphasis is notable but not outside the source's recent pattern."
  }
  return "$meaning Because this is close to the $BaselineFrame baseline, it looks routine for $Source."
}

function Get-NarrativeCoveredByText {
  param([object] $Narrative)

  $covered = New-Object System.Collections.Generic.List[string]
  $counts = Get-ObjectValue -Object $Narrative -Name "exact_coverage_counts"
  if ($counts) {
    foreach ($property in @($counts.PSObject.Properties | Sort-Object Name)) {
      $value = $property.Value
      $total = Get-ObjectNumber -Object $value -Names @("total")
      $full = Get-ObjectNumber -Object $value -Names @("full_text", "full")
      $metadata = Get-ObjectNumber -Object $value -Names @("metadata_only", "metadata")
      if ($total -gt 0 -or ($full + $metadata) -gt 0) {
        $label = $property.Name
        if ($metadata -gt 0 -and $full -eq 0) {
          $covered.Add("$label metadata")
        }
        else {
          $covered.Add($label)
        }
      }
    }
  }

  if ($covered.Count -eq 0) {
    foreach ($group in @(Get-ObjectValue -Object $Narrative -Name "source_group_framing")) {
      $name = Get-ObjectValue -Object $group -Name "source_group"
      if ($name) { $covered.Add([string]$name) }
    }
  }

  if ($covered.Count -eq 0) { return "Limited retained coverage" }
  return (@($covered.ToArray()) | Select-Object -First 10) -join ", "
}

function Get-NarrativeLimitedCoverageText {
  param([object] $Narrative)

  $items = New-Object System.Collections.Generic.List[string]
  foreach ($gap in @(Get-ObjectValue -Object $Narrative -Name "coverage_gaps")) {
    if (-not $gap) { continue }
    $text = [string]$gap
    $text = $text -replace "(?i):\s*not represented in the current dataset\.?", ""
    $text = $text -replace "(?i):\s*limited metadata-only signal within the current dataset\.?", " metadata-only"
    if (-not [string]::IsNullOrWhiteSpace($text)) { $items.Add($text.Trim()) }
  }

  if ($items.Count -eq 0) {
    $ownership = Get-ObjectValue -Object $Narrative -Name "narrative_ownership"
    foreach ($name in @(Get-ObjectValue -Object $ownership -Name "thin_or_absent_coverage")) {
      if ($name) { $items.Add([string]$name) }
    }
  }

  if ($items.Count -eq 0) { return "No major gap detected in retained records" }
  return (@($items.ToArray()) | Select-Object -Unique -First 8) -join ", "
}

function Get-BehaviorSourceGroup {
  param([string] $Source)

  if ($Source -match "(?i)^(AP News|AP|Reuters)$") { return "AP/Reuters" }
  if ($Source -match "(?i)^(CNN|NBC News|NBC)$") { return "CNN/NBC" }
  if ($Source -match "(?i)^Fox") { return "Fox" }
  if ($Source -match "(?i)^(BBC News|BBC|France24|The Guardian|Guardian|Deutsche Welle)$") { return "BBC/France24/Guardian" }
  if ($Source -match "(?i)^Al Jazeera") { return "Al Jazeera" }
  if ($Source -match "(?i)^(CNBC|Bloomberg|Financial Times|Wall Street Journal|WSJ|Yahoo Finance)$") { return "CNBC/Bloomberg/FT/WSJ" }
  if ($Source -match "(?i)^(Politico|Axios)$") { return "Politico/Axios" }
  return "Other"
}

function Get-FrameBucketName {
  param([string] $Frame)

  if ($Frame -match "(?i)diplomatic|institutional") { return "Institutional" }
  if ($Frame -match "(?i)security|military|regional stability") { return "Security" }
  if ($Frame -match "(?i)humanitarian|public health") { return "Humanitarian" }
  if ($Frame -match "(?i)economic|market|energy|climate") { return "Economic" }
  if ($Frame -match "(?i)political|legal|governance|immigration|election|culture") { return "Political" }
  if ($Frame) { return $Frame }
  return "Unclassified"
}

function Get-GroupBaselineFrame {
  param(
    [object[]] $HistoricalRows,
    [string] $SourceGroup
  )

  $frames = @(
    foreach ($row in @($HistoricalRows)) {
      $source = Get-ObjectValue -Object $row -Name "source"
      if ((Get-BehaviorSourceGroup -Source $source) -eq $SourceGroup) {
        $frame = Get-ObjectValue -Object $row -Name "baseline_dominant_frame"
        if ($frame) { [string]$frame }
      }
    }
  )

  if ($frames.Count -eq 0) { return "Insufficient baseline" }
  return (@($frames | Group-Object | Sort-Object @{ Expression = "Count"; Descending = $true }, Name | Select-Object -First 1).Name)
}

function Get-StoryFrameDeviation {
  param(
    [string] $BaselineFrame,
    [string] $TodayFrame
  )

  if (-not $BaselineFrame -or $BaselineFrame -eq "Insufficient baseline" -or -not $TodayFrame) { return "Insufficient" }
  if ($BaselineFrame -eq $TodayFrame) { return "Low" }
  if ((Get-FrameBucketName -Frame $BaselineFrame) -eq (Get-FrameBucketName -Frame $TodayFrame)) { return "Moderate" }
  return "High"
}

function Get-BiasPatternLabel {
  param([string] $Frame)

  if ($Frame -match "(?i)diplomatic|institutional") { return "Institutional Bias" }
  if ($Frame -match "(?i)security|military") { return "Security Bias" }
  if ($Frame -match "(?i)humanitarian|public health") { return "Humanitarian Bias" }
  if ($Frame -match "(?i)economic|market|energy") { return "Economic Bias" }
  if ($Frame -match "(?i)legal") { return "Legal/Procedural Bias" }
  if ($Frame -match "(?i)political|governance|election") { return "Political-Process Bias" }
  if ($Frame -match "(?i)regional stability") { return "Regional Perspective Bias" }
  return "Observable Emphasis"
}

function Get-SourceSimilarityWhy {
  param(
    [string] $SourceA,
    [string] $SourceB
  )

  $groupA = Get-BehaviorSourceGroup -Source $SourceA
  $groupB = Get-BehaviorSourceGroup -Source $SourceB
  if ($groupA -eq $groupB) {
    switch ($groupA) {
      "AP/Reuters" { return "Similar institutional and factual-baseline framing." }
      "CNN/NBC" { return "Similar U.S. mainstream political/governance emphasis." }
      "CNBC/Bloomberg/FT/WSJ" { return "Similar financial, market, and economic emphasis." }
      "BBC/France24/Guardian" { return "Similar international-governance and institutional emphasis." }
      default { return "Similar frame, topic, and entity distribution in the current archive." }
    }
  }
  return "Similarity is based on frame, topic, entity, and narrative overlap in the archive."
}

function Get-SourceSimilarityConfidence {
  param([object] $Row)

  $confidence = Get-ObjectValue -Object $Row -Name "similarity_confidence"
  if ($confidence) { return [string]$confidence }

  $articlesA = Get-ObjectNumber -Object $Row -Names @("articles_a")
  $articlesB = Get-ObjectNumber -Object $Row -Names @("articles_b")
  $sharedTopics = Get-ObjectNumber -Object $Row -Names @("shared_topics")
  $sharedEntities = Get-ObjectNumber -Object $Row -Names @("shared_entities")
  $archiveDays = Get-ObjectNumber -Object $Row -Names @("archive_days")

  if ($articlesA -ge 20 -and $articlesB -ge 20 -and $sharedTopics -ge 5 -and $sharedEntities -ge 5 -and $archiveDays -ge 30) {
    return "High"
  }
  if ($articlesA -ge 10 -and $articlesB -ge 10 -and $sharedTopics -ge 3 -and $sharedEntities -ge 3 -and $archiveDays -ge 14) {
    return "Moderate"
  }
  return "Low"
}

function Test-SourceSimilarityShown {
  param([object] $Row)

  $confidence = Get-SourceSimilarityConfidence -Row $Row
  return ($confidence -in @("High", "Moderate"))
}

function Get-SourceGroupDisplayLabel {
  param([AllowNull()][string] $SourceGroup)

  $group = if ($SourceGroup) { ([string]$SourceGroup).Trim().ToLowerInvariant() } else { "" }
  switch ($group) {
    "wire_institutional" { return "AP/Reuters" }
    "ap/reuters" { return "AP/Reuters" }
    "us_mainstream" { return "CNN/NBC" }
    "cnn/nbc" { return "CNN/NBC" }
    "security_political" { return "Fox" }
    "fox" { return "Fox" }
    "international_governance" { return "BBC/France24/Guardian" }
    "bbc/france24/guardian" { return "BBC/France24/Guardian" }
    "regional_humanitarian" { return "Al Jazeera" }
    "al jazeera" { return "Al Jazeera" }
    "financial_market" { return "CNBC/Bloomberg/FT/WSJ" }
    "cnbc/bloomberg/ft/wsj" { return "CNBC/Bloomberg/FT/WSJ" }
    "policy_signal" { return "Politico/Axios" }
    "politico/axios" { return "Politico/Axios" }
    default { if ($SourceGroup) { return [string]$SourceGroup } else { return "Other" } }
  }
}
