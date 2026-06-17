<#
Daily Media Intelligence pipeline entrypoint.

How this script runs:
1. Select a report profile and source stack.
2. Scrape configured homepages and optionally pull NewsAPI metadata.
3. Normalize, deduplicate, freshness-check, and quality-filter article records.
4. Run the Python pre-AI analyzer for classification, narrative clustering, entity extraction, source density, and debug CSV output.
5. Build narrative authority data in PowerShell: final categories, final lanes, evidence utilization, promotion readiness, and report validation state.
6. Ask local AI only for the prose analysis body, then merge deterministic tables, appendix, and validation metadata around it.
7. Validate the final Markdown before PDF conversion, write dashboards/debug artifacts, archive successful behavior inputs, and clean intermediates.

Design note:
The script is intentionally strict after pre-AI filtering. Dashboard, appendix, report, and debug outputs should all read from the same final authority objects so rejected or low-confidence evidence cannot quietly leak back into the PDF.
#>
[CmdletBinding()]
param(
  [datetime] $ReportDate = (Get-Date).Date,

  [switch] $Fast,
  [string] $Profile = "",
  [string] $ReportProfilesPath = "config\report_profiles.json",
  [switch] $UseNewsApi,
  [switch] $NewsApiOnly,
  [switch] $UseLocalAi,
  [switch] $SkipLocalAiPreflight,

  [string] $OllamaModel = "mistral",
  [int] $MaxArticlesPerSource = 6,
  [int] $MaxArticleChars = 9000,
  [int] $HomepageTimeoutSec = 20,
  [int] $ArticleTimeoutSec = 12,
  [double] $Delay = 0.5,
  [int] $NewsApiPageSize = 25,
  [string[]] $NewsApiSources = @(),
  [switch] $UseExpandedSources,
  [switch] $UseFinancialSources,
  [switch] $UseInternationalSources,
  [switch] $UsePolicySources,
  [switch] $UseMetadataSources,
  [int] $MaxTotalRecords = 0,
  [int] $MaxQualityRecords = 35,
  [double] $NewsQualityMinScore = 6,
  [switch] $DisableNewsQualityFilter,
  [int] $AnalysisTopItems = 10,
  [int] $ReportArticleExcerptChars = 360,
  [int] $MaxAppendixRecords = 20,
  [switch] $DisablePythonPreprocessing,
  [switch] $AllowPythonModelDownload,
  [string] $PythonEmbeddingModel = "sentence-transformers/all-MiniLM-L6-v2",
  [double] $PythonClusterThreshold = 0.50,

  [int] $LocalAiMaxInputChars = 16000,
  [int] $LocalAiMaxPreparedChars = 16000,
  [int] $LocalAiMaxChunks = 2,
  [int] $LocalAiMaxOutputTokens = 1800,
  [int] $LocalAiFinalOutputTokens = 5500,
  [int] $LocalAiMaxFieldChars = 1400,
  [int] $LocalAiContextTokens = 8192,
  [int] $OllamaTimeoutSec = 600,

  [string] $ReportsDirectory = "NewsReports",
  [string] $ArchiveDirectory = "Archive",
  [string] $NewsArchiveDirectory = "NewsArchive",
  [string] $BehaviorBaselinePath = "behavior_output\daily_report_baseline_export.json",
  [switch] $KeepRunArchive,
  [switch] $NoArchive,
  [switch] $KeepArchive,
  [switch] $NoBehaviorArchive,
  [switch] $DisableBehaviorBaseline,
  [switch] $NoQualityDashboard,
  [switch] $NoQualityTrends,
  [switch] $NoSourceHealth,
  [switch] $NoFailureDoctor,
  [switch] $NoReportArchiveIndex,
  [switch] $NoOpen,
  [switch] $KeepIntermediate,
  [switch] $KeepDebugFiles,
  [switch] $AllowUnfilteredFallback,
  [switch] $AllowPartialReport,
  [switch] $AllowStaleArticles
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Basic filesystem and required-script guards used throughout the workflow.
function Ensure-Directory {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path)) {
    New-Item -ItemType Directory -Path $Path -Force | Out-Null
  }
}

function Assert-Script {
  param([string] $Path)

  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
    throw "Required script is missing: $Path"
  }
}

# Profile defaults are needed before the normal engine load block, so load this one early.
$bootstrapRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$profileEnginePath = Join-Path -Path $bootstrapRoot -ChildPath "ProfileEngine.ps1"
Assert-Script $profileEnginePath
. $profileEnginePath

$effectiveProfile = Get-EffectiveReportProfile -FastMode ([bool]$Fast) -RequestedProfile $Profile
Apply-ReportProfileDefaults -Profile $effectiveProfile -BoundParameters $PSBoundParameters -ProfilesPath $ReportProfilesPath
if ($effectiveProfile) {
  Write-Host "Report profile: $effectiveProfile"
}

if (-not $effectiveProfile -and -not $PSBoundParameters.ContainsKey("MaxTotalRecords")) {
  $MaxTotalRecords = 60
}
if (-not $effectiveProfile -and -not $PSBoundParameters.ContainsKey("MaxQualityRecords")) {
  $MaxQualityRecords = 25
}
$scriptRoot = if ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
Set-Location -LiteralPath $scriptRoot

Assert-Script ".\scraper.ps1"
Assert-Script ".\article_fetcher.ps1"
Assert-Script ".\newsapi_fetch.ps1"
Assert-Script ".\news_analyzer.ps1"
Assert-Script ".\summarizer.ps1"
Assert-Script ".\Convert-MarkdownReport.ps1"
Assert-Script ".\UtilityEngine.ps1"
Assert-Script ".\LocalAiEngine.ps1"
Assert-Script ".\SourceRegistryEngine.ps1"
Assert-Script ".\PreAiRecordQualityEngine.ps1"
Assert-Script ".\ClassificationEngine.ps1"
Assert-Script ".\NarrativeIdentityEngine.ps1"
Assert-Script ".\HistoricalBehaviorEngine.ps1"
Assert-Script ".\EvidenceTraceEngine.ps1"
Assert-Script ".\DebugOutputEngine.ps1"
Assert-Script ".\OllamaInputEngine.ps1"
Assert-Script ".\EvidenceRoutingEngine.ps1"
Assert-Script ".\FinalStateEngine.ps1"
Assert-Script ".\ArchiveEngine.ps1"
Assert-Script ".\ReportQualityEngine.ps1"
Assert-Script ".\QualityDashboardEngine.ps1"
Assert-Script ".\ReportAssemblyEngine.ps1"
Assert-Script ".\AppendixEngine.ps1"
Assert-Script ".\SecondaryDevelopmentsEngine.ps1"
Assert-Script ".\RunHealthEngine.ps1"
Assert-Script ".\NarrativeAuthorityEngine.ps1"
# Engine modules keep source, quality, narrative, rendering, archive, and dashboard logic out of the orchestrator.
. .\UtilityEngine.ps1
. .\LocalAiEngine.ps1
. .\SourceRegistryEngine.ps1
. .\PreAiRecordQualityEngine.ps1
. .\ClassificationEngine.ps1
. .\NarrativeIdentityEngine.ps1
. .\HistoricalBehaviorEngine.ps1
. .\EvidenceTraceEngine.ps1
. .\DebugOutputEngine.ps1
. .\OllamaInputEngine.ps1
. .\EvidenceRoutingEngine.ps1
. .\FinalStateEngine.ps1
. .\ArchiveEngine.ps1
. .\ReportQualityEngine.ps1
. .\QualityDashboardEngine.ps1
. .\ReportAssemblyEngine.ps1
. .\AppendixEngine.ps1
. .\SecondaryDevelopmentsEngine.ps1
. .\RunHealthEngine.ps1
. .\NarrativeAuthorityEngine.ps1
Ensure-Directory $ReportsDirectory

$dateStamp = $ReportDate.ToString("yyyy-MM-dd")
$combinedPath = "combined_articles_$dateStamp.csv"
$analysisPath = "daily_news_analysis_$dateStamp.md"
$jsonPath = "daily_news_intelligence_$dateStamp.json"
$preAiJsonPath = "daily_news_pre_ai_$dateStamp.json"
$qualityDebugCsvPath = "quality_debug_$dateStamp.csv"
$preAiSummaryPath = "pre_ai_summary_$dateStamp.json"
$reportMarkdownPath = Join-Path -Path $ReportsDirectory -ChildPath "daily_news_report_$dateStamp.md"
$reportOutputName = "daily_news_report_$dateStamp"
$reportPdf = Join-Path -Path $ReportsDirectory -ChildPath "$reportOutputName.pdf"
$reportHtml = Join-Path -Path $ReportsDirectory -ChildPath "$reportOutputName.html"
$qualityDashboardPath = Join-Path -Path $ReportsDirectory -ChildPath "quality_dashboard_$dateStamp.html"
$reportQualityScorePath = Join-Path -Path $ReportsDirectory -ChildPath "report_quality_score_$dateStamp.json"
$qualityImprovementPlanPath = Join-Path -Path $ReportsDirectory -ChildPath "quality_improvement_plan_$dateStamp.md"
$runHealthSummaryJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "run_health_summary_$dateStamp.json"
$runHealthSummaryTextPath = Join-Path -Path $ReportsDirectory -ChildPath "run_health_summary_$dateStamp.txt"
$runQualityTrendsJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "run_quality_trends.json"
$runQualityTrendsHtmlPath = Join-Path -Path $ReportsDirectory -ChildPath "run_quality_trends.html"
$sourceHealthJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "source_health_$dateStamp.json"
$sourceHealthHtmlPath = Join-Path -Path $ReportsDirectory -ChildPath "source_health_$dateStamp.html"
$failureDoctorJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "failure_doctor_$dateStamp.json"
$failureDoctorTextPath = Join-Path -Path $ReportsDirectory -ChildPath "failure_doctor_$dateStamp.txt"
$reportArchiveIndexJsonPath = Join-Path -Path $ReportsDirectory -ChildPath "report_archive_index.json"
$reportArchiveIndexHtmlPath = Join-Path -Path $ReportsDirectory -ChildPath "index.html"
$aiBodyPath = "daily_news_ai_body_$dateStamp.md"
$aiPromptDebugPath = "ai_prompt_final_$dateStamp.txt"
$aiInputDebugPath = "ai_input_final_$dateStamp.json"
$rawOllamaOutputPath = "raw_ollama_output_$dateStamp.md"
$programmaticTablesPath = "programmatic_tables_$dateStamp.md"
$programmaticAppendixPath = "programmatic_appendix_$dateStamp.md"
$finalBeforePdfPath = "final_report_before_pdf_$dateStamp.md"
$finalReportStatsPath = "final_report_stats_$dateStamp.json"
$clusterAssignmentDebugPath = "cluster_assignment_debug_$dateStamp.csv"
$narrativeAssemblyPoolDebugPath = "narrative_assembly_pool_debug_$dateStamp.csv"
$candidateNarrativesDebugPath = "candidate_narratives_debug_$dateStamp.csv"
$narrativeIdentityDebugPath = "narrative_identity_debug_$dateStamp.csv"
$categoryRegressionDebugPath = "category_regression_debug_$dateStamp.csv"
$identityRescueDebugPath = "identity_rescue_debug_$dateStamp.csv"
$rescuedArticlesDebugPath = "rescued_articles_debug_$dateStamp.csv"
$rejectedAfterAssemblyDebugPath = "rejected_after_assembly_debug_$dateStamp.csv"
$keyDevelopmentDebugPath = "key_development_debug_$dateStamp.csv"
$topicIntelligenceDebugPath = "topic_intelligence_debug_$dateStamp.csv"
$similarityDebugPath = "similarity_debug_$dateStamp.csv"
$narrativeIntegrityDebugPath = "narrative_integrity_debug_$dateStamp.csv"
$clusterContaminationDebugPath = "cluster_contamination_debug_$dateStamp.csv"
$contaminationControlDebugPath = "contamination_control_debug_$dateStamp.csv"
$orphanArticlesDebugPath = "orphan_articles_debug_$dateStamp.csv"
$boilerplateCleanupDebugPath = "boilerplate_cleanup_debug_$dateStamp.csv"
$storyEvidenceDebugPath = "story_evidence_debug_$dateStamp.csv"
$categoryValidationDebugPath = "category_validation_debug_$dateStamp.csv"
$classificationConfidenceDebugPath = "classification_confidence_debug_$dateStamp.csv"
$classificationCorrectionsDebugPath = "classification_corrections_debug_$dateStamp.csv"
$classificationLeakageDebugPath = "classification_leakage_debug_$dateStamp.csv"
$narrativeTitleDebugPath = "narrative_title_debug_$dateStamp.csv"
$articleDispositionDebugPath = "article_disposition_debug_$dateStamp.csv"
$narrativeConsolidationDebugPath = "narrative_consolidation_debug_$dateStamp.csv"
$evidenceUtilizationDebugPath = "evidence_utilization_debug_$dateStamp.csv"
$evidenceTraceMapDebugPath = "evidence_trace_map_debug_$dateStamp.csv"
$narrativeValidationReconciliationDebugPath = "narrative_validation_reconciliation_debug_$dateStamp.csv"
$ollamaInputValidationPath = "ollama_input_validation_$dateStamp.json"
$pipelineConsistencyCheckPath = "pipeline_consistency_check_$dateStamp.json"
$candidatePromotionConsistencyPath = "candidate_promotion_consistency_$dateStamp.json"
$finalReportStatePath = "final_report_state_$dateStamp.json"
$finalNarrativeStatePath = "final_narrative_state_$dateStamp.json"
$finalArticleClassificationPath = "final_article_classification_$dateStamp.json"
$finalLaneAssignmentPath = "final_lane_assignment_$dateStamp.json"
$finalNarrativeAuthorityPath = "final_narrative_authority_$dateStamp.json"
$narrativeAuthorityValidationDebugPath = "narrative_authority_validation_debug_$dateStamp.csv"
$dailyChangeComparisonPath = "daily_change_comparison_$dateStamp.json"
$runTimestamp = Get-Date -Format "yyyyMMdd_HHmmss"
$archiveMonth = $ReportDate.ToString("yyyy-MM")
$archiveRunPath = Join-Path -Path (Join-Path -Path $ArchiveDirectory -ChildPath $archiveMonth) -ChildPath "$dateStamp`_$runTimestamp"
$generatedFiles = New-Object System.Collections.Generic.List[string]
$articleCsvs = New-Object System.Collections.Generic.List[string]
$localAiPreflightStatus = if ($UseLocalAi) { "not_run" } else { "not_requested" }
$newsApiStatus = if ($UseNewsApi) { "requested" } else { "not_requested" }
$newsApiDetail = ""
$newsArchivePath = ""
$behaviorBaselineRefreshed = $false

# Current-run archiving gathers generated artifacts when the run succeeds or fails validation.


if ($UseLocalAi -and -not $SkipLocalAiPreflight) {
  Write-Host ""
  Write-Host "LOCAL AI PREFLIGHT START"
  $localAiPreflight = Test-LocalAiPreflight `
    -BaseUrl $env:OLLAMA_URL `
    -ModelName $OllamaModel `
    -TimeoutSec $OllamaTimeoutSec
  $localAiPreflightStatus = "passed"
  Write-Host "Ollama URL: $($localAiPreflight.ollama_url)"
  Write-Host "Model: $($localAiPreflight.model)"
  Write-Host "Model available: $($localAiPreflight.model_available)"
  Write-Host "Tiny generation: $($localAiPreflight.tiny_generation)"
  Write-Host "LOCAL AI PREFLIGHT COMPLETE"
  Write-Host ""
}
elseif ($UseLocalAi -and $SkipLocalAiPreflight) {
  Write-Warning "Skipping local-AI preflight. Scraping will continue even if Ollama is unavailable or the model cannot generate."
  $localAiPreflightStatus = "skipped"
}
# Main workflow: select the source stack for this run and derive any NewsAPI source IDs.
$sourceDefinitions = @(Get-SourceDefinitions)
$sources = @(Select-SourceDefinitions -Definitions $sourceDefinitions)

if ($UseNewsApi -and $NewsApiSources.Count -eq 0) {
  $NewsApiSources = @($sources | Where-Object { $_.NewsApiId } | Select-Object -ExpandProperty NewsApiId -Unique)
}

Write-Host "Enabled source stack: $(([string]::Join(', ', @($sources | Select-Object -ExpandProperty Name))))"

# Scrape source homepages, enrich each discovered URL with article text/metadata, and collect per-source CSV outputs.
if (-not $NewsApiOnly) {
  foreach ($source in $sources) {
    $homeCsv = "$($source.Slug)_home_$dateStamp.csv"
    $sourceHomeCsv = "$($source.Slug)_home_sources_$dateStamp.csv"
    $articleCsv = "$($source.Slug)_articles_$dateStamp.csv"
    $generatedFiles.Add($homeCsv)
    $generatedFiles.Add($sourceHomeCsv)
    $generatedFiles.Add($articleCsv)

    Write-Host "Scraping $($source.Name)..."
    try {
      & .\scraper.ps1 $source.BaseUrl -OutputPath $homeCsv -TimeoutSec $HomepageTimeoutSec
      Add-SourceColumns -InputPath $homeCsv -OutputPath $sourceHomeCsv -Source $source
      & .\article_fetcher.ps1 $sourceHomeCsv `
        -OutputPath $articleCsv `
        -MaxArticles $MaxArticlesPerSource `
        -MaxArticleChars $MaxArticleChars `
        -TimeoutSec $ArticleTimeoutSec `
        -Delay $Delay `
        -SkipLowQuality

      if (Test-Path -LiteralPath $articleCsv) {
        $articleCsvs.Add($articleCsv)
      }
    }
    catch {
      Write-Warning "$($source.Name) failed: $($_.Exception.Message)"
    }
  }
}

# Optional metadata-only NewsAPI pull broadens source visibility without replacing scraped full-text records.
if ($UseNewsApi) {
  $newsApiCsv = "newsapi_headlines_$dateStamp.csv"
  $generatedFiles.Add($newsApiCsv)
  Write-Host "Fetching NewsAPI metadata..."
  try {
    & .\newsapi_fetch.ps1 `
      -OutputPath $newsApiCsv `
      -Sources $NewsApiSources `
      -PageSize $NewsApiPageSize

    if (Test-Path -LiteralPath $newsApiCsv) {
      $articleCsvs.Add($newsApiCsv)
      $newsApiStatus = "used"
      $newsApiDetail = $newsApiCsv
    }
    else {
      $newsApiStatus = "no_output"
      $newsApiDetail = "NewsAPI completed without writing $newsApiCsv"
    }
  }
  catch {
    Write-Warning "NewsAPI failed: $($_.Exception.Message)"
    $newsApiStatus = "failed"
    $newsApiDetail = [string]$_.Exception.Message
  }
}

if ($articleCsvs.Count -eq 0) {
  $message = "No source CSVs were created. Check network/API access and try again."
  $archivePath = Save-CurrentRunArchive -Status "failed_no_sources" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

# Normalize all source CSVs into one combined row shape before dedupe and quality filtering.
$combinedRows = New-Object System.Collections.Generic.List[object]
foreach ($csv in $articleCsvs) {
  foreach ($row in @(Import-Csv -LiteralPath $csv)) {
    if (Test-IsNprRecord -Row $row) {
      continue
    }
    $combinedRows.Add((New-CombinedArticleRow -Row $row -DefaultOutlet "Unknown"))
  }
}

# First-pass dedupe prevents repeated URLs/headlines from crowding out better evidence.
$dedupedRows = New-Object System.Collections.Generic.List[object]
$seenCombined = @{}
foreach ($row in @($combinedRows.ToArray())) {
  $linkKey = if ($row.canonical_url) { $row.canonical_url } elseif ($row.link) { $row.link } else { "" }
  $titleKey = if ($row.title) { ([regex]::Replace($row.title.ToLowerInvariant(), "[^a-z0-9]+", " ")).Trim() } else { "" }
  $key = if ($linkKey) { $linkKey.ToLowerInvariant() } elseif ($titleKey) { "$($row.outlet)|$titleKey" } else { [guid]::NewGuid().ToString() }
  if ($seenCombined.ContainsKey($key)) {
    continue
  }
  $seenCombined[$key] = $true
  $dedupedRows.Add($row)
}

# Freshness and lightweight quality filters keep stale/low-signal items out before Python analysis.
$rowsForQuality = @($dedupedRows.ToArray())
if (-not $AllowStaleArticles) {
  $freshRows = New-Object System.Collections.Generic.List[object]
  $staleCount = 0
  foreach ($row in @($rowsForQuality)) {
    if (Test-IsStaleArticleRow -Row $row -ReportDate $ReportDate -WindowDays 7) {
      $staleCount++
      $row | Add-Member -NotePropertyName "stale_article_reject_reason" -NotePropertyValue "older than daily report window" -Force
      continue
    }
    $freshRows.Add($row)
  }
  if ($staleCount -gt 0) {
    Write-Host "Stale article filter removed $staleCount row(s) older than the 7-day daily report window."
  }
  $rowsForQuality = @($freshRows.ToArray())
}

$qualityRows = @(Apply-NewsQualityFilter -Rows @($rowsForQuality) -MinScore $NewsQualityMinScore -MaxRecords $MaxQualityRecords)
if (-not $DisableNewsQualityFilter) {
  $removedByQuality = $rowsForQuality.Count - $qualityRows.Count
  Write-Host "News quality filter retained $($qualityRows.Count) of $($rowsForQuality.Count) fresh deduped rows; removed $removedByQuality low-signal rows."
}

$finalCombinedRows = @(Limit-CombinedRows -Rows @($qualityRows) -MaxCount $MaxTotalRecords)
if ($MaxTotalRecords -gt 0 -and $qualityRows.Count -gt $finalCombinedRows.Count) {
  Write-Host "Capped quality-filtered records from $($qualityRows.Count) to $($finalCombinedRows.Count) for report readability."
}

@($finalCombinedRows) | Export-Csv -LiteralPath $combinedPath -NoTypeInformation -Encoding UTF8
$generatedFiles.Add($combinedPath)
$generatedFiles.Add($analysisPath)
$generatedFiles.Add($jsonPath)

$preAiPathForAnalyzer = ""
# Required pre-AI quality layer: classification, entity extraction, narrative clustering, source density, and debug CSVs.
if (-not $DisablePythonPreprocessing) {
  $uvCommand = Get-Command uv -ErrorAction SilentlyContinue
  if ($null -eq $uvCommand) {
    $message = "UV was not found, so the required Python pre-AI analyzer could not run."
    Write-PreAiSummary `
      -Path $preAiSummaryPath `
      -InputCsv $combinedPath `
      -OutputJson $preAiJsonPath `
      -DebugCsv $qualityDebugCsvPath `
      -RecordsLoaded $finalCombinedRows.Count `
      -RecordsRejected 0 `
      -RecordsKept 0 `
      -RecordsClustered 0 `
      -RecordsSentToOllama 0 `
      -RanSuccessfully $false `
      -ErrorMessage $message
    if ($AllowUnfilteredFallback) {
      Write-Warning "$message Continuing because -AllowUnfilteredFallback was provided."
    }
    else {
      $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai_uv_missing" -ErrorMessage $message
      if ($archivePath) { Write-Host "Run archive: $archivePath" }
      throw "$message Install/sync uv or rerun with -AllowUnfilteredFallback if you intentionally want unfiltered fallback."
    }
  }
  else {
    $generatedFiles.Add($preAiJsonPath)
    if (-not $KeepDebugFiles) {
      $generatedFiles.Add($qualityDebugCsvPath)
      $generatedFiles.Add($clusterAssignmentDebugPath)
      $generatedFiles.Add($narrativeAssemblyPoolDebugPath)
      $generatedFiles.Add($candidateNarrativesDebugPath)
      $generatedFiles.Add($narrativeIdentityDebugPath)
      $generatedFiles.Add($categoryRegressionDebugPath)
      $generatedFiles.Add($identityRescueDebugPath)
      $generatedFiles.Add($rescuedArticlesDebugPath)
      $generatedFiles.Add($rejectedAfterAssemblyDebugPath)
    }
    Write-Host ""
    Write-Host "PRE-AI ANALYZER START"
    Write-Host "Input CSV: $combinedPath"
    Write-Host "Records loaded: $($finalCombinedRows.Count)"
    Write-Host "Output JSON: $preAiJsonPath"
    Write-Host "Debug CSV: $qualityDebugCsvPath"
    $preAiArgs = @(
      "run",
      "pre-ai-analyzer",
      "--input",
      $combinedPath,
      "--output-json",
      $preAiJsonPath,
      "--debug-csv",
      $qualityDebugCsvPath,
      "--max-quality-records",
      ([string]$MaxQualityRecords),
      "--min-score",
      ([string]$NewsQualityMinScore),
      "--top-n",
      ([string]$AnalysisTopItems),
      "--cluster-threshold",
      ([string]$PythonClusterThreshold),
      "--model",
      $PythonEmbeddingModel
    )
    if ($AllowPythonModelDownload) {
      $preAiArgs += @("--allow-model-download", "true")
    }
    else {
      $preAiArgs += @("--allow-model-download", "false")
    }

    try {
      & uv @preAiArgs
      if (-not (Test-Path -LiteralPath $preAiJsonPath)) {
        throw "pre-ai-analyzer completed without creating '$preAiJsonPath'."
      }

      $preAiJson = Get-Content -LiteralPath $preAiJsonPath -Raw | ConvertFrom-Json
      $recordsLoaded = if ($preAiJson.metadata.records_input -ne $null) { [int]$preAiJson.metadata.records_input } else { $finalCombinedRows.Count }
      $recordsKept = if ($preAiJson.metadata.records_used_for_analysis -ne $null) { [int]$preAiJson.metadata.records_used_for_analysis } else { 0 }
      $recordsRejected = [Math]::Max(0, ($recordsLoaded - $recordsKept))
      $clusteredRecordIds = @(
        foreach ($cluster in @($preAiJson.semantic_narrative_clusters)) {
          foreach ($recordId in @($cluster.record_indices)) {
            if ($null -ne $recordId) { [int]$recordId }
          }
        }
      ) | Select-Object -Unique
      $recordsClustered = @($clusteredRecordIds).Count
      if ($preAiJson.metadata.records_clustered -ne $null) { $recordsClustered = [int]$preAiJson.metadata.records_clustered }
      if ($recordsClustered -eq 0) { $recordsClustered = $recordsKept }
      $recordsSentToOllama = if ($preAiJson.metadata.records_sent_to_ollama -ne $null) { [int]$preAiJson.metadata.records_sent_to_ollama } else { $recordsKept }

      Write-Host "Records rejected: $recordsRejected"
      Write-Host "Records kept: $recordsKept"
      Write-Host "Records clustered: $recordsClustered"
      Write-Host "Records sent to Ollama: $recordsSentToOllama"
      Write-Host "PRE-AI ANALYZER COMPLETE"
      Write-Host ""

      Write-PreAiSummary `
        -Path $preAiSummaryPath `
        -InputCsv $combinedPath `
        -OutputJson $preAiJsonPath `
        -DebugCsv $qualityDebugCsvPath `
        -RecordsLoaded $recordsLoaded `
        -RecordsRejected $recordsRejected `
        -RecordsKept $recordsKept `
        -RecordsClustered $recordsClustered `
        -RecordsSentToOllama $recordsSentToOllama `
        -RanSuccessfully $true `
        -ErrorMessage $null

      if ($recordsKept -le 0) {
        $message = "pre-ai-analyzer rejected every record. Run with -KeepDebugFiles and inspect '$qualityDebugCsvPath'."
        $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai_all_rejected" -ErrorMessage $message
        if ($archivePath) { Write-Host "Run archive: $archivePath" }
        throw "pre-ai-analyzer rejected every record. Run with -KeepDebugFiles and inspect '$qualityDebugCsvPath'."
      }
      $preAiPathForAnalyzer = $preAiJsonPath
    }
    catch {
      $message = "Python pre-AI analysis failed: $($_.Exception.Message)"
      Write-PreAiSummary `
        -Path $preAiSummaryPath `
        -InputCsv $combinedPath `
        -OutputJson $preAiJsonPath `
        -DebugCsv $qualityDebugCsvPath `
        -RecordsLoaded $finalCombinedRows.Count `
        -RecordsRejected 0 `
        -RecordsKept 0 `
        -RecordsClustered 0 `
        -RecordsSentToOllama 0 `
        -RanSuccessfully $false `
        -ErrorMessage $message
      if ($AllowUnfilteredFallback) {
        Write-Warning "$message Continuing because -AllowUnfilteredFallback was provided."
      }
      else {
        $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai" -ErrorMessage $message
        if ($archivePath) { Write-Host "Run archive: $archivePath" }
        throw "$message Rerun with -KeepDebugFiles to inspect filtering, or use -AllowUnfilteredFallback to intentionally continue without the pre-AI quality layer."
      }
    }
  }
}
else {
  $message = "Python pre-AI preprocessing was disabled by -DisablePythonPreprocessing."
  Write-PreAiSummary `
    -Path $preAiSummaryPath `
    -InputCsv $combinedPath `
    -OutputJson $preAiJsonPath `
    -DebugCsv $qualityDebugCsvPath `
    -RecordsLoaded $finalCombinedRows.Count `
    -RecordsRejected 0 `
    -RecordsKept 0 `
    -RecordsClustered 0 `
    -RecordsSentToOllama 0 `
    -RanSuccessfully $false `
    -ErrorMessage $message
  if ($AllowUnfilteredFallback) {
    Write-Warning "$message Continuing because -AllowUnfilteredFallback was provided."
  }
  else {
    $archivePath = Save-CurrentRunArchive -Status "failed_pre_ai_disabled" -ErrorMessage $message
    if ($archivePath) { Write-Host "Run archive: $archivePath" }
    throw "$message The pre-AI layer is required by default; rerun with -AllowUnfilteredFallback if you intentionally want unfiltered fallback."
  }
}

# news_analyzer.ps1 converts filtered records into structured intelligence JSON for report generation.
Write-Host "Analyzing combined source data..."
$analyzerParams = @{
  InputPath = $combinedPath
  OutputPath = $analysisPath
  JsonOutputPath = $jsonPath
  TopItems = $AnalysisTopItems
  NoHistoricalTrends = $true
}
if ($preAiPathForAnalyzer) {
  $analyzerParams["PreAiJsonPath"] = $preAiPathForAnalyzer
}
try {
  & .\news_analyzer.ps1 @analyzerParams
}
catch {
  $message = "News analysis failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_news_analysis" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

try {
  $behaviorContext = Add-HistoricalBehaviorContextToJson `
    -JsonPath $jsonPath `
    -BaselinePath $BehaviorBaselinePath `
    -Disabled ([bool]$DisableBehaviorBaseline)
  if ($behaviorContext -and [bool](Get-ObjectValue -Object $behaviorContext -Name "available")) {
    $lookback = Get-ObjectValue -Object $behaviorContext -Name "lookback_days"
    if (-not $lookback) { $lookback = "30" }
    $comparisonCount = @((Get-ObjectValue -Object $behaviorContext -Name "comparisons")).Count
    Write-Host "Historical source behavior comparison loaded: $comparisonCount sources against $lookback-day baseline."
  }
  elseif ($behaviorContext) {
    Write-Host "Historical source behavior comparison unavailable: $(Get-ObjectValue -Object $behaviorContext -Name 'note')"
  }
}
catch {
  Write-Warning "Could not add historical source behavior comparison: $($_.Exception.Message)"
}

try {
  $analysisJson = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
  $narrativeIntegrity = Set-NarrativeIntegrityFields -AnalysisJson $analysisJson
  $analysisJson | ConvertTo-Json -Depth 22 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
  $ollamaInputValidation = New-OllamaInputValidation -AnalysisJson $analysisJson
  $ollamaInputValidation | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $ollamaInputValidationPath -Encoding UTF8
  if (-not [bool](Get-ObjectValue -Object $ollamaInputValidation -Name "validation_passed")) {
    $failures = @((Get-ObjectValue -Object $ollamaInputValidation -Name "failures") | Where-Object { $_ })
    throw "Ollama input validation failed: $($failures -join '; ')"
  }
  Write-Host "Narrative integrity validation: $($narrativeIntegrity.stories_validated) validated, $($narrativeIntegrity.stories_rejected) rejected, $($narrativeIntegrity.zero_record_stories) zero-record story/stories."
}
catch {
  $message = "Narrative integrity preprocessing failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_narrative_integrity" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

$appendixRows = @($finalCombinedRows)
try {
  if (Test-Path -LiteralPath $jsonPath) {
    $analysisJson = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
    $validatedAppendixRows = @(Get-ValidatedAppendixRows -AnalysisJson $analysisJson)
    if ($validatedAppendixRows.Count -gt 0) {
      $appendixRows = @($validatedAppendixRows)
      Write-Host "Appendix limited to $($appendixRows.Count) validated story evidence records."
    }
    else {
    $directAiReadyRows = @($analysisJson.ai_ready_records)
    if ($directAiReadyRows.Count -gt 0) {
      $appendixRows = @($directAiReadyRows)
      Write-Host "Appendix limited to $($appendixRows.Count) relevance-filtered AI-ready records."
    }
    else {
      $aiReadyIds = @(
        foreach ($record in @($analysisJson.ai_ready_records)) {
          if ($null -ne $record.id) {
            [int]$record.id
          }
        }
      ) | Select-Object -Unique

      if ($aiReadyIds.Count -gt 0) {
        $selectedRows = New-Object System.Collections.Generic.List[object]
        foreach ($id in $aiReadyIds) {
          $index = $id - 1
          if ($index -ge 0 -and $index -lt $finalCombinedRows.Count) {
            $selectedRows.Add($finalCombinedRows[$index])
          }
        }

        if ($selectedRows.Count -gt 0) {
          $appendixRows = @($selectedRows.ToArray())
          Write-Host "Appendix limited to $($appendixRows.Count) relevance-filtered AI-ready records."
        }
      }
    }
    }
  }
}
catch {
  Write-Warning "Could not align appendix with AI-ready records; using quality-filtered combined rows. Details: $($_.Exception.Message)"
}

# Ollama generates only the prose body; deterministic PowerShell sections are merged afterward.
Write-Host "Creating final report..."
$debugArtifacts = @(
  $aiBodyPath,
  $aiPromptDebugPath,
  $aiInputDebugPath,
  $rawOllamaOutputPath,
  $programmaticTablesPath,
  $programmaticAppendixPath,
  $finalBeforePdfPath,
  $finalReportStatsPath,
  $clusterAssignmentDebugPath,
  $narrativeAssemblyPoolDebugPath,
  $candidateNarrativesDebugPath,
  $narrativeIdentityDebugPath,
  $categoryRegressionDebugPath,
  $identityRescueDebugPath,
  $rescuedArticlesDebugPath,
  $rejectedAfterAssemblyDebugPath,
  $keyDevelopmentDebugPath,
  $topicIntelligenceDebugPath,
  $similarityDebugPath,
  $narrativeIntegrityDebugPath,
  $clusterContaminationDebugPath,
  $contaminationControlDebugPath,
  $orphanArticlesDebugPath,
  $boilerplateCleanupDebugPath,
  $storyEvidenceDebugPath,
  $categoryValidationDebugPath,
  $classificationConfidenceDebugPath,
  $classificationCorrectionsDebugPath,
  $classificationLeakageDebugPath,
  $narrativeTitleDebugPath,
  $articleDispositionDebugPath,
  $narrativeConsolidationDebugPath,
  $evidenceUtilizationDebugPath,
  $evidenceTraceMapDebugPath,
  $narrativeValidationReconciliationDebugPath,
  $ollamaInputValidationPath,
  $pipelineConsistencyCheckPath,
  $candidatePromotionConsistencyPath,
  $finalReportStatePath,
  $finalNarrativeStatePath,
  $finalArticleClassificationPath,
  $finalLaneAssignmentPath,
  $finalNarrativeAuthorityPath,
  $narrativeAuthorityValidationDebugPath
)
foreach ($debugArtifact in $debugArtifacts) {
  if (-not $KeepDebugFiles) {
    $generatedFiles.Add($debugArtifact)
  }
}

try {
  Copy-Item -LiteralPath $jsonPath -Destination $aiInputDebugPath -Force

  if ($UseLocalAi) {
    & .\summarizer.ps1 $jsonPath `
      -OutputPath $aiBodyPath `
      -Style IntelligenceBrief `
      -LocalAi `
      -FallbackOffline `
      -OllamaModel $OllamaModel `
      -OllamaTimeoutSec $OllamaTimeoutSec `
      -MaxInputChars $LocalAiMaxInputChars `
      -MaxPreparedChars $LocalAiMaxPreparedChars `
      -MaxChunks $LocalAiMaxChunks `
      -MaxOutputTokens $LocalAiMaxOutputTokens `
      -FinalMaxOutputTokens $LocalAiFinalOutputTokens `
      -MaxFieldChars $LocalAiMaxFieldChars `
      -OllamaContextTokens $LocalAiContextTokens `
      -DebugPromptPath $aiPromptDebugPath `
      -RawOutputPath $rawOllamaOutputPath
  }
  else {
    & .\summarizer.ps1 $jsonPath `
      -OutputPath $aiBodyPath `
      -Style IntelligenceBrief `
      -Offline `
      -MaxFieldChars $LocalAiMaxFieldChars `
      -RawOutputPath $rawOllamaOutputPath
  }
}
catch {
  $message = "Report analysis generation failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_report_generation" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

# Post-AI authority pass: rebuild classifications, lanes, evidence utilization, and promotion state from structured data.
$analysisJsonForReport = Get-Content -LiteralPath $jsonPath -Raw | ConvertFrom-Json
$dailyChangeComparison = New-DailyChangeComparison -AnalysisJson $analysisJsonForReport -ReportDate $ReportDate -ArchiveRoot $NewsArchiveDirectory
$analysisJsonForReport | Add-Member -NotePropertyName "daily_change_comparison" -NotePropertyValue $dailyChangeComparison -Force
$dailyChangeComparison | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $dailyChangeComparisonPath -Encoding UTF8
$generatedFiles.Add($dailyChangeComparisonPath)
$articleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $analysisJsonForReport -QualityDebugCsvPath $qualityDebugCsvPath)
$narrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows $articleDispositionRows -AnalysisJson $analysisJsonForReport)
$narrativeValidationReconciliationRows = @(Invoke-NarrativeValidationReconciliation -AnalysisJson $analysisJsonForReport)
$postReconciliationIntegrity = Set-NarrativeIntegrityFields -AnalysisJson $analysisJsonForReport
$dailyChangeComparison = New-DailyChangeComparison -AnalysisJson $analysisJsonForReport -ReportDate $ReportDate -ArchiveRoot $NewsArchiveDirectory
$analysisJsonForReport | Add-Member -NotePropertyName "daily_change_comparison" -NotePropertyValue $dailyChangeComparison -Force
$dailyChangeComparison | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $dailyChangeComparisonPath -Encoding UTF8
$articleDispositionRows = @(Get-ArticleDispositionRows -AnalysisJson $analysisJsonForReport -QualityDebugCsvPath $qualityDebugCsvPath)
$narrativeCandidateRows = @(Get-NarrativeCandidateRows -DispositionRows $articleDispositionRows -AnalysisJson $analysisJsonForReport)
$evidenceUtilizationRows = @(Get-EvidenceUtilizationRows -AnalysisJson $analysisJsonForReport -ArticleDispositionRows $articleDispositionRows -NarrativeCandidateRows $narrativeCandidateRows)
$evidenceUtilizationSummary = Get-EvidenceUtilizationSummary -Rows $evidenceUtilizationRows
$watchlistNarratives = @(New-EvidencePromotionWatchlist -AnalysisJson $analysisJsonForReport -ArticleDispositionRows @($articleDispositionRows) -NarrativeCandidateRows @($narrativeCandidateRows) -EvidenceUtilizationRows @($evidenceUtilizationRows) -Limit 5)
$evidencePromotionSummary = Get-EvidencePromotionSummary -WatchlistNarratives @($watchlistNarratives) -EvidenceUtilizationRows @($evidenceUtilizationRows)
$articleDispositionRows = @(Add-WatchlistFieldsToArticleDispositionRows -Rows @($articleDispositionRows) -WatchlistNarratives @($watchlistNarratives))
$analysisJsonForReport | Add-Member -NotePropertyName "article_dispositions" -NotePropertyValue @($articleDispositionRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "narrative_candidates" -NotePropertyValue @($narrativeCandidateRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "narrative_validation_reconciliation" -NotePropertyValue @($narrativeValidationReconciliationRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_utilization_rows" -NotePropertyValue @($evidenceUtilizationRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_utilization" -NotePropertyValue $evidenceUtilizationSummary -Force
$analysisJsonForReport | Add-Member -NotePropertyName "watchlist_narratives" -NotePropertyValue @($watchlistNarratives) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_promotion" -NotePropertyValue $evidencePromotionSummary -Force
$finalNarrativeState = New-FinalNarrativeState `
  -AnalysisJson $analysisJsonForReport `
  -EvidenceUtilizationRows @($evidenceUtilizationRows) `
  -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
$analysisJsonForReport | Add-Member -NotePropertyName "final_narrative_state" -NotePropertyValue $finalNarrativeState -Force
$finalArticleClassificationRows = @(New-FinalArticleClassificationRows -AnalysisJson $analysisJsonForReport)
$classificationConsistencyRows = @(New-ClassificationConsistencyRows -FinalArticleClassificationRows @($finalArticleClassificationRows) -ArticleDispositionRows @($articleDispositionRows))
$classificationConsistencyCheck = New-ClassificationConsistencyCheck -FinalArticleClassificationRows @($finalArticleClassificationRows) -ConsistencyRows @($classificationConsistencyRows)
$finalLaneAssignmentRows = @(New-FinalLaneAssignmentRows -AnalysisJson $analysisJsonForReport -FinalNarrativeState $finalNarrativeState -EvidenceUtilizationRows @($evidenceUtilizationRows) -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows))
$laneAssignmentConsistencyRows = @(New-LaneAssignmentConsistencyRows -FinalLaneAssignmentRows @($finalLaneAssignmentRows))
$promotionDecisionAuditRows = @(New-PromotionDecisionAuditRows -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows))
$finalNarrativeAuthority = New-NarrativeAuthorityState `
  -ReportDate $dateStamp `
  -AnalysisJson $analysisJsonForReport `
  -FinalNarrativeState $finalNarrativeState `
  -EvidenceUtilizationRows @($evidenceUtilizationRows) `
  -FinalArticleClassificationRows @($finalArticleClassificationRows) `
  -FinalLaneAssignmentRows @($finalLaneAssignmentRows) `
  -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
$analysisJsonForReport | Add-Member -NotePropertyName "final_narrative_authority" -NotePropertyValue $finalNarrativeAuthority -Force
$finalNarrativeState | Add-Member -NotePropertyName "final_narrative_authority" -NotePropertyValue $finalNarrativeAuthority -Force
$finalNarrativeState | Add-Member -NotePropertyName "final_article_classification" -NotePropertyValue @($finalArticleClassificationRows) -Force
$finalNarrativeState | Add-Member -NotePropertyName "final_lane_assignment" -NotePropertyValue @($finalLaneAssignmentRows) -Force
$finalNarrativeState | Add-Member -NotePropertyName "classification_consistency_check" -NotePropertyValue $classificationConsistencyCheck -Force
$finalNarrativeState | Add-Member -NotePropertyName "lane_assignment_consistency_rows" -NotePropertyValue @($laneAssignmentConsistencyRows) -Force
$finalNarrativeState | Add-Member -NotePropertyName "promotion_decision_audit" -NotePropertyValue @($promotionDecisionAuditRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_article_classification" -NotePropertyValue @($finalArticleClassificationRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "classification_consistency_check" -NotePropertyValue $classificationConsistencyCheck -Force
$analysisJsonForReport | Add-Member -NotePropertyName "classification_consistency_rows" -NotePropertyValue @($classificationConsistencyRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_lane_assignment" -NotePropertyValue @($finalLaneAssignmentRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "lane_assignment_consistency_rows" -NotePropertyValue @($laneAssignmentConsistencyRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "promotion_decision_audit" -NotePropertyValue @($promotionDecisionAuditRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_report_state" -NotePropertyValue ([pscustomobject][ordered]@{ final_narrative_state = $finalNarrativeState; final_narrative_authority = $finalNarrativeAuthority; final_article_classification = @($finalArticleClassificationRows); final_lane_assignment = @($finalLaneAssignmentRows); classification_consistency_check = $classificationConsistencyCheck; lane_assignment_consistency_rows = @($laneAssignmentConsistencyRows); promotion_decision_audit = @($promotionDecisionAuditRows); watchlist_narratives = @($watchlistNarratives); evidence_promotion = $evidencePromotionSummary }) -Force
$evidenceTraceMapRows = @(New-EvidenceTraceMapRows -AnalysisJson $analysisJsonForReport)
$analysisJsonForReport | Add-Member -NotePropertyName "evidence_trace_map" -NotePropertyValue @($evidenceTraceMapRows) -Force
$classificationCorrectionRows = @(Get-ClassificationCorrectionRows -AnalysisJson $analysisJsonForReport)
$classificationLeakageRows = @(Get-ClassificationLeakageRows -AnalysisJson $analysisJsonForReport)
$analysisJsonForReport | Add-Member -NotePropertyName "classification_corrections" -NotePropertyValue @($classificationCorrectionRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "classification_leakage_audit" -NotePropertyValue @($classificationLeakageRows) -Force
$canonicalStoriesForReport = @((Get-ObjectValue -Object $analysisJsonForReport -Name "canonical_stories") | Where-Object { $null -ne $_ })
if ($canonicalStoriesForReport.Count -eq 0) {
  $canonicalStoriesForReport = @(New-CanonicalStoryObjects -AnalysisJson $analysisJsonForReport -ArticleDispositionRows $articleDispositionRows)
  $analysisJsonForReport | Add-Member -NotePropertyName "canonical_stories" -NotePropertyValue @($canonicalStoriesForReport) -Force
}
$topicProfilesForReport = @((Get-ObjectValue -Object $analysisJsonForReport -Name "topic_profiles") | Where-Object { $null -ne $_ })
if ($topicProfilesForReport.Count -eq 0) {
  $topicProfilesForReport = @(New-TopicProfiles -AnalysisJson $analysisJsonForReport)
  $analysisJsonForReport | Add-Member -NotePropertyName "topic_profiles" -NotePropertyValue @($topicProfilesForReport) -Force
}
try {
  Write-ClusterAssignmentDebug -AnalysisJson $analysisJsonForReport -Path $clusterAssignmentDebugPath
  Write-StoryKeyDevelopmentDebug -AnalysisJson $analysisJsonForReport -Path $keyDevelopmentDebugPath
  Write-TopicIntelligenceDebug -AnalysisJson $analysisJsonForReport -Path $topicIntelligenceDebugPath
  Write-SimilarityDebug -AnalysisJson $analysisJsonForReport -Path $similarityDebugPath
  Write-NarrativeIntegrityDebug -AnalysisJson $analysisJsonForReport -Path $narrativeIntegrityDebugPath
  Write-ClusterContaminationDebug -AnalysisJson $analysisJsonForReport -Path $clusterContaminationDebugPath
  Write-ContaminationControlDebug -AnalysisJson $analysisJsonForReport -Path $contaminationControlDebugPath
  Write-OrphanArticlesDebug -AnalysisJson $analysisJsonForReport -Path $orphanArticlesDebugPath
  Write-BoilerplateCleanupDebug -AnalysisJson $analysisJsonForReport -Path $boilerplateCleanupDebugPath
  Write-StoryEvidenceDebug -AnalysisJson $analysisJsonForReport -Path $storyEvidenceDebugPath
  Write-CategoryValidationDebug -AnalysisJson $analysisJsonForReport -Path $categoryValidationDebugPath
  Write-ClassificationConfidenceDebug -AnalysisJson $analysisJsonForReport -Path $classificationConfidenceDebugPath
  Write-ClassificationCorrectionsDebug -AnalysisJson $analysisJsonForReport -Path $classificationCorrectionsDebugPath
  Write-ClassificationLeakageDebug -AnalysisJson $analysisJsonForReport -Path $classificationLeakageDebugPath
  Write-NarrativeTitleDebug -AnalysisJson $analysisJsonForReport -Path $narrativeTitleDebugPath
  Write-ArticleDispositionDebug -AnalysisJson $analysisJsonForReport -QualityDebugCsvPath $qualityDebugCsvPath -Path $articleDispositionDebugPath
  Write-NarrativeConsolidationDebug -DispositionRows @($articleDispositionRows) -NarrativeCandidateRows @($narrativeCandidateRows) -Path $narrativeConsolidationDebugPath
  Write-EvidenceUtilizationDebug -EvidenceRows @($evidenceUtilizationRows) -Path $evidenceUtilizationDebugPath
  Write-EvidenceTraceMapDebug -Rows @($evidenceTraceMapRows) -Path $evidenceTraceMapDebugPath
  Write-NarrativeValidationReconciliationDebug -Rows @($narrativeValidationReconciliationRows) -Path $narrativeValidationReconciliationDebugPath
  Write-NarrativeAuthorityValidationDebug -AuthorityState $finalNarrativeAuthority -Path $narrativeAuthorityValidationDebugPath
}
catch {
  Write-Warning "Could not write story validation debug files: $($_.Exception.Message)"
}
$aiBodyMarkdown = Get-Content -LiteralPath $aiBodyPath -Raw
if ($UseLocalAi -and -not $AllowPartialReport -and $aiBodyMarkdown -match "(?i)Deterministic offline fallback|Local AI was unavailable") {
  $message = "Local AI returned invalid or unusable output and the deterministic fallback was used. Debug artifacts remain in the project root for this failed run; inspect '$rawOllamaOutputPath' and '$aiPromptDebugPath'."
  $archivePath = Save-CurrentRunArchive -Status "failed_local_ai_fallback" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}
# Repair and enrich the AI body before deterministic tables, secondary developments, and appendix are attached.
$aiBodyMarkdown = Repair-AiBodyMarkdown -AiMarkdown $aiBodyMarkdown -AnalysisJson $analysisJsonForReport
$readerFrontMatterBlocks = New-Object System.Collections.Generic.List[string]
$secondaryDevelopmentsMarkdown = New-SecondaryDevelopmentsMarkdown -AnalysisJson $analysisJsonForReport -ArticleDispositionRows $articleDispositionRows
if (-not [string]::IsNullOrWhiteSpace($secondaryDevelopmentsMarkdown)) { $readerFrontMatterBlocks.Add($secondaryDevelopmentsMarkdown.Trim()) }
$dailyChangeMarkdown = New-DailyChangeMarkdown -DailyChange (Get-ObjectValue -Object $analysisJsonForReport -Name "daily_change_comparison")
if (-not [string]::IsNullOrWhiteSpace($dailyChangeMarkdown)) { $readerFrontMatterBlocks.Add($dailyChangeMarkdown.Trim()) }
if ($readerFrontMatterBlocks.Count -gt 0) {
  $aiBodyMarkdown = Insert-MarkdownAfterNumberedSection -Markdown $aiBodyMarkdown -SectionNumber "2" -InsertMarkdown (($readerFrontMatterBlocks.ToArray()) -join "`n`n")
}
Set-Content -LiteralPath $aiBodyPath -Value $aiBodyMarkdown -Encoding UTF8
# Source density, behavior comparisons, topic/entity tables, and trace maps are generated programmatically.
$programmaticTablesMarkdown = New-ProgrammaticTablesMarkdown -AnalysisJson $analysisJsonForReport
Set-Content -LiteralPath $programmaticTablesPath -Value $programmaticTablesMarkdown -Encoding UTF8

$mergedMarkdown = Merge-FinalReportMarkdown -AiMarkdown $aiBodyMarkdown -ProgrammaticTablesMarkdown $programmaticTablesMarkdown
Set-Content -LiteralPath $reportMarkdownPath -Value $mergedMarkdown -Encoding UTF8

if (Test-Path -LiteralPath $programmaticAppendixPath) {
  Remove-Item -LiteralPath $programmaticAppendixPath -Force -ErrorAction SilentlyContinue
}
# Appendix is appended last and only contains evidence that survived final filters.
Add-CompactAppendix `
  -Path $programmaticAppendixPath `
  -Rows @($appendixRows) `
  -ExcerptChars $ReportArticleExcerptChars `
  -MaxRecords $MaxAppendixRecords

if (-not (Test-Path -LiteralPath $programmaticAppendixPath)) {
  Set-Content -LiteralPath $programmaticAppendixPath -Value "`n---`n`n# 10. Appendix`n`nNo appendix records passed the final evidence filter." -Encoding UTF8
}

$appendixMarkdown = Get-Content -LiteralPath $programmaticAppendixPath -Raw
Add-Content -LiteralPath $reportMarkdownPath -Value $appendixMarkdown -Encoding UTF8

$finalMarkdown = Get-Content -LiteralPath $reportMarkdownPath -Raw
$finalRejectedStoryNames = @(
  foreach ($story in @(Get-ObjectValue -Object $analysisJsonForReport -Name "rejected_stories")) {
    $name = Get-NarrativeTitle -Narrative $story
    if ($name) { $name }
  }
  $finalIntegritySummary = Get-ObjectValue -Object $analysisJsonForReport -Name "narrative_integrity"
  foreach ($row in @((Get-ObjectValue -Object $finalIntegritySummary -Name "story_rows") | Where-Object { $null -ne $_ -and -not [bool](Get-ObjectValue -Object $_ -Name "validated") })) {
    $name = [string](Get-ObjectValue -Object $row -Name "story")
    if ($name) { $name }
  }
) | Select-Object -Unique
$finalMarkdown = Remove-RejectedStoryReferences -Markdown $finalMarkdown -RejectedStoryNames @($finalRejectedStoryNames)
Set-Content -LiteralPath $reportMarkdownPath -Value $finalMarkdown -Encoding UTF8
Set-Content -LiteralPath $finalBeforePdfPath -Value $finalMarkdown -Encoding UTF8
$appendixRecordCount = Get-AppendixRecordCountFromMarkdown -Markdown $finalMarkdown
# Final validation runs before PDF conversion so partial, contaminated, or prompt-summary reports fail safely.
$finalReportStats = New-FinalReportStats -AiOutput $aiBodyMarkdown -FinalMarkdown $finalMarkdown -AppendixRecordCount $appendixRecordCount
$candidatePromotionConsistencyCheck = New-CandidatePromotionConsistencyCheck `
  -AnalysisJson $analysisJsonForReport `
  -FinalMarkdown $finalMarkdown
$analysisJsonForReport | Add-Member -NotePropertyName "candidate_promotion_consistency" -NotePropertyValue $candidatePromotionConsistencyCheck -Force
$candidatePromotionConsistencyCheck | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $candidatePromotionConsistencyPath -Encoding UTF8
$pipelineConsistencyCheck = New-PipelineConsistencyCheck `
  -AnalysisJson $analysisJsonForReport `
  -FinalReportStats $finalReportStats `
  -FinalMarkdown $finalMarkdown
$pipelineConsistencyCheck | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $pipelineConsistencyCheckPath -Encoding UTF8
$analysisJsonForReport | Add-Member -NotePropertyName "pipeline_consistency_check" -NotePropertyValue $pipelineConsistencyCheck -Force
$laneConsistencyCheckForReport = Get-ObjectValue -Object $pipelineConsistencyCheck -Name "lane_consistency_check"
if ($laneConsistencyCheckForReport) {
  $analysisJsonForReport | Add-Member -NotePropertyName "lane_consistency_check" -NotePropertyValue $laneConsistencyCheckForReport -Force
}
$integrityValidation = Test-FinalNarrativeIntegrity `
  -AnalysisJson $analysisJsonForReport `
  -FinalMarkdown $finalMarkdown `
  -KeyDevelopmentDebugPath $keyDevelopmentDebugPath `
  -TopicIntelligenceDebugPath $topicIntelligenceDebugPath `
  -CategoryValidationDebugPath $categoryValidationDebugPath `
  -PipelineConsistencyCheck $pipelineConsistencyCheck
$finalReportStats | Add-Member -NotePropertyName "narrative_integrity_passed" -NotePropertyValue ([bool]$integrityValidation.passed) -Force
$finalReportStats | Add-Member -NotePropertyName "narrative_integrity_failures" -NotePropertyValue @($integrityValidation.failures) -Force
$finalReportStats | Add-Member -NotePropertyName "pipeline_counts_match" -NotePropertyValue ([bool](Get-ObjectValue -Object $pipelineConsistencyCheck -Name "counts_match")) -Force
$finalReportStats | Add-Member -NotePropertyName "narrative_authority_passed" -NotePropertyValue ([bool](Get-ObjectValue -Object (Get-ObjectValue -Object $finalNarrativeAuthority -Name "validation") -Name "passed")) -Force
$finalReportStats | Add-Member -NotePropertyName "narrative_authority_failures" -NotePropertyValue @((Get-ObjectValue -Object (Get-ObjectValue -Object $finalNarrativeAuthority -Name "validation") -Name "failures")) -Force
$finalReportStats | Add-Member -NotePropertyName "final_key_development_count" -NotePropertyValue ([int](Get-ObjectNumber -Object $integrityValidation -Names @("final_key_development_count"))) -Force
$finalReportStats | Add-Member -NotePropertyName "final_invalid_key_development_count" -NotePropertyValue ([int](Get-ObjectNumber -Object $integrityValidation -Names @("final_invalid_key_development_count"))) -Force
$finalReportStats | Add-Member -NotePropertyName "final_key_development_validation_rate" -NotePropertyValue ([double](Get-ObjectNumber -Object $integrityValidation -Names @("final_key_development_validation_rate") -Default 100)) -Force
$finalReportStats | Add-Member -NotePropertyName "debug_invalid_key_development_candidate_count" -NotePropertyValue ([int](Get-ObjectNumber -Object $integrityValidation -Names @("debug_invalid_key_development_candidate_count"))) -Force
if (-not [bool]$integrityValidation.passed) {
  $finalReportStats.possible_truncation = $true
}
$finalReportStats | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $finalReportStatsPath -Encoding UTF8
$reportQualityScore = New-ReportQualityScore `
  -AnalysisJson $analysisJsonForReport `
  -PreAiSummaryPath $preAiSummaryPath `
  -QualityDebugCsvPath $qualityDebugCsvPath `
  -FinalReportStats $finalReportStats
$finalReportState = New-FinalReportState `
  -AnalysisJson $analysisJsonForReport `
  -AppendixRows @($appendixRows) `
  -FinalReportStats $finalReportStats `
  -ReportQualityScore $reportQualityScore `
  -PipelineConsistencyCheck $pipelineConsistencyCheck `
  -IntegrityValidation $integrityValidation `
  -ArticleDispositionRows @($articleDispositionRows) `
  -NarrativeCandidateRows @($narrativeCandidateRows) `
  -NarrativeValidationReconciliationRows @($narrativeValidationReconciliationRows)
$finalReportState | Add-Member -NotePropertyName "final_narrative_state" -NotePropertyValue $finalNarrativeState -Force
$finalReportState | Add-Member -NotePropertyName "final_narrative_authority" -NotePropertyValue $finalNarrativeAuthority -Force
$finalReportState | Add-Member -NotePropertyName "final_article_classification" -NotePropertyValue @($finalArticleClassificationRows) -Force
$finalReportState | Add-Member -NotePropertyName "classification_consistency_check" -NotePropertyValue $classificationConsistencyCheck -Force
$finalReportState | Add-Member -NotePropertyName "classification_consistency_rows" -NotePropertyValue @($classificationConsistencyRows) -Force
$finalReportState | Add-Member -NotePropertyName "final_lane_assignment" -NotePropertyValue @($finalLaneAssignmentRows) -Force
$finalReportState | Add-Member -NotePropertyName "lane_assignment_consistency_rows" -NotePropertyValue @($laneAssignmentConsistencyRows) -Force
$finalReportState | Add-Member -NotePropertyName "promotion_decision_audit" -NotePropertyValue @($promotionDecisionAuditRows) -Force
$analysisJsonForReport | Add-Member -NotePropertyName "final_report_state" -NotePropertyValue $finalReportState -Force
$finalReportState | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $finalReportStatePath -Encoding UTF8
$finalNarrativeState | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $finalNarrativeStatePath -Encoding UTF8
$finalArticleClassificationRows | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $finalArticleClassificationPath -Encoding UTF8
$finalLaneAssignmentRows | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $finalLaneAssignmentPath -Encoding UTF8
$finalNarrativeAuthority | ConvertTo-Json -Depth 18 | Set-Content -LiteralPath $finalNarrativeAuthorityPath -Encoding UTF8
$analysisJsonForReport | ConvertTo-Json -Depth 22 | Set-Content -LiteralPath $jsonPath -Encoding UTF8
$reportQualityScore | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $reportQualityScorePath -Encoding UTF8
$qualityImprovementPlanMarkdown = New-QualityImprovementPlanMarkdown `
  -ReportQualityScore $reportQualityScore `
  -AnalysisJson $analysisJsonForReport `
  -DateStamp $dateStamp
Set-Content -LiteralPath $qualityImprovementPlanPath -Value $qualityImprovementPlanMarkdown -Encoding UTF8
Write-Host "Report quality score: $($reportQualityScore.overall_score)/100 ($($reportQualityScore.label))"
Write-Host "Quality improvement plan: $qualityImprovementPlanPath"

# The dashboard is written after final validation inputs exist, so it reflects the same state as the report.
if (-not $NoQualityDashboard) {
  try {
    New-QualityDashboardHtml `
      -OutputPath $qualityDashboardPath `
      -DateStamp $dateStamp `
      -AnalysisJson $analysisJsonForReport `
      -PreAiSummaryPath $preAiSummaryPath `
      -QualityDebugCsvPath $qualityDebugCsvPath `
      -FinalReportStats $finalReportStats `
      -ReportPdf $reportPdf `
      -ReportQualityScore $reportQualityScore | Out-Null
    Write-Host "Quality dashboard: $qualityDashboardPath"
  }
  catch {
    Write-Warning "Could not create quality dashboard: $($_.Exception.Message)"
  }
}

if ($finalReportStats.possible_truncation -and -not $AllowPartialReport) {
  $missingSections = @($finalReportStats.missing_sections | Where-Object { $_ })
  $integrityFailures = @($finalReportStats.narrative_integrity_failures | Where-Object { $_ })
  $failureParts = @($missingSections + $integrityFailures | Where-Object { $_ })
  $missingText = if ($failureParts.Count -gt 0) { $failureParts -join ", " } else { "bad report start or possible instruction-summary output" }
  $archivePath = Save-CurrentRunArchive -Status "failed_report_validation" -ErrorMessage $missingText
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw "Final report validation failed before PDF conversion: $missingText. Debug files remain in the project root for this failed run. Rerun with -AllowPartialReport only if you intentionally want a partial PDF."
}

# PDF/HTML conversion happens only after the final Markdown passes validation unless partial output is explicitly allowed.
Write-Host "Converting final report to PDF..."
try {
  & .\Convert-MarkdownReport.ps1 `
    -InputPath $reportMarkdownPath `
    -OutputDirectory $ReportsDirectory `
    -Format Both `
    -OutputName $reportOutputName `
    -NoOpen:$NoOpen
}
catch {
  $message = "PDF conversion failed: $($_.Exception.Message)"
  $archivePath = Save-CurrentRunArchive -Status "failed_pdf_conversion" -ErrorMessage $message
  if ($archivePath) { Write-Host "Run archive: $archivePath" }
  throw $message
}

# Successful runs archive the exact artifacts needed to inspect or reproduce the report later.
$archivePath = Save-CurrentRunArchive -Status "success" -ErrorMessage ""
if ($archivePath) { Write-Host "Run archive: $archivePath" }

# NewsArchive stores behavior-engine inputs so historical baselines improve over time.
if (-not $NoBehaviorArchive) {
  try {
    $newsArchivePath = Save-NewsArchive `
      -ArchiveRoot $NewsArchiveDirectory `
      -ArchiveDate $ReportDate `
      -ArtifactPaths @($jsonPath, $combinedPath, $qualityDebugCsvPath)
    if ($newsArchivePath) { Write-Host "News behavior archive: $newsArchivePath" }
  }
  catch {
    Write-Warning "Could not write NewsArchive behavior inputs: $($_.Exception.Message)"
  }
}

$runHealthSummary = New-RunHealthSummary `
  -ReportDate $ReportDate `
  -ReportQualityScore $reportQualityScore `
  -FinalReportStats $finalReportStats `
  -ReportPdf $reportPdf `
  -QualityDashboardPath $qualityDashboardPath `
  -ReportQualityScorePath $reportQualityScorePath `
  -PreAiSummaryPath $preAiSummaryPath `
  -AiPromptDebugPath $aiPromptDebugPath `
  -AiBodyMarkdown $aiBodyMarkdown `
  -LocalAiPreflightStatus $localAiPreflightStatus `
  -NewsApiStatus $newsApiStatus `
  -NewsApiDetail $newsApiDetail `
  -NewsArchivePath $newsArchivePath `
  -UseLocalAi ([bool]$UseLocalAi) `
  -BehaviorBaselineRefreshed ([bool]$behaviorBaselineRefreshed)

if (-not $NoSourceHealth) {
  $sourceHealthScript = Join-Path -Path $scriptRoot -ChildPath "source_health_monitor.ps1"
  if (Test-Path -LiteralPath $sourceHealthScript -PathType Leaf) {
    try {
      $expectedSourceNames = @($sources | ForEach-Object { $_.Name })
      & $sourceHealthScript `
        -ReportDate $ReportDate `
        -ReportsDirectory $ReportsDirectory `
        -CombinedCsv $combinedPath `
        -QualityDebugCsv $qualityDebugCsvPath `
        -SourceCsvPaths @($articleCsvs.ToArray()) `
        -ExpectedSources $expectedSourceNames `
        -OutputJson $sourceHealthJsonPath `
        -OutputHtml $sourceHealthHtmlPath `
        -Quiet
      Write-Host "Source health dashboard: $sourceHealthHtmlPath"
    }
    catch {
      Write-Warning "Could not create source health dashboard: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Source health monitor script not found: $sourceHealthScript"
  }
}

Write-RunHealthSummary `
  -Summary $runHealthSummary `
  -JsonPath $runHealthSummaryJsonPath `
  -TextPath $runHealthSummaryTextPath

if (-not $NoQualityTrends) {
  $trendScript = Join-Path -Path $scriptRoot -ChildPath "run_quality_trends.ps1"
  if (Test-Path -LiteralPath $trendScript -PathType Leaf) {
    try {
      & $trendScript `
        -ReportsDirectory $ReportsDirectory `
        -LookbackDays 30 `
        -OutputJson $runQualityTrendsJsonPath `
        -OutputHtml $runQualityTrendsHtmlPath `
        -Quiet
      Write-Host "Run quality trends refreshed: $runQualityTrendsHtmlPath"
    }
    catch {
      Write-Warning "Could not refresh run quality trends: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Run quality trends script not found: $trendScript"
  }
}

if (-not $NoFailureDoctor) {
  $failureDoctorScript = Join-Path -Path $scriptRoot -ChildPath "failure_doctor.ps1"
  if (Test-Path -LiteralPath $failureDoctorScript -PathType Leaf) {
    try {
      & $failureDoctorScript `
        -ReportDate $ReportDate `
        -ReportsDirectory $ReportsDirectory `
        -WorkspaceRoot $scriptRoot `
        -OutputJson $failureDoctorJsonPath `
        -OutputText $failureDoctorTextPath `
        -Quiet
      Write-Host "Failure Doctor: $failureDoctorTextPath"
    }
    catch {
      Write-Warning "Could not run Failure Doctor: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Failure Doctor script not found: $failureDoctorScript"
  }
}

if (-not $NoReportArchiveIndex) {
  $archiveIndexScript = Join-Path -Path $scriptRoot -ChildPath "report_archive_index.ps1"
  if (Test-Path -LiteralPath $archiveIndexScript -PathType Leaf) {
    try {
      & $archiveIndexScript `
        -ReportsDirectory $ReportsDirectory `
        -NewsArchiveDirectory $NewsArchiveDirectory `
        -OutputJson $reportArchiveIndexJsonPath `
        -OutputHtml $reportArchiveIndexHtmlPath `
        -Quiet
      Write-Host "Report archive index: $reportArchiveIndexHtmlPath"
    }
    catch {
      Write-Warning "Could not refresh report archive index: $($_.Exception.Message)"
    }
  }
  else {
    Write-Warning "Report archive index script not found: $archiveIndexScript"
  }
}

# Cleanup removes transient root-level artifacts by default while preserving final reports and selected debug/archive outputs.
if (-not $KeepIntermediate) {
  foreach ($path in @($generatedFiles.ToArray())) {
    if (Test-Path -LiteralPath $path) {
      Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    }
  }
  if (Test-Path -LiteralPath $reportMarkdownPath) {
    Remove-Item -LiteralPath $reportMarkdownPath -Force -ErrorAction SilentlyContinue
  }
  if (Test-Path -LiteralPath $reportHtml) {
    Remove-Item -LiteralPath $reportHtml -Force -ErrorAction SilentlyContinue
  }
}

if (-not $KeepDebugFiles -and (Test-Path -LiteralPath $preAiSummaryPath)) {
  Remove-Item -LiteralPath $preAiSummaryPath -Force -ErrorAction SilentlyContinue
}

Write-Host ""
Write-Host "Done."
Write-Host "Final report: $reportPdf"
if (Test-Path -LiteralPath $reportQualityScorePath -PathType Leaf) {
  Write-Host "Report quality score: $reportQualityScorePath"
}
if (-not $NoQualityDashboard -and (Test-Path -LiteralPath $qualityDashboardPath -PathType Leaf)) {
  Write-Host "Quality dashboard: $qualityDashboardPath"
}
if (Test-Path -LiteralPath $runHealthSummaryTextPath -PathType Leaf) {
  Write-Host "Run health summary: $runHealthSummaryTextPath"
}
if (-not $NoSourceHealth -and (Test-Path -LiteralPath $sourceHealthHtmlPath -PathType Leaf)) {
  Write-Host "Source health dashboard: $sourceHealthHtmlPath"
}
if (-not $NoQualityTrends -and (Test-Path -LiteralPath $runQualityTrendsHtmlPath -PathType Leaf)) {
  Write-Host "Run quality trends: $runQualityTrendsHtmlPath"
}
if (-not $NoFailureDoctor -and (Test-Path -LiteralPath $failureDoctorTextPath -PathType Leaf)) {
  Write-Host "Failure Doctor: $failureDoctorTextPath"
}
if (-not $NoReportArchiveIndex -and (Test-Path -LiteralPath $reportArchiveIndexHtmlPath -PathType Leaf)) {
  Write-Host "Report archive index: $reportArchiveIndexHtmlPath"
}
