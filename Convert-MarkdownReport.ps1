<#
.SYNOPSIS
Converts an Ollama-formatted Markdown news report into a polished HTML/PDF report.

.EXAMPLE
.\Convert-MarkdownReport.ps1 `
  -InputPath ".\NewsReports\daily_news_report_2026-05-27.md"

.EXAMPLE
.\Convert-MarkdownReport.ps1

.EXAMPLE
.\Convert-MarkdownReport.ps1 -ReportDate "2026-05-27"
Implementation map:
- Resolve the markdown input and output filenames.
- Convert markdown headings, lists, tables, links, and emphasis into report HTML.
- Apply print-focused CSS and use Microsoft Edge headless mode for PDF export.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string]$InputPath,

    [string]$SourceDirectory,

    [datetime]$ReportDate = (Get-Date).Date,

    [string]$OutputDirectory,

    [ValidateSet("Html", "Pdf", "Both")]
    [string]$Format = "Both",

    [string]$OutputName,

    [string]$Title,

    [string]$EdgePath,

    [switch]$NoOpen
)

$ErrorActionPreference = "Stop"

$scriptRoot = $PSScriptRoot
if (-not $scriptRoot) {
    $scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}
if (-not $scriptRoot) {
    $scriptRoot = (Get-Location).Path
}

if (-not $SourceDirectory) {
    $SourceDirectory = Join-Path -Path $scriptRoot -ChildPath "NewsReports"
}

if (-not $OutputDirectory) {
    $OutputDirectory = Join-Path -Path $scriptRoot -ChildPath "Reports"
}

# Input resolution helpers find the requested Markdown report by explicit path, date, or newest file.
function Resolve-InputFile {
    param([string]$Path)

    $resolved = @(Resolve-Path -LiteralPath $Path -ErrorAction Stop)
    if ($resolved.Count -ne 1) {
        throw "InputPath must resolve to exactly one file."
    }
    $resolvedPath = $resolved[0].Path
    if (-not (Test-Path -LiteralPath $resolvedPath -PathType Leaf)) {
        throw "InputPath is not a file: $Path"
    }
    return $resolvedPath
}

function Resolve-ReportInput {
    param(
        [string]$Path,
        [string]$Directory,
        [datetime]$Date
    )

    if ($Path) {
        return Resolve-InputFile $Path
    }

    if (-not (Test-Path -LiteralPath $Directory -PathType Container)) {
        throw "SourceDirectory does not exist: $Directory"
    }

    $dateText = $Date.ToString("yyyy-MM-dd")
    $dailyReportPath = Join-Path -Path $Directory -ChildPath "daily_news_report_$dateText.md"
    if (Test-Path -LiteralPath $dailyReportPath -PathType Leaf) {
        return (Resolve-Path -LiteralPath $dailyReportPath).Path
    }

    $recentReports = Get-ChildItem -LiteralPath $Directory -Filter "daily_news_report_*.md" -File |
        Sort-Object LastWriteTime -Descending |
        Select-Object -First 5 -ExpandProperty Name

    $message = "Could not find today's markdown report: $dailyReportPath"
    if ($recentReports) {
        $message += "`nRecent reports in ${Directory}:`n- " + ($recentReports -join "`n- ")
    }
    throw $message
}

function Get-EdgePath {
    param([string]$PreferredPath)

    if ($PreferredPath) {
        if (Test-Path -LiteralPath $PreferredPath -PathType Leaf) {
            return (Resolve-Path -LiteralPath $PreferredPath).Path
        }
        throw "EdgePath was provided but does not exist: $PreferredPath"
    }

    $candidates = @(
        "C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        "C:\Program Files\Google\Chrome\Application\chrome.exe",
        "C:\Program Files (x86)\Google\Chrome\Application\chrome.exe"
    )

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }

    $command = Get-Command msedge -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    $command = Get-Command chrome -ErrorAction SilentlyContinue
    if ($command) {
        return $command.Source
    }

    return $null
}

function ConvertTo-FileUri {
    param([string]$Path)

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    return ([System.Uri]$fullPath).AbsoluteUri
}

# Text cleanup repairs common encoding artifacts before Markdown becomes HTML.
function Repair-CommonMojibake {
    param([string]$Text)

    $g = [string][char]0x0393
    $c = [string][char]0x00c7
    $a = [string][char]0x00e2
    $euro = [string][char]0x20ac

    $pairs = @(
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00d6; Replace = [string][char]0x2019 },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00ff; Replace = [string][char]0x2018 },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00a3; Replace = [string][char]0x201c },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00a5; Replace = [string][char]0x201d },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00f4; Replace = [string][char]0x2013 },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00f6; Replace = [string][char]0x2014 },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00aa; Replace = [string][char]0x2026 },
        [pscustomobject]@{ Find = $g + $c + [string][char]0x00f3; Replace = [string][char]0x2022 },
        [pscustomobject]@{ Find = $a + $euro + [string][char]0x2122; Replace = [string][char]0x2019 },
        [pscustomobject]@{ Find = $a + $euro + [string][char]0x0153; Replace = [string][char]0x201c },
        [pscustomobject]@{ Find = $a + $euro + [string][char]0x009d; Replace = [string][char]0x201d },
        [pscustomobject]@{ Find = $a + $euro + [string][char]0x201c; Replace = [string][char]0x2013 },
        [pscustomobject]@{ Find = $a + $euro + [string][char]0x009d; Replace = [string][char]0x201d },
        [pscustomobject]@{ Find = $a + $euro + [string][char]0x00a6; Replace = [string][char]0x2026 },
        [pscustomobject]@{ Find = [string][char]0x00c2 + [string][char]0x00a0; Replace = " " }
    )

    $fixed = $Text
    foreach ($pair in $pairs) {
        $fixed = $fixed.Replace($pair.Find, $pair.Replace)
    }
    return $fixed
}

# Markdown conversion helpers cover the subset of Markdown used by generated reports.
function Convert-InlineMarkdown {
    param([string]$Text)

    $links = @{}
    $linkIndex = 0
    $work = [regex]::Replace(
        $Text,
        '\[([^\]]+)\]\(([^)\s]+)\)',
        {
            param($match)
            $key = "@@LINK$linkIndex@@"
            $linkIndex++
            $label = [System.Net.WebUtility]::HtmlEncode($match.Groups[1].Value)
            $href = [System.Net.WebUtility]::HtmlEncode($match.Groups[2].Value)
            $links[$key] = "<a href=""$href"">$label</a>"
            return $key
        }
    )

    $work = [System.Net.WebUtility]::HtmlEncode($work)

    $work = [regex]::Replace(
        $work,
        '(https?://[^\s<]+)',
        {
            param($match)
            $url = $match.Value
            $suffix = ""
            while ($url -match '[\.,;\)\]]$') {
                $suffix = $url.Substring($url.Length - 1) + $suffix
                $url = $url.Substring(0, $url.Length - 1)
            }
            return "<a href=""$url"">$url</a>$suffix"
        }
    )

    $work = [regex]::Replace($work, '`([^`]+)`', '<code>$1</code>')
    $work = [regex]::Replace($work, '\*\*([^*]+)\*\*', '<strong>$1</strong>')
    $work = [regex]::Replace($work, '(?<!\*)\*([^*]+)\*(?!\*)', '<em>$1</em>')

    foreach ($key in $links.Keys) {
        $work = $work.Replace($key, $links[$key])
    }

    return $work
}

function Remove-MarkdownMarks {
    param([string]$Text)

    $clean = $Text.Trim()
    $clean = [regex]::Replace($clean, '^\s*#+\s*', "")
    $clean = [regex]::Replace($clean, '\*\*([^*]+)\*\*', '$1')
    $clean = [regex]::Replace($clean, '\*([^*]+)\*', '$1')
    return $clean.Trim()
}

function Get-ReportTitle {
    param(
        [string]$Markdown,
        [string]$Fallback
    )

    foreach ($line in ($Markdown -split "`r?`n")) {
        $trimmed = $line.Trim()
        if (-not $trimmed) {
            continue
        }
        if ($trimmed -match '^\s*#\s+(.+)$') {
            return (Remove-MarkdownMarks $matches[1])
        }
        if ($trimmed -match '^\*\*(.+)\*\*$') {
            return (Remove-MarkdownMarks $matches[1])
        }
        if ($trimmed -notmatch '^---+$') {
            return (Remove-MarkdownMarks $trimmed)
        }
    }

    return $Fallback
}

function Test-TableSeparator {
    param([string]$Line)

    return ($Line.Trim() -match '^\|?\s*:?-{3,}:?\s*(\|\s*:?-{3,}:?\s*)+\|?\s*$')
}

function Split-MarkdownTableRow {
    param([string]$Line)

    $trimmed = $Line.Trim()
    if ($trimmed.StartsWith("|")) {
        $trimmed = $trimmed.Substring(1)
    }
    if ($trimmed.EndsWith("|")) {
        $trimmed = $trimmed.Substring(0, $trimmed.Length - 1)
    }
    return $trimmed -split '\s*\|\s*'
}

function Convert-MarkdownToHtml {
    param([string]$Markdown)

    $lines = @($Markdown -split "`r?`n")
    $html = New-Object System.Collections.Generic.List[string]
    $paragraph = New-Object System.Collections.Generic.List[string]
    $inFence = $false
    $fenceLines = New-Object System.Collections.Generic.List[string]
    $listType = $null
    $seenTitle = $false

    function Flush-Paragraph {
        if ($paragraph.Count -gt 0) {
            $text = ($paragraph -join " ").Trim()
            if ($text) {
                $html.Add("<p>$(Convert-InlineMarkdown $text)</p>")
            }
            $paragraph.Clear()
        }
    }

    function Close-List {
        if ($listType) {
            $html.Add("</$listType>")
            Set-Variable -Name listType -Value $null -Scope 1
        }
    }

    for ($i = 0; $i -lt $lines.Count; $i++) {
        $line = $lines[$i]
        $trimmed = $line.Trim()

        if ($trimmed -match '^```') {
            if ($inFence) {
                $html.Add("<pre><code>$([System.Net.WebUtility]::HtmlEncode(($fenceLines -join "`n")))</code></pre>")
                $fenceLines.Clear()
                $inFence = $false
            }
            else {
                Flush-Paragraph
                Close-List
                $inFence = $true
            }
            continue
        }

        if ($inFence) {
            $fenceLines.Add($line)
            continue
        }

        if (-not $trimmed) {
            Flush-Paragraph
            Close-List
            continue
        }

        if (($i + 1) -lt $lines.Count -and $trimmed -match '^\|?.+\|.+$' -and (Test-TableSeparator $lines[$i + 1])) {
            Flush-Paragraph
            Close-List

            $headers = Split-MarkdownTableRow $line
            $i += 2
            $html.Add("<table>")
            $html.Add("<thead><tr>")
            foreach ($header in $headers) {
                $html.Add("<th>$(Convert-InlineMarkdown $header)</th>")
            }
            $html.Add("</tr></thead>")
            $html.Add("<tbody>")
            while ($i -lt $lines.Count -and $lines[$i].Trim() -match '^\|?.+\|.+$') {
                $cells = Split-MarkdownTableRow $lines[$i]
                $html.Add("<tr>")
                foreach ($cell in $cells) {
                    $html.Add("<td>$(Convert-InlineMarkdown $cell)</td>")
                }
                $html.Add("</tr>")
                $i++
            }
            $i--
            $html.Add("</tbody></table>")
            continue
        }

        if ($trimmed -match '^-{3,}$') {
            Flush-Paragraph
            Close-List
            $html.Add("<hr>")
            continue
        }

        if ($trimmed -match '^(#{1,6})\s+(.+?)\s*#*\s*$') {
            Flush-Paragraph
            Close-List
            $level = $matches[1].Length
            $headingText = $matches[2]

            if ($level -eq 1 -and -not $seenTitle) {
                $tag = "h1"
                $seenTitle = $true
            }
            elseif ($level -le 3) {
                $tag = "h2"
            }
            elseif ($level -eq 4) {
                $tag = "h3"
            }
            else {
                $tag = "h4"
            }

            $html.Add("<$tag>$(Convert-InlineMarkdown $headingText)</$tag>")
            continue
        }

        if (-not $seenTitle -and $trimmed -match '^\*\*(.+)\*\*$') {
            Flush-Paragraph
            Close-List
            $seenTitle = $true
            $html.Add("<h1>$(Convert-InlineMarkdown $matches[1])</h1>")
            continue
        }

        if ($line -match '^(\s*)[-*+]\s+(.+)$') {
            Flush-Paragraph
            if ($listType -ne "ul") {
                Close-List
                $listType = "ul"
                $html.Add("<ul>")
            }
            $depth = [Math]::Min([Math]::Floor($matches[1].Length / 4) + 1, 4)
            $html.Add("<li class=""depth-$depth"">$(Convert-InlineMarkdown $matches[2])</li>")
            continue
        }

        if ($line -match '^(\s*)\d+\.\s+(.+)$') {
            Flush-Paragraph
            if ($listType -ne "ol") {
                Close-List
                $listType = "ol"
                $html.Add("<ol>")
            }
            $depth = [Math]::Min([Math]::Floor($matches[1].Length / 4) + 1, 4)
            $html.Add("<li class=""depth-$depth"">$(Convert-InlineMarkdown $matches[2])</li>")
            continue
        }

        Close-List
        $paragraph.Add($trimmed)
    }

    Flush-Paragraph
    Close-List

    if ($inFence) {
        $html.Add("<pre><code>$([System.Net.WebUtility]::HtmlEncode(($fenceLines -join "`n")))</code></pre>")
    }

    return ($html -join "`n")
}

# Report CSS controls PDF readability, table wrapping, pagination, and print layout.
function Get-ReportCss {
    return @"
@page {
  size: Letter;
  margin: 0.72in 0.82in;
}

* {
  box-sizing: border-box;
}

html {
  background: #e9e9e9;
}

body {
  margin: 0;
  color: #111;
  font-family: Arial, Helvetica, sans-serif;
  font-size: 12px;
  line-height: 1.55;
}

.report {
  max-width: 816px;
  min-height: 1056px;
  margin: 28px auto;
  padding: 0.72in 0.82in;
  background: #fff;
  box-shadow: 0 8px 28px rgba(0, 0, 0, 0.14);
}

h1,
h2,
h3,
h4 {
  color: #050505;
  line-height: 1.2;
  page-break-after: avoid;
}

h1 {
  margin: 0 0 26px;
  font-size: 24px;
  font-weight: 700;
}

h2 {
  margin: 30px 0 10px;
  padding-top: 4px;
  font-size: 18px;
  font-weight: 700;
}

h2 + p,
h3 + p {
  margin-top: 0;
}

h3 {
  margin: 20px 0 8px;
  font-size: 14px;
  font-weight: 700;
}

h4 {
  margin: 16px 0 6px;
  font-size: 12.5px;
  font-weight: 700;
}

p {
  margin: 0 0 12px;
}

hr {
  height: 1px;
  margin: 22px 0;
  border: 0;
  background: #b8b8b8;
}

ul,
ol {
  margin: 8px 0 14px;
  padding-left: 22px;
}

li {
  margin: 4px 0;
  break-inside: avoid;
}

li.depth-2 {
  margin-left: 18px;
}

li.depth-3 {
  margin-left: 36px;
}

li.depth-4 {
  margin-left: 54px;
}

strong {
  font-weight: 700;
}

a {
  color: #164f86;
  text-decoration: none;
  word-break: break-word;
}

table {
  width: 100%;
  margin: 14px 0 18px;
  border-collapse: collapse;
  font-size: 11.5px;
  page-break-inside: avoid;
}

th,
td {
  padding: 7px 10px;
  text-align: left;
  vertical-align: top;
  border-bottom: 1px solid #bdbdbd;
}

th {
  border-bottom: 1.5px solid #111;
  font-weight: 700;
}

pre {
  margin: 12px 0 16px;
  padding: 12px;
  overflow-wrap: anywhere;
  white-space: pre-wrap;
  border: 1px solid #d0d0d0;
  background: #f7f7f7;
  font-size: 11px;
}

code {
  font-family: Consolas, "Courier New", monospace;
  font-size: 0.95em;
}

@media print {
  html {
    background: #fff;
  }

  body {
    -webkit-print-color-adjust: exact;
    print-color-adjust: exact;
  }

  .report {
    min-height: auto;
    margin: 0;
    padding: 0;
    box-shadow: none;
    max-width: none;
  }
}
"@
}

function New-ReportHtml {
    param(
        [string]$BodyHtml,
        [string]$DocumentTitle
    )

    $encodedTitle = [System.Net.WebUtility]::HtmlEncode($DocumentTitle)
    $css = Get-ReportCss

    return @"
<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>$encodedTitle</title>
  <style>
$css
  </style>
</head>
<body>
  <main class="report">
$BodyHtml
  </main>
</body>
</html>
"@
}

# PDF export uses headless Microsoft Edge so no extra PDF dependency is required.
function Export-PdfWithEdge {
    param(
        [string]$HtmlPath,
        [string]$PdfPath,
        [string]$BrowserPath
    )

    if (-not $BrowserPath) {
        throw "Microsoft Edge or Google Chrome was not found. Re-run with -Format Html, or pass -EdgePath."
    }

    $profileRoot = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath "MarkdownReportProfiles"
    if (-not (Test-Path -LiteralPath $profileRoot)) {
        New-Item -ItemType Directory -Path $profileRoot | Out-Null
    }
    $profilePath = Join-Path -Path $profileRoot -ChildPath ([guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $profilePath | Out-Null

    $arguments = @(
        "--headless=new",
        "--disable-gpu",
        "--no-sandbox",
        "--no-first-run",
        "--no-default-browser-check",
        "--disable-background-networking",
        "--disable-breakpad",
        "--disable-component-update",
        "--disable-crashpad",
        "--disable-crash-reporter",
        "--disable-features=Crashpad",
        "--disable-sync",
        "--no-pdf-header-footer",
        "--print-to-pdf-no-header",
        "--user-data-dir=$profilePath",
        "--print-to-pdf=$PdfPath",
        "--virtual-time-budget=1000",
        (ConvertTo-FileUri $HtmlPath)
    )

    try {
        & $BrowserPath @arguments | Out-Host
    }
    finally {
        if (Test-Path -LiteralPath $profilePath) {
            Remove-Item -LiteralPath $profilePath -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if (-not (Test-Path -LiteralPath $PdfPath -PathType Leaf)) {
        throw "PDF export failed. HTML was created at: $HtmlPath"
    }
}

function Open-ReportPdf {
    param([string]$PdfPath)

    try {
        Start-Process -FilePath $PdfPath | Out-Null
    }
    catch {
        Write-Warning "PDF was created but could not be opened automatically: $($_.Exception.Message)"
    }
}

# Main execution: resolve input, render HTML, optionally export PDF, and open the final artifact.
$inputFile = Resolve-ReportInput -Path $InputPath -Directory $SourceDirectory -Date $ReportDate
$inputItem = Get-Item -LiteralPath $inputFile

if (-not (Test-Path -LiteralPath $OutputDirectory)) {
    New-Item -ItemType Directory -Path $OutputDirectory | Out-Null
}

$outputDirectoryFull = (Resolve-Path -LiteralPath $OutputDirectory).Path

if (-not $OutputName) {
    $OutputName = [System.IO.Path]::GetFileNameWithoutExtension($inputItem.Name)
}

$safeOutputName = [regex]::Replace($OutputName, '[<>:"/\\|?*]', "_")
$htmlPath = Join-Path -Path $outputDirectoryFull -ChildPath "$safeOutputName.html"
$pdfPath = Join-Path -Path $outputDirectoryFull -ChildPath "$safeOutputName.pdf"

if (Test-Path -LiteralPath $htmlPath -PathType Leaf) {
    Remove-Item -LiteralPath $htmlPath -Force
}
if (($Format -eq "Pdf" -or $Format -eq "Both") -and (Test-Path -LiteralPath $pdfPath -PathType Leaf)) {
    Remove-Item -LiteralPath $pdfPath -Force
}

$markdown = Get-Content -LiteralPath $inputFile -Raw -Encoding UTF8
$markdown = Repair-CommonMojibake $markdown

if (-not $Title) {
    $Title = Get-ReportTitle -Markdown $markdown -Fallback $safeOutputName
}

$bodyHtml = Convert-MarkdownToHtml $markdown
$reportHtml = New-ReportHtml -BodyHtml $bodyHtml -DocumentTitle $Title
Set-Content -LiteralPath $htmlPath -Value $reportHtml -Encoding UTF8

$createdPdf = $false
if ($Format -eq "Pdf" -or $Format -eq "Both") {
    $browserPath = Get-EdgePath -PreferredPath $EdgePath
    Export-PdfWithEdge -HtmlPath $htmlPath -PdfPath $pdfPath -BrowserPath $browserPath
    $createdPdf = $true
}

Write-Host "Report HTML: $htmlPath"
if ($createdPdf) {
    Write-Host "Report PDF:  $pdfPath"
    if (-not $NoOpen) {
        Open-ReportPdf -PdfPath $pdfPath
    }
}
