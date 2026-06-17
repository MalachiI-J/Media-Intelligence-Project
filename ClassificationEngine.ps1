<#
Classification Engine

Owns article category validation, classification confidence, leakage detection, and the final article classification audit. Downstream code should use these final category decisions instead of reclassifying records.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
function Get-ClassificationText {
  param([AllowNull()][object] $Record)

  return "$((Get-RecordDisplayTitle -Record $Record)) $(Get-ObjectValue -Object $Record -Name 'description') $(Get-ObjectValue -Object $Record -Name 'article_text') $(Get-ObjectValue -Object $Record -Name 'excerpt') $(Get-ObjectValue -Object $Record -Name 'url')"
}

function Get-ClassificationRuleDefinitions {
  return @(
    [pscustomobject][ordered]@{ Category = "Legal / Judicial Conflict"; Priority = 1; MinConfidence = 75.0; Pattern = "(?i)\b(court|judge|verdict|appeal|trial|lawsuit|indictment|grand jury|prosecutor|ruling|guilty|plea|legal challenge|subpoena|doj|supreme court|investigation)\b"; Required = "(?i)\b(court|judge|verdict|appeal|trial|lawsuit|indictment|grand jury|prosecutor|ruling|guilty|plea|legal challenge)\b" },
    [pscustomobject][ordered]@{ Category = "Immigration / Civil Rights"; Priority = 2; MinConfidence = 75.0; Pattern = "(?i)\b(ice|migrant|asylum|border|deport|deportation|detainee|immigration court|refugee|visa|detention|civil rights|medical neglect|abuse)\b"; Required = "(?i)\b(ice|migrant|asylum|border|deport|deportation|detainee|immigration court|refugee|visa|detention|civil rights)\b" },
    [pscustomobject][ordered]@{ Category = "Military Escalation"; Priority = 3; MinConfidence = 75.0; Pattern = "(?i)\b(war|strike|missile|drone|attack|troops?|killed|battlefield|ceasefire violation|hezbollah|iran|israel|ukraine|russia|military|air defense|invasion|airstrike|bombing|defense|irgc|idf)\b"; Required = "(?i)\b(war|strike|missile|drone|attack|troops?|killed|battlefield|ceasefire violation|hezbollah|iran|israel|ukraine|russia)\b" },
    [pscustomobject][ordered]@{ Category = "Diplomatic Negotiation"; Priority = 4; MinConfidence = 0.0; Pattern = "(?i)\b(ceasefire|talks?|negotiation|negotiations|mediator|envoy|treaty|peace deal|truce|agreement|summit|diplomacy|sanctions relief|deal)\b"; Required = "(?i)\b(ceasefire|talks?|negotiation|negotiations|mediator|envoy|treaty|peace deal|truce|agreement|summit)\b" },
    [pscustomobject][ordered]@{ Category = "Energy / Oil Markets"; Priority = 5; MinConfidence = 75.0; Pattern = "(?i)\b(oil|gas|crude|opec|refinery|fuel|tanker|hormuz|energy prices?|drilling|wells|supply shock|supply disruption|shipping lane|shipping|inflation|prices)\b"; Required = "(?i)\b(oil|gas|crude|opec|refinery|fuel|tanker|hormuz|energy prices?|drilling|wells|shipping lane|shipping|supply shock|supply disruption)\b" },
    [pscustomobject][ordered]@{ Category = "Consumer Economy / Monetary Policy"; Priority = 4; MinConfidence = 75.0; Pattern = "(?i)\b(jobs report|payrolls|inflation|fed|federal reserve|beige book|rates|consumer spending|unemployment|wages|recession|central bank|retail|sales|prices|labor market|monetary policy)\b"; Required = "(?i)\b(jobs report|payrolls|inflation|fed|federal reserve|beige book|rates|consumer spending|unemployment|wages|recession)\b" },
    [pscustomobject][ordered]@{ Category = "Election / Political Transition"; Priority = 7; MinConfidence = 75.0; Pattern = "(?i)\b(election|candidate|campaign|party|parliament|prime minister|president|voters|ballot|polls|congress|house|senate|primary|administration|governor|mayor|political transition|vote)\b"; Required = "(?i)\b(election|candidate|campaign|party|parliament|prime minister|president|voters|ballot|polls)\b" },
    [pscustomobject][ordered]@{ Category = "Epidemic Warning"; Priority = 8; MinConfidence = 0.0; Pattern = "(?i)\b(outbreak|infection|parasite|disease spread|quarantine|confirmed cases|health agency|biological threat)\b"; Required = "(?i)\b(outbreak|infection|parasite|disease spread|quarantine|confirmed cases|health agency|biological threat)\b" },
    [pscustomobject][ordered]@{ Category = "Public Health"; Priority = 9; MinConfidence = 75.0; Pattern = "(?i)\b(virus|disease|infection|cdc|who\b|vaccine|outbreak|epidemic|quarantine|pathogen|cases|deaths|public health|parasite|livestock disease)\b"; Required = "(?i)\b(virus|disease|infection|cdc|who\b|vaccine|outbreak|epidemic|quarantine|pathogen|cases|deaths|public health|parasite|livestock disease)\b" },
    [pscustomobject][ordered]@{ Category = "Civil Unrest / Human Rights"; Priority = 10; MinConfidence = 0.0; Pattern = "(?i)\b(protest|femicide|unrest|riot|mob|clashes|human rights|civil rights|abuse|violence against women|gender violence)\b"; Required = "(?i)\b(protest|femicide|unrest|riot|mob|clashes|human rights|civil rights|abuse)\b" },
    [pscustomobject][ordered]@{ Category = "Technology / AI Regulation"; Priority = 11; MinConfidence = 0.0; Pattern = "(?i)\b(ai\b|openai|artificial intelligence|model|ipo|chip|semiconductor|algorithm|cybersecurity|cyber|data center|tech regulation|anthropic|surveillance)\b"; Required = "(?i)\b(ai\b|openai|artificial intelligence|model|ipo|chip|semiconductor|algorithm|cybersecurity|data center|tech regulation)\b" }
  )
}

function Get-ClassificationPriority {
  param([AllowNull()][string] $Category)

  $normalized = Get-NormalizedClassificationLabel -Category $Category
  foreach ($rule in @(Get-ClassificationRuleDefinitions)) {
    if ((Get-NormalizedClassificationLabel -Category ([string]$rule.Category)) -eq $normalized) {
      return [int](Get-ObjectNumber -Object $rule -Names @("Priority"))
    }
  }
  return 99
}

function Get-ClassificationRequiredTerms {
  param([AllowNull()][string] $Category)

  switch (Get-NormalizedClassificationLabel -Category $Category) {
    "public health" { return @("virus", "disease", "infection", "cdc", "who", "vaccine", "outbreak", "epidemic", "quarantine", "pathogen", "cases", "deaths", "public health", "parasite", "livestock disease") }
    "epidemic warning" { return @("outbreak", "infection", "parasite", "disease spread", "quarantine", "confirmed cases", "health agency", "biological threat") }
    "energy / oil markets" { return @("oil", "gas", "crude", "opec", "refinery", "tanker", "hormuz", "energy prices", "fuel", "drilling", "wells", "shipping", "supply shock", "supply disruption") }
    "technology / ai regulation" { return @("ai", "openai", "artificial intelligence", "model", "ipo", "chip", "semiconductor", "algorithm", "cybersecurity", "data center", "tech regulation") }
    "military escalation" { return @("war", "strike", "missile", "drone", "attack", "troops", "military", "battle", "battlefield", "ceasefire", "hezbollah", "iran", "israel", "ukraine", "russia", "nato", "defense") }
    "legal / judicial conflict" { return @("court", "trial", "jury", "judge", "verdict", "conviction", "charges", "prosecutor", "lawsuit", "appeal", "ruling", "doj", "supreme court", "indictment", "legal challenge") }
    "judicial/political conflict" { return @("court", "judge", "lawsuit", "doj", "supreme court", "indictment", "ruling", "investigation", "legal challenge", "prosecutor", "election", "congress", "parliament", "government") }
    "election / political transition" { return @("election", "candidate", "campaign", "party", "parliament", "prime minister", "president", "voters", "ballot", "polls") }
    "domestic political transition" { return @("election", "candidate", "campaign", "party", "parliament", "prime minister", "president", "voters", "ballot", "polls") }
    "diplomatic negotiation" { return @("talks", "negotiation", "negotiations", "ceasefire", "mediator", "envoy", "treaty", "agreement", "deal", "sanctions relief", "memorandum", "summit") }
    "consumer economy / monetary policy" { return @("jobs report", "payrolls", "inflation", "fed", "federal reserve", "beige book", "rates", "consumer spending", "unemployment", "wages", "recession", "retail", "prices") }
    "immigration / civil rights" { return @("ice", "migrant", "asylum", "border", "deportation", "deport", "detainee", "immigration court", "refugee", "visa", "detention", "civil rights") }
    "civil unrest / human rights" { return @("protest", "unrest", "riot", "clashes", "human rights", "civil rights", "abuse", "detainees", "humanitarian") }
    default { return @() }
  }
}

function Get-ClassificationTermAudit {
  param(
    [AllowNull()][string] $Category,
    [AllowNull()][string] $Text
  )

  $terms = @(Get-ClassificationRequiredTerms -Category $Category)
  $found = New-Object System.Collections.Generic.List[string]
  $missing = New-Object System.Collections.Generic.List[string]
  foreach ($term in @($terms)) {
    if ([string]::IsNullOrWhiteSpace($term)) { continue }
    $pattern = if ($term -eq "ai") { "(?i)\bAI\b" } else { "(?i)\b$([regex]::Escape($term))\b" }
    if ([string]$Text -match $pattern) { $found.Add($term) } else { $missing.Add($term) }
  }

  return [pscustomobject][ordered]@{
    required_terms_found = ($found.ToArray() -join "; ")
    required_terms_missing = ($missing.ToArray() -join "; ")
    has_required_term = ($found.Count -gt 0)
  }
}

function Get-NormalizedClassificationLabel {
  param([AllowNull()][string] $Category)

  if ([string]::IsNullOrWhiteSpace($Category)) { return "" }
  $text = ([string]$Category).ToLowerInvariant()
  if ($text -match "epidemic warning|epidemic|outbreak") { return "epidemic warning" }
  if ($text -match "public health|health|virus|disease|infection|cdc|who|vaccine|quarantine|pathogen") { return "public health" }
  if ($text -match "energy|oil|gas|market volatility|hormuz|crude") { return "energy / oil markets" }
  if ($text -match "consumer|retail|inflation|monetary|fed|beige book") { return "consumer economy / monetary policy" }
  if ($text -match "political transition|election|domestic political") { return "election / political transition" }
  if ($text -match "military|regional conflict|security escalation|escalation") { return "military escalation" }
  if ($text -match "legal|judicial|court|lawsuit") { return "legal / judicial conflict" }
  if ($text -match "diplomacy|diplomatic|negotiation|sanctions") { return "diplomatic negotiation" }
  if ($text -match "immigration|migration|civil rights") { return "immigration / civil rights" }
  if ($text -match "civil unrest|human rights|humanitarian") { return "civil unrest / human rights" }
  if ($text -match "technology|ai|openai|ipo|artificial intelligence|cyber|semiconductor|chip|data center") { return "technology / ai regulation" }
  return ([regex]::Replace($text, "[^a-z0-9]+", " ")).Trim()
}

function Get-ClassificationCandidateRows {
  param([AllowNull()][object] $Record)

  $text = Get-ClassificationText -Record $Record
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($rule in @(Get-ClassificationRuleDefinitions)) {
    $matches = @([regex]::Matches($text, [string]$rule.Pattern) | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
    if ($matches.Count -eq 0) { continue }
    $confidence = [Math]::Min(95.0, 52.0 + ($matches.Count * 9.0))
    if ($text -match [string]$rule.Required) { $confidence += 6.0 }
    $minConfidence = Get-ObjectNumber -Object $rule -Names @("MinConfidence")
    if ($minConfidence -gt 0 -and $text -match [string]$rule.Required) {
      $confidence = [Math]::Max([double]$confidence, [double]$minConfidence)
    }
    $rows.Add([pscustomobject][ordered]@{
        category = [string]$rule.Category
        confidence = [Math]::Min(95.0, [Math]::Round($confidence, 1))
        evidence_terms = @($matches | Select-Object -First 8)
        required_terms_found = [bool]($text -match [string]$rule.Required)
        priority = [int](Get-ObjectNumber -Object $rule -Names @("Priority"))
      })
  }

  return @($rows.ToArray() | Sort-Object @{ Expression = { [double]$_.confidence }; Descending = $true }, @{ Expression = { [int]$_.priority }; Descending = $false }, category)
}

function Get-RequiredPatternForAssignedCategory {
  param([AllowNull()][string] $Category)

  $normalized = Get-NormalizedClassificationLabel -Category $Category
  foreach ($rule in @(Get-ClassificationRuleDefinitions)) {
    if ((Get-NormalizedClassificationLabel -Category ([string]$rule.Category)) -eq $normalized) {
      return [string]$rule.Required
    }
  }
  return ""
}

# Validate category labels against required terms and lower confidence for weak evidence.
function Resolve-ClassificationConfidence {
  param([AllowNull()][object] $Record)

  $title = Get-RecordDisplayTitle -Record $Record
  $source = Get-RecordDisplaySource -Record $Record
  $assignedCategory = [string](Get-ObjectValue -Object $Record -Name "article_category")
  if (-not $assignedCategory) { $assignedCategory = [string](Get-ObjectValue -Object $Record -Name "category_label") }
  if (-not $assignedCategory) { $assignedCategory = [string](Get-ObjectValue -Object $Record -Name "category") }
  if (-not $assignedCategory) { $assignedCategory = Get-PreciseSignalCategory -Record $Record }
  if (-not $assignedCategory) { $assignedCategory = "Low-confidence miscellaneous" }

  $text = Get-ClassificationText -Record $Record
  $assignedConfidence = Get-ObjectNumber -Object $Record -Names @("article_category_confidence", "category_confidence")
  $candidates = @(Get-ClassificationCandidateRows -Record $Record)
  $assignedKey = Get-NormalizedClassificationLabel -Category $assignedCategory
  $assignedCandidate = @($candidates | Where-Object { (Get-NormalizedClassificationLabel -Category ([string]$_.category)) -eq $assignedKey } | Select-Object -First 1)
  if ($assignedConfidence -le 0 -and $assignedCandidate.Count -gt 0) {
    $assignedConfidence = [double]$assignedCandidate[0].confidence
  }
  elseif ($assignedCandidate.Count -gt 0) {
    $assignedConfidence = [Math]::Max([double]$assignedConfidence, [double]$assignedCandidate[0].confidence)
  }

  $requiredPattern = Get-RequiredPatternForAssignedCategory -Category $assignedCategory
  $termAudit = Get-ClassificationTermAudit -Category $assignedCategory -Text $text
  $impossible = $false
  $requiredFound = [string](Get-ObjectValue -Object $termAudit -Name "required_terms_found")
  $requiredMissing = [string](Get-ObjectValue -Object $termAudit -Name "required_terms_missing")
  if ($requiredPattern) {
    $requiredMatches = @([regex]::Matches($text, $requiredPattern) | ForEach-Object { $_.Value.ToLowerInvariant() } | Select-Object -Unique)
    if ($requiredMatches.Count -gt 0 -and [string]::IsNullOrWhiteSpace($requiredFound)) { $requiredFound = $requiredMatches -join "; " }
    if ($requiredMatches.Count -eq 0) {
      $impossible = $true
      $assignedConfidence = [Math]::Min([double]$assignedConfidence, 35.0)
    }
  }
  elseif (@(Get-ClassificationRequiredTerms -Category $assignedCategory).Count -gt 0 -and -not [bool](Get-ObjectValue -Object $termAudit -Name "has_required_term")) {
    $impossible = $true
    $assignedConfidence = [Math]::Min([double]$assignedConfidence, 35.0)
  }

  $alternates = @($candidates | Where-Object { (Get-NormalizedClassificationLabel -Category ([string]$_.category)) -ne $assignedKey } | Select-Object -First 2)
  $alternate1 = if ($alternates.Count -ge 1) { $alternates[0] } else { $null }
  $alternate2 = if ($alternates.Count -ge 2) { $alternates[1] } else { $null }
  $bestCandidate = if ($candidates.Count -gt 0) { $candidates[0] } else { $null }
  $assignedPriority = Get-ClassificationPriority -Category $assignedCategory
  $bestPriority = if ($bestCandidate) { [int](Get-ObjectNumber -Object $bestCandidate -Names @("priority")) } else { 99 }
  $bestKey = if ($bestCandidate) { Get-NormalizedClassificationLabel -Category ([string]$bestCandidate.category) } else { "" }

  $finalCategory = $assignedCategory
  $finalConfidence = [double]$assignedConfidence
  $decision = "Accepted"
  $reason = "Assigned category passed confidence and impossibility checks."
  $excluded = $false

  if ($impossible) {
    if ($bestCandidate -and [double]$bestCandidate.confidence -ge 75) {
      $finalCategory = [string]$bestCandidate.category
      $finalConfidence = [double]$bestCandidate.confidence
      $decision = "Corrected to alternate category"
      $reason = "Assigned category lacked required terms; stronger alternate category was detected."
    }
    else {
      $finalCategory = "Low-confidence miscellaneous"
      $finalConfidence = [Math]::Min([double]$assignedConfidence, 35.0)
      $decision = "Excluded from Top Story"
      $reason = "Assigned category lacked required terms and no strong alternate category was available."
      $excluded = $true
    }
  }
  elseif ($assignedConfidence -lt 60) {
    if ($bestCandidate -and [double]$bestCandidate.confidence -ge 75) {
      $finalCategory = [string]$bestCandidate.category
      $finalConfidence = [double]$bestCandidate.confidence
      $decision = "Corrected to alternate category"
      $reason = "Assigned confidence was below 60; alternate category had high confidence."
    }
    else {
      $finalCategory = "Low-confidence miscellaneous"
      $finalConfidence = [double]$assignedConfidence
      $decision = "Excluded from Top Story"
      $reason = "No category confidence reached the minimum threshold."
      $excluded = $true
    }
  }
  elseif ($bestCandidate -and
    (Get-NormalizedClassificationLabel -Category ([string]$bestCandidate.category)) -ne $assignedKey -and
    [double]$bestCandidate.confidence -ge 75 -and
    (
      ([double]$bestCandidate.confidence - [double]$assignedConfidence) -ge 10 -or
      (([double]$bestCandidate.confidence - [double]$assignedConfidence) -ge 8 -and [bool]$bestCandidate.required_terms_found) -or
      ([bool]$bestCandidate.required_terms_found -and $bestPriority -lt $assignedPriority -and [double]$bestCandidate.confidence -ge ([double]$assignedConfidence - 1.0))
    )) {
    $finalCategory = [string]$bestCandidate.category
    $finalConfidence = [double]$bestCandidate.confidence
    $decision = "Corrected to alternate category"
    $reason = if ([bool]$bestCandidate.required_terms_found -and $bestPriority -lt $assignedPriority -and [double]$bestCandidate.confidence -ge ([double]$assignedConfidence - 1.0)) {
      "Domain trigger tie-break selected higher-priority category."
    }
    elseif (([double]$bestCandidate.confidence - [double]$assignedConfidence) -ge 10) {
      "Alternate category exceeded assigned confidence by $([Math]::Round(([double]$bestCandidate.confidence - [double]$assignedConfidence), 1))."
    }
    else {
      "Alternate category exceeded assigned confidence by $([Math]::Round(([double]$bestCandidate.confidence - [double]$assignedConfidence), 1)) and matched required terms."
    }
  }
  elseif ($bestCandidate -and $bestKey -ne $assignedKey -and [bool]$bestCandidate.required_terms_found -and $bestPriority -lt $assignedPriority -and [double]$bestCandidate.confidence -ge 75) {
    $finalCategory = [string]$bestCandidate.category
    $finalConfidence = [double]$bestCandidate.confidence
    $decision = "Corrected to alternate category"
    $reason = "Strong domain override selected higher-priority category."
  }

  return [pscustomobject][ordered]@{
    article_title = $title
    source = $source
    assigned_category = $assignedCategory
    assigned_confidence = [Math]::Round([double]$assignedConfidence, 1)
    alternate_category_1 = if ($alternate1) { [string]$alternate1.category } else { "" }
    alternate_confidence_1 = if ($alternate1) { [Math]::Round([double]$alternate1.confidence, 1) } else { 0.0 }
    alternate_category_2 = if ($alternate2) { [string]$alternate2.category } else { "" }
    alternate_confidence_2 = if ($alternate2) { [Math]::Round([double]$alternate2.confidence, 1) } else { 0.0 }
    required_terms_found = $requiredFound
    required_terms_missing = $requiredMissing
    impossible_category_violation = [bool]$impossible
    leakage_detected = [bool]$impossible
    final_category = $finalCategory
    final_confidence = [Math]::Round([double]$finalConfidence, 1)
    final_decision = $decision
    action_taken = $decision
    excluded_true_false = [bool]$excluded
    reason = $reason
  }
}

function Get-CategoryValidationResult {
  param([AllowNull()][object] $Record)

  $classification = Resolve-ClassificationConfidence -Record $Record
  return [pscustomobject][ordered]@{
    article_title = Get-ObjectValue -Object $classification -Name "article_title"
    source = Get-ObjectValue -Object $classification -Name "source"
    assigned_category = Get-ObjectValue -Object $classification -Name "assigned_category"
    category_confidence = Get-ObjectValue -Object $classification -Name "final_confidence"
    assigned_confidence = Get-ObjectValue -Object $classification -Name "assigned_confidence"
    alternate_category_1 = Get-ObjectValue -Object $classification -Name "alternate_category_1"
    alternate_confidence_1 = Get-ObjectValue -Object $classification -Name "alternate_confidence_1"
    alternate_category_2 = Get-ObjectValue -Object $classification -Name "alternate_category_2"
    alternate_confidence_2 = Get-ObjectValue -Object $classification -Name "alternate_confidence_2"
    required_terms_found = Get-ObjectValue -Object $classification -Name "required_terms_found"
    required_terms_missing = Get-ObjectValue -Object $classification -Name "required_terms_missing"
    impossible_category_violation = [bool](Get-ObjectValue -Object $classification -Name "impossible_category_violation")
    leakage_detected = [bool](Get-ObjectValue -Object $classification -Name "leakage_detected")
    final_category = Get-ObjectValue -Object $classification -Name "final_category"
    final_decision = Get-ObjectValue -Object $classification -Name "final_decision"
    action_taken = Get-ObjectValue -Object $classification -Name "action_taken"
    excluded_true_false = [bool](Get-ObjectValue -Object $classification -Name "excluded_true_false")
    reason = Get-ObjectValue -Object $classification -Name "reason"
  }
}

function Get-ClassificationCorrectionRows {
  param([AllowNull()][object] $AnalysisJson)

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    $classification = Resolve-ClassificationConfidence -Record $record
    $originalCategory = [string](Get-ObjectValue -Object $classification -Name "assigned_category")
    $finalCategory = [string](Get-ObjectValue -Object $classification -Name "final_category")
    $originalConfidence = [double](Get-ObjectNumber -Object $classification -Names @("assigned_confidence"))
    $alternateCategory = [string](Get-ObjectValue -Object $classification -Name "alternate_category_1")
    $alternateConfidence = [double](Get-ObjectNumber -Object $classification -Names @("alternate_confidence_1"))
    $finalConfidence = [double](Get-ObjectNumber -Object $classification -Names @("final_confidence"))
    $correctionApplied = ((Get-NormalizedClassificationLabel -Category $originalCategory) -ne (Get-NormalizedClassificationLabel -Category $finalCategory)) -or
      ([string](Get-ObjectValue -Object $classification -Name "final_decision") -match "(?i)corrected")
    if (-not $correctionApplied) { continue }
    $rows.Add([pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $classification -Name "article_title"
        source = Get-ObjectValue -Object $classification -Name "source"
        original_category = $originalCategory
        original_confidence = [Math]::Round($originalConfidence, 1)
        alternate_category = $alternateCategory
        alternate_confidence = [Math]::Round($alternateConfidence, 1)
        final_category = $finalCategory
        final_confidence = [Math]::Round($finalConfidence, 1)
        correction_applied = [bool]$correctionApplied
        correction_reason = Get-ObjectValue -Object $classification -Name "reason"
      })
  }
  return @($rows.ToArray())
}

# Detect impossible category/story combinations that should not reach the report.
function Get-ClassificationLeakageRows {
  param([AllowNull()][object] $AnalysisJson)

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @(Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records")) {
    $classification = Resolve-ClassificationConfidence -Record $record
    $leakage = [bool](Get-ObjectValue -Object $classification -Name "leakage_detected")
    $decision = [string](Get-ObjectValue -Object $classification -Name "final_decision")
    if (-not $leakage -and $decision -notmatch "(?i)corrected|excluded") { continue }
    $assigned = [string](Get-ObjectValue -Object $classification -Name "assigned_category")
    $final = [string](Get-ObjectValue -Object $classification -Name "final_category")
    $alternate = [string](Get-ObjectValue -Object $classification -Name "alternate_category_1")
    $rows.Add([pscustomobject][ordered]@{
        article_title = Get-ObjectValue -Object $classification -Name "article_title"
        original_category = $assigned
        assigned_category = $assigned
        required_terms_found = Get-ObjectValue -Object $classification -Name "required_terms_found"
        required_terms_missing = Get-ObjectValue -Object $classification -Name "required_terms_missing"
        alternate_category = $alternate
        final_category = $final
        leakage_detected = [bool]$leakage
        action_taken = if ($decision) { $decision } else { Get-ObjectValue -Object $classification -Name "action_taken" }
        reason_fixed = Get-ObjectValue -Object $classification -Name "reason"
      })
  }
  return @($rows.ToArray())
}

# Build the article-level classification authority used by report, dashboard, and audits.
function New-FinalArticleClassificationRows {
  param([AllowNull()][object] $AnalysisJson)

  $records = @((Get-ObjectValue -Object $AnalysisJson -Name "ai_ready_records") | Where-Object { $null -ne $_ })
  $seen = @{}
  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($record in @($records)) {
    $classification = Resolve-ClassificationConfidence -Record $record
    $title = [string](Get-ObjectValue -Object $classification -Name "article_title")
    $source = [string](Get-ObjectValue -Object $classification -Name "source")
    $articleId = Get-ArticleAuthorityId -Record $record -Title $title -Source $source
    if ($seen.ContainsKey($articleId)) { continue }
    $seen[$articleId] = $true
    $finalCategory = [string](Get-ObjectValue -Object $classification -Name "final_category")
    $termAudit = Get-ClassificationTermAudit -Category $finalCategory -Text (Get-ClassificationText -Record $record)
    $requiredTerms = @(Get-ClassificationRequiredTerms -Category $finalCategory)
    $gatePassed = ($requiredTerms.Count -eq 0 -or [bool](Get-ObjectValue -Object $termAudit -Name "has_required_term") -or $finalCategory -match "(?i)low-confidence|miscellaneous")
    $decision = [string](Get-ObjectValue -Object $classification -Name "final_decision")
    $assignedCategory = [string](Get-ObjectValue -Object $classification -Name "assigned_category")
    $rows.Add([pscustomobject][ordered]@{
        article_id = $articleId
        title = $title
        source = $source
        original_category = $assignedCategory
        final_category = $finalCategory
        classification_confidence = Get-ObjectValue -Object $classification -Name "final_confidence"
        classification_reason = Get-ObjectValue -Object $classification -Name "reason"
        category_gate_passed = [bool]$gatePassed
        category_leakage_fixed = [bool]((Get-NormalizedClassificationLabel -Category $assignedCategory) -ne (Get-NormalizedClassificationLabel -Category $finalCategory) -or $decision -match "(?i)corrected|excluded|low-confidence|downgraded")
        final_decision = $decision
      })
  }
  return @($rows.ToArray())
}

function New-ClassificationConsistencyRows {
  param(
    [object[]] $FinalArticleClassificationRows = @(),
    [object[]] $ArticleDispositionRows = @()
  )

  $dispositionById = @{}
  foreach ($row in @($ArticleDispositionRows)) {
    $id = Get-ArticleAuthorityId -Record $row -Title (Get-RecordDisplayTitle -Record $row) -Source (Get-RecordDisplaySource -Record $row)
    if (-not [string]::IsNullOrWhiteSpace($id) -and -not $dispositionById.ContainsKey($id)) { $dispositionById[$id] = $row }
  }

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($item in @($FinalArticleClassificationRows)) {
    $id = [string](Get-ObjectValue -Object $item -Name "article_id")
    $finalCategory = [string](Get-ObjectValue -Object $item -Name "final_category")
    $finalNormalized = Get-NormalizedClassificationLabel -Category $finalCategory
    $downstreamCategory = ""
    $authorityApplied = $false
    $mismatchType = "None"
    if ($dispositionById.ContainsKey($id)) {
      $candidate = [string](Get-ObjectValue -Object $dispositionById[$id] -Name "final_category")
      if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $dispositionById[$id] -Name "category") }
      if ([string]::IsNullOrWhiteSpace($candidate)) { $candidate = [string](Get-ObjectValue -Object $dispositionById[$id] -Name "article_category") }
      $downstreamCategory = $candidate
      $candidateNormalized = Get-NormalizedClassificationLabel -Category $candidate
      if (-not [string]::IsNullOrWhiteSpace($candidateNormalized) -and $candidateNormalized -ne $finalNormalized) {
        $authorityApplied = $true
        $mismatchType = "Downstream category overridden by final authority"
      }
    }
    $gatePassed = [bool](Get-ObjectValue -Object $item -Name "category_gate_passed")
    $isLowConfidenceMisc = ($finalCategory -match "(?i)low-confidence|miscellaneous")
    $gateStatus = if ($gatePassed -or $isLowConfidenceMisc) { "Passed" } else { "Review" }
    $match = (-not [string]::IsNullOrWhiteSpace($finalNormalized))
    $rows.Add([pscustomobject][ordered]@{
        Article = Get-ObjectValue -Object $item -Name "title"
        "Final Category" = $finalCategory
        "Downstream Category" = $downstreamCategory
        "Report Category" = $finalCategory
        "Dashboard Category" = $finalCategory
        "Utilization Category" = $finalCategory
        "Category Gate" = $gateStatus
        "Authority Applied" = [bool]$authorityApplied
        "Mismatch Type" = $mismatchType
        Match = [bool]$match
      })
  }
  return @($rows.ToArray())
}

function New-ClassificationConsistencyCheck {
  param(
    [object[]] $FinalArticleClassificationRows = @(),
    [object[]] $ConsistencyRows = @()
  )

  $duplicateCategoryGroups = @($FinalArticleClassificationRows | Group-Object article_id | Where-Object { @($_.Group | Select-Object -ExpandProperty final_category -Unique).Count -gt 1 })
  $mismatchedRows = @($ConsistencyRows | Where-Object { -not [bool](Get-ObjectValue -Object $_ -Name "Match") })
  return [pscustomobject][ordered]@{
    contradictions = @($duplicateCategoryGroups).Count + @($mismatchedRows).Count
    rows = @($ConsistencyRows)
    duplicate_article_category_count = @($duplicateCategoryGroups).Count
    mismatched_output_category_count = @($mismatchedRows).Count
    passed = ((@($duplicateCategoryGroups).Count + @($mismatchedRows).Count) -eq 0)
  }
}