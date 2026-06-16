<#
Utility Engine

Shared low-level helpers for object/row access, text cleanup, boilerplate removal, display formatting, and record identity. These helpers are intentionally generic and are used by several engines.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-RowValue {
  param(
    [AllowNull()][object] $Row,
    [string] $Name
  )

  if ($null -eq $Row -or [string]::IsNullOrWhiteSpace($Name)) {
    return ""
  }

  try {
    $property = $Row.PSObject.Properties[$Name]
  }
  catch {
    return ""
  }
  if ($null -eq $property -or $null -eq $property.Value) {
    return ""
  }

  return ([string]$property.Value).Trim()
}

function Get-FirstRowValue {
  param(
    [AllowNull()][object] $Row,
    [string[]] $Names
  )

  foreach ($name in @($Names)) {
    $value = Get-RowValue -Row $Row -Name $name
    if (-not [string]::IsNullOrWhiteSpace($value)) { return $value }
  }
  return ""
}

function Format-ReportText {
  param(
    [string] $Text,
    [int] $MaxChars = 0
  )

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return ""
  }

  $clean = [regex]::Replace($Text, "\s+", " ").Trim()
  $fence = ([string][char]96) + ([string][char]96) + ([string][char]96)
  $clean = $clean.Replace($fence, "'''")
  if ($MaxChars -gt 0 -and $clean.Length -gt $MaxChars) {
    return $clean.Substring(0, $MaxChars).TrimEnd() + " ... [excerpt]"
  }

  return $clean
}

function Limit-ReportWords {
  param(
    [string] $Text,
    [int] $MaxWords = 60
  )

  if ([string]::IsNullOrWhiteSpace($Text) -or $MaxWords -le 0) {
    return $Text
  }

  $words = @($Text -split "\s+" | Where-Object { $_ })
  if ($words.Count -le $MaxWords) {
    return $Text
  }

  return (($words | Select-Object -First $MaxWords) -join " ") + " ... [excerpt]"
}

function ConvertTo-DisplayValue {
  param([string] $Value)

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  $words = @(
    $Value -split "_" |
      Where-Object { $_ } |
      ForEach-Object {
        if ($_.Length -eq 1) {
          $_.ToUpperInvariant()
        }
        else {
          $_.Substring(0, 1).ToUpperInvariant() + $_.Substring(1).ToLowerInvariant()
        }
      }
  )

  return ($words -join " ")
}

function ConvertTo-BoolString {
  param([string] $Value)

  if ([string]::IsNullOrWhiteSpace($Value)) {
    return ""
  }

  if ($Value -match "(?i)^(true|1|yes)$") {
    return "True"
  }
  if ($Value -match "(?i)^(false|0|no)$") {
    return "False"
  }

  return $Value
}

function Get-RecordPublishedDate {
  param([AllowNull()][object] $Record)

  foreach ($name in @("published_at", "publish_date", "published", "date", "publishedAt")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      try { return [datetime]$value } catch {}
    }
  }

  return $null
}

function Test-IsStaleArticleRow {
  param(
    [AllowNull()][object] $Row,
    [datetime] $ReportDate,
    [int] $WindowDays = 7
  )

  $published = Get-RecordPublishedDate -Record $Row
  if ($null -eq $published) { return $false }
  $cutoff = $ReportDate.Date.AddDays(-1 * [Math]::Max(1, $WindowDays))
  return ($published.Date -lt $cutoff)
}

function Get-RecordEntityText {
  param([AllowNull()][object] $Record)

  $items = New-Object System.Collections.Generic.List[string]
  foreach ($name in @("entities", "countries", "people", "organizations", "companies")) {
    foreach ($value in @(Get-ObjectValue -Object $Record -Name $name)) {
      if (-not $value) { continue }
      if ($value -is [string]) {
        $items.Add([string]$value)
      }
      else {
        $entityName = Get-ObjectValue -Object $value -Name "name"
        if (-not $entityName) { $entityName = Get-ObjectValue -Object $value -Name "entity" }
        if ($entityName) { $items.Add([string]$entityName) }
      }
    }
  }

  return (@($items.ToArray()) | Where-Object { $_ -and -not (Test-MetadataEntityName -Entity $_) } | Select-Object -Unique) -join "; "
}

function Test-IsNprRecord {
  param([object] $Row)

  $combined = @(
    Get-RowValue -Row $Row -Name "outlet"
    Get-RowValue -Row $Row -Name "source_name"
    Get-RowValue -Row $Row -Name "canonical_outlet"
    Get-RowValue -Row $Row -Name "source_id"
    Get-RowValue -Row $Row -Name "link"
    Get-RowValue -Row $Row -Name "url"
    Get-RowValue -Row $Row -Name "canonical_url"
  ) -join " "

  return ($combined -match "(?i)\bnpr\b|national public radio|npr\.org|national-public-radio")
}

# Safely read a property from PSCustomObject, hashtable, or loose object shapes.
function Get-ObjectValue {
  param(
    [AllowNull()][object] $Object,
    [string] $Name
  )

  if ($null -eq $Object -or [string]::IsNullOrWhiteSpace($Name)) {
    return $null
  }

  $property = $Object.PSObject.Properties[$Name]
  if ($null -eq $property) {
    return $null
  }

  return $property.Value
}

function Get-ObjectNumber {
  param(
    [AllowNull()][object] $Object,
    [string[]] $Names
  )

  foreach ($name in $Names) {
    $value = Get-ObjectValue -Object $Object -Name $name
    if ($null -ne $value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      try { return [double]$value } catch {}
    }
  }

  return 0.0
}

function Get-EvidenceBoilerplateRegex {
  return "(?i)(fox news channel offers|newsletter signup|subscribe to continue|cookie settings|enable javascript|contributed reporting|contributed to this report|reports on world news|is based in|senior white house correspondent|digital editor|senior reporter|platforms editor|breaking news reporter|is\s+(?:a|an|the)?\s*[^.]{0,120}\b(correspondent|reporter|editor|producer|writer)\b\s+(for|at|with)\s+(nbc news|cnn|fox news|ap|the associated press|bbc news|reuters))"
}

function Test-EvidenceBoilerplateText {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return $false
  }

  return ([string]$Text -match (Get-EvidenceBoilerplateRegex))
}

# Strip author bios and publisher boilerplate before evidence reaches reports or appendices.
function Get-CleanEvidenceExcerpt {
  param(
    [AllowNull()][string] $Title,
    [AllowNull()][string] $Description,
    [AllowNull()][string] $ArticleText,
    [AllowNull()][string] $Excerpt,
    [int] $MaxChars = 360
  )

  $candidate = if (-not [string]::IsNullOrWhiteSpace($Excerpt)) { [string]$Excerpt } elseif (-not [string]::IsNullOrWhiteSpace($Description)) { [string]$Description } else { [string]$ArticleText }
  $flagged = Test-EvidenceBoilerplateText -Text (($Title, $Description, $ArticleText, $Excerpt) -join " ")
  $removed = $false
  $action = "kept"

  if (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-EvidenceBoilerplateText -Text $candidate)) {
    $removed = $true
    $action = "removed_boilerplate"
    if (-not [string]::IsNullOrWhiteSpace($Description) -and -not (Test-EvidenceBoilerplateText -Text $Description)) {
      $candidate = [string]$Description
      $action = "used_description_fallback"
    }
    elseif (-not [string]::IsNullOrWhiteSpace($ArticleText) -and -not (Test-EvidenceBoilerplateText -Text $ArticleText)) {
      $candidate = [string]$ArticleText
      $action = "used_article_text_fallback"
    }
    else {
      $candidate = ""
    }
  }

  if ([string]::IsNullOrWhiteSpace($candidate) -and -not [string]::IsNullOrWhiteSpace($Description) -and -not (Test-EvidenceBoilerplateText -Text $Description)) {
    $candidate = [string]$Description
    if ($flagged) { $action = "used_description_fallback" }
  }

  if ([string]::IsNullOrWhiteSpace($candidate) -and -not [string]::IsNullOrWhiteSpace($Title) -and -not (Test-EvidenceBoilerplateText -Text $Title)) {
    $candidate = [string]$Title
    if ($flagged) { $action = "used_title_fallback" }
  }

  $candidate = [regex]::Replace([string]$candidate, "\s+", " ").Trim()
  $remaining = (-not [string]::IsNullOrWhiteSpace($candidate) -and (Test-EvidenceBoilerplateText -Text $candidate))
  if ($remaining) {
    $candidate = ""
    $action = "excluded_boilerplate_remaining"
  }
  elseif ([string]::IsNullOrWhiteSpace($candidate)) {
    $action = if ($flagged) { "excluded_no_clean_excerpt" } else { "no_excerpt" }
  }

  if (-not [string]::IsNullOrWhiteSpace($candidate) -and $MaxChars -gt 0) {
    $candidate = Format-ReportText -Text $candidate -MaxChars $MaxChars
    $candidate = Limit-ReportWords -Text $candidate -MaxWords 70
  }

  return [pscustomobject][ordered]@{
    boilerplate_detected = [bool]$flagged
    boilerplate_removed = [bool]$removed
    boilerplate_remaining = [bool]$remaining
    cleaned_excerpt = $candidate
    cleaned_excerpt_length = if ($candidate) { $candidate.Length } else { 0 }
    final_action = $action
  }
}

# Pick the best available title/headline field for display and matching.
function Get-RecordDisplayTitle {
  param([AllowNull()][object] $Record)

  foreach ($name in @("title", "headline", "article_title")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }
  return ""
}

function Get-RecordDisplaySource {
  param([AllowNull()][object] $Record)

  foreach ($name in @("outlet", "source", "canonical_outlet", "source_name")) {
    $value = Get-ObjectValue -Object $Record -Name $name
    if ($value -and -not [string]::IsNullOrWhiteSpace([string]$value)) {
      return [string]$value
    }
  }
  return ""
}

function Get-NormalizedRecordTitleKey {
  param([AllowNull()][string] $Title)

  if ([string]::IsNullOrWhiteSpace($Title)) {
    return ""
  }

  return ([regex]::Replace(([string]$Title).ToLowerInvariant(), "[^a-z0-9]+", " ")).Trim()
}

function Get-RecordRelevanceNumber {
  param([AllowNull()][object] $Record)

  return Get-ObjectNumber -Object $Record -Names @("relevance_score", "intelligence_relevance_score", "news_quality_score", "score")
}

function Get-RecordContentWeightNumber {
  param([AllowNull()][object] $Record)

  $weight = Get-ObjectNumber -Object $Record -Names @("content_weight", "weight")
  if ($weight -gt 0) { return $weight }
  $access = [string](Get-ObjectValue -Object $Record -Name "access_status")
  $role = [string](Get-ObjectValue -Object $Record -Name "source_role")
  $source = Get-RecordDisplaySource -Record $Record
  return Get-DefaultContentWeightForOutlet -Outlet $source -AccessStatus $access -SourceRole $role
}
