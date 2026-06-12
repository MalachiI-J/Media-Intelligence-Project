<#
Generic homepage/link scraper used by the daily pipeline and single-site tool.

It downloads one or more pages, extracts links and optional custom fields, then
exports a lightweight CSV/JSON list that article_fetcher.ps1 can enrich with
full article text.
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [string[]] $Url = @(),

    [string] $InputFile,
    [string] $OutputPath,

    [ValidateSet("Auto", "Json", "Csv")]
    [string] $Format = "Auto",

    [string] $ItemPattern,
    [string[]] $Field = @(),

    [double] $Delay = 1,
    [int] $TimeoutSec = 20,
    [string] $UserAgent = "Mozilla/5.0 (compatible; SimplePowerShellScraper/1.0)"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Text and field helpers normalize HTML fragments into compact readable values.
function ConvertTo-PlainText {
    param([AllowNull()][string] $Html)

    if ([string]::IsNullOrWhiteSpace($Html)) {
        return ""
    }

    $withoutScripts = [regex]::Replace($Html, "(?is)<(script|style)\b.*?</\1>", " ")
    $withoutTags = [regex]::Replace($withoutScripts, "(?is)<[^>]+>", " ")
    $decoded = [System.Net.WebUtility]::HtmlDecode($withoutTags)

    return [regex]::Replace($decoded, "\s+", " ").Trim()
}

function Get-FirstCapture {
    param(
        [string] $Text,
        [string] $Pattern
    )

    $match = [regex]::Match($Text, $Pattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    if (-not $match.Success) {
        return ""
    }

    if ($match.Groups.Count -gt 1) {
        return ConvertTo-PlainText $match.Groups[1].Value
    }

    return ConvertTo-PlainText $match.Value
}

function ConvertFrom-FieldSpec {
    param([string] $Spec)

    if ($Spec -notmatch "^([^=]+)=(.+)$") {
        throw "Invalid field '$Spec'. Use name=regex, where the first capture group becomes the value."
    }

    $name = $Matches[1].Trim()
    $pattern = $Matches[2].Trim()

    if ([string]::IsNullOrWhiteSpace($name) -or [string]::IsNullOrWhiteSpace($pattern)) {
        throw "Invalid field '$Spec'. Field names and regex patterns cannot be empty."
    }

    [pscustomobject]@{
        Name = $name
        Pattern = $pattern
    }
}

# Input URL helpers support direct URLs or files containing URL lists.
function Get-InputUrls {
    param(
        [string[]] $DirectUrls,
        [string] $Path
    )

    $allUrls = New-Object System.Collections.Generic.List[string]

    foreach ($directUrl in $DirectUrls) {
        if (-not [string]::IsNullOrWhiteSpace($directUrl)) {
            $allUrls.Add($directUrl.Trim())
        }
    }

    if ($Path) {
        Get-Content -Path $Path | ForEach-Object {
            $line = $_.Trim()
            if ($line -and -not $line.StartsWith("#")) {
                $allUrls.Add($line)
            }
        }
    }

    $uniqueUrls = $allUrls | Select-Object -Unique
    if (-not $uniqueUrls) {
        throw "Provide at least one URL or pass -InputFile."
    }

    return @($uniqueUrls)
}

# Link resolution turns relative homepage URLs into absolute article URLs.
function Resolve-Link {
    param(
        [string] $BaseUrl,
        [string] $Href
    )

    if ([string]::IsNullOrWhiteSpace($Href)) {
        return ""
    }

    try {
        return ([System.Uri]::new([System.Uri]::new($BaseUrl), $Href)).AbsoluteUri
    }
    catch {
        return $Href
    }
}

# HTTP wrapper centralizes timeout, user-agent, and basic download failures.
function Invoke-HttpGetContent {
    param(
        [string] $Url,
        [int] $Timeout,
        [string] $Agent
    )

    $curlError = ""

    if (Get-Command curl.exe -ErrorAction SilentlyContinue) {
        $previousErrorActionPreference = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        try {
            $curlOutput = & curl.exe `
                --silent `
                --show-error `
                --location `
                --noproxy "*" `
                --max-time $Timeout `
                --user-agent $Agent `
                --header "Accept: text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8" `
                --header "Accept-Language: en-US,en;q=0.9" `
                $Url 2>&1
        }
        finally {
            $ErrorActionPreference = $previousErrorActionPreference
        }

        if ($LASTEXITCODE -eq 0) {
            return ($curlOutput -join "`n")
        }

        $curlError = "curl failed with exit code ${LASTEXITCODE}: $($curlOutput -join ' ')"
    }

    try {
        $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec $Timeout -Headers @{
            "User-Agent" = $Agent
        }

        return [string]$response.Content
    }
    catch {
        if ($curlError) {
            throw "$curlError; Invoke-WebRequest failed: $($_.Exception.Message)"
        }

        throw
    }
}

function Get-DefaultRow {
    param(
        [string] $PageUrl,
        [string] $Html
    )

    $title = Get-FirstCapture -Text $Html -Pattern "<title\b[^>]*>(.*?)</title>"
    $headingMatches = [regex]::Matches($Html, "<h[12]\b[^>]*>(.*?)</h[12]>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    $headings = @(
        foreach ($headingMatch in $headingMatches) {
            ConvertTo-PlainText $headingMatch.Groups[1].Value
        }
    ) | Where-Object { $_ }

    $linkMatches = [regex]::Matches($Html, "<a\b[^>]*?href\s*=\s*[""']?(?<href>[^""'\s>]+)[""']?[^>]*>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    $links = @(
        foreach ($linkMatch in $linkMatches) {
            Resolve-Link -BaseUrl $PageUrl -Href $linkMatch.Groups["href"].Value
        }
    ) | Where-Object { $_ } | Select-Object -Unique

    [pscustomobject][ordered]@{
        url = $PageUrl
        title = $title
        headings = ($headings -join " | ")
        links = ($links -join " | ")
    }
}

function Get-CustomRows {
    param(
        [string] $PageUrl,
        [string] $Html,
        [string] $RepeatPattern,
        [object[]] $FieldSpecs
    )

    if ($RepeatPattern) {
        $items = [regex]::Matches($Html, $RepeatPattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    }
    else {
        $items = @([regex]::Match($Html, ".*", [System.Text.RegularExpressions.RegexOptions] "Singleline"))
    }

    $rows = New-Object System.Collections.Generic.List[object]
    $index = 1

    foreach ($item in $items) {
        $source = if ($item.Groups.Count -gt 1) { $item.Groups[1].Value } else { $item.Value }
        $row = [ordered]@{
            source_url = $PageUrl
            item_index = $index
        }

        foreach ($fieldSpec in $FieldSpecs) {
            $row[$fieldSpec.Name] = Get-FirstCapture -Text $source -Pattern $fieldSpec.Pattern
        }

        $rows.Add([pscustomobject]$row)
        $index++
    }

    return $rows
}

function Get-OutputFormat {
    param(
        [string] $RequestedFormat,
        [string] $Path
    )

    if ($RequestedFormat -ne "Auto") {
        return $RequestedFormat
    }

    if ($Path -and [System.IO.Path]::GetExtension($Path).ToLowerInvariant() -eq ".csv") {
        return "Csv"
    }

    return "Json"
}

# Main execution: scrape each page, collect default/custom rows, and export the requested format.
$urls = @(Get-InputUrls -DirectUrls $Url -Path $InputFile)
$fieldSpecs = @($Field | ForEach-Object { ConvertFrom-FieldSpec $_ })
$rows = New-Object System.Collections.Generic.List[object]

for ($i = 0; $i -lt $urls.Count; $i++) {
    if ($i -gt 0 -and $Delay -gt 0) {
        Start-Sleep -Seconds $Delay
    }

    $pageUrl = $urls[$i]
    Write-Information "Scraping $pageUrl" -InformationAction Continue

    $html = Invoke-HttpGetContent -Url $pageUrl -Timeout $TimeoutSec -Agent $UserAgent

    if ($fieldSpecs.Count -gt 0) {
        Get-CustomRows -PageUrl $pageUrl -Html $html -RepeatPattern $ItemPattern -FieldSpecs $fieldSpecs |
            ForEach-Object { $rows.Add($_) }
    }
    else {
        $rows.Add((Get-DefaultRow -PageUrl $pageUrl -Html $html))
    }
}

$outputFormat = Get-OutputFormat -RequestedFormat $Format -Path $OutputPath

if ($outputFormat -eq "Csv") {
    if ($OutputPath) {
        $rows | Export-Csv -Path $OutputPath -NoTypeInformation -Encoding UTF8
    }
    else {
        $rows | ConvertTo-Csv -NoTypeInformation
    }
}
else {
    $json = ConvertTo-Json -InputObject @($rows.ToArray()) -Depth 10
    if ($OutputPath) {
        Set-Content -Path $OutputPath -Value $json -Encoding UTF8
    }
    else {
        $json
    }
}
