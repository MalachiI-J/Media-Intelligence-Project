# Media Intelligence Project

## 90-Day Media Behavior Observer
```
uv run media-behavior-engine `
  --input-dir NewsArchive `
  --lookback-days 30 `
  --output-dir behavior_output `
  --min-entity-mentions 10 `
  --min-story-source-groups 3

```

## Quick Run NewsApi Scrape/Report
Open PowerShell in the Media Intelligence Project folder.

```powershell
.\.venv\Scripts\Activate.ps1
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
$env:NEWSAPI_KEY = "your-newsapi-key"
ollama pull phi3
ollama pull llama3.1:8b
```
## Report Profiles
Use report profiles for the normal daily workflow. Profiles apply the usual source, record, and local-AI settings automatically; any parameter you pass explicitly still overrides the profile default.

Profile defaults live in:

```text
config\report_profiles.json
```

Tune Fast/Medium/Long there instead of editing the large PowerShell script. You can also add a custom profile name in that file and run it with `-Profile YourProfileName`.

## Engine Modules
`daily_free_news.ps1` is still the one-command daily orchestrator. It loads focused engine files for parts of the workflow that need their own review surface:

- `ProfileEngine.ps1` loads Fast/Medium/Long and custom profile defaults.
- `UtilityEngine.ps1` provides shared row/object/text/evidence cleanup helpers.
- `LocalAiEngine.ps1` runs the Ollama preflight check.
- `SourceRegistryEngine.ps1` defines source metadata and normalizes combined article rows.
- `PreAiRecordQualityEngine.ps1` applies pre-AI PowerShell quality scoring and record limits.
- `ClassificationEngine.ps1` owns article category confidence, corrections, and leakage audits.
- `NarrativeIdentityEngine.ps1` owns narrative naming, identity matching, evidence strength, and integrity gates.
- `HistoricalBehaviorEngine.ps1` adds daily-change and source-behavior baseline context.
- `EvidenceTraceEngine.ps1` connects report claims back to article-level evidence.
- `DebugOutputEngine.ps1` writes CSV debug artifacts for quality and validation decisions.
- `OllamaInputEngine.ps1` validates structured local-AI input before generation.
- `EvidenceRoutingEngine.ps1` assigns retained articles to evidence lanes and promotion watchlists.
- `FinalStateEngine.ps1` builds final narrative/report state authority objects.
- `ArchiveEngine.ps1` writes run archives and behavior-engine history inputs.
- `ReportQualityEngine.ps1` calculates the dashboard score, component scores, warnings, and hard quality caps.
- `QualityDashboardEngine.ps1` renders the HTML quality dashboard from the final pipeline state.
- `ReportAssemblyEngine.ps1` merges AI analysis with deterministic report sections and validates final Markdown structure.
- `AppendixEngine.ps1` selects and renders compact appendix evidence that passed final filters.
- `SecondaryDevelopmentsEngine.ps1` renders monitored secondary, emerging, and watchlist developments without weakening Top Story gates.
- `RunHealthEngine.ps1` writes the run-health JSON/text summaries after each daily run.
- `NarrativeAuthorityEngine.ps1` owns final narrative identity, strength, promotion, and lane authority.

This split makes the project easier to inspect without changing the commands you run each day.

### Fast Profile
Best for quick checks and smaller reports. Defaults to `phi3`, but you can override the model.

```powershell
.\daily_free_news.ps1 -Profile Fast -UseNewsApi -UseLocalAi
```

Legacy shortcut, still supported:

```powershell
.\daily_free_news.ps1 -Fast -UseNewsApi -UseLocalAi
```

### Medium Profile (Recommended)
Best daily-use balance of source breadth, quality filtering, and generation time.

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi
```

### Long Profile
Best when you want a deeper report with more retained records and metadata sources.

```powershell
.\daily_free_news.ps1 -Profile Long -UseNewsApi -UseLocalAi
```

### Override A Profile Default
Explicit parameters win over profile defaults:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi -MaxQualityRecords 30 -OllamaModel llama3.1:8b
```

### Use A Different Profile Config

```powershell
.\daily_free_news.ps1 -Profile Medium -ReportProfilesPath .\config\report_profiles.local.json -UseNewsApi -UseLocalAi
```

## Local AI Reliability

Daily local-AI runs now perform an Ollama preflight before scraping starts. The workflow checks that Ollama is responding, confirms the requested model is installed, and sends a tiny generation request so failures are caught before the scraper spends time collecting articles.

Normal Medium command:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi
```

If you intentionally want to skip the preflight check:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi -SkipLocalAiPreflight
```

The summarizer also applies model-safe Ollama request settings and retries structurally invalid local-AI output with a compact validation-safe prompt before falling back to deterministic report text.

## Daily Run Health Summary

Every successful daily run writes a small run-health checkup beside the final report:

```text
NewsReports\run_health_summary_YYYY-MM-DD.txt
NewsReports\run_health_summary_YYYY-MM-DD.json
```

Use this first when something feels off. It shows the report quality score, whether the PDF was created, whether Ollama used normal generation or a fallback/retry path, NewsAPI status, pre-AI record counts, top/supporting/emerging narrative counts, archive status, and the main quality item to watch.

The text file is the quick human-readable version. The JSON file is easier to compare across runs or attach when debugging.

## Run Quality Trend Monitor

Successful daily runs automatically refresh a compact trend dashboard from recent `NewsReports` artifacts:

```text
NewsReports\run_quality_trends.html
NewsReports\run_quality_trends.json
```

Use this when you want to know why a run scored lower or what is repeatedly holding the dashboard below 90. It tracks quality score movement, recurring watch components, evidence utilization, top/supporting/emerging narrative counts, Ollama output mode, NewsAPI status, and recommended next checks.

Manual refresh command:

```powershell
.\run_quality_trends.ps1 -ReportsDirectory .\NewsReports -LookbackDays 30
```

To skip automatic trend refresh during a daily run:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi -NoQualityTrends
```

## Quality Improvement Plan

Every daily run writes a deterministic 95+ score action plan beside the dashboard:

```text
NewsReports\quality_improvement_plan_YYYY-MM-DD.md
```

Open this when the dashboard score is below your target. It lists the active score cap, the lowest scoring components, and the fastest concrete fixes, such as key-development validation, cluster contamination, source-group diversity, visible secondary evidence, or historical baseline maturity. It does not loosen evidence gates; it explains what the pipeline must improve to earn a higher score.

## Source Health Monitor

Successful daily runs automatically write a per-source health dashboard:

```text
NewsReports\source_health_YYYY-MM-DD.html
NewsReports\source_health_YYYY-MM-DD.json
```

This monitor explains upstream source quality before the report is generated. It tracks collected records, full-text vs metadata-only rate, rejection rate, boilerplate indicators, average relevance, average category confidence, and how much each source contributed to narratives/framing/appendix evidence. Status labels are `Healthy`, `Degraded`, `Failing`, or `No Output`.

Manual refresh from an archived run:

```powershell
.\source_health_monitor.ps1 `
  -ReportDate "2026-06-15" `
  -ReportsDirectory .\NewsReports `
  -CombinedCsv .\NewsArchive\2026-06-15\combined_articles_2026-06-15.csv `
  -QualityDebugCsv .\NewsArchive\2026-06-15\quality_debug_2026-06-15.csv
```

To skip automatic source-health generation during a daily run:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi -NoSourceHealth
```

Source health measures observed scrape/output quality. It does not evaluate outlet ideology, motive, or political orientation.


## Failure Doctor

Successful daily runs automatically write a plain-English diagnostic file:

```text
NewsReports\failure_doctor_YYYY-MM-DD.txt
NewsReports\failure_doctor_YYYY-MM-DD.json
```

Use this first after a failed run or a lower-than-expected dashboard score. It scans the run health summary, report quality score, source health, trend monitor, raw Ollama output, final validation files, candidate promotion consistency, and debug CSVs. The text file tells you the most likely issue, evidence, first files to inspect, and a recommended fix.

Manual diagnostic command:

```powershell
.\failure_doctor.ps1 -ReportDate "2026-06-15" -ReportsDirectory .\NewsReports
```

To skip automatic Failure Doctor generation during a daily run:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi -NoFailureDoctor
```

Failure Doctor is deterministic. It does not call Ollama, scrape websites, or make political/ideological judgments.

## Report Archive Index

Successful daily runs automatically refresh a single landing page for saved report artifacts:

```text
NewsReports\index.html
NewsReports\report_archive_index.json
```

Open `NewsReports\index.html` when you want to browse past runs. It links each available report date to the PDF, quality dashboard, source health dashboard, Failure Doctor output, run health summary, archived source records, and quality JSON. It also shows the average score, best run, lowest run, 90+ score count, and missing-artifact flags.

Manual refresh command:

```powershell
.\report_archive_index.ps1 -ReportsDirectory .\NewsReports -NewsArchiveDirectory .\NewsArchive
```

To skip automatic archive-index refresh during a daily run:

```powershell
.\daily_free_news.ps1 -Profile Medium -UseNewsApi -UseLocalAi -NoReportArchiveIndex
```

The archive index is deterministic. It only scans saved local artifacts and does not scrape websites, call NewsAPI, or call Ollama.

## Quality Regression Tests

Run these before committing bigger changes. They do not scrape live sites or call Ollama.

```powershell
uv run python -m unittest discover -s tests -p "test_*.py"
.\tests\run_report_quality_regression_tests.ps1
```

The Python regression test checks the pre-AI quality layer against a small fixture dataset. The PowerShell regression test checks report repair, required sections, programmatic tables, and appendix boilerplate filtering.

## Evidence Trace Map

Daily reports now include a programmatic **Evidence Trace Map** inside **Coverage Gaps & Evidence Confidence**. It links report claims back to retained evidence:

- key developments -> validated supporting article
- source-group framing -> represented outlet/source-group evidence
- why-it-matters claims -> validated story evidence set

When `-KeepDebugFiles` is enabled, inspect `evidence_trace_map_debug_YYYY-MM-DD.csv` for the full trace rows, including claim text, source article, outlet, access, role, link, excerpt, and trace status.

## Daily Change Comparison

Daily reports now include a standalone **What Changed Since Yesterday** section near the top of the brief when a prior archive is available. It compares today's retained narratives against the previous archived report and highlights:

- new or newly promoted narratives
- continuing narratives
- declining narratives that were not retained today
- source framing shifts
- entity mention movement

The comparison uses `NewsArchive\YYYY-MM-DD\daily_news_intelligence_YYYY-MM-DD.json`. If yesterday is missing, the workflow uses the latest prior archive within seven days and notes that in the report.

## Narrative Lifecycle Tracking

Daily reports also include a **Narrative Lifecycle** table inside **What Changed Since Yesterday** when archived daily intelligence JSON files are available. It compares today's retained narratives against the last 30 days of `NewsArchive` data and labels each narrative as:

- `New`
- `Continuing`
- `Escalating`
- `Reappearing`
- `Fading / not retained`

This helps distinguish a genuinely new story from a continuing story that gained intensity, disappeared yesterday, or dropped out of today's validated narrative set.

## Narrative Naming Engine

Narrative names are generated from validated evidence before the report is sent to Ollama. The naming engine uses recurring entities, topic categories, frame tags, and high-signal keywords to prefer specific story titles over broad buckets.

Examples:

- `Iran Nuclear Diplomacy and Sanctions Pressure`
- `Hormuz and Oil Supply Risk`
- `Immigration Enforcement and Civil-Rights Pressure`
- `Retail Spending and Consumer Economy Outlook`

The PowerShell report assembly also keeps a final naming safety pass, so generic labels are rewritten when supporting evidence clearly points to a more specific story. When `-KeepDebugFiles` is enabled, `narrative_title_debug_YYYY-MM-DD.csv` includes the naming strategy, evidence terms, whether the input title was generic, and whether the final title was rewritten.

## Source Mix Balancer

The pre-AI quality layer now balances the records that are sent into narrative clustering and Ollama. This runs automatically with the normal report commands, including Medium Mode.

The balancer:

- seeds the final input with strong records from represented source groups
- caps dominant source groups and individual outlets so one source cannot flood the report
- preserves Reuters/AP grounding when available
- limits metadata-only records so FT/Bloomberg/Yahoo-style signals support narratives without dominating them
- writes `source_mix_balance` into the intelligence JSON
- writes `source_mix_status`, `source_mix_reason`, and `source_mix_round` into the quality debug CSV

Use `-KeepDebugFiles` when you want to inspect why a strong article was selected or excluded by source-mix balancing.

## Narrative Assembly Engine

The pre-AI layer now gives articles a narrative-building pass before final category-based rejection. Hard junk, boilerplate, duplicate filler, and low-value entertainment/lifestyle records are still rejected early, but entity-rich or geography-rich records can enter an assembly pool even when the first category label is uncertain.

The assembly engine:

- groups records by shared countries, organizations, entities, frames, and event terms
- promotes strong groups into top-story candidates
- routes moderate groups into Supporting Narrative lanes
- keeps weak but meaningful single-source signals visible as Emerging Signal, Watchlist, or Orphan Monitoring lanes
- rejects records only after they fail narrative-fit validation

When `-KeepDebugFiles` is enabled, inspect:

- `narrative_assembly_pool_debug_YYYY-MM-DD.csv`
- `candidate_narratives_debug_YYYY-MM-DD.csv`
- `rescued_articles_debug_YYYY-MM-DD.csv`
- `rejected_after_assembly_debug_YYYY-MM-DD.csv`
- `narrative_validation_reconciliation_debug_YYYY-MM-DD.csv`
- `classification_leakage_debug_YYYY-MM-DD.csv`
- `contamination_control_debug_YYYY-MM-DD.csv`
- `final_narrative_state_YYYY-MM-DD.json`

The reconciliation file and `final_narrative_state_YYYY-MM-DD.json` show each assembled candidate's authoritative `narrative_lane`: `Top Story`, `Supporting Narrative`, `Emerging Signal`, `Watchlist`, `Supporting Evidence`, `Orphan Monitoring`, or `Rejected`. Strong assembled candidates must either appear in the report or show a concrete validation blocker. Supporting evidence can now be attached to a stronger narrative without being promoted as its own top story.

The quality dashboard includes `Narrative Strength & Ranking`, `Lane Consistency Check`, `Classification Leakage Audit`, and `Supporting Evidence Rescue` tables. These are meant to make lane contradictions, category leakage, and rescued supporting articles visible before the final PDF is trusted.

## Narrative Authority Engine

After narrative assembly, identity validation, evidence rescue, and strength scoring, the workflow now builds a single final court-of-record file:

```text
final_narrative_authority_YYYY-MM-DD.json
```

This file is the final source of truth for narrative status, lane, final title, article role, report usage, and evidence counts. It reconciles canonical/display title drift, blocks weak Top Story promotions, downgrades loose evidence rescues that do not match enough entity/geography/frame/event signals, and keeps evidence trace rows limited to Core Evidence or Supporting Evidence.

When `-KeepDebugFiles` is enabled, inspect:

- `final_narrative_authority_YYYY-MM-DD.json`
- `narrative_authority_validation_debug_YYYY-MM-DD.csv`

The quality dashboard includes `Narrative Authority Summary`, `Narrative Distance / Rescue Audit`, and `Final State Consistency` sections. If authority validation fails, the quality score is capped and the dashboard shows the failure reason so report, dashboard, utilization, and trace-map disagreements are visible before PDF trust.

## Narrative Identity Engine

After candidate narratives are assembled, the pre-AI layer now verifies what each candidate is actually about before validation and promotion. It builds titles and categories from article titles, cleaned excerpts, entities, countries, organizations, event terms, and frame tags rather than trusting stale cluster labels.

The identity engine:

- rewrites stale candidate names when the evidence points elsewhere
- prevents category regression, such as legal stories becoming public-health stories
- blocks unsupported title terms, such as `Colombia` or `Iran`, when those terms are absent from the candidate evidence
- keeps low-confidence identities out of the Top Story lane
- rescues related low-confidence records when they share dominant geography, entities, or event terms

When `-KeepDebugFiles` is enabled, inspect:

- `narrative_identity_debug_YYYY-MM-DD.csv`
- `category_regression_debug_YYYY-MM-DD.csv`
- `identity_rescue_debug_YYYY-MM-DD.csv`

The quality dashboard includes a `Narrative Identity Engine` section showing old title, new title, identity category, confidence, dominant signals, title validation, and category regression checks.

## Overview
This project collects multi-source news data, follows article links, extracts
readable article text and metadata, runs pre-AI quality analysis, and creates
one media-intelligence PDF summary report.

The main workflow uses PowerShell. You do not need Python, OpenAI, or NewsAPI to
run the daily news report. PDF export uses Microsoft Edge or Google Chrome.

## Quick Start

Open PowerShell in the Media Intelligence Project folder:

```powershell
cd path\to\media-intelligence-project
```

If PowerShell blocks scripts, allow scripts for this terminal session:

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

Run the full workflow:

```powershell
.\daily_free_news.ps1
```

That one command does everything:

1. Scrapes AP News, CNN, Fox News, BBC News, Al Jazeera, Reuters, and Financial Times homepages.
2. Finds article links from those homepage scrapes.
3. Fetches article pages and extracts readable `article_text`.
4. Combines all article rows into one CSV.
5. Creates one internal Markdown report.
6. Adds the fetched article records and excerpts into that same report.
7. Converts the report into a PDF in the `NewsReports` folder.
8. Deletes every generated CSV, analysis, JSON, Markdown, and HTML file.
9. Opens the saved PDF report.

## Optional: Add NewsAPI Enrichment

NewsAPI can add cleaner metadata, including source names, descriptions, publish
times, and extra headline links. This can improve the offline summary because
the combined CSV has more structured information.

Set your NewsAPI key in the current PowerShell session:

```powershell
$env:NEWSAPI_KEY = "your-real-newsapi-key"
```

Then run:

```powershell
.\daily_free_news.ps1 -UseNewsApi
```

With NewsAPI enabled, the daily run still scrapes AP, CNN, Fox, BBC, Al Jazeera,
Reuters, and Financial Times. It also temporarily creates:

```text
newsapi_headlines_YYYY-MM-DD.csv
```

Those rows are added to the final report through the temporary combined CSV.

If `NEWSAPI_KEY` is missing or NewsAPI fails, the script prints a warning and
continues with the normal scraper-based workflow.

## Files Created By The Daily Run

The normal daily run keeps only the final PDF report. The keeper file is:

```text
NewsReports\daily_news_report_YYYY-MM-DD.pdf
```

That report contains:

- the offline summary
- source links
- fetched article titles
- descriptions
- publish dates
- text lengths
- fetched text excerpts
- NewsAPI metadata when `-UseNewsApi` is enabled

Temporary CSV, analysis, JSON, Markdown, and HTML files are deleted after the
report is completed. The final PDF report is the only file kept by the daily
run.

## Daily Run Options

Fetch fewer or more articles per site:

```powershell
.\daily_free_news.ps1 -MaxArticlesPerSource 3
```

Save more text from each article:

```powershell
.\daily_free_news.ps1 -MaxArticleChars 20000
```

Give each article request more time before timing out:

```powershell
.\daily_free_news.ps1 -ArticleTimeoutSec 20
```

Run without opening the PDF at the end:

```powershell
.\daily_free_news.ps1 -NoOpen
```

Save the final report to a different folder:

```powershell
.\daily_free_news.ps1 -ReportsDirectory "My Reports"
```

Change how much fetched article text appears in the final report:

```powershell
.\daily_free_news.ps1 -ReportArticleExcerptChars 1500
```

Enable NewsAPI and fetch 30 structured headline rows:

```powershell
.\daily_free_news.ps1 -UseNewsApi -NewsApiPageSize 30
```

Choose NewsAPI source IDs:

```powershell
.\daily_free_news.ps1 `
  -UseNewsApi `
  -NewsApiSources associated-press,cnn,fox-news,bbc-news,al-jazeera-english,reuters,financial-times `
  -NewsApiPageSize 30
```

Run a date-specific NewsAPI pull:

```powershell
.\daily_free_news.ps1 `
  -ReportDate "2026-05-27" `
  -NewsApiOnly `
  -Fast `
  -UseLocalAi
```

You can combine options:

```powershell
.\daily_free_news.ps1 `
  -MaxArticlesPerSource 5 `
  -MaxArticleChars 15000 `
  -ArticleTimeoutSec 15 `
  -UseNewsApi `
  -NewsApiPageSize 30 `
  -ReportArticleExcerptChars 1500 `
  -NoOpen
```

## What Each Script Does

- `daily_free_news.ps1`: Runs the full AP News, CNN, Fox News, BBC News,
  Al Jazeera, Reuters, and Financial Times workflow and saves the final PDF
  report in `NewsReports`.
- `scraper.ps1`: Scrapes one webpage and saves metadata such as `title`,
  `headings`, and `links`.
- `article_fetcher.ps1`: Follows links from a scrape and saves article fields
  such as `title`, `description`, `published_at`, `article_text`, and `link`.
- `summarizer.ps1`: Creates the offline summary report from CSV files.
- `Convert-MarkdownReport.ps1`: Converts the temporary Markdown report into
  the final PDF.
- `newsapi_fetch.ps1`: Optional NewsAPI tool if you want API-based news data.

## Run One Site Manually

Scrape a homepage:

```powershell
.\scraper.ps1 https://www.cnn.com -OutputPath cnn_home.csv
```

Fetch article text from that homepage scrape:

```powershell
.\article_fetcher.ps1 .\cnn_home.csv `
  -OutputPath cnn_articles.csv `
  -MaxArticles 10 `
  -MaxArticleChars 12000
```

Create an offline summary:

```powershell
.\summarizer.ps1 .\cnn_articles.csv `
  -Offline `
  -Columns title,description,published_at,article_text,link `
  -OfflineTopLinks 20 `
  -OfflineTopSentences 15 `
  -OutputPath cnn_report.md
```

Open it:

```powershell
notepad cnn_report.md
```

## Manual Three-Site Example

The daily script already does this for you, but this is the same workflow written
out manually:

```powershell
$today = Get-Date -Format "yyyy-MM-dd"

.\scraper.ps1 https://apnews.com -OutputPath "ap_home_$today.csv"
.\scraper.ps1 https://www.cnn.com -OutputPath "cnn_home_$today.csv"
.\scraper.ps1 https://www.foxnews.com -OutputPath "fox_home_$today.csv"

.\article_fetcher.ps1 ".\ap_home_$today.csv" -OutputPath "ap_articles_$today.csv" -MaxArticles 8
.\article_fetcher.ps1 ".\cnn_home_$today.csv" -OutputPath "cnn_articles_$today.csv" -MaxArticles 8
.\article_fetcher.ps1 ".\fox_home_$today.csv" -OutputPath "fox_articles_$today.csv" -MaxArticles 8

$combined = "combined_articles_$today.csv"
if (Test-Path $combined) {
  Remove-Item $combined -Force
}

Import-Csv "ap_articles_$today.csv" |
  Select-Object *, @{Name = "outlet"; Expression = { "AP News" }} |
  Export-Csv $combined -NoTypeInformation

Import-Csv "cnn_articles_$today.csv" |
  Select-Object *, @{Name = "outlet"; Expression = { "CNN" }} |
  Export-Csv $combined -NoTypeInformation -Append

Import-Csv "fox_articles_$today.csv" |
  Select-Object *, @{Name = "outlet"; Expression = { "Fox News" }} |
  Export-Csv $combined -NoTypeInformation -Append

.\summarizer.ps1 ".\$combined" `
  -Offline `
  -Columns outlet,source_name,title,description,published_at,article_text,content,link `
  -OfflineTopLinks 60 `
  -OfflineTopSentences 35 `
  -OutputPath "daily_news_report_$today.md"

notepad "daily_news_report_$today.md"
```

## How To Check The Results

Run the daily workflow without opening the PDF:

```powershell
.\daily_free_news.ps1 -Fast -UseNewsApi -UseLocalAi -NoOpen
```

Open the final PDF report:

```powershell
Start-Process .\NewsReports\daily_news_report_YYYY-MM-DD.pdf
```

The temporary combined CSV, homepage CSVs, article CSVs, NewsAPI CSV, analysis
Markdown, intelligence JSON, temporary Markdown report, and temporary HTML file
are deleted after each daily run.

To inspect intermediate data, run the individual scripts manually:

```powershell
.\scraper.ps1 https://www.cnn.com -OutputPath cnn_home.csv
.\article_fetcher.ps1 .\cnn_home.csv -OutputPath cnn_articles.csv
```

## Common Problems

`article_text` is empty:

Some sites block automated requests, require JavaScript, return category pages,
or hide article text behind a paywall. The fetcher saves whatever readable
metadata it can find.

The report only shows headlines:

Run `.\daily_free_news.ps1` again. The daily script now appends fetched article
records and excerpts into the final report after creating the summary.

The script takes too long:

Use fewer articles per source:

```powershell
.\daily_free_news.ps1 -MaxArticlesPerSource 3
```

A source fails:

The daily script prints warnings and continues with any source that succeeds.
Network failures, TLS issues, site blocking, and timeouts can happen.

## Responsible Scraping

Before scraping a site, check its terms of service, robots.txt, and rate limits.
Use small article counts and delays so you do not send aggressive traffic.
