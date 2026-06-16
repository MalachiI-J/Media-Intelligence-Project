<#
Archive Engine

This module owns file archival for daily runs and behavior-engine history. It copies
selected run artifacts into durable folders and writes manifests, but it does not
change report content, scoring, scraping, or narrative decisions.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
# Convert an artifact path into a stable archive-relative path when possible.
function Get-RelativeArtifactPath {
  param(
    [string] $WorkspaceRoot,
    [string] $FullPath
  )

  $root = (Resolve-Path -LiteralPath $WorkspaceRoot).Path
  $root = $root.TrimEnd([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
  if ($FullPath.StartsWith($root, [System.StringComparison]::OrdinalIgnoreCase)) {
    return $FullPath.Substring($root.Length).TrimStart([char[]]@([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar))
  }

  return (Split-Path -Path $FullPath -Leaf)
}

# Copy selected generated artifacts into a timestamped run archive and write a manifest.
function Save-RunArchive {
  param(
    [string] $ArchivePath,
    [string] $WorkspaceRoot,
    [string[]] $ArtifactPaths,
    [object] $Metadata
  )

  if ([string]::IsNullOrWhiteSpace($ArchivePath)) {
    return ""
  }

  Ensure-Directory $ArchivePath

  $seen = @{}
  $manifest = New-Object System.Collections.Generic.List[object]

  foreach ($candidate in @($ArtifactPaths)) {
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      continue
    }

    try {
      $item = Get-Item -LiteralPath $candidate -ErrorAction Stop
    }
    catch {
      continue
    }

    if ($item.PSIsContainer) {
      continue
    }

    $key = $item.FullName.ToLowerInvariant()
    if ($seen.ContainsKey($key)) {
      continue
    }
    $seen[$key] = $true

    $relative = Get-RelativeArtifactPath -WorkspaceRoot $WorkspaceRoot -FullPath $item.FullName
    $target = Join-Path -Path $ArchivePath -ChildPath $relative
    $targetDirectory = Split-Path -Path $target -Parent
    if (-not [string]::IsNullOrWhiteSpace($targetDirectory)) {
      Ensure-Directory $targetDirectory
    }

    Copy-Item -LiteralPath $item.FullName -Destination $target -Force
    $manifest.Add([pscustomobject][ordered]@{
      source = $item.FullName
      archived_as = $relative
      bytes = $item.Length
      last_write_time = $item.LastWriteTime.ToString("o")
    })
  }

  $archiveInfo = [ordered]@{
    created_at = (Get-Date).ToString("o")
    archive_path = (Resolve-Path -LiteralPath $ArchivePath).Path
    artifact_count = $manifest.Count
    metadata = $Metadata
    artifacts = @($manifest.ToArray())
  }

  $manifestPath = Join-Path -Path $ArchivePath -ChildPath "archive_manifest.json"
  $archiveInfo | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

  return (Resolve-Path -LiteralPath $ArchivePath).Path
}

# Store the structured records needed by the behavior engine for long-term baselines.
function Save-NewsArchive {
  param(
    [string] $ArchiveRoot,
    [datetime] $ArchiveDate,
    [string[]] $ArtifactPaths
  )

  if ([string]::IsNullOrWhiteSpace($ArchiveRoot)) {
    return ""
  }

  $datePart = $ArchiveDate.ToString("yyyy-MM-dd")
  $targetDirectory = Join-Path -Path $ArchiveRoot -ChildPath $datePart
  Ensure-Directory $targetDirectory

  $copied = New-Object System.Collections.Generic.List[string]
  foreach ($candidate in @($ArtifactPaths)) {
    if ([string]::IsNullOrWhiteSpace($candidate)) {
      continue
    }
    if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
      continue
    }
    $target = Join-Path -Path $targetDirectory -ChildPath (Split-Path -Path $candidate -Leaf)
    Copy-Item -LiteralPath $candidate -Destination $target -Force
    $copied.Add((Split-Path -Path $target -Leaf))
  }

  $manifest = [ordered]@{
    created_at = (Get-Date).ToString("o")
    archive_date = $datePart
    copied_files = @($copied.ToArray())
    purpose = "Stable daily inputs for the 90-day media behavior engine."
  }
  $manifestPath = Join-Path -Path $targetDirectory -ChildPath "news_archive_manifest.json"
  $manifest | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $manifestPath -Encoding UTF8

  return (Resolve-Path -LiteralPath $targetDirectory).Path
}

# Gather the current run's known artifact paths and archive them on success or failure.
function Save-CurrentRunArchive {
  param(
    [string] $Status,
    [string] $ErrorMessage = ""
  )

  if ($NoArchive -or -not $KeepRunArchive) {
    return ""
  }

  $artifactPaths = New-Object System.Collections.Generic.List[string]
  foreach ($path in @($generatedFiles.ToArray())) {
    if (-not [string]::IsNullOrWhiteSpace($path)) {
      $artifactPaths.Add($path)
    }
  }

  foreach ($path in @(
      $combinedPath,
      $analysisPath,
      $jsonPath,
      $preAiJsonPath,
      $qualityDebugCsvPath,
      $preAiSummaryPath,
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
      $dailyChangeComparisonPath,
      $reportMarkdownPath,
      $reportHtml,
      $reportPdf,
      $qualityDashboardPath,
      $reportQualityScorePath
    )) {
    if (-not [string]::IsNullOrWhiteSpace($path)) {
      $artifactPaths.Add($path)
    }
  }

  $metadata = [ordered]@{
    status = $Status
    error = $ErrorMessage
    report_date = $dateStamp
    generated_at = (Get-Date).ToString("o")
    use_local_ai = [bool]$UseLocalAi
    ollama_model = $OllamaModel
    fast_mode = [bool]$Fast
    keep_run_archive = [bool]$KeepRunArchive
    keep_intermediate = [bool]$KeepIntermediate
    keep_debug_files = [bool]$KeepDebugFiles
    allow_partial_report = [bool]$AllowPartialReport
    quality_dashboard = (-not [bool]$NoQualityDashboard)
  }

  try {
    return Save-RunArchive `
      -ArchivePath $archiveRunPath `
      -WorkspaceRoot $scriptRoot `
      -ArtifactPaths @($artifactPaths.ToArray()) `
      -Metadata $metadata
  }
  catch {
    Write-Warning "Could not archive run artifacts: $($_.Exception.Message)"
    return ""
  }
}
