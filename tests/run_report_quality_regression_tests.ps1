[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

$projectRoot = Split-Path -Parent $PSScriptRoot
$dailyScript = Join-Path -Path $projectRoot -ChildPath "daily_free_news.ps1"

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

$parseErrors = $null
$tokens = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Resolve-Path $dailyScript).Path, [ref]$tokens, [ref]$parseErrors)
Assert-True -Condition ($parseErrors.Count -eq 0) -Message "daily_free_news.ps1 failed to parse."

$functionText = ($ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) | ForEach-Object {
    $_.Extent.Text
  }) -join "`n`n"
. ([scriptblock]::Create($functionText))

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

$tables = New-ProgrammaticTablesMarkdown -AnalysisJson $analysis
Assert-Matches -Text $tables -Pattern "(?im)^##\s*What Changed Since Yesterday\b" -Message "What Changed Since Yesterday subsection missing from programmatic tables."
Assert-Matches -Text $tables -Pattern "(?im)^###\s*Key Changes\b" -Message "Daily change comparison key-change summary missing."
Assert-Matches -Text $tables -Pattern "Iran Diplomacy and Gulf Energy Risk" -Message "Daily change comparison did not include the fixture narrative."
Assert-Matches -Text $tables -Pattern "(?im)^#\s*6\.\s*Coverage Density and Source Comparison\b" -Message "Coverage Density section missing from programmatic tables."
Assert-Matches -Text $tables -Pattern "(?im)^#\s*7\.\s*Topic and Entity Intelligence\b" -Message "Topic and Entity Intelligence section missing from programmatic tables."
Assert-Matches -Text $tables -Pattern "Iran Nuclear Diplomacy" -Message "Topic Intelligence did not include the validated fixture topic."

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

Add-CompactAppendix -Path $appendixPath -Rows @($validAppendixRow, $bioAppendixRow) -ExcerptChars 280 -MaxRecords 10
$appendixMarkdown = Get-Content -LiteralPath $appendixPath -Raw
Remove-Item -LiteralPath $appendixPath -Force -ErrorAction SilentlyContinue

Assert-Matches -Text $appendixMarkdown -Pattern "Iran and U.S. negotiators resume nuclear talks" -Message "Valid appendix evidence was not included."
Assert-NotMatches -Text $appendixMarkdown -Pattern "Asia Digital Editor|newsletter signup|Navigation text" -Message "Author bio boilerplate survived appendix filtering."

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

$candidateRows = Get-NarrativeCandidateRows -DispositionRows @(
  [pscustomobject][ordered]@{ final_decision = "Orphan Candidate"; category = "Energy / Oil Markets"; source = "CNBC"; relevance_score = 45 },
  [pscustomobject][ordered]@{ final_decision = "Orphan Candidate"; category = "Energy / Oil Markets"; source = "Reuters"; relevance_score = 44 }
)
Assert-True -Condition (@($candidateRows | Where-Object { $_.Status -eq "Promoted to Top Story" }).Count -eq 0) -Message "Candidate narrative was labeled Promoted to Top Story without report integration."
Assert-Matches -Text ([string]$candidateRows[0].Status) -Pattern "Emerging|Monitoring|Rejected" -Message "Candidate narrative status was not constrained to non-top-story states."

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

Write-Host "PowerShell report quality regressions passed."
