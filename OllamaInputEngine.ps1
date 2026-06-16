<#
Ollama Input Engine

Validates the structured JSON before it is sent to local AI so rejected categories, zero-record stories, and bad narrative titles do not become prompt input.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
# Check that local-AI input only contains validated stories, clean titles, and acceptable categories.
function New-OllamaInputValidation {
  param([object] $AnalysisJson)

  $activeNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "validated_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $topNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $rejectedNames = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $name = Get-NarrativeTitle -Narrative $story
      if ($name) { $name }
    }
  ) | Select-Object -Unique

  $zeroExcluded = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "rejected_stories")) {
      $count = Get-ObjectNumber -Object $story -Names @("validated_records_count")
      if ($count -le 0) { Get-NarrativeTitle -Narrative $story }
    }
  ) | Select-Object -Unique

  $overlap = @($topNames | Where-Object { $rejectedNames -contains $_ })
  $zeroActive = @(
    foreach ($story in @(Get-ObjectValue -Object $AnalysisJson -Name "top_story_narratives")) {
      $count = Get-ObjectNumber -Object $story -Names @("validated_records_count", "record_count", "records_count")
      if ($count -le 0) { Get-NarrativeTitle -Narrative $story }
    }
  )

  return [pscustomobject][ordered]@{
    stories_sent_to_ollama = @($topNames)
    validated_stories = @($activeNames)
    rejected_stories_excluded = @($rejectedNames)
    zero_record_stories_excluded = @($zeroExcluded)
    validation_passed = (@($overlap).Count -eq 0 -and @($zeroActive).Count -eq 0)
    failures = @(
      foreach ($name in @($overlap)) { "Rejected story sent to Ollama: $name" }
      foreach ($name in @($zeroActive)) { "Zero-record story sent to Ollama: $name" }
    )
  }
}
