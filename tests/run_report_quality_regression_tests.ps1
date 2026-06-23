<#
PowerShell regression suite for the daily report assembly logic.

These tests load selected functions from the main scripts without running a full
news scrape. They protect report structure, narrative validation, appendix
filters, evidence utilization, promotion/watchlist behavior, and prompt-leak
repair logic.
#>
[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$projectRoot = Split-Path -Parent $PSScriptRoot
$dailyScript = Join-Path -Path $projectRoot -ChildPath "daily_free_news.ps1"

# Minimal assertion helpers keep this test file dependency-free.
function Assert-True {
  param(
    [bool] $Condition,
    [string] $Message
  )
  if (-not $Condition) {
    throw $Message
  }
}

function Assert-Matches {
  param(
    [AllowNull()][string] $Text,
    [string] $Pattern,
    [string] $Message
  )
  if ([string]::IsNullOrWhiteSpace($Text) -or $Text -notmatch $Pattern) {
    throw $Message
  }
}

function Assert-NotMatches {
  param(
    [AllowNull()][string] $Text,
    [string] $Pattern,
    [string] $Message
  )
  if ($Text -and $Text -match $Pattern) {
    throw $Message
  }
}

# Load function definitions from the production scripts while avoiding the expensive live workflow.
$parseErrors = $null
$tokens = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $dailyScript).Path, [ref]$tokens, [ref]$parseErrors)
Assert-True -Condition ($parseErrors.Count -eq 0) -Message "daily_free_news.ps1 failed to parse."

$functionText = ($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
    $_.Extent.Text
  }) -join "`n`n"
. ([scriptblock]::Create($functionText))
# Load extracted engine modules after the daily helper functions so tests use production scoring logic.
$reportQualityScript = Join-Path -Path $projectRoot -ChildPath "ReportQualityEngine.ps1"
$reportQualityParseErrors = $null
$reportQualityTokens = $null
$reportQualityAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $reportQualityScript).Path, [ref]$reportQualityTokens, [ref]$reportQualityParseErrors)
Assert-True -Condition ($reportQualityParseErrors.Count -eq 0) -Message "ReportQualityEngine.ps1 failed to parse."
$reportQualityFunctionText = ($reportQualityAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
    $_.Extent.Text
  }) -join "`n`n"
. ([scriptblock]::Create($reportQualityFunctionText))
$qualityDashboardScript = Join-Path -Path $projectRoot -ChildPath "QualityDashboardEngine.ps1"
$qualityDashboardParseErrors = $null
$qualityDashboardTokens = $null
$qualityDashboardAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $qualityDashboardScript).Path, [ref]$qualityDashboardTokens, [ref]$qualityDashboardParseErrors)
Assert-True -Condition ($qualityDashboardParseErrors.Count -eq 0) -Message "QualityDashboardEngine.ps1 failed to parse."
$qualityDashboardFunctionText = ($qualityDashboardAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
    $_.Extent.Text
  }) -join "`n`n"
. ([scriptblock]::Create($qualityDashboardFunctionText))

$summarizerScript = Join-Path -Path $projectRoot -ChildPath "summarizer.ps1"
$summarizerParseErrors = $null
$summarizerTokens = $null
$summarizerAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $summarizerScript).Path, [ref]$summarizerTokens, [ref]$summarizerParseErrors)
Assert-True -Condition ($summarizerParseErrors.Count -eq 0) -Message "summarizer.ps1 failed to parse."
$summarizerFunctionNames = @("Normalize-IntelligenceBriefSectionHeadings", "Remove-GeneratedAppendixSection", "Test-AnalysisBodyIncomplete", "Test-PromptInstructionLeak")
$summarizerFunctionText = ($summarizerAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $summarizerFunctionNames -contains $node.Name }, $true) | ForEach-Object {
    $_.Extent.Text
  }) -join "`n`n"
. ([scriptblock]::Create($summarizerFunctionText))
# Load the extracted workflow engines after summarizer helpers so tests mirror production behavior.
$extractedEngineScripts = @(
  "ProfileEngine.ps1",
  "UtilityEngine.ps1",
  "LocalAiEngine.ps1",
  "SourceRegistryEngine.ps1",
  "PreAiRecordQualityEngine.ps1",
  "ClassificationEngine.ps1",
  "NarrativeIdentityEngine.ps1",
  "HistoricalBehaviorEngine.ps1",
  "EvidenceTraceEngine.ps1",
  "DebugOutputEngine.ps1",
  "OllamaInputEngine.ps1",
  "EvidenceRoutingEngine.ps1",
  "FinalStateEngine.ps1",
  "ArchiveEngine.ps1",
  "ReportAssemblyEngine.ps1",
  "AppendixEngine.ps1",
  "SecondaryDevelopmentsEngine.ps1",
  "RunHealthEngine.ps1"
)
foreach ($engineScriptName in $extractedEngineScripts) {
  $engineScript = Join-Path -Path $projectRoot -ChildPath $engineScriptName
  $engineParseErrors = $null
  $engineTokens = $null
  $engineAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $engineScript).Path, [ref]$engineTokens, [ref]$engineParseErrors)
  Assert-True -Condition ($engineParseErrors.Count -eq 0) -Message "$engineScriptName failed to parse."
  $engineFunctionText = ($engineAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
      $_.Extent.Text
    }) -join "`n`n"
  . ([scriptblock]::Create($engineFunctionText))
}

$authorityScript = Join-Path -Path $projectRoot -ChildPath "NarrativeAuthorityEngine.ps1"
$authorityParseErrors = $null
$authorityTokens = $null
$authorityAst = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $authorityScript).Path, [ref]$authorityTokens, [ref]$authorityParseErrors)
Assert-True -Condition ($authorityParseErrors.Count -eq 0) -Message "NarrativeAuthorityEngine.ps1 failed to parse."
$authorityFunctionText = ($authorityAst.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
    $_.Extent.Text
  }) -join "`n`n"
. ([scriptblock]::Create($authorityFunctionText))

# Profile tests verify the public Fast/Medium/Long commands keep expected defaults.
$fastProfile = Get-ReportProfileDefaults -Profile Fast
Assert-True -Condition ($fastProfile["OllamaModel"] -eq "phi3") -Message "Fast profile should default to phi3."
Assert-True -Condition ($fastProfile["MaxQualityRecords"] -eq 20) -Message "Fast profile should cap quality records at 20."
Assert-True -Condition ($fastProfile["OllamaTimeoutSec"] -eq 180) -Message "Fast profile should keep the short Ollama timeout."

$mediumProfile = Get-ReportProfileDefaults -Profile Medium
Assert-True -Condition ($mediumProfile["OllamaModel"] -eq "llama3.1:8b") -Message "Medium profile should default to llama3.1:8b."
Assert-True -Condition ([bool]$mediumProfile["UseExpandedSources"]) -Message "Medium profile should enable expanded sources."
Assert-True -Condition ($mediumProfile["MaxTotalRecords"] -eq 35) -Message "Medium profile should match the recommended total-record budget."
Assert-True -Condition ($mediumProfile["LocalAiFinalOutputTokens"] -eq 5500) -Message "Medium profile should match the recommended final output budget."

$longProfile = Get-ReportProfileDefaults -Profile Long
Assert-True -Condition ([bool]$longProfile["UseMetadataSources"]) -Message "Long profile should enable metadata sources."
Assert-True -Condition ($longProfile["MaxQualityRecords"] -eq 30) -Message "Long profile should expand the quality-record budget."
Assert-True -Condition ($longProfile["LocalAiFinalOutputTokens"] -eq 6500) -Message "Long profile should expand final output tokens."

Assert-True -Condition ((Get-EffectiveReportProfile -FastMode $true -RequestedProfile "") -eq "Fast") -Message "-Fast should map to the Fast profile."
$profileConflictThrown = $false
try {
  Get-EffectiveReportProfile -FastMode $true -RequestedProfile "Medium" | Out-Null
}
catch {
  $profileConflictThrown = $true
}
Assert-True -Condition $profileConflictThrown -Message "-Fast should reject conflicting profile names."
# Synthetic fixtures exercise report repair, narrative validation, and deterministic table generation.
$story = [pscustomobject][ordered]@{
  narrative = "Iran Diplomacy and Gulf Energy Risk"
  importance = "Very High"
  confidence = "High"
  cluster_confidence = "High"
  momentum = "Rising"
  record_count = 2
  records_count = 2
  validated_records_count = 2
  source_count = 2
  source_group_count = 1
  primary_grounding_count = 2
  average_relevance = 42
  why_this_matters = "The story links diplomacy, sanctions, regional security, and energy-market risk through validated reporting."
  summary = "Validated Reuters and AP records describe Iran-related negotiations, sanctions pressure, and Gulf security risk."
  shared_entities = @("Iran", "United States", "Hormuz")
  shared_facts = @(
    "Iran and U.S. negotiators resumed talks after ceasefire warnings.",
    "Oil traders watched Hormuz risk as crude prices moved higher."
  )
  exact_coverage_counts = [pscustomobject][ordered]@{
    Reuters = [pscustomobject][ordered]@{ total = 1; full_text = 1; metadata_only = 0; weighted_score = 1.0 }
    "AP News" = [pscustomobject][ordered]@{ total = 1; full_text = 1; metadata_only = 0; weighted_score = 1.0 }
  }
  source_group_framing = @(
    [pscustomobject][ordered]@{
      source_group = "wire_institutional"
      represented_count = 2
      dominant_frames = @("Diplomatic", "Security")
      summary = "Focused on official statements, timelines, and verified diplomatic developments."
    }
  )
  supporting_articles = @(
    [pscustomobject][ordered]@{
      headline = "Iran and U.S. negotiators resume nuclear talks after ceasefire warnings"
      source = "Reuters"
      excerpt = "Officials described sanctions relief, inspections, diplomatic channels, and Gulf regional security risk."
    },
    [pscustomobject][ordered]@{
      headline = "AP sources describe Iran diplomacy timeline as Gulf tensions rise"
      source = "AP News"
      excerpt = "Diplomats said talks remain active while military planners monitor regional escalation risk."
    }
  )
}

$analysis = [pscustomobject][ordered]@{
  top_story_narratives = @($story)
  validated_stories = @($story)
  narrative_superclusters = @($story)
  other_notable_developments = @()
  emerging_signals = @()
  narrative_integrity = [pscustomobject][ordered]@{
    rejected_story_count = 0
    stories_rejected = 0
    emerging_signals = @()
  }
  historical_source_behavior = [pscustomobject][ordered]@{
    available = $false
    note = "Historical source behavior baseline was not available for this regression fixture."
  }
  daily_change_comparison = [pscustomobject][ordered]@{
    available = $true
    current_date = "2026-06-04"
    previous_date = "2026-06-03"
    note = "Compared with yesterday's archived daily intelligence JSON."
    new_narratives = @(
      [pscustomobject][ordered]@{ narrative = "Iran Diplomacy and Gulf Energy Risk"; note = "Newly promoted in today's validated narrative set." }
    )
    continuing_narratives = @()
    declining_narratives = @()
    source_behavior_changes = @(
      [pscustomobject][ordered]@{ source = "Reuters"; yesterday_frame = "Institutional"; today_frame = "Diplomatic"; interpretation = "Reuters shifted toward diplomatic framing in retained records." }
    )
    entity_changes = @(
      [pscustomobject][ordered]@{ entity = "Iran"; yesterday = 1; today = 3; delta = 2; direction = "Rising" }
    )
  }
  topic_intelligence = @(
    [pscustomobject][ordered]@{
      topic = "Iran Nuclear Diplomacy"
      presence = "High"
      momentum = "Rising"
      notes = "Validated Iran diplomacy signal."
      key_entities = @("Iran", "United States")
    }
  )
  entity_intelligence = [pscustomobject][ordered]@{
    categories = @(
      [pscustomobject][ordered]@{
        category = "Countries / Regions"
        items = @(
          [pscustomobject][ordered]@{ Name = "Iran"; Mentions = 2; "Connected Story" = "Iran Diplomacy and Gulf Energy Risk" },
          [pscustomobject][ordered]@{ Name = "United States"; Mentions = 2; "Connected Story" = "Iran Diplomacy and Gulf Energy Risk" }
        )
      }
    )
  }
}

$blankAi = "# DAILY MEDIA INTELLIGENCE BRIEF`n`n# 1. Executive Summary`n`n# 2. Top Stories Today`n`n"
$repaired = Repair-AiBodyMarkdown -AiMarkdown $blankAi -AnalysisJson $analysis
Assert-Matches -Text $repaired -Pattern "(?im)^#\s*1\.\s*Executive Summary\b" -Message "Executive Summary heading was not repaired."
Assert-Matches -Text $repaired -Pattern "(?is)#\s*1\.\s*Executive Summary\s+.+Iran Diplomacy and Gulf Energy Risk" -Message "Executive Summary body is blank or missing story evidence."
Assert-Matches -Text $repaired -Pattern "(?im)^#\s*2\.\s*Top Story Today\b" -Message "Single validated story did not use Top Story Today heading."
Assert-Matches -Text $repaired -Pattern "(?im)^##\s*Story\s+1:" -Message "Top story block was not generated."
Assert-NotMatches -Text $repaired -Pattern "(?i)provided text appears|document outlines|summary of the guidelines" -Message "AI repair output contains prompt-summary language."

$misnumberedAi = @"
# DAILY MEDIA INTELLIGENCE BRIEF

# 1. Executive Summary

Validated analysis text.

# 2. Top Stories Today

## Story 1: Iran diplomacy

Evidence-grounded story text.

## Story 3: Cross-Source Framing & Narrative Analysis

## Framing Overview

AP emphasized official statements while CNBC emphasized market effects.

# 8. Neutral Combined Summary

Balanced summary text.
"@
$normalizedAi = Normalize-IntelligenceBriefSectionHeadings -Text $misnumberedAi
$normalizedAi = Remove-GeneratedAppendixSection -Text $normalizedAi
Assert-Matches -Text $normalizedAi -Pattern "(?im)^#\s*5\.\s*Cross-Source Framing & Narrative Analysis\b" -Message "Misnumbered cross-source heading was not normalized."
Assert-True -Condition (-not (Test-AnalysisBodyIncomplete -Text $normalizedAi)) -Message "Normalized AI output was still treated as incomplete."
Assert-True -Condition (-not (Test-PromptInstructionLeak -Text $normalizedAi)) -Message "Normalized AI output was incorrectly treated as a prompt leak."

$dailyChangeMarkdown = New-DailyChangeMarkdown -DailyChange (Get-ObjectValue -Object $analysis -Name "daily_change_comparison")
$tables = New-ProgrammaticTablesMarkdown -AnalysisJson $analysis
Assert-Matches -Text $dailyChangeMarkdown -Pattern "(?im)^#\s*4\.\s*What Changed Since Yesterday\b" -Message "What Changed Since Yesterday section missing from daily change markdown."
Assert-Matches -Text $dailyChangeMarkdown -Pattern "(?im)^###\s*Key Changes\b" -Message "Daily change comparison key-change summary missing."
Assert-Matches -Text $dailyChangeMarkdown -Pattern "Iran Diplomacy and Gulf Energy Risk" -Message "Daily change comparison did not include the fixture narrative."
Assert-Matches -Text $tables -Pattern "(?im)^#\s*7\.\s*Coverage Gaps & Evidence Confidence\b" -Message "Coverage/evidence section missing from programmatic tables."
Assert-Matches -Text $tables -Pattern "(?im)^#\s*8\.\s*Topic and Entity Intelligence\b" -Message "Topic and Entity Intelligence section missing from programmatic tables."
Assert-Matches -Text $tables -Pattern "Iran Nuclear Diplomacy" -Message "Topic Intelligence did not include the validated fixture topic."
Assert-Matches -Text $tables -Pattern "(?im)^##\s*Evidence Trace Map\b" -Message "Evidence Trace Map subsection missing from programmatic tables."
Assert-Matches -Text $tables -Pattern "Key development" -Message "Evidence Trace Map did not include key-development trace rows."
Assert-Matches -Text $tables -Pattern "Source-group framing" -Message "Evidence Trace Map did not include source-group framing trace rows."
Assert-Matches -Text $tables -Pattern "Why it matters" -Message "Evidence Trace Map did not include why-it-matters trace rows."
Assert-Matches -Text $tables -Pattern "Iran and U.S. negotiators resume nuclear talks" -Message "Evidence Trace Map did not reference supporting Reuters evidence."
$traceRows = @(New-EvidenceTraceMapRows -AnalysisJson $analysis)
Assert-True -Condition ($traceRows.Count -gt 0) -Message "Evidence Trace Map rows were not generated."
$traceDebugPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "media_intelligence_trace_map_regression.csv"
Remove-Item -LiteralPath $traceDebugPath -Force -ErrorAction SilentlyContinue
Write-EvidenceTraceMapDebug -Rows @($traceRows) -Path $traceDebugPath
$traceDebugRows = @(Import-Csv -LiteralPath $traceDebugPath)
Remove-Item -LiteralPath $traceDebugPath -Force -ErrorAction SilentlyContinue
Assert-True -Condition ($traceDebugRows.Count -gt 0) -Message "Evidence Trace Map debug CSV was empty."
Assert-True -Condition (@($traceDebugRows[0] | Get-Member -MemberType NoteProperty | Select-Object -ExpandProperty Name) -contains "report_claim") -Message "Evidence Trace Map debug CSV did not include report_claim column."

$lifecycleArchive = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("media_intelligence_lifecycle_" + [guid]::NewGuid().ToString("N"))
function Write-LifecycleArchiveJson {
  param(
    [string] $Root,
    [string] $Date,
    [object] $Payload
  )
  $dayDir = Join-Path -Path $Root -ChildPath $Date
  New-Item -ItemType Directory -Path $dayDir -Force | Out-Null
  $jsonPath = Join-Path -Path $dayDir -ChildPath "daily_news_intelligence_$Date.json"
  $Payload | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
}

try {
  New-Item -ItemType Directory -Path $lifecycleArchive -Force | Out-Null
  $currentLifecycleAnalysis = [pscustomobject][ordered]@{
    top_story_narratives = @(
      [pscustomobject][ordered]@{
        narrative = "Iran Nuclear Diplomacy"
        record_count = 4
        validated_records_count = 4
        cluster_confidence = "High"
        shared_entities = @("Iran", "United States")
        dominant_topics = @("Diplomacy", "Security")
        shared_facts = @("Iran nuclear talks and sanctions diplomacy continue.")
      },
      [pscustomobject][ordered]@{
        narrative = "Ukraine Peace Negotiations"
        record_count = 1
        validated_records_count = 1
        cluster_confidence = "Moderate"
        shared_entities = @("Ukraine", "Russia")
        dominant_topics = @("Diplomacy", "Military")
        shared_facts = @("Ukraine and Russia negotiation pressure returned to the retained narrative set.")
      }
    )
  }
  $previousLifecycleAnalysis = [pscustomobject][ordered]@{
    top_story_narratives = @(
      [pscustomobject][ordered]@{ narrative = "Iran Nuclear Diplomacy"; record_count = 1; validated_records_count = 1; shared_entities = @("Iran", "United States"); dominant_topics = @("Diplomacy"); shared_facts = @("Iran nuclear talks continued.") },
      [pscustomobject][ordered]@{ narrative = "Gaza Aid Pressure"; record_count = 2; validated_records_count = 2; shared_entities = @("Gaza", "Israel"); dominant_topics = @("Humanitarian"); shared_facts = @("Gaza aid pressure remained in the retained narrative set.") }
    )
  }
  $olderLifecycleAnalysis = [pscustomobject][ordered]@{
    top_story_narratives = @(
      [pscustomobject][ordered]@{ narrative = "Ukraine Peace Negotiations"; record_count = 1; validated_records_count = 1; shared_entities = @("Ukraine", "Russia"); dominant_topics = @("Diplomacy", "Military"); shared_facts = @("Ukraine and Russia negotiation pressure appeared earlier in the archive.") }
    )
  }

  Write-LifecycleArchiveJson -Root $lifecycleArchive -Date "2026-06-07" -Payload $previousLifecycleAnalysis
  Write-LifecycleArchiveJson -Root $lifecycleArchive -Date "2026-06-05" -Payload $olderLifecycleAnalysis
  $lifecycleComparison = New-DailyChangeComparison -AnalysisJson $currentLifecycleAnalysis -ReportDate ([datetime]"2026-06-08") -ArchiveRoot $lifecycleArchive
  $lifecycle = Get-ObjectValue -Object $lifecycleComparison -Name "narrative_lifecycle"
  Assert-True -Condition ([bool](Get-ObjectValue -Object $lifecycle -Name "available")) -Message "Narrative lifecycle tracking was not available for archive fixture."
  $lifecycleRows = @(Get-ObjectValue -Object $lifecycle -Name "rows")
  $iranLifecycle = @($lifecycleRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative") -eq "Iran Nuclear Diplomacy" } | Select-Object -First 1)
  $ukraineLifecycle = @($lifecycleRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative") -eq "Ukraine Peace Negotiations" } | Select-Object -First 1)
  $gazaLifecycle = @($lifecycleRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "narrative") -eq "Gaza Aid Pressure" } | Select-Object -First 1)
  Assert-Matches -Text ([string](Get-ObjectValue -Object $iranLifecycle[0] -Name "lifecycle_status")) -Pattern "Escalating" -Message "Escalating lifecycle status was not detected."
  Assert-Matches -Text ([string](Get-ObjectValue -Object $ukraineLifecycle[0] -Name "lifecycle_status")) -Pattern "Reappearing" -Message "Reappearing lifecycle status was not detected."
  Assert-Matches -Text ([string](Get-ObjectValue -Object $gazaLifecycle[0] -Name "lifecycle_status")) -Pattern "Fading / not retained" -Message "Fading lifecycle status was not detected."
  $lifecycleMarkdown = New-DailyChangeMarkdown -DailyChange $lifecycleComparison
  Assert-Matches -Text $lifecycleMarkdown -Pattern "(?im)^###\s*Narrative Lifecycle\b" -Message "Narrative Lifecycle subsection missing from daily change markdown."
  Assert-Matches -Text $lifecycleMarkdown -Pattern "Escalating" -Message "Lifecycle markdown did not include escalating status."
}
finally {
  Remove-Item -LiteralPath $lifecycleArchive -Recurse -Force -ErrorAction SilentlyContinue
}


$appendixPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "media_intelligence_appendix_regression.md"
Remove-Item -LiteralPath $appendixPath -Force -ErrorAction SilentlyContinue
$validAppendixRow = [pscustomobject][ordered]@{
  title = "Iran and U.S. negotiators resume nuclear talks after ceasefire warnings"
  source = "Reuters"
  outlet = "Reuters"
  access_status = "full_text"
  source_role = "primary_grounding"
  article_category = "Diplomatic negotiation"
  article_category_confidence = 90
  relevance_score = 42
  used_for_analysis = "true"
  used_in_narrative = "true"
  included_in_appendix = "true"
  description = "Officials described sanctions relief, inspections, diplomatic channels, and Gulf regional security risk."
  article_text = "Officials described sanctions relief, inspections, diplomatic channels, and Gulf regional security risk."
  url = "https://www.reuters.com/world/middle-east/iran-us-nuclear-talks"
}
$staleReasonAppendixRow = [pscustomobject][ordered]@{
  title = "The US economy added 172,000 jobs last month, extending the labor market rebound"
  source = "CNN"
  outlet = "CNN"
  access_status = "full_text"
  source_role = "supporting_source"
  article_category = "Consumer spending / retail economy"
  article_category_confidence = 88
  relevance_score = 31
  used_for_analysis = "true"
  used_in_narrative = "true"
  included_in_appendix = "true"
  inclusion_reason = "Consumer spending and retail outlook."
  description = "The US labor market added jobs as payrolls, inflation, wages, and Federal Reserve rate expectations shaped the economic outlook."
  article_text = "The US labor market added jobs as payrolls, inflation, wages, and Federal Reserve rate expectations shaped the economic outlook."
  url = "https://www.cnn.com/2026/06/05/economy/us-jobs-may-final"
}
$bioAppendixRow = [pscustomobject][ordered]@{
  title = "Jennifer Jett is the Asia Digital Editor for NBC News"
  source = "NBC News"
  outlet = "NBC News"
  access_status = "metadata_only"
  source_role = "supporting_source"
  article_category = "Institutional Governance"
  article_category_confidence = 90
  relevance_score = 25
  used_for_analysis = "true"
  used_in_narrative = "true"
  included_in_appendix = "true"
  description = "Jennifer Jett is the Asia Digital Editor for NBC News."
  article_text = "Jennifer Jett is the Asia Digital Editor for NBC News. Newsletter signup. Navigation text."
  url = "https://www.nbcnews.com/author/jennifer-jett-ncpn"
}

Add-CompactAppendix -Path $appendixPath -Rows @($validAppendixRow, $staleReasonAppendixRow, $bioAppendixRow) -ExcerptChars 280 -MaxRecords 10
$appendixMarkdown = Get-Content -LiteralPath $appendixPath -Raw
Remove-Item -LiteralPath $appendixPath -Force -ErrorAction SilentlyContinue

Assert-Matches -Text $appendixMarkdown -Pattern "Iran and U.S. negotiators resume nuclear talks" -Message "Valid appendix evidence was not included."
Assert-Matches -Text $appendixMarkdown -Pattern "Economic pressure signal" -Message "Stale narrative-style appendix reason was not sanitized."
Assert-NotMatches -Text $appendixMarkdown -Pattern "Why Included:\s*Consumer spending and retail outlook" -Message "Rejected narrative label survived as appendix inclusion reason."
Assert-NotMatches -Text $appendixMarkdown -Pattern "Asia Digital Editor|newsletter signup|Navigation text" -Message "Author bio boilerplate survived appendix filtering."

$rejectedStoryValidationAnalysis = [pscustomobject][ordered]@{
  top_story_narratives = @()
  rejected_stories = @(
    [pscustomobject][ordered]@{ narrative = "Consumer spending and retail outlook" }
  )
  narrative_integrity = [pscustomobject][ordered]@{
    story_rows = @()
    boilerplate_remaining_count = 0
  }
}
$appendixOnlyValidation = Test-FinalNarrativeIntegrity `
  -AnalysisJson $rejectedStoryValidationAnalysis `
  -FinalMarkdown "# 1. Executive Summary`nValidated summary text explains the retained report body without mentioning rejected narrative labels. It contains enough detail to pass the length guard and focuses on active evidence only.`n`n# 2. Top Story Today`nStory 1: Active validated story. The body contains enough evidence-focused text to pass the length guard without using rejected narrative labels or unsupported appendix metadata.`n`n# 10. Appendix`n`n## Jobs report`n`n- Why Included: Consumer spending and retail outlook."
Assert-True -Condition ([bool]$appendixOnlyValidation.passed) -Message "Appendix metadata caused a false rejected-story validation failure."

$bodyRejectedValidation = Test-FinalNarrativeIntegrity `
  -AnalysisJson $rejectedStoryValidationAnalysis `
  -FinalMarkdown "# 1. Executive Summary`nConsumer spending and retail outlook returned as an active story. The rest of this sentence pads the section so the failure comes from rejected-story validation rather than section length validation.`n`n# 2. Top Story Today`nStory 1: Active validated story. The body contains enough evidence-focused text to pass the length guard without relying on appendix metadata or short-section behavior.`n`n# 10. Appendix`n"
Assert-True -Condition (-not [bool]$bodyRejectedValidation.passed) -Message "Rejected story in report body did not fail validation."
$historicalNotRetainedValidation = Test-FinalNarrativeIntegrity `
  -AnalysisJson $rejectedStoryValidationAnalysis `
  -FinalMarkdown "# 1. Executive Summary`nValidated summary text explains the retained report body without promoting rejected narrative labels. It contains enough detail to pass the length guard and focuses on active evidence only.`n`n# 2. Top Story Today`nStory 1: Active validated story. The body contains enough evidence-focused text to pass the length guard without using rejected narrative labels as active stories.`n`n# 4. What Changed Since Yesterday`n`n- Declining / not retained narratives: Consumer spending and retail outlook`n`n| Status | Narrative | Note |`n| --- | --- | --- |`n| Fading / not retained | Consumer spending and retail outlook | Present in the prior archive but not retained as a validated or emerging narrative today. |`n`n# 10. Appendix`n"
Assert-True -Condition ([bool]$historicalNotRetainedValidation.passed) -Message "Historical not-retained narrative mention caused a false rejected-story validation failure."

$keyDevelopmentDebugPath = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "key_development_rejected_candidate_regression.csv"
try {
  @(
    [pscustomobject][ordered]@{
      story_name = "Energy and Oil Market Volatility"
      key_development = "Rejected mismatch article should stay out of final key developments"
      source_article = "Rejected mismatch article should stay out of final key developments"
      matched_entities = ""
      matched_topics = ""
      matched_frames = "Political"
      validated_true_false = "False"
      validation_reason = "Entity/topic mismatch"
    },
    [pscustomobject][ordered]@{
      story_name = "Energy and Oil Market Volatility"
      key_development = "Validated Iran-Hormuz agreement detail"
      source_article = "Validated Iran-Hormuz agreement detail"
      matched_entities = "Iran; Hormuz"
      matched_topics = "Energy"
      matched_frames = "Diplomatic; Energy"
      validated_true_false = "True"
      validation_reason = "Matched validated supporting article."
    }
  ) | Export-Csv -LiteralPath $keyDevelopmentDebugPath -NoTypeInformation -Encoding UTF8

  $keyDevelopmentValidationAnalysis = [pscustomobject][ordered]@{
    top_story_narratives = @(
      [pscustomobject][ordered]@{
        narrative = "Energy and Oil Market Volatility"
        cluster_confidence = "High"
        contamination_rate = 0
        validated_records_count = 1
      }
    )
    rejected_stories = @()
    narrative_integrity = [pscustomobject][ordered]@{ story_rows = @(); boilerplate_remaining_count = 0 }
  }
  $keyDevelopmentValidation = Test-FinalNarrativeIntegrity `
    -AnalysisJson $keyDevelopmentValidationAnalysis `
    -FinalMarkdown "# 1. Executive Summary`nValidated summary text explains the retained report body with enough detail to satisfy the section length guard. It focuses only on active validated evidence and avoids rejected key-development candidates.`n`n# 2. Top Story Today`n## Story 1: Energy and Oil Market Volatility`nSummary:`nValidated body text is long enough to satisfy the top-story length guard and describes only retained evidence.`n`nKey Developments:`n- Validated Iran-Hormuz agreement detail`n`nWhy It Matters:`nThis story remains grounded in the validated source bullet rather than the rejected candidate.`n`n# 10. Appendix`n" `
    -KeyDevelopmentDebugPath $keyDevelopmentDebugPath
  Assert-True -Condition ([bool]$keyDevelopmentValidation.passed) -Message "Rejected key-development debug candidate caused a false final-report validation failure after it was removed from Markdown."
}
finally {
  Remove-Item -LiteralPath $keyDevelopmentDebugPath -Force -ErrorAction SilentlyContinue
}

$fedMisclassified = [pscustomobject][ordered]@{
  title = "Fed Beige Book shows consumers pulling back as inflation pressures remain"
  source = "CNBC"
  article_category = "Energy volatility"
  article_category_confidence = 88
  description = "The Federal Reserve Beige Book described consumer spending, inflation, wages, and monetary policy conditions."
  article_text = "Federal Reserve officials said inflation, consumer spending, retail sales, wages, and interest rates shaped the economic outlook."
}
$fedClassification = Resolve-ClassificationConfidence -Record $fedMisclassified
Assert-Matches -Text ([string](Get-ObjectValue -Object $fedClassification -Name "final_category")) -Pattern "Consumer Economy|Monetary" -Message "Fed/Beige Book item was not corrected away from Energy volatility."
Assert-Matches -Text ([string](Get-ObjectValue -Object $fedClassification -Name "final_decision")) -Pattern "Corrected" -Message "Classification correction decision was not recorded."

$badHealth = [pscustomobject][ordered]@{
  title = "Fox conflict of interest article raises questions over agency leadership"
  source = "Fox News"
  article_category = "Public Health"
  article_category_confidence = 86
  description = "The report focused on conflict of interest claims, government oversight, and political accountability."
  article_text = "The article described agency oversight, political accountability, ethics questions, and government leadership disputes."
}
$badHealthClassification = Resolve-ClassificationConfidence -Record $badHealth
Assert-Matches -Text ([string](Get-ObjectValue -Object $badHealthClassification -Name "final_decision")) -Pattern "Excluded|Corrected" -Message "Impossible Public Health assignment was not downgraded or corrected."

$lebanonNarrative = [pscustomobject][ordered]@{
  narrative = "Iran-U.S. Diplomacy Strained by Regional Military Risk"
  shared_entities = @("Israel", "Hezbollah", "Lebanon")
  supporting_articles = @(
    [pscustomobject][ordered]@{ headline = "Hezbollah rejects ceasefire terms as tensions rise in Lebanon"; source = "Reuters"; excerpt = "Hezbollah rejected ceasefire language after Israeli strikes in Lebanon." },
    [pscustomobject][ordered]@{ headline = "Israeli attacks kill nine in Lebanon after ceasefire strain"; source = "AP News"; excerpt = "Israeli airstrikes in Lebanon killed nine and raised escalation risk." }
  )
}
$lebanonTitle = Get-ImprovedNarrativeTitle -Narrative $lebanonNarrative
Assert-Matches -Text $lebanonTitle -Pattern "Israel-Hezbollah.*Lebanon" -Message "Narrative title did not update from stale Iran-U.S. diplomacy label."
Assert-NotMatches -Text $lebanonTitle -Pattern "Iran-U\.S\." -Message "Narrative title retained stale Iran-U.S. cluster label."
$genericSanctionsNarrative = [pscustomobject][ordered]@{
  narrative = "Sanctions Escalation and Economic Pressure"
  shared_entities = @("Russia", "oil", "sanctions")
  frames = @("Economic", "Market")
  supporting_articles = @(
    [pscustomobject][ordered]@{ headline = "Russian oil tanker sanctions tighten pressure on shipping routes"; source = "Reuters"; excerpt = "Russia-linked crude tankers, oil sanctions, and shipping pressure shaped the energy market signal." },
    [pscustomobject][ordered]@{ headline = "Markets watch crude supply as Russian tanker sanctions expand"; source = "CNBC"; excerpt = "Oil traders tracked tanker sanctions, crude supply, and shipping disruption risk." }
  )
}
$genericSanctionsTitle = Get-ImprovedNarrativeTitle -Narrative $genericSanctionsNarrative
Assert-Matches -Text $genericSanctionsTitle -Pattern "Russian Oil Sanctions.*Energy-Shipping" -Message "Generic sanctions/economic narrative was not renamed from evidence terms."
$genericNamingProfile = Get-NarrativeNamingProfile -Narrative $genericSanctionsNarrative
Assert-True -Condition ([bool](Get-ObjectValue -Object $genericNamingProfile -Name "title_changed")) -Message "Narrative naming profile did not record a title rewrite."
Assert-Matches -Text ((Get-ObjectValue -Object $genericNamingProfile -Name "evidence_terms") -join "; ") -Pattern "Russia|Energy|Sanctions" -Message "Narrative naming profile did not expose evidence terms."

$narrativeTitleDebugPath = Join-Path ([System.IO.Path]::GetTempPath()) "narrative_title_debug_regression.csv"
try {
  Write-NarrativeTitleDebug -AnalysisJson ([pscustomobject][ordered]@{ validated_stories = @($genericSanctionsNarrative); top_story_narratives = @(); narrative_superclusters = @() }) -Path $narrativeTitleDebugPath
  $narrativeTitleDebugRows = @(Import-Csv -LiteralPath $narrativeTitleDebugPath)
  Assert-True -Condition ($narrativeTitleDebugRows.Count -eq 1) -Message "Narrative title debug row was not written."
  Assert-Matches -Text ([string]$narrativeTitleDebugRows[0].new_title) -Pattern "Russian Oil Sanctions" -Message "Narrative title debug did not show improved title."
  Assert-Matches -Text ([string]$narrativeTitleDebugRows[0].naming_strategy) -Pattern "evidence_rule_rewrite" -Message "Narrative title debug did not include naming strategy."
}
finally {
  Remove-Item -LiteralPath $narrativeTitleDebugPath -Force -ErrorAction SilentlyContinue
}

$candidateRows = Get-NarrativeCandidateRows -DispositionRows @(
  [pscustomobject][ordered]@{ final_decision = "Orphan Candidate"; category = "Energy / Oil Markets"; source = "CNBC"; source_role = "supporting_source"; access_status = "full_text"; relevance_score = 45; entities = "OPEC; oil" },
  [pscustomobject][ordered]@{ final_decision = "Orphan Candidate"; category = "Energy / Oil Markets"; source = "Reuters"; source_role = "primary_grounding"; access_status = "full_text"; relevance_score = 44; entities = "OPEC; oil" }
)
Assert-True -Condition (@($candidateRows | Where-Object { $_.Status -eq "Promoted to Top Story" }).Count -eq 0) -Message "Candidate narrative was labeled Promoted to Top Story without report integration."
Assert-Matches -Text ([string]$candidateRows[0].Status) -Pattern "Emerging|Monitoring|Rejected" -Message "Candidate narrative status was not constrained to non-top-story states."
Assert-Matches -Text ([string](Get-ObjectValue -Object $candidateRows[0] -Name "Evidence Strength")) -Pattern "Moderate|Strong" -Message "Candidate narrative evidence strength was not calculated."
Assert-Matches -Text ([string](Get-ObjectValue -Object $candidateRows[0] -Name "Recommended Action")) -Pattern "Review|monitor" -Message "Candidate narrative recommended action was not calculated."

$ukraineOrphanGroup = Get-OrphanCandidateGroup -Record ([pscustomobject][ordered]@{
  title = "Ukraine and Russia hold prisoner talks as NATO pressure grows"
  category = "Diplomatic Negotiation"
  description = "Ukraine, Russia, and NATO officials were central to the latest diplomatic pressure."
})
Assert-Matches -Text $ukraineOrphanGroup -Pattern "Ukraine-Russia" -Message "Entity-first orphan grouping did not override generic category labels."

$renamedStory = [pscustomobject][ordered]@{
  narrative = "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
  name = "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
  shared_entities = @("Putin", "Ukraine", "Zelenskyy", "Israel", "Lebanon", "Hezbollah")
  source_group_framing = @(
    [pscustomobject][ordered]@{ source_group = "BBC/France24/Guardian"; represented_count = 1; example_headlines = @("Zelenskyy calls for face-to-face Ukraine war negotiations in letter to Putin"); dominant_frames = @("Political") },
    [pscustomobject][ordered]@{ source_group = "CNN/NBC"; represented_count = 1; example_headlines = @("Exclusive: Israel sent troops to Azerbaijan during Iran war as part of secret network across region, sources say"); dominant_frames = @("Military", "Security") },
    [pscustomobject][ordered]@{ source_group = "AP/Reuters"; represented_count = 1; example_headlines = @("Hezbollah rejects ceasefire as Israeli strikes kill 4"); dominant_frames = @("Diplomatic", "Military") }
  )
  supporting_articles = @(
    [pscustomobject][ordered]@{ headline = "Zelenskyy calls for face-to-face Ukraine war negotiations in letter to Putin"; outlet = "The Guardian"; source_group = "international_governance"; excerpt = "Ukrainian president proposes meeting in neutral third country as Trump says both sides have to make compromises." },
    [pscustomobject][ordered]@{ headline = "Exclusive: Israel sent troops to Azerbaijan during Iran war as part of secret network across region, sources say"; outlet = "CNN"; source_group = "us_mainstream"; excerpt = "Israel secretly deployed elite military and intelligence units to Azerbaijan during the war with Iran." },
    [pscustomobject][ordered]@{ headline = "Hezbollah rejects ceasefire as Israeli strikes kill 4"; outlet = "AP News"; source_group = "wire_institutional"; excerpt = "Hezbollah rejected the latest ceasefire agreement and demanded a complete Israeli withdrawal from Lebanon." }
  )
}
$renamedAiReady = @(
  [pscustomobject][ordered]@{ title = "Zelenskyy calls for face-to-face Ukraine war negotiations in letter to Putin"; source = "The Guardian"; source_group = "international_governance"; frames = @("Diplomatic", "Political", "Military"); article_text = "Ukraine and Russia negotiations involving Zelenskyy and Putin."; relevance_score = 45 },
  [pscustomobject][ordered]@{ title = "Exclusive: Israel sent troops to Azerbaijan during Iran war as part of secret network across region, sources say"; source = "CNN"; source_group = "us_mainstream"; frames = @("Regional Stability", "Military", "Security"); article_text = "Israel deployed military and intelligence units in a regional conflict network."; relevance_score = 58 },
  [pscustomobject][ordered]@{ title = "Hezbollah rejects ceasefire as Israeli strikes kill 4"; source = "AP News"; source_group = "wire_institutional"; frames = @("Regional Stability", "Military", "Diplomatic", "Security", "Political"); article_text = "Hezbollah rejected the ceasefire as Israeli strikes killed people in Lebanon."; relevance_score = 62 }
)
Repair-StoryEvidenceForCurrentTitle -Story $renamedStory -AiReadyRecords $renamedAiReady | Out-Null
Assert-True -Condition (@(Get-ObjectValue -Object $renamedStory -Name "supporting_articles").Count -eq 2) -Message "Renamed story evidence repair did not prune mismatched support."
Assert-NotMatches -Text ((Get-ObjectValue -Object $renamedStory -Name "shared_facts") -join " ") -Pattern "Zelenskyy|Putin" -Message "Mismatched Ukraine key development survived story evidence repair."
Assert-Matches -Text ((Get-ObjectValue -Object $renamedStory -Name "shared_facts") -join " ") -Pattern "Hezbollah|Israel" -Message "Validated Israel-Hezbollah support was not retained."

$thinAnalysis = [pscustomobject][ordered]@{
  source_coverage = @()
  top_story_narratives = @($story)
  validated_stories = @($story)
  rejected_stories = @()
  other_notable_developments = @()
  ai_ready_records = @($validAppendixRow)
  historical_source_behavior = [pscustomobject][ordered]@{ comparisons = @() }
  narrative_integrity = [pscustomobject][ordered]@{
    story_rows = @(
      [pscustomobject][ordered]@{
        story = "Iran Diplomacy and Gulf Energy Risk"
        is_top_story = $true
        validated = $true
        cluster_confidence = "High"
        source_count = 2
        source_group_count = 1
        validated_records_count = 2
      }
    )
    validated_story_count = 1
    stories_validated = 1
    zero_record_stories = 0
    cluster_contamination_rate = 0
    boilerplate_flagged_count = 0
    boilerplate_removed_count = 0
    boilerplate_remaining_count = 0
    topic_validation_pass_rate = 100
    orphan_article_count = 0
    emerging_signals = @()
  }
}
$thinQuality = New-ReportQualityScore -AnalysisJson $thinAnalysis -PreAiSummaryPath "missing_pre_ai_summary.json" -QualityDebugCsvPath "missing_quality_debug.csv" -FinalReportStats ([pscustomobject][ordered]@{ possible_truncation = $false; missing_sections = @(); appendix_record_count = 1; final_report_has_boilerplate = $false })
Assert-True -Condition ([double](Get-ObjectValue -Object $thinQuality -Name "overall_score") -le 75) -Message "Quality score was not capped for a one-story/two-record evidence base."
Assert-Matches -Text ([string](Get-ObjectValue -Object $thinQuality -Name "quality_score_cap_reason")) -Pattern "Score capped" -Message "Quality score cap reason was not recorded."

$wisconsinJudge = [pscustomobject][ordered]@{
  title = "Federal judge reconsiders jury's guilty verdict for ex-Wisconsin judge"
  source = "AP News"
  article_category = "Election / political transition"
  article_category_confidence = 76
  description = "A federal judge reviewed a guilty verdict, court filings, a ruling, prosecutors, and a legal challenge."
  article_text = "The court reviewed a judge, guilty verdict, trial record, prosecutors, and legal challenge after the ruling."
}
$wisconsinClassification = Resolve-ClassificationConfidence -Record $wisconsinJudge
Assert-Matches -Text ([string](Get-ObjectValue -Object $wisconsinClassification -Name "final_category")) -Pattern "Legal / Judicial Conflict" -Message "Wisconsin judge article did not switch to Legal / Judicial Conflict."
Assert-Matches -Text ([string](Get-ObjectValue -Object $wisconsinClassification -Name "final_decision")) -Pattern "Corrected" -Message "Wisconsin judge classification correction was not recorded."

$lebanonAttack = [pscustomobject][ordered]@{
  title = "Israeli attacks kill nine in Lebanon, reach Beirut outskirts"
  source = "Al Jazeera"
  article_category = "Diplomatic negotiation"
  article_category_confidence = 76
  description = "Israeli attacks and airstrikes in Lebanon killed civilians near Beirut and raised Hezbollah escalation concerns."
  article_text = "The report described Israeli attacks, strikes, Lebanon, Hezbollah, Beirut, and military escalation."
}
$lebanonAttackClassification = Resolve-ClassificationConfidence -Record $lebanonAttack
Assert-Matches -Text ([string](Get-ObjectValue -Object $lebanonAttackClassification -Name "final_category")) -Pattern "Military Escalation" -Message "Lebanon attack article did not switch to Military Escalation."

$iceArticle = [pscustomobject][ordered]@{
  title = "ICE detention lawsuit alleges civil rights violations and medical neglect"
  source = "NBC News"
  article_category = "Energy volatility"
  article_category_confidence = 82
  description = "The lawsuit described ICE detention, immigration enforcement, civil rights, detainees, court filings, and medical neglect."
  article_text = "Immigration lawyers filed a court challenge over ICE detention conditions, civil rights, medical neglect, and detainee treatment."
}
$iceClassification = Resolve-ClassificationConfidence -Record $iceArticle
Assert-Matches -Text ([string](Get-ObjectValue -Object $iceClassification -Name "final_category")) -Pattern "Immigration / Civil Rights" -Message "ICE civil-rights article did not override an impossible energy label."

$lebanonStoryWithContamination = [pscustomobject][ordered]@{
  narrative = "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
  importance = "Very High"
  confidence = "High"
  cluster_confidence = "High"
  momentum = "Rising"
  record_count = 3
  records_count = 3
  validated_records_count = 3
  source_count = 3
  source_group_count = 2
  primary_grounding_count = 2
  average_relevance = 44
  why_this_matters = "Lebanon escalation pressure raises regional security risk."
  shared_entities = @("Israel", "Hezbollah", "Lebanon", "Vladimir Putin", "Ukraine")
  shared_facts = @(
    "Hezbollah rejects ceasefire as Israeli strikes kill 4",
    "Guardian reports Israeli strikes near Beirut after Hezbollah warnings",
    "Zelensky sends open letter to Putin calling for full ceasefire"
  )
  source_group_framing = @(
    [pscustomobject][ordered]@{
      source_group = "wire_institutional"
      represented_count = 1
      dominant_frames = @("Military", "Diplomatic")
      summary = "Focused on official statements and verified developments."
      example_headlines = @("Hezbollah rejects ceasefire as Israeli strikes kill 4")
    },
    [pscustomobject][ordered]@{
      source_group = "international_governance"
      represented_count = 2
      dominant_frames = @("Military", "Diplomatic")
      summary = "Mixed international coverage."
      example_headlines = @(
        "Guardian reports Israeli strikes near Beirut after Hezbollah warnings",
        "Zelensky sends open letter to Putin calling for full ceasefire"
      )
    }
  )
  outlet_framing = @(
    [pscustomobject][ordered]@{ outlet = "France24"; framing = "Diplomatic ceasefire framing."; example_headlines = @("Zelensky sends open letter to Putin calling for full ceasefire") },
    [pscustomobject][ordered]@{ outlet = "The Guardian"; framing = "International security framing."; example_headlines = @("Guardian reports Israeli strikes near Beirut after Hezbollah warnings") }
  )
  supporting_articles = @(
    [pscustomobject][ordered]@{
      headline = "Hezbollah rejects ceasefire as Israeli strikes kill 4"
      source = "AP News"
      excerpt = "Hezbollah and Israel traded ceasefire accusations in Lebanon after Israeli strikes."
    },
    [pscustomobject][ordered]@{
      headline = "Guardian reports Israeli strikes near Beirut after Hezbollah warnings"
      source = "The Guardian"
      excerpt = "Israeli strikes near Beirut renewed Lebanon escalation fears after Hezbollah warnings."
    },
    [pscustomobject][ordered]@{
      headline = "Zelensky sends open letter to Putin calling for full ceasefire"
      source = "France24"
      excerpt = "Ukraine's president urged Russia to consider a full ceasefire in a letter."
    }
  )
}
$lebanonAiReadyRecords = @(
  [pscustomobject][ordered]@{
    title = "Hezbollah rejects ceasefire as Israeli strikes kill 4"
    source = "AP News"
    outlet = "AP News"
    article_category = "Military Escalation"
    article_category_confidence = 91
    intelligence_relevance_score = 48
    source_role = "primary_grounding"
    access_status = "full_text"
    content_weight = 1.0
    source_group = "wire_institutional"
    frames = @("Military", "Diplomatic")
    primary_frame = "Military"
    description = "Hezbollah, Israel, Lebanon, ceasefire, and strikes remained central to escalation reporting."
    article_text = "Hezbollah and Israel traded ceasefire accusations in Lebanon after Israeli strikes killed civilians."
  },
  [pscustomobject][ordered]@{
    title = "Guardian reports Israeli strikes near Beirut after Hezbollah warnings"
    source = "The Guardian"
    outlet = "The Guardian"
    article_category = "Military Escalation"
    article_category_confidence = 88
    intelligence_relevance_score = 43
    source_role = "supporting_source"
    access_status = "full_text"
    content_weight = 0.85
    source_group = "international_governance"
    frames = @("Military", "Regional Stability")
    primary_frame = "Military"
    description = "Israeli strikes near Beirut renewed Lebanon escalation fears after Hezbollah warnings."
    article_text = "Israeli strikes near Beirut renewed Lebanon escalation fears after Hezbollah warnings."
  },
  [pscustomobject][ordered]@{
    title = "Zelensky sends open letter to Putin calling for full ceasefire"
    source = "France24"
    outlet = "France24"
    article_category = "Diplomatic Negotiation"
    article_category_confidence = 90
    intelligence_relevance_score = 41
    source_role = "supporting_source"
    access_status = "full_text"
    content_weight = 0.85
    source_group = "international_governance"
    frames = @("Diplomatic")
    primary_frame = "Diplomatic"
    semantic_similarity = 0.78
    description = "Zelensky urged Putin and Russia to consider a full Ukraine ceasefire."
    article_text = "Zelensky urged Putin and Russia to consider a full Ukraine ceasefire."
  }
)
$ukraineValidation = Get-SupportingArticleValidation `
  -Narrative $lebanonStoryWithContamination `
  -Support $lebanonStoryWithContamination.supporting_articles[2] `
  -MatchedRecord $lebanonAiReadyRecords[2]
Assert-True -Condition (-not [bool](Get-ObjectValue -Object $ukraineValidation -Name "validated")) -Message "Ukraine ceasefire article was incorrectly validated inside Lebanon story."
Assert-Matches -Text ([string](Get-ObjectValue -Object $ukraineValidation -Name "reject_reason")) -Pattern "Entity/topic mismatch" -Message "Ukraine contamination was not rejected for entity/topic mismatch."

$contaminationAnalysis = [pscustomobject][ordered]@{
  ai_ready_records = @($lebanonAiReadyRecords)
  top_story_narratives = @($lebanonStoryWithContamination)
  narrative_superclusters = @($lebanonStoryWithContamination)
  other_notable_developments = @()
  rejected_stories = @()
  topic_intelligence = @()
}
Set-NarrativeIntegrityFields -AnalysisJson $contaminationAnalysis | Out-Null
$cleanedStoryCandidates = @()
$cleanedStoryCandidates += @((Get-ObjectValue -Object $contaminationAnalysis -Name "top_story_narratives") | Where-Object { $null -ne $_ })
$cleanedStoryCandidates += @((Get-ObjectValue -Object $contaminationAnalysis -Name "validated_stories") | Where-Object { $null -ne $_ })
$cleanedStoryCandidates += @((Get-ObjectValue -Object $contaminationAnalysis -Name "other_notable_developments") | Where-Object { $null -ne $_ })
$cleanedLebanonStory = @($cleanedStoryCandidates | Select-Object -First 1)[0]
Assert-True -Condition ($null -ne $cleanedLebanonStory) -Message "Cleaned Lebanon story was not retained in any validated/other notable lane."
$cleanedText = Get-NarrativeEvidenceText -Narrative $cleanedLebanonStory
Assert-NotMatches -Text $cleanedText -Pattern "Zelensky|Putin|Ukraine" -Message "Invalid Ukraine evidence remained in cleaned Lebanon story."
$cleanedOutletNames = @(
  foreach ($row in @(Get-ObjectValue -Object $cleanedLebanonStory -Name "outlet_framing")) {
    Get-ObjectValue -Object $row -Name "outlet"
  }
) -join "; "
Assert-NotMatches -Text $cleanedOutletNames -Pattern "France24" -Message "Invalid France24 outlet framing survived cleanup."

$canonicalFixture = [pscustomobject][ordered]@{
  narrative = "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
  original_narrative_name = "Iran-US ceasefire and nuclear diplomacy"
  canonical_story_name = "Iran-US ceasefire and nuclear diplomacy"
  display_title = "Israel-Hezbollah Ceasefire Breakdown Raises Lebanon Escalation Risk"
  validated_records_count = 3
  source_count = 3
  source_group_count = 2
  confidence = "High"
  importance = "Very High"
  contamination_rate = 0
  shared_entities = @("Israel", "Hezbollah", "Lebanon")
  supporting_articles = @(
    [pscustomobject][ordered]@{ headline = "Hezbollah rejects ceasefire as Israeli strikes kill 4"; source = "AP News"; excerpt = "Hezbollah and Israel traded ceasefire accusations in Lebanon." }
  )
  source_group_framing = @(
    [pscustomobject][ordered]@{ source_group = "wire_institutional"; represented_count = 1; dominant_frames = @("Military", "Diplomatic") }
  )
}
$canonicalAnalysis = [pscustomobject][ordered]@{
  top_story_narratives = @($canonicalFixture)
  validated_stories = @($canonicalFixture)
  other_notable_developments = @()
  rejected_stories = @()
  narrative_integrity = [pscustomobject][ordered]@{ story_rows = @(); emerging_signals = @() }
}
$canonicalObjects = @(New-CanonicalStoryObjects -AnalysisJson $canonicalAnalysis)
Assert-True -Condition ($canonicalObjects.Count -eq 1) -Message "Canonical story object was not created."
Assert-Matches -Text ([string](Get-ObjectValue -Object $canonicalObjects[0] -Name "canonical_story_name")) -Pattern "Iran-US ceasefire" -Message "Canonical story name was not preserved."
Assert-Matches -Text ([string](Get-ObjectValue -Object $canonicalObjects[0] -Name "display_title")) -Pattern "Israel-Hezbollah" -Message "Display title did not preserve improved story name."

$canonicalAnalysis | Add-Member -NotePropertyName "canonical_stories" -NotePropertyValue @($canonicalObjects) -Force
$topicProfiles = @(New-TopicProfiles -AnalysisJson $canonicalAnalysis)
Assert-True -Condition ($topicProfiles.Count -eq 1) -Message "Topic profile was not generated from canonical stories."
Assert-Matches -Text ([string](Get-ObjectValue -Object $topicProfiles[0] -Name "evidence_strength")) -Pattern "Moderate|Strong" -Message "Topic profile evidence strength was not calculated."

$emergingAnalysis = [pscustomobject][ordered]@{
  validated_stories = @($story, $canonicalFixture)
  top_story_narratives = @($story, $canonicalFixture)
  emerging_signals = @(
    [pscustomobject][ordered]@{
      title = "Fed Beige Book shows steady employment and higher inflation"
      source = "Bloomberg"
      category = "Consumer Economy / Monetary Policy"
      candidate_group = "Consumer Economy / Monetary Policy"
      why_it_may_matter = "Monetary policy signals may affect market expectations."
      needed_for_promotion = "Needs corroboration from another financial source."
      status = "Single-Source Monitored Signal"
    }
  )
}
$emergingMarkdown = Insert-EmergingSignalsMarkdown -Markdown "# 1. Executive Summary`n`nBody`n`n# 2. Top Stories Today`n`n## Story 1: A`n`n## Story 2: B`n`n# 3. Cross-Source Framing & Narrative Analysis`n`nBody" -AnalysisJson $emergingAnalysis
Assert-Matches -Text $emergingMarkdown -Pattern "(?im)^#\s*Emerging Signals\b" -Message "Emerging Signals section was not inserted when multiple top stories exist."

$zeroTopAnalysis = [pscustomobject][ordered]@{
  top_story_narratives = @()
  validated_stories = @()
  narrative_integrity = [pscustomobject][ordered]@{ stories_rejected = 2 }
}
$zeroTopAi = "# 1. Executive Summary`n`nEnough executive text for the section to be considered populated by the repair logic. It should remain a real section while the invented top story below gets removed.`n`n# 2. Top Stories Today`n`n## Story 1: Invented story`n`nImportance:`nHigh`n`nConfidence:`nHigh - unsupported.`n`nSummary:`nThis should not survive because JSON has zero validated top stories.`n`n# 3. Cross-Source Framing & Narrative Analysis`n`nBody"
$zeroTopRepaired = Ensure-AiBodyRequiredSections -Markdown $zeroTopAi -AnalysisJson $zeroTopAnalysis
Assert-True -Condition ((Get-TopStoryCountFromMarkdown -Markdown $zeroTopRepaired) -eq 0) -Message "AI-invented top story was not removed when JSON had zero validated top stories."
Assert-Matches -Text $zeroTopRepaired -Pattern "No validated top stories passed" -Message "Zero-top-story fallback text was not inserted."

$promotionAnalysis = [pscustomobject][ordered]@{
  validated_stories = @($story)
  other_notable_developments = @()
  emerging_signals = @($emergingAnalysis.emerging_signals)
  narrative_candidates = @(
    [pscustomobject][ordered]@{ "Candidate Narrative" = "Consumer Economy / Monetary Policy"; Status = "Promoted to Emerging Signal"; Articles = 1; Sources = "Bloomberg"; "Avg Score" = 31; "Promotion Score" = 62 }
  )
  narrative_integrity = [pscustomobject][ordered]@{ emerging_signals = @($emergingAnalysis.emerging_signals) }
}
$promotionCheck = New-CandidatePromotionConsistencyCheck -AnalysisJson $promotionAnalysis -FinalMarkdown $emergingMarkdown
Assert-True -Condition ([bool](Get-ObjectValue -Object $promotionCheck -Name "validation_passed")) -Message "Visible promoted emerging signal failed promotion consistency check."
$secondaryMarkdown = New-SecondaryDevelopmentsMarkdown -AnalysisJson $promotionAnalysis -ArticleDispositionRows @()
Assert-Matches -Text $secondaryMarkdown -Pattern "(?im)^#\s*3\.\s*Secondary Developments Worth Monitoring\b" -Message "Secondary developments section was not generated."
Assert-Matches -Text $secondaryMarkdown -Pattern "Consumer Economy / Monetary Policy" -Message "Promoted emerging candidate was missing from Secondary Developments."
$promotionCheckSecondary = New-CandidatePromotionConsistencyCheck -AnalysisJson $promotionAnalysis -FinalMarkdown $secondaryMarkdown
Assert-True -Condition ([bool](Get-ObjectValue -Object $promotionCheckSecondary -Name "validation_passed")) -Message "Secondary Developments promoted emerging signal failed promotion consistency check."

$correctionAnalysis = [pscustomobject][ordered]@{ ai_ready_records = @($wisconsinJudge, $lebanonAttack) }
$correctionRows = @(Get-ClassificationCorrectionRows -AnalysisJson $correctionAnalysis)
Assert-True -Condition ($correctionRows.Count -ge 2) -Message "Classification corrections debug rows were not generated."

$otherNotableArticle = [pscustomobject][ordered]@{
  title = "Ukraine diplomacy track draws new sanctions talks"
  source = "Reuters"
  description = "Officials described Ukraine talks, sanctions, Russia, and diplomatic pressure."
  article_text = "Officials described Ukraine talks, sanctions, Russia, and diplomatic pressure."
  article_category = "Diplomacy / Sanctions"
  relevance_score = 42
  category_confidence = 88
}
$otherNotableAnalysis = [pscustomobject][ordered]@{
  ai_ready_records = @($otherNotableArticle)
  validated_stories = @()
  other_notable_developments = @(
    [pscustomobject][ordered]@{
      narrative = "Ukraine Diplomacy and Sanctions Pressure"
      supporting_articles = @(
        [pscustomobject][ordered]@{
          headline = "Ukraine diplomacy track draws new sanctions talks"
          source = "Reuters"
        }
      )
    }
  )
  emerging_signals = @()
  narrative_integrity = [pscustomobject][ordered]@{ orphan_articles = @(); story_rows = @(); emerging_signals = @() }
}
$otherDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $otherNotableAnalysis)
Assert-True -Condition ($otherDispositionRows.Count -eq 1) -Message "Other notable fixture did not produce a disposition row."
Assert-Matches -Text ([string](Get-ObjectValue -Object $otherDispositionRows[0] -Name "final_decision")) -Pattern "Used in Other Notable Development" -Message "Other notable supporting article was not marked as used."

$evidenceDispositionRows = @(
  [pscustomobject][ordered]@{ title = "Validated Iran talks story"; source = "AP News"; source_group = "wire_institutional"; final_decision = "Used in Validated Story"; primary_reason = "Strong entity/topic overlap"; relevance_score = 45; category = "Diplomacy / Sanctions"; entities = "Iran; United States" },
  [pscustomobject][ordered]@{ title = "Other notable Ukraine diplomacy story"; source = "Reuters"; source_group = "wire_institutional"; final_decision = "Used in Other Notable Development"; primary_reason = "Validated secondary narrative evidence"; relevance_score = 42; category = "Diplomacy / Sanctions"; entities = "Ukraine; Russia" },
  [pscustomobject][ordered]@{ title = "Single-source ICE civil rights case"; source = "NBC News"; source_group = "us_mainstream"; final_decision = "Used in Emerging Signal"; primary_reason = "Single-source signal"; relevance_score = 35; category = "Immigration / Civil Rights"; candidate_group = "Immigration / Civil Rights"; entities = "ICE; United States" },
  [pscustomobject][ordered]@{ title = "Oil market watches OPEC supply"; source = "CNBC"; source_group = "financial_market"; final_decision = "Orphan Candidate"; primary_reason = "No validated narrative support"; relevance_score = 45; category = "Energy / Oil Markets"; candidate_group = "Energy / Oil Markets"; entities = "OPEC; oil; Gulf" },
  [pscustomobject][ordered]@{ title = "Reuters reports crude supply pressure"; source = "Reuters"; source_group = "wire_institutional"; final_decision = "Orphan Candidate"; primary_reason = "No validated narrative support"; relevance_score = 44; category = "Energy / Oil Markets"; candidate_group = "Energy / Oil Markets"; entities = "OPEC; oil; Gulf" },
  [pscustomobject][ordered]@{ title = "Thin but retained local governance signal"; source = "Guardian"; source_group = "international_governance"; final_decision = "Orphan Candidate"; primary_reason = "No validated narrative support"; relevance_score = 24; category = "Government / Institutions"; candidate_group = "Government / Institutions"; entities = "Parliament" },
  [pscustomobject][ordered]@{ title = "Author bio should not be rescued"; source = "NBC News"; source_group = "us_mainstream"; final_decision = "Rejected - Boilerplate"; primary_reason = "Author/site boilerplate or non-article page"; relevance_score = 60; category = "Low-confidence miscellaneous article"; entities = "NBC News" },
  [pscustomobject][ordered]@{ title = "Mismatched article rejected after validation"; source = "CNN"; source_group = "us_mainstream"; final_decision = "Rejected - Topic/Entity Mismatch"; primary_reason = "Failed topic/entity validation"; relevance_score = 39; category = "Diplomacy / Sanctions"; entities = "Colombia" }
)
$evidenceCandidateRows = @(
  [pscustomobject][ordered]@{ "Candidate Narrative" = "Energy / Oil Markets"; Articles = 2; Sources = "CNBC, Reuters"; "Source Groups" = 2; "Avg Score" = 44.5; "Promotion Score" = 88; "Evidence Strength" = "Moderate"; Status = "Monitoring - candidate signal"; Reason = "Related retained evidence failed one promotion requirement."; "Shared Entities" = "OPEC, oil"; "Missing Requirement" = "Needs final report-state promotion"; "Recommended Action" = "Review for Other Notable promotion" }
)
$evidenceRows = @(Get-EvidenceUtilizationRows -AnalysisJson ([pscustomobject][ordered]@{}) -ArticleDispositionRows $evidenceDispositionRows -NarrativeCandidateRows $evidenceCandidateRows)
$evidenceSummary = Get-EvidenceUtilizationSummary -Rows $evidenceRows
Assert-True -Condition (@($evidenceRows | Where-Object { $_.article_title -match "Author bio" }).Count -eq 0) -Message "Boilerplate rejected record was rescued into evidence utilization."
Assert-True -Condition (@($evidenceRows | Where-Object { $_.final_lane -eq "Top Story" }).Count -eq 1) -Message "Validated top story lane count is wrong."
Assert-True -Condition (@($evidenceRows | Where-Object { $_.final_lane -eq "Other Notable Development" }).Count -eq 1) -Message "Other notable lane count is wrong."
Assert-True -Condition (@($evidenceRows | Where-Object { $_.final_lane -eq "Emerging Signal" }).Count -eq 1) -Message "Emerging signal lane count is wrong."
Assert-True -Condition (@($evidenceRows | Where-Object { $_.final_lane -eq "Near-Miss" }).Count -eq 2) -Message "Multi-source orphan cluster was not retained as a near-miss narrative."
Assert-True -Condition (@($evidenceRows | Where-Object { $_.final_lane -eq "Orphan Monitoring" }).Count -eq 1) -Message "Single weak retained signal was not left in orphan monitoring."
Assert-True -Condition (@($evidenceRows | Where-Object { $_.final_lane -eq "Rejected" }).Count -eq 1) -Message "Validation-stage rejection was not preserved."
Assert-True -Condition ([int](Get-ObjectValue -Object $evidenceSummary -Name "retained_records") -eq 7) -Message "Retained evidence denominator is wrong."
Assert-True -Condition ([int](Get-ObjectValue -Object $evidenceSummary -Name "used_evidence_count") -eq 5) -Message "Evidence utilization numerator does not include near-miss narratives."
Assert-True -Condition ([double](Get-ObjectValue -Object $evidenceSummary -Name "utilization_rate") -ge 70) -Message "Evidence utilization rate did not count useful secondary lanes."
$secondaryEvidenceMarkdown = New-SecondaryDevelopmentsMarkdown -AnalysisJson ([pscustomobject][ordered]@{
    narrative_candidates = @($evidenceCandidateRows)
    evidence_utilization_rows = @($evidenceRows)
    emerging_signals = @()
    narrative_integrity = [pscustomobject][ordered]@{ emerging_signals = @() }
  }) -ArticleDispositionRows @($evidenceDispositionRows)
Assert-Matches -Text $secondaryEvidenceMarkdown -Pattern "Energy / Oil Markets" -Message "Multi-source near-miss candidate was not surfaced in secondary developments."
Assert-Matches -Text $secondaryEvidenceMarkdown -Pattern "Energy / Oil Markets\*\* \(Near-Miss, Multi-source\)" -Message "Multi-source near-miss candidate did not receive the Multi-source evidence label."
Assert-Matches -Text $secondaryEvidenceMarkdown -Pattern "Immigration / Civil Rights\*\* \(Emerging Signal, Single-source\)" -Message "Single-source emerging signal was not clearly labeled."
Assert-True -Condition (@([regex]::Matches($secondaryEvidenceMarkdown, "(?m)^- \*\*")).Count -le 8) -Message "Secondary developments exceeded the maximum visible item count."
$laneConsistencyFixture = [pscustomobject][ordered]@{
  top_story_narratives = @([pscustomobject]@{ narrative = "Validated Iran talks story" })
  other_notable_developments = @([pscustomobject]@{ narrative = "Other notable Ukraine diplomacy story" })
  narrative_integrity = [pscustomobject][ordered]@{ emerging_signals = @([pscustomobject]@{ narrative = "Single-source ICE civil rights case" }) }
}
$laneReconciliationFixture = @(
  [pscustomobject][ordered]@{ final_validation_lane = "Top Story" },
  [pscustomobject][ordered]@{ final_validation_lane = "Other Notable Development" },
  [pscustomobject][ordered]@{ final_validation_lane = "Emerging Signal" }
)
$laneConsistency = New-LaneConsistencyCheck -AnalysisJson $laneConsistencyFixture -EvidenceUtilizationRows $evidenceRows -NarrativeValidationReconciliationRows $laneReconciliationFixture
Assert-True -Condition ([bool](Get-ObjectValue -Object $laneConsistency -Name "counts_match")) -Message "Lane consistency check did not pass for canonical lanes."
$badLaneConsistencyFixture = [pscustomobject][ordered]@{
  top_story_narratives = @()
  other_notable_developments = @()
  narrative_integrity = [pscustomobject][ordered]@{ emerging_signals = @() }
}
$badLaneConsistency = New-LaneConsistencyCheck -AnalysisJson $badLaneConsistencyFixture -EvidenceUtilizationRows $evidenceRows -NarrativeValidationReconciliationRows $laneReconciliationFixture
Assert-True -Condition (-not [bool](Get-ObjectValue -Object $badLaneConsistency -Name "counts_match")) -Message "Lane consistency check did not fail on contradictory story counts."
Assert-True -Condition (Test-PromotionMetadataLeakageTitle -Title "additionalTaxonomy") -Message "Metadata placeholder title was not detected."
Assert-True -Condition (Test-PromotionMetadataLeakageTitle -Title "NBC News") -Message "Publisher-only title was not detected."
Assert-True -Condition (Test-PromotionMetadataLeakageTitle -Title "Cookie settings") -Message "Cookie settings title was not detected."

$watchlistRows = @(New-EvidencePromotionWatchlist -AnalysisJson ([pscustomobject][ordered]@{}) -ArticleDispositionRows $evidenceDispositionRows -NarrativeCandidateRows $evidenceCandidateRows -EvidenceUtilizationRows $evidenceRows -Limit 5)
$energyWatchlist = @($watchlistRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_title") -match "Energy / Oil Markets" })
Assert-True -Condition ($energyWatchlist.Count -eq 1) -Message "Multi-source orphan energy cluster was not converted into a watchlist candidate."
Assert-True -Condition ([double](Get-ObjectValue -Object $energyWatchlist[0] -Name "promotion_readiness_score") -ge 60) -Message "Multi-source watchlist candidate did not receive a meaningful promotion readiness score."
Assert-Matches -Text ([string](Get-ObjectValue -Object $energyWatchlist[0] -Name "status")) -Pattern "Watchlist|Near Promotion|Monitor" -Message "Multi-source watchlist candidate received an invalid status."
Assert-Matches -Text ([string](Get-ObjectValue -Object $energyWatchlist[0] -Name "promotion_blocker")) -Pattern ".+" -Message "Watchlist candidate did not include a promotion blocker."
Assert-Matches -Text ([string](Get-ObjectValue -Object $energyWatchlist[0] -Name "needed_for_promotion")) -Pattern ".+" -Message "Watchlist candidate did not explain what is needed for promotion."
Assert-True -Condition (@($watchlistRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_title") -match "Author bio|additionalTaxonomy" }).Count -eq 0) -Message "Boilerplate or metadata placeholder was rescued into the watchlist."

$highImpactRows = @($evidenceRows) + @(
  [pscustomobject][ordered]@{
    article_title = "7.8 magnitude earthquake in Philippines triggers tsunami evacuations"
    source = "AP News"
    source_group = "wire_institutional"
    source_role = "primary_grounding"
    access_status = "full_text"
    relevance_score = 45
    category = "Disaster / Public Safety"
    category_confidence = 45
    candidate_narrative = "Philippines Earthquake and Tsunami"
    shared_entities = "Philippines"
    shared_countries = "Philippines"
    final_lane = "Orphan Monitoring"
    final_decision = "Orphan Candidate"
    primary_reason = "Category confidence below threshold"
    evidence_lane_reason = "High-impact disaster signal retained for monitoring."
    reason_not_used = "Single-source only"
  }
)
$highImpactWatchlist = @(New-EvidencePromotionWatchlist -AnalysisJson ([pscustomobject][ordered]@{}) -ArticleDispositionRows $evidenceDispositionRows -NarrativeCandidateRows $evidenceCandidateRows -EvidenceUtilizationRows $highImpactRows -Limit 8)
$earthquakeWatch = @($highImpactWatchlist | Where-Object { [string](Get-ObjectValue -Object $_ -Name "candidate_title") -match "Philippines Earthquake" })
Assert-True -Condition ($earthquakeWatch.Count -eq 1) -Message "High-impact single-source disaster signal was not retained for watchlist monitoring."
Assert-Matches -Text ([string](Get-ObjectValue -Object $earthquakeWatch[0] -Name "needed_for_promotion")) -Pattern "override validation|corroborating source" -Message "High-impact single-source signal did not explain override/corroboration need."
Assert-True -Condition (-not ([string](Get-ObjectValue -Object $earthquakeWatch[0] -Name "status") -match "Top Story")) -Message "High-impact single-source watchlist signal was incorrectly promoted to a top story."

$watchlistSummary = Get-EvidencePromotionSummary -WatchlistNarratives $watchlistRows -EvidenceUtilizationRows $evidenceRows
Assert-True -Condition ([int](Get-ObjectValue -Object $watchlistSummary -Name "watchlist_candidate_count") -ge 1) -Message "Evidence Promotion summary did not count watchlist candidates."
Assert-True -Condition ([double](Get-ObjectValue -Object $watchlistSummary -Name "evidence_promotion_transparency_score") -gt 0) -Message "Evidence Promotion transparency score was not calculated."

$watchlistMarkdownAnalysis = [pscustomobject][ordered]@{
  final_report_state = [pscustomobject][ordered]@{
    watchlist_narratives = @($watchlistRows)
    evidence_promotion = $watchlistSummary
  }
  watchlist_narratives = @($watchlistRows)
}
$watchlistMarkdown = Insert-WatchlistMarkdown -Markdown "# 1. Executive Summary`n`nBody`n`n# Emerging Signals`n`nNone.`n`n# 3. Cross-Source Framing & Narrative Analysis`n`nBody" -AnalysisJson $watchlistMarkdownAnalysis
Assert-Matches -Text $watchlistMarkdown -Pattern "(?im)^#\s*Watchlist:\s*Near-Promotion Narratives\b" -Message "Watchlist section was not inserted into final markdown."
Assert-Matches -Text $watchlistMarkdown -Pattern "Energy / Oil Markets" -Message "Watchlist markdown did not include the rescued energy candidate."
Assert-NotMatches -Text $watchlistMarkdown -Pattern "additionalTaxonomy|Author bio should not be rescued" -Message "Watchlist markdown included metadata or boilerplate evidence."

$watchlistDispositionRows = @(Add-WatchlistFieldsToArticleDispositionRows -Rows @($evidenceDispositionRows) -WatchlistNarratives @($watchlistRows))
$energyDisposition = @($watchlistDispositionRows | Where-Object { [string](Get-ObjectValue -Object $_ -Name "title") -match "Oil market watches" })
Assert-True -Condition ($energyDisposition.Count -eq 1 -and [bool](Get-ObjectValue -Object $energyDisposition[0] -Name "watchlist_candidate_true_false")) -Message "Article disposition rows did not expose watchlist candidate status."
Assert-Matches -Text ([string](Get-ObjectValue -Object $energyDisposition[0] -Name "needed_for_promotion")) -Pattern ".+" -Message "Article disposition watchlist fields did not include promotion needs."

$assemblyRecord1 = [pscustomobject][ordered]@{
  title = "Ukraine diplomacy track draws sanctions talks"
  source = "Reuters"
  source_group = "wire_institutional"
  source_role = "primary_grounding"
  access_status = "full_text"
  content_weight = 1.0
  article_text = "Ukraine, Russia, NATO, sanctions, and diplomatic talks shaped the latest negotiations."
  description = "Officials discussed Ukraine diplomacy and sanctions pressure on Russia."
  category = "Diplomacy / Sanctions"
  article_category = "Diplomacy / Sanctions"
  primary_frame = "Diplomatic"
  frames = @("Diplomatic", "Security")
  countries = @("Ukraine", "Russia")
  organizations = @("NATO")
  entities = @("Ukraine", "Russia", "NATO")
  relevance_score = 45
  category_confidence = 88
  exclude_from_narrative = $false
}
$assemblyRecord2 = [pscustomobject][ordered]@{
  title = "NATO allies weigh Ukraine security guarantees"
  source = "AP News"
  source_group = "wire_institutional"
  source_role = "primary_grounding"
  access_status = "full_text"
  content_weight = 1.0
  article_text = "NATO allies discussed Ukraine security guarantees while Russia remained central to diplomatic pressure."
  description = "NATO and Ukraine officials assessed security guarantees and talks with Russia."
  category = "Diplomacy / Sanctions"
  article_category = "Diplomacy / Sanctions"
  primary_frame = "Diplomatic"
  frames = @("Diplomatic", "Security")
  countries = @("Ukraine", "Russia")
  organizations = @("NATO")
  entities = @("Ukraine", "Russia", "NATO")
  relevance_score = 43
  category_confidence = 86
  exclude_from_narrative = $false
}
$assemblyRecord3 = [pscustomobject][ordered]@{
  title = "European officials keep Ukraine sanctions pressure on Russia"
  source = "BBC News"
  source_group = "international_governance"
  source_role = "supporting_source"
  access_status = "full_text"
  content_weight = 0.85
  article_text = "European officials said Ukraine sanctions pressure on Russia remains tied to diplomatic talks."
  description = "European officials linked Ukraine diplomacy to continued sanctions pressure on Russia."
  category = "Diplomacy / Sanctions"
  article_category = "Diplomacy / Sanctions"
  primary_frame = "Diplomatic"
  frames = @("Diplomatic", "Political")
  countries = @("Ukraine", "Russia")
  organizations = @("EU")
  entities = @("Ukraine", "Russia", "EU")
  relevance_score = 41
  category_confidence = 84
  exclude_from_narrative = $false
}
$assemblyCandidate = [pscustomobject][ordered]@{
  candidate_id = "candidate-ukraine-diplomacy"
  narrative = "Ukraine Diplomacy and Sanctions Pressure"
  canonical_story_name = "Ukraine Diplomacy and Sanctions Pressure"
  display_title = "Ukraine Diplomacy and Sanctions Pressure"
  promotion_status = "Top Story Candidate"
  evidence_strength = "Strong"
  article_count = 3
  source_count = 3
  source_group_count = 2
  contamination_rate = 0
  confidence = "High"
  importance = "High"
  dominant_category = "Diplomacy / Sanctions"
  dominant_frame = "Diplomatic"
  shared_entities = @("Ukraine", "Russia", "NATO")
  shared_countries = @("Ukraine", "Russia")
  article_titles = @(
    "Ukraine diplomacy track draws sanctions talks",
    "NATO allies weigh Ukraine security guarantees",
    "European officials keep Ukraine sanctions pressure on Russia"
  )
  supporting_articles = @(
    [pscustomobject][ordered]@{ headline = "Ukraine diplomacy track draws sanctions talks"; title = "Ukraine diplomacy track draws sanctions talks"; source = "Reuters" },
    [pscustomobject][ordered]@{ headline = "NATO allies weigh Ukraine security guarantees"; title = "NATO allies weigh Ukraine security guarantees"; source = "AP News" },
    [pscustomobject][ordered]@{ headline = "European officials keep Ukraine sanctions pressure on Russia"; title = "European officials keep Ukraine sanctions pressure on Russia"; source = "BBC News" }
  )
}
$assemblyValidationAnalysis = [pscustomobject][ordered]@{
  ai_ready_records = @($assemblyRecord1, $assemblyRecord2, $assemblyRecord3)
  top_story_narratives = @()
  narrative_superclusters = @()
  validated_stories = @()
  other_notable_developments = @()
  narrative_assembly = [pscustomobject][ordered]@{
    candidate_narratives = @($assemblyCandidate)
  }
}
$assemblyReconciliationRows = @(Invoke-NarrativeValidationReconciliation -AnalysisJson $assemblyValidationAnalysis)
Assert-True -Condition ($assemblyReconciliationRows.Count -eq 1) -Message "Narrative validation reconciliation did not produce a row for the strong assembly candidate."
Assert-Matches -Text ([string](Get-ObjectValue -Object $assemblyReconciliationRows[0] -Name "final_validation_lane")) -Pattern "Top Story" -Message "Strong assembly candidate was not promoted to a validated top story lane."
Assert-True -Condition ([bool](Get-ObjectValue -Object $assemblyReconciliationRows[0] -Name "appears_in_report")) -Message "Validated top story reconciliation row was not marked visible in report."
Assert-True -Condition (@((Get-ObjectValue -Object $assemblyValidationAnalysis -Name "top_story_narratives") | Where-Object { $null -ne $_ }).Count -ge 1) -Message "Validated top story was not materialized into top_story_narratives."
Assert-True -Condition (@((Get-ObjectValue -Object $assemblyValidationAnalysis -Name "validated_stories") | Where-Object { $null -ne $_ }).Count -ge 1) -Message "Validated top story was not materialized into validated_stories."
$materializedAssemblyStory = @((Get-ObjectValue -Object $assemblyValidationAnalysis -Name "top_story_narratives") | Where-Object { $null -ne $_ } | Select-Object -First 1)[0]
Assert-True -Condition ([int](Get-ObjectValue -Object $materializedAssemblyStory -Name "validated_records_count") -ge 3) -Message "Materialized assembly story lost validated article evidence."
Assert-True -Condition (-not [string](Get-ObjectValue -Object $assemblyReconciliationRows[0] -Name "validation_reject_reason")) -Message "Validated strong candidate retained a rejection reason."


$classificationAuthorityTitle = "Netanyahu coalition faces election pressure"
$classificationAuthoritySource = "AP News"
$classificationAuthorityRecord = [pscustomobject][ordered]@{ title = $classificationAuthorityTitle; source = $classificationAuthoritySource; url = "" }
$classificationAuthorityId = Get-ArticleAuthorityId -Record $classificationAuthorityRecord -Title $classificationAuthorityTitle -Source $classificationAuthoritySource
$classificationAuthorityRows = @(
  [pscustomobject][ordered]@{
    article_id = $classificationAuthorityId
    title = $classificationAuthorityTitle
    source = $classificationAuthoritySource
    final_category = "Election / Political Transition"
    category_gate_passed = $true
    category_leakage_fixed = $true
  }
)
$classificationDispositionRows = @(
  [pscustomobject][ordered]@{
    title = $classificationAuthorityTitle
    source = $classificationAuthoritySource
    url = ""
    category = "Public Health / Epidemic Warning"
    article_category = "Public Health / Epidemic Warning"
    final_category = ""
  }
)
$classificationConsistencyRows = @(New-ClassificationConsistencyRows -FinalArticleClassificationRows $classificationAuthorityRows -ArticleDispositionRows $classificationDispositionRows)
Assert-True -Condition ($classificationConsistencyRows.Count -eq 1) -Message "Classification consistency audit did not return the authority row."
Assert-True -Condition ([bool](Get-ObjectValue -Object $classificationConsistencyRows[0] -Name "Authority Applied")) -Message "Stale downstream category was not marked as overridden by final authority."
Assert-Matches -Text ([string](Get-ObjectValue -Object $classificationConsistencyRows[0] -Name "Downstream Category")) -Pattern "Public Health" -Message "Classification audit did not expose the stale downstream category."
Assert-Matches -Text ([string](Get-ObjectValue -Object $classificationConsistencyRows[0] -Name "Report Category")) -Pattern "Election / Political Transition" -Message "Report category did not obey final article classification authority."
$classificationConsistencyCheck = New-ClassificationConsistencyCheck -FinalArticleClassificationRows $classificationAuthorityRows -ConsistencyRows $classificationConsistencyRows
Assert-True -Condition ([int](Get-ObjectValue -Object $classificationConsistencyCheck -Name "contradictions") -eq 0) -Message "Corrected downstream category drift should not count as an active contradiction."

$classificationGateReviewRows = @(
  [pscustomobject][ordered]@{
    article_id = "gate-review-article"
    title = "Valid category needs confidence review"
    source = "Reuters"
    final_category = "Institutional Governance"
    category_gate_passed = $false
    category_leakage_fixed = $false
  }
)
$classificationGateReviewAudit = @(New-ClassificationConsistencyRows -FinalArticleClassificationRows $classificationGateReviewRows -ArticleDispositionRows @())
Assert-Matches -Text ([string](Get-ObjectValue -Object $classificationGateReviewAudit[0] -Name "Category Gate")) -Pattern "Review" -Message "Category gate review status was not exposed in the classification audit."
Assert-True -Condition ([bool](Get-ObjectValue -Object $classificationGateReviewAudit[0] -Name "Match")) -Message "Category gate review was incorrectly treated as output category inconsistency."
$classificationGateReviewCheck = New-ClassificationConsistencyCheck -FinalArticleClassificationRows $classificationGateReviewRows -ConsistencyRows $classificationGateReviewAudit
Assert-True -Condition ([int](Get-ObjectValue -Object $classificationGateReviewCheck -Name "contradictions") -eq 0) -Message "Category gate review should not count as a cross-output classification contradiction."

$duplicateAuthorityRows = @($classificationAuthorityRows + [pscustomobject][ordered]@{
    article_id = $classificationAuthorityId
    title = $classificationAuthorityTitle
    source = $classificationAuthoritySource
    final_category = "Public Health / Epidemic Warning"
    category_gate_passed = $true
    category_leakage_fixed = $false
  })
$duplicateConsistencyCheck = New-ClassificationConsistencyCheck -FinalArticleClassificationRows $duplicateAuthorityRows -ConsistencyRows $classificationConsistencyRows
Assert-True -Condition ([int](Get-ObjectValue -Object $duplicateConsistencyCheck -Name "contradictions") -gt 0) -Message "Duplicate final categories for the same article should still fail classification consistency."

# Narrative Authority Engine regressions ensure final report/dashboard/trace decisions share one court-of-record.
$authorityStory = [pscustomobject][ordered]@{
  canonical_story_name = "Iran Diplomacy and Gulf Energy Risk"
  display_title = "Iranian Missile and Drone Attacks Expand Gulf Security Risk"
  narrative = "Iranian Missile and Drone Attacks Expand Gulf Security Risk"
  dominant_frames = @("Diplomatic", "Market")
  shared_entities = @("Iran", "United States")
  shared_countries = @("Iran", "United States")
  article_count = 2
  validated_records_count = 2
  source_count = 2
  source_group_count = 2
  narrative_strength_score = 82
  evidence_strength = "Strong"
  contamination_rate = 0
  confidence = "High"
  promotion_reason = "Two primary sources support the diplomacy/energy narrative."
}
$coreAuthorityArticleId = Get-ArticleAuthorityId -Title "Iran and U.S. negotiators resume talks" -Source "Reuters"
$falseRescueArticleId = Get-ArticleAuthorityId -Title "Trump comments on gas prices in campaign stop" -Source "CNBC"
$authorityEvidenceRows = @(
  [pscustomobject][ordered]@{
    article_id = $coreAuthorityArticleId
    article_title = "Iran and U.S. negotiators resume talks"
    source = "Reuters"
    source_group = "wire_institutional"
    source_role = "primary_grounding"
    access_status = "full_text"
    candidate_narrative = "Iranian Missile and Drone Attacks Expand Gulf Security Risk"
    attached_to_narrative = "Iranian Missile and Drone Attacks Expand Gulf Security Risk"
    final_lane = "Top Story"
    narrative_lane = "Top Story"
    article_lane = "Core Evidence"
    used_in_report = $true
    category = "Diplomatic negotiation"
    category_confidence = 91
    relevance_score = 45
    shared_entities = "Iran; United States"
    shared_countries = "Iran; United States"
    frames = "Diplomatic; Market"
    evidence_lane_reason = "Matched entities, countries, frames, and event type."
  },
  [pscustomobject][ordered]@{
    article_id = $falseRescueArticleId
    article_title = "Trump comments on gas prices in campaign stop"
    source = "CNBC"
    source_group = "financial_market"
    source_role = "supporting_source"
    access_status = "full_text"
    candidate_narrative = "Iran Diplomacy and Gulf Energy Risk"
    attached_to_narrative = "Iran Diplomacy and Gulf Energy Risk"
    final_lane = "Supporting Evidence"
    narrative_lane = "Top Story"
    article_lane = "Supporting Evidence"
    used_in_report = $true
    category = "Consumer Economy / Monetary Policy"
    category_confidence = 86
    relevance_score = 33
    shared_entities = "Trump"
    shared_countries = "United States"
    frames = "Economic"
    evidence_lane_reason = "Loose entity overlap only."
    promotion_result = "rescued"
  }
)
$authorityClassificationRows = @(
  [pscustomobject][ordered]@{ article_id = $coreAuthorityArticleId; title = "Iran and U.S. negotiators resume talks"; source = "Reuters"; final_category = "Diplomatic negotiation"; classification_confidence = 91 },
  [pscustomobject][ordered]@{ article_id = $falseRescueArticleId; title = "Trump comments on gas prices in campaign stop"; source = "CNBC"; final_category = "Consumer Economy / Monetary Policy"; classification_confidence = 86 }
)
$authorityState = New-NarrativeAuthorityState `
  -ReportDate "2026-06-11" `
  -AnalysisJson ([pscustomobject][ordered]@{}) `
  -FinalNarrativeState ([pscustomobject][ordered]@{ top_story_narratives = @($authorityStory); supporting_narratives = @(); emerging_signals = @(); watchlist = @(); orphan_monitoring = @(); rejected = @() }) `
  -EvidenceUtilizationRows @($authorityEvidenceRows) `
  -FinalArticleClassificationRows @($authorityClassificationRows)
$authorityCounts = Get-ObjectValue -Object $authorityState -Name "counts"
Assert-True -Condition ([int](Get-ObjectNumber -Object $authorityCounts -Names @("top_story_count")) -eq 1) -Message "Narrative Authority Top Story count did not reflect the authoritative top story."
$authorityNarrative = @((Get-ObjectValue -Object $authorityState -Name "narratives") | Select-Object -First 1)[0]
Assert-Matches -Text ([string](Get-ObjectValue -Object $authorityNarrative -Name "final_title")) -Pattern "Iran Diplomacy" -Message "Canonical/display title conflict was not reconciled toward the dominant evidence frame."
$coreAuthorityArticle = @((Get-ObjectValue -Object $authorityState -Name "articles") | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_id") -eq $coreAuthorityArticleId } | Select-Object -First 1)[0]
Assert-Matches -Text ([string](Get-ObjectValue -Object $coreAuthorityArticle -Name "final_narrative_id")) -Pattern "iran diplomacy and gulf energy risk" -Message "Display-title evidence alias was not attached to the canonical narrative authority parent."
$falseRescueAuthorityArticle = @((Get-ObjectValue -Object $authorityState -Name "articles") | Where-Object { [string](Get-ObjectValue -Object $_ -Name "article_id") -eq $falseRescueArticleId } | Select-Object -First 1)[0]
Assert-True -Condition ([string](Get-ObjectValue -Object $falseRescueAuthorityArticle -Name "article_role") -ne "Supporting Evidence") -Message "Loose Trump/Iran-style overlap was incorrectly rescued as supporting evidence."
Assert-True -Condition (-not [bool](Get-ObjectValue -Object $falseRescueAuthorityArticle -Name "used_in_report")) -Message "Rejected rescue remained report-used."
$authorityTraceRows = @(New-EvidenceTraceMapRows -AnalysisJson ([pscustomobject][ordered]@{ final_narrative_authority = $authorityState }))
Assert-True -Condition ($authorityTraceRows.Count -eq 1) -Message "Authority trace map should include only core/supporting evidence rows."
Assert-NotMatches -Text (($authorityTraceRows | ForEach-Object { [string](Get-ObjectValue -Object $_ -Name "evidence_article") }) -join "`n") -Pattern "gas prices" -Message "Authority trace map included a downgraded false rescue article."
$authorityLaneCheck = New-LaneConsistencyCheck -AnalysisJson ([pscustomobject][ordered]@{ final_narrative_authority = $authorityState })
Assert-True -Condition ([bool](Get-ObjectValue -Object $authorityLaneCheck -Name "counts_match")) -Message "Lane consistency check did not defer to Narrative Authority counts."

$malformedAiTopStoryState = New-NarrativeAuthorityState `
  -ReportDate "2026-06-23" `
  -AnalysisJson ([pscustomobject][ordered]@{}) `
  -FinalNarrativeState ([pscustomobject][ordered]@{ top_story_narratives = @([pscustomobject][ordered]@{ topic = "World"; narrative_label = "Iran-US ceasefire and nuclear diplomacy"; story_cluster = "Iran-US ceasefire and nuclear diplomacy"; articles = @("AP report", "Reuters report"); outlets = @("AP", "Reuters"); source_group_framing = @([pscustomobject][ordered]@{ source_group = "AP/Reuters" }) }); supporting_narratives = @(); emerging_signals = @(); watchlist = @(); orphan_monitoring = @(); rejected = @() }) `
  -EvidenceUtilizationRows @() `
  -FinalArticleClassificationRows @()
$malformedAiTopStory = @((Get-ObjectValue -Object $malformedAiTopStoryState -Name "narratives") | Select-Object -First 1)[0]
Assert-NotMatches -Text ([string](Get-ObjectValue -Object $malformedAiTopStory -Name "final_title")) -Pattern "^World$" -Message "Malformed AI top-story object fell back to a generic topic title."
Assert-True -Condition ([int](Get-ObjectValue -Object $malformedAiTopStory -Name "article_count") -ge 2) -Message "Malformed AI top-story object did not infer article count from its article list."
Assert-True -Condition ([int](Get-ObjectValue -Object $malformedAiTopStory -Name "source_count") -ge 2) -Message "Malformed AI top-story object did not infer source count from outlets."
Assert-True -Condition ([bool](Get-ObjectValue -Object (Get-ObjectValue -Object $malformedAiTopStoryState -Name "validation") -Name "passed")) -Message "Malformed but evidence-bearing top-story object failed Narrative Authority validation."

$finalCategoryRescueValidation = Validate-NarrativeAuthorityState -State ([pscustomobject][ordered]@{
    narratives = @([pscustomobject][ordered]@{ narrative_id = "oil"; final_title = "Oil Supply and Energy Market Volatility"; canonical_title = "Oil Supply and Energy Market Volatility"; display_title = "Oil Supply and Energy Market Volatility"; status = "Supporting Narrative"; lane = "Supporting Narrative"; article_count = 2; source_count = 2; evidence_strength = "Moderate"; dominant_entities = @("Iran"); dominant_countries = @(); dominant_frames = @("Energy", "Market") })
    articles = @([pscustomobject][ordered]@{ article_id = "oil-a1"; title = "Strait of Hormuz shipping problem affects oil market risk"; article_role = "Supporting Evidence"; used_in_report = $true; final_narrative_id = "oil"; rescue_applied = $true; final_category = "Energy market volatility"; validated_entities = @("Iran"); validated_countries = @("Iran"); validated_frames = @() })
    counts = [pscustomobject][ordered]@{ top_story_count = 0 }
  })
Assert-True -Condition ([bool](Get-ObjectValue -Object $finalCategoryRescueValidation -Name "passed")) -Message "Rescue validation ignored final_category when frames/category fields were absent."

$multiEntitySupportDistance = [pscustomobject][ordered]@{
  distance_score = 25
  entity_overlap = @("Jay Clayton", "Senate Hearing")
  country_overlap = @()
  frame_overlap = @()
  event_type_overlap = $false
  overlap_dimensions = 1
}
Assert-True -Condition (Test-NarrativeAuthoritySupportDistance -Distance $multiEntitySupportDistance) -Message "Multi-entity supporting evidence should satisfy the authority rescue policy."
$looseSingleEntityDistance = [pscustomobject][ordered]@{
  distance_score = 25
  entity_overlap = @("Trump")
  country_overlap = @("United States")
  frame_overlap = @()
  event_type_overlap = $false
  overlap_dimensions = 1
}
Assert-True -Condition (-not (Test-NarrativeAuthoritySupportDistance -Distance $looseSingleEntityDistance)) -Message "Loose single-entity overlap should not satisfy the authority rescue policy."

$weakAuthorityState = New-NarrativeAuthorityState `
  -ReportDate "2026-06-11" `
  -AnalysisJson ([pscustomobject][ordered]@{}) `
  -FinalNarrativeState ([pscustomobject][ordered]@{ top_story_narratives = @([pscustomobject][ordered]@{ canonical_story_name = "Single-source weak signal"; display_title = "Single-source weak signal"; narrative = "Single-source weak signal"; article_count = 1; validated_records_count = 1; source_count = 1; source_group_count = 1; narrative_strength_score = 52; evidence_strength = "Weak"; contamination_rate = 0 }); supporting_narratives = @(); emerging_signals = @(); watchlist = @(); orphan_monitoring = @(); rejected = @() }) `
  -EvidenceUtilizationRows @() `
  -FinalArticleClassificationRows @()
$weakAuthorityNarrative = @((Get-ObjectValue -Object $weakAuthorityState -Name "narratives") | Select-Object -First 1)[0]
Assert-True -Condition ([string](Get-ObjectValue -Object $weakAuthorityNarrative -Name "status") -ne "Top Story") -Message "A 1 article / 1 source / weak-evidence narrative was allowed as Top Story."
Assert-True -Condition ([bool](Get-ObjectValue -Object (Get-ObjectValue -Object $weakAuthorityState -Name "validation") -Name "passed")) -Message "Demoted weak top-story candidate should pass final authority validation."

$coreParentValidation = Validate-NarrativeAuthorityState -State ([pscustomobject][ordered]@{
    narratives = @([pscustomobject][ordered]@{ narrative_id = "watch"; final_title = "Watchlist narrative"; status = "Watchlist"; lane = "Watchlist"; article_count = 2; source_count = 2; evidence_strength = "Moderate" })
    articles = @([pscustomobject][ordered]@{ article_id = "a1"; title = "Core evidence with watchlist parent"; article_role = "Core Evidence"; used_in_report = $true; final_narrative_id = "watch" })
    counts = [pscustomobject][ordered]@{ top_story_count = 0 }
  })
Assert-True -Condition (-not [bool](Get-ObjectValue -Object $coreParentValidation -Name "passed")) -Message "Core Evidence was allowed under a non-report narrative parent."
Write-Host "PowerShell report quality regressions passed."
