<#
Local AI Engine

Owns the lightweight Ollama preflight check that catches missing models, stopped Ollama services, or broken local generation before the scraper spends time collecting articles.

The daily entry point remains daily_free_news.ps1; this file is dot-sourced by that
orchestrator so one-command report generation still works.
#>
# Verify Ollama is reachable, the requested model exists, and tiny generation works.
function Test-LocalAiPreflight {
  param(
    [string] $BaseUrl,
    [string] $ModelName,
    [int] $TimeoutSec
  )

  if ([string]::IsNullOrWhiteSpace($BaseUrl)) { $BaseUrl = "http://localhost:11434" }
  if ([string]::IsNullOrWhiteSpace($ModelName)) { throw "No Ollama model was provided for local-AI preflight." }

  $BaseUrl = $BaseUrl.TrimEnd("/")
  $requestTimeout = [Math]::Max(5, [Math]::Min($TimeoutSec, 20))

  try {
    $tags = Invoke-RestMethod -Uri "$BaseUrl/api/tags" -Method Get -TimeoutSec $requestTimeout
  }
  catch {
    throw "LOCAL AI PREFLIGHT FAILED: Ollama is not responding at $BaseUrl. Open Ollama or run 'ollama serve'. Details: $($_.Exception.Message)"
  }

  $modelNames = @(
    foreach ($model in @($tags.models)) {
      if ($model.PSObject.Properties["name"]) { [string]$model.name }
      if ($model.PSObject.Properties["model"]) { [string]$model.model }
    }
  ) | Where-Object { $_ } | Select-Object -Unique

  $requestedNames = @($ModelName)
  if ($ModelName -notmatch ":") { $requestedNames += "${ModelName}:latest" }

  $hasModel = $false
  foreach ($requestedName in $requestedNames) {
    if ($modelNames -contains $requestedName) {
      $hasModel = $true
      break
    }
  }

  if (-not $hasModel) {
    $available = if ($modelNames.Count -gt 0) { $modelNames -join ", " } else { "none" }
    throw "LOCAL AI PREFLIGHT FAILED: model '$ModelName' is not installed. Available models: $available. Try: ollama pull $ModelName"
  }

  $probeBody = @{
    model = $ModelName
    prompt = "Reply with OK."
    stream = $false
    options = @{
      temperature = 0
      num_predict = 8
      num_ctx = 1024
    }
  } | ConvertTo-Json -Depth 8

  try {
    $probe = Invoke-RestMethod `
      -Uri "$BaseUrl/api/generate" `
      -Method Post `
      -ContentType "application/json" `
      -Body $probeBody `
      -TimeoutSec $requestTimeout
  }
  catch {
    $message = [string]$_.Exception.Message
    try {
      if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $message = "$message $($_.ErrorDetails.Message)" }
    }
    catch { }
    throw "LOCAL AI PREFLIGHT FAILED: model '$ModelName' is installed, but a tiny generation request failed. Details: $message"
  }

  $responseText = ""
  if ($probe.PSObject.Properties["response"]) { $responseText = [string]$probe.response }
  if ([string]::IsNullOrWhiteSpace($responseText) -and $probe.PSObject.Properties["message"]) {
    $messageProperty = $probe.message.PSObject.Properties["content"]
    if ($messageProperty) { $responseText = [string]$messageProperty.Value }
  }
  if ([string]::IsNullOrWhiteSpace($responseText)) {
    throw "LOCAL AI PREFLIGHT FAILED: Ollama returned no text for the tiny generation request."
  }

  return [pscustomobject][ordered]@{
    ollama_url = $BaseUrl
    model = $ModelName
    model_available = $true
    tiny_generation = "success"
  }
}
