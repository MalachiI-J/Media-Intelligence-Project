<#
Fetches article pages discovered by scraper.ps1 and enriches them with text,
metadata, canonical URLs, access status, source role, and content weighting.

This stage decides whether a record is full-text grounding, metadata-only,
blocked, or failed, which later controls how much the record can influence the
report.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string[]] $InputPath,

    [string] $OutputPath,

    [ValidateSet("Auto", "Csv", "Json")]
    [string] $Format = "Auto",

    [string[]] # Main execution: collect candidate article URLs, fetch each page, classify access status, and export enriched rows.
$LinkColumns = @("link", "url", "links"),
    [int] $MaxArticles = 30,
    [int] $MaxArticleChars = 15000,
    [int] $TimeoutSec = 12,
    [double] $Delay = 1,
    [int] $MinArticleChars = 1000,
    [switch] $SkipLowQuality,

    [switch] $IncludeVideos,
    [string[]] $IncludePattern = @(),
    [string[]] $ExcludePattern = @(),
    [string] $UserAgent = "Mozilla/5.0 (compatible; SimplePowerShellScraper/1.0)"
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Boilerplate patterns strip navigation, author bios, subscription text, and site chrome from fetched pages.
$boilerplatePatterns = @(
    "fox news channel offers",
    "fox news media",
    "jennifer jett is the asia digital editor",
    "is the asia digital editor for nbc news",
    "is a breaking news reporter for nbc news",
    "platforms editor for nbc news",
    "click here to get the fox news app",
    "download the fox news app",
    "subscribe to",
    "sign up for .*newsletter",
    "cookie policy",
    "how can i change my bbc cookie settings",
    "bbc cookie settings",
    "manage privacy settings",
    "your privacy choices",
    "privacy policy",
    "privacy notice",
    "terms of use",
    "terms and conditions",
    "all rights reserved",
    "advertisement",
    "sponsored content",
    "affiliate commission",
    "this material may not be published",
    "skip to content",
    "skip to main content",
    "follow us on",
    "breaking news alerts",
    "create an account",
    "sign in to your account",
    "subscribe now",
    "subscription offer",
    "publisher description",
    "is not responsible for the content of external sites",
    "\blog\s*in\b",
    "\blogin\b",
    "enable javascript",
    "please enable cookies",
    "accept additional cookies",
    "reject additional cookies"
)

function ConvertTo-PlainText {
    param([AllowNull()][string] $Html)

    if ([string]::IsNullOrWhiteSpace($Html)) {
        return ""
    }

    $withoutScripts = [regex]::Replace($Html, "(?is)<(script|style|noscript|svg)\b.*?</\1>", " ")
    $withoutTags = [regex]::Replace($withoutScripts, "(?is)<[^>]+>", " ")
    $decoded = [System.Net.WebUtility]::HtmlDecode($withoutTags)

    return [regex]::Replace($decoded, "\s+", " ").Trim()
}

function Test-BoilerplateText {
    param([AllowNull()][string] $Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return $false
    }

    foreach ($pattern in $boilerplatePatterns) {
        if ($Text -match "(?i)$pattern") {
            return $true
        }
    }

    return $false
}

function Clean-ExtractedText {
    param([AllowNull()][string] $Text)

    if ([string]::IsNullOrWhiteSpace($Text)) {
        return ""
    }

    $normalized = $Text.Trim() -replace "`r`n", "`n" -replace "`r", "`n"
    if (Test-BoilerplateText -Text $normalized) {
        $parts = New-Object System.Collections.Generic.List[string]
        foreach ($part in @($normalized -split "(`n\s*){2,}")) {
            $cleanPart = [regex]::Replace($part, "\s+", " ").Trim()
            if ($cleanPart -and -not (Test-BoilerplateText -Text $cleanPart)) {
                $parts.Add($cleanPart)
            }
        }

        return ($parts -join "`n`n").Trim()
    }

    return ([regex]::Replace($normalized, "[ \t]+", " ")).Trim()
}

# Input helpers accept CSV or JSON from scraper/news sources and normalize records for fetching.
function Import-InputData {
    param([string[]] $Paths)

    $records = New-Object System.Collections.Generic.List[object]

    foreach ($path in $Paths) {
        foreach ($resolvedPath in Resolve-Path -Path $path) {
            $filePath = $resolvedPath.Path
            $extension = [System.IO.Path]::GetExtension($filePath).ToLowerInvariant()

            if ($extension -eq ".csv") {
                foreach ($record in Import-Csv -LiteralPath $filePath) {
                    $records.Add($record)
                }
            }
            elseif ($extension -eq ".json") {
                $content = Get-Content -LiteralPath $filePath -Raw
                if (-not [string]::IsNullOrWhiteSpace($content)) {
                    foreach ($record in @($content | ConvertFrom-Json)) {
                        $records.Add($record)
                    }
                }
            }
            else {
                foreach ($line in Get-Content -LiteralPath $filePath) {
                    if (-not [string]::IsNullOrWhiteSpace($line)) {
                        $records.Add([pscustomobject][ordered]@{
                            source_file = $filePath
                            link = $line.Trim()
                        })
                    }
                }
            }
        }
    }

    return $records
}

function Get-RecordValue {
    param(
        [object] $Record,
        [string] $ColumnName
    )

    $property = $Record.PSObject.Properties[$ColumnName]
    if ($null -eq $property -or $null -eq $property.Value) {
        return ""
    }

    return ([string]$property.Value).Trim()
}

function Get-UrlMatches {
    param([string] $Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return @()
    }

    $decoded = [System.Net.WebUtility]::HtmlDecode($Value).Replace("\u0026", "&")
    return @(
        foreach ($match in [regex]::Matches($decoded, "https?://[^\s|""'<>]+")) {
            $url = $match.Value.TrimEnd([char[]]".,;)")
            try {
                $builder = [System.UriBuilder]::new($url)
                $builder.Fragment = ""
                $builder.Uri.AbsoluteUri
            }
            catch {
                $url
            }
        }
    )
}

function Test-PatternMatch {
    param(
        [string] $Text,
        [string[]] $Patterns
    )

    foreach ($pattern in $Patterns) {
        if ($Text -match $pattern) {
            return $true
        }
    }

    return $false
}

# URL filters avoid videos, indexes, low-value sections, and non-article pages before HTTP fetches.
function Test-ArticleUrl {
    param(
        [string] $Url,
        [switch] $AllowVideos,
        [string[]] $IncludePatterns,
        [string[]] $ExcludePatterns
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $false
    }

    if (Test-PatternMatch -Text $Url -Patterns $ExcludePatterns) {
        return $false
    }

    if ($IncludePatterns.Count -gt 0) {
        return (Test-PatternMatch -Text $Url -Patterns $IncludePatterns)
    }

    try {
        $uri = [System.Uri]::new($Url)
    }
    catch {
        return $false
    }

    if ($uri.Scheme -notin @("http", "https")) {
        return $false
    }

    $uriHost = $uri.Host.ToLowerInvariant()
    $path = [System.Net.WebUtility]::UrlDecode($uri.AbsolutePath)
    $segments = @($path.Split("/") | Where-Object { $_ })

    if ($uriHost -match "(facebook|instagram|twitter|x|youtube|google|apple|onelink|iheart|spotify|radio)\.") {
        return $false
    }

    if ($uriHost -match "(^|\.)shopping\.yahoo\.com$|(^|\.)yahoo\.com$") {
        return $false
    }

    if ($uriHost -eq "finance.yahoo.com" -and $path -notmatch "(?i)^/news/") {
        return $false
    }

    if ($path -match "(?i)\.(jpg|jpeg|png|gif|webp|svg|pdf|mp4|mov|m3u8)$") {
        return $false
    }

    if ($path -match "(?i)(/live-news/|/vrtc/|/404/|/weather/video/|/shopping/|/gift-ideas/|/lifestyle/|/wellness/|/entertainment/|/sports/|/sport/|/football/|/soccer/|/film/|/music/|/culture/|/life-and-style/|/travel/|/food/|/food-drink/|/celebrity/|/deals/|/coupons/)") {
        return $false
    }

    if (-not $AllowVideos -and $path -match "(?i)(/video/|/videos/|/watch)") {
        return $false
    }

    if ($path -match "(?i)/(terms|privacy|cookies|cookie-settings|login|account|subscription|newsletters|about|contact|accessibility|careers|help|profiles|weather|games|audio|podcasts|category|shows|apps-products|fnctv|person|story)(/|$)") {
        return $false
    }

    if ($path -match "(?i)/article/|/\d{4}/\d{2}/\d{2}/") {
        return $true
    }

    if ($uriHost -match "(^|\.)cnn\.com$|(^|\.)apnews\.com$") {
        return $false
    }

    if ($segments.Count -ge 2) {
        $lastSegment = $segments[$segments.Count - 1]
        $slugSeparatorCount = [regex]::Matches($lastSegment, "[-_]").Count
        if ($lastSegment.Length -ge 20 -and $slugSeparatorCount -ge 3) {
            return $true
        }
    }

    return $false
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

function Get-MetaContent {
    param(
        [string] $Html,
        [string[]] $Names
    )

    foreach ($name in $Names) {
        $escaped = [regex]::Escape($name)
        $pattern = "<meta\b(?=[^>]*(?:name|property|itemprop)\s*=\s*[""']$escaped[""'])(?=[^>]*content\s*=\s*[""']([^""']+)[""'])[^>]*>"
        $match = [regex]::Match($Html, $pattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
        if ($match.Success) {
            return [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value).Trim()
        }
    }

    return ""
}

function Get-ItempropValue {
    param(
        [string] $Html,
        [string[]] $Names
    )

    foreach ($name in $Names) {
        $escaped = [regex]::Escape($name)
        $attributePattern = "<[^>]+\bitemprop\s*=\s*[""']$escaped[""'][^>]*(?:content|datetime)\s*=\s*[""']([^""']+)[""'][^>]*>"
        $attributeMatch = [regex]::Match($Html, $attributePattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
        if ($attributeMatch.Success) {
            return [System.Net.WebUtility]::HtmlDecode($attributeMatch.Groups[1].Value).Trim()
        }

        $innerTextPattern = "<[^>]+\bitemprop\s*=\s*[""']$escaped[""'][^>]*>(.*?)</[^>]+>"
        $innerTextMatch = [regex]::Match($Html, $innerTextPattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
        if ($innerTextMatch.Success) {
            $value = ConvertTo-PlainText $innerTextMatch.Groups[1].Value
            if ($value) {
                return $value
            }
        }
    }

    return ""
}

function Test-FinancialTimesUrl {
    param(
        [string] $Url,
        [string] $SourceName
    )

    $combined = (($Url, $SourceName) | Where-Object { $_ }) -join " "
    return ($combined -match "(?i)(^|//|\.|/)ft\.com\b|www\.ft\.com|financial-times|financial times")
}

function Test-MetadataSignalSource {
    param(
        [string] $Url,
        [string] $SourceName
    )

    $combined = (($Url, $SourceName) | Where-Object { $_ }) -join " "
    return ($combined -match "(?i)(financial times|financial-times|(^|//|\.|/)ft\.com\b|bloomberg|wall street journal|\bwsj\b|(^|//|\.|/)wsj\.com\b|yahoo finance|finance\.yahoo\.com|axios)")
}

function Test-IsFinancialTimesUrl {
    param([string] $Url)

    return (Test-FinancialTimesUrl -Url $Url -SourceName "")
}

function Test-ReutersSource {
    param(
        [string] $Url,
        [string] $SourceName
    )

    $combined = (($Url, $SourceName) | Where-Object { $_ }) -join " "
    return ($combined -match "(?i)reuters")
}

function Test-PrimaryGroundingSource {
    param(
        [string] $Url,
        [string] $SourceName
    )

    $combined = (($Url, $SourceName) | Where-Object { $_ }) -join " "
    return ($combined -match "(?i)(reuters|associated press|ap news|\bapnews\.com\b)")
}

function Get-DefaultSourceCategory {
    param(
        [string] $Url,
        [string] $SourceName
    )

    $combined = (($Url, $SourceName) | Where-Object { $_ }) -join " "
    if ($combined -match "(?i)(reuters|associated press|ap news|\bapnews\.com\b)") { return "primary_grounding" }
    if ($combined -match "(?i)(cnn|fox news|nbc)") { return "us_mainstream" }
    if ($combined -match "(?i)(bbc|al jazeera|deutsche welle|\bdw\.com\b|france24|guardian)") { return "international_geopolitical" }
    if ($combined -match "(?i)(cnbc|yahoo finance|finance\.yahoo\.com|financial times|ft\.com|bloomberg|wall street journal|wsj)") { return "financial_economic" }
    if ($combined -match "(?i)(politico|axios)") { return "policy_signal" }

    return ""
}

function Get-BoolRecordValue {
    param(
        [object] $Record,
        [string] $ColumnName,
        [bool] $Default
    )

    $value = Get-RecordValue -Record $Record -ColumnName $ColumnName
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }
    if ($value -match "(?i)^(true|1|yes)$") {
        return $true
    }
    if ($value -match "(?i)^(false|0|no)$") {
        return $false
    }

    return $Default
}

function Get-DoubleRecordValue {
    param(
        [object] $Record,
        [string] $ColumnName,
        [double] $Default
    )

    $value = Get-RecordValue -Record $Record -ColumnName $ColumnName
    if ([string]::IsNullOrWhiteSpace($value)) {
        return $Default
    }

    try {
        return [double]$value
    }
    catch {
        return $Default
    }
}

function Get-CanonicalUrl {
    param(
        [string] $Html,
        [string] $FallbackUrl
    )

    $metaUrl = Get-MetaContent -Html $Html -Names @("og:url", "twitter:url")
    if ($metaUrl) {
        return $metaUrl
    }

    $match = [regex]::Match($Html, "<link\b(?=[^>]*rel\s*=\s*[""']canonical[""'])(?=[^>]*href\s*=\s*[""']([^""']+)[""'])[^>]*>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    if ($match.Success) {
        return [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value).Trim()
    }

    return $FallbackUrl
}

function Get-MetadataSnippet {
    param(
        [string] $Html,
        [string] $Description,
        [string] $Title
    )

    if (-not [string]::IsNullOrWhiteSpace($Description)) {
        return Clean-ExtractedText -Text $Description
    }

    $visibleSnippet = Get-ParagraphTextFromBlock -Html $Html
    if (-not [string]::IsNullOrWhiteSpace($visibleSnippet)) {
        $firstParagraph = @($visibleSnippet -split "(`r`n|`n){2,}" | Where-Object { $_.Trim() } | Select-Object -First 1)
        if ($firstParagraph.Count -gt 0) {
            return Clean-ExtractedText -Text $firstParagraph[0]
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Title)) {
        return Clean-ExtractedText -Text $Title
    }

    return ""
}

# Source role and content weight determine whether a record is grounding evidence or light metadata signal.
function Get-ContentWeight {
    param(
        [string] $AccessStatus,
        [string] $SourceRole,
        [double] $DefaultWeight = 1.0
    )

    switch ($AccessStatus) {
        "full_text" {
            if ($SourceRole -eq "primary_grounding") { return 1.0 }
            if ($DefaultWeight -gt 0 -and $DefaultWeight -le 1.0) { return [Math]::Round($DefaultWeight, 2) }
            return 0.85
        }
        "metadata_only" { return 0.35 }
        "blocked" { return 0.2 }
        "failed" { return 0.0 }
        default { return 0.0 }
    }
}

function Get-SourceRole {
    param(
        [string] $Url,
        [string] $SourceName,
        [string] $AccessStatus,
        [string] $SourceRoleHint = ""
    )

    if ($AccessStatus -eq "failed") {
        return "supporting_source"
    }

    if ($SourceRoleHint -in @("primary_grounding", "supporting_source", "metadata_signal")) {
        return $SourceRoleHint
    }

    if (Test-MetadataSignalSource -Url $Url -SourceName $SourceName) {
        return "metadata_signal"
    }

    if ((Test-PrimaryGroundingSource -Url $Url -SourceName $SourceName) -and $AccessStatus -ne "failed") {
        return "primary_grounding"
    }

    return "supporting_source"
}

function ConvertFrom-JsonStringLiteral {
    param([string] $Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return ""
    }

    try {
        $decoded = [regex]::Unescape($Value)
        return [System.Net.WebUtility]::HtmlDecode($decoded).Trim()
    }
    catch {
        return [System.Net.WebUtility]::HtmlDecode($Value).Trim()
    }
}

# HTTP wrapper centralizes timeout, user-agent, and response error handling.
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

    $request = [System.Net.HttpWebRequest] [System.Net.WebRequest]::Create($Url)
    $request.Method = "GET"
    $request.UserAgent = $Agent
    $request.Accept = "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"
    $request.Headers.Add("Accept-Language", "en-US,en;q=0.9")
    $request.Timeout = $Timeout * 1000
    $request.ReadWriteTimeout = $Timeout * 1000
    $request.AllowAutoRedirect = $true
    $request.KeepAlive = $false
    $request.AutomaticDecompression = [System.Net.DecompressionMethods]::GZip -bor [System.Net.DecompressionMethods]::Deflate

    $response = $null
    $reader = $null

    try {
        $response = $request.GetResponse()
        $stream = $response.GetResponseStream()
        $reader = New-Object System.IO.StreamReader($stream)
        return $reader.ReadToEnd()
    }
    catch {
        if ($curlError) {
            throw "$curlError; HttpWebRequest failed: $($_.Exception.Message)"
        }

        throw
    }
    finally {
        if ($null -ne $reader) {
            $reader.Dispose()
        }
        if ($null -ne $response) {
            $response.Dispose()
        }
        $request.Abort()
    }
}

function Find-JsonProperty {
    param(
        [AllowNull()][object] $Node,
        [string[]] $Names
    )

    if ($null -eq $Node) {
        return ""
    }

    if ($Node -is [string]) {
        return ""
    }

    if ($Node -is [System.Collections.IEnumerable] -and -not ($Node -is [string])) {
        foreach ($item in $Node) {
            $found = Find-JsonProperty -Node $item -Names $Names
            if ($found) {
                return $found
            }
        }
    }

    foreach ($property in $Node.PSObject.Properties) {
        if ($property.Name -in $Names -and $null -ne $property.Value) {
            $value = [string]$property.Value
            if (-not [string]::IsNullOrWhiteSpace($value)) {
                return [System.Net.WebUtility]::HtmlDecode($value).Trim()
            }
        }
    }

    foreach ($property in $Node.PSObject.Properties) {
        $found = Find-JsonProperty -Node $property.Value -Names $Names
        if ($found) {
            return $found
        }
    }

    return ""
}

function Get-JsonLdProperty {
    param(
        [string] $Html,
        [string[]] $Names
    )

    $scripts = [regex]::Matches($Html, "<script\b[^>]*type\s*=\s*[""']application/ld\+json[""'][^>]*>(.*?)</script>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    foreach ($script in $scripts) {
        $jsonText = [System.Net.WebUtility]::HtmlDecode($script.Groups[1].Value).Trim()
        if ([string]::IsNullOrWhiteSpace($jsonText)) {
            continue
        }

        foreach ($name in $Names) {
            $escaped = [regex]::Escape($name)
            $pattern = """" + $escaped + """\s*:\s*""((?:\\.|[^""\\])*)"""
            $match = [regex]::Match($jsonText, $pattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
            if ($match.Success) {
                $value = ConvertFrom-JsonStringLiteral -Value $match.Groups[1].Value
                if (-not [string]::IsNullOrWhiteSpace($value)) {
                    return $value
                }
            }
        }
    }

    return ""
}

function Get-ParagraphTextFromBlock {
    param([string] $Html)

    $paragraphs = New-Object System.Collections.Generic.List[string]
    $patterns = @("<p\b[^>]*>(.*?)</p>", "<h2\b[^>]*>(.*?)</h2>")

    foreach ($pattern in $patterns) {
        foreach ($match in [regex]::Matches($Html, $pattern, [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")) {
            $text = ConvertTo-PlainText $match.Groups[1].Value
            if ($text.Length -lt 35) {
                continue
            }

            if (Test-BoilerplateText -Text $text) {
                continue
            }

            if (-not $paragraphs.Contains($text)) {
                $paragraphs.Add($text)
            }
        }
    }

    return ($paragraphs -join "`n`n").Trim()
}

# Article extraction pulls readable paragraphs and falls back through metadata/JSON-LD when needed.
function Get-ReadableArticleText {
    param([string] $Html)

    $articleBody = Get-JsonLdProperty -Html $Html -Names @("articleBody")
    if ($articleBody.Length -ge 120) {
        return $articleBody
    }

    $articleBlocks = [regex]::Matches($Html, "<article\b[^>]*>(.*?)</article>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    $bestText = ""

    foreach ($block in $articleBlocks) {
        $text = Get-ParagraphTextFromBlock -Html $block.Groups[1].Value
        if ($text.Length -gt $bestText.Length) {
            $bestText = $text
        }
    }

    if ($bestText.Length -ge 120) {
        return $bestText
    }

    $mainBlocks = [regex]::Matches($Html, "<main\b[^>]*>(.*?)</main>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline")
    foreach ($block in $mainBlocks) {
        $text = Get-ParagraphTextFromBlock -Html $block.Groups[1].Value
        if ($text.Length -gt $bestText.Length) {
            $bestText = $text
        }
    }

    if ($bestText.Length -ge 120) {
        return $bestText
    }

    return Get-ParagraphTextFromBlock -Html $Html
}

function Get-ArticleExtract {
    param(
        [string] $Url,
        [string] $SourceName,
        [string] $SourceRoleHint,
        [string] $SourceCategoryHint,
        [double] $DefaultWeight,
        [bool] $FullTextAllowedHint,
        [string] $SourcePriorityHint,
        [int] $Timeout,
        [int] $MaxChars,
        [string] $Agent
    )

    $html = Invoke-HttpGetContent -Url $Url -Timeout $Timeout -Agent $Agent
    $isMetadataSignal = (Test-MetadataSignalSource -Url $Url -SourceName $SourceName) -or (-not $FullTextAllowedHint) -or ($SourceRoleHint -eq "metadata_signal")
    $canonicalUrl = Get-CanonicalUrl -Html $html -FallbackUrl $Url

    $title = Get-JsonLdProperty -Html $html -Names @("headline", "name")
    if (-not $title) {
        $title = Get-MetaContent -Html $html -Names @("og:title", "twitter:title")
    }
    if (-not $title) {
        $title = ConvertTo-PlainText ([regex]::Match($html, "<title\b[^>]*>(.*?)</title>", [System.Text.RegularExpressions.RegexOptions] "IgnoreCase,Singleline").Groups[1].Value)
    }
    $title = Clean-ExtractedText -Text $title

    $description = Get-JsonLdProperty -Html $html -Names @("description")
    if (-not $description) {
        $description = Get-MetaContent -Html $html -Names @("description", "og:description", "twitter:description")
    }
    $description = Clean-ExtractedText -Text $description

    $publishedAt = Get-JsonLdProperty -Html $html -Names @("datePublished", "dateCreated")
    if (-not $publishedAt) {
        $publishedAt = Get-MetaContent -Html $html -Names @("article:published_time", "date", "datePublished", "pubdate", "publishdate")
    }
    if (-not $publishedAt) {
        $publishedAt = Get-ItempropValue -Html $html -Names @("datePublished", "dateCreated")
    }

    $modifiedAt = Get-JsonLdProperty -Html $html -Names @("dateModified")
    if (-not $modifiedAt) {
        $modifiedAt = Get-MetaContent -Html $html -Names @("article:modified_time", "dateModified", "lastmod")
    }
    if (-not $modifiedAt) {
        $modifiedAt = Get-ItempropValue -Html $html -Names @("dateModified")
    }

    $articleText = ""
    $accessStatus = "blocked"
    $fullTextAllowed = (-not $isMetadataSignal) -and $FullTextAllowedHint

    if ($isMetadataSignal) {
        $articleText = Get-MetadataSnippet -Html $html -Description $description -Title $title
        $accessStatus = if ($articleText) { "metadata_only" } else { "blocked" }
    }
    else {
        $articleText = Clean-ExtractedText -Text (Get-ReadableArticleText -Html $html)
        if ($articleText) {
            $accessStatus = "full_text"
            if (Test-BoilerplateText -Text $articleText) {
                $articleText = Get-MetadataSnippet -Html $html -Description $description -Title $title
                $accessStatus = if ($articleText) { "metadata_only" } else { "blocked" }
            }
        }
        elseif ($description) {
            $articleText = $description
            $accessStatus = "metadata_only"
        }
        elseif ($title) {
            $articleText = $title
            $accessStatus = "blocked"
        }
    }

    if ($articleText.Length -gt $MaxChars) {
        $articleText = $articleText.Substring(0, $MaxChars) + " ... [truncated]"
    }

    $sourceRole = Get-SourceRole -Url $Url -SourceName $SourceName -AccessStatus $accessStatus -SourceRoleHint $SourceRoleHint
    $sourceCategory = if ($SourceCategoryHint) { $SourceCategoryHint } else { Get-DefaultSourceCategory -Url $Url -SourceName $SourceName }
    $contentWeight = Get-ContentWeight -AccessStatus $accessStatus -SourceRole $sourceRole -DefaultWeight $DefaultWeight

    [pscustomobject][ordered]@{
        canonical_outlet = $SourceName
        source_name = $SourceName
        source_url = $Url
        link = $Url
        url = $canonicalUrl
        canonical_url = $canonicalUrl
        title = $title
        description = $description
        published_at = $publishedAt
        modified_at = $modifiedAt
        access_status = $accessStatus
        source_role = $sourceRole
        source_category = $sourceCategory
        content_weight = $contentWeight
        full_text_allowed = $fullTextAllowed
        source_priority = $SourcePriorityHint
        article_text = $articleText
        text_length = $articleText.Length
    }
}

# Main execution: collect candidate article URLs, fetch each page, classify access status, and export enriched rows.
$LinkColumns = @(
    $LinkColumns |
        ForEach-Object { $_ -split "," } |
        ForEach-Object { $_.Trim() } |
        Where-Object { $_ }
)

$records = @(Import-InputData -Paths $InputPath)
if ($records.Count -eq 0) {
    throw "No records were loaded from the input path."
}

$candidates = New-Object System.Collections.Generic.List[object]
$seen = @{}

foreach ($record in $records) {
    $sourceName = Get-RecordValue -Record $record -ColumnName "source_name"
    if (-not $sourceName) {
        $sourceName = Get-RecordValue -Record $record -ColumnName "source"
    }
    $sourceRoleHint = Get-RecordValue -Record $record -ColumnName "source_role"
    $sourceCategoryHint = Get-RecordValue -Record $record -ColumnName "source_category"
    $defaultWeight = Get-DoubleRecordValue -Record $record -ColumnName "content_weight" -Default 1.0
    $defaultFullTextAllowed = -not (Test-MetadataSignalSource -Url "" -SourceName $sourceName)
    $fullTextAllowedHint = Get-BoolRecordValue -Record $record -ColumnName "full_text_allowed" -Default $defaultFullTextAllowed
    $sourcePriority = Get-RecordValue -Record $record -ColumnName "source_priority"

    foreach ($column in $LinkColumns) {
        $value = Get-RecordValue -Record $record -ColumnName $column
        foreach ($url in (Get-UrlMatches -Value $value)) {
            if ($seen.ContainsKey($url)) {
                continue
            }

            if (Test-ArticleUrl -Url $url -AllowVideos:$IncludeVideos -IncludePatterns $IncludePattern -ExcludePatterns $ExcludePattern) {
                $seen[$url] = $true
                $candidates.Add([pscustomobject][ordered]@{
                    url = $url
                    source_name = $sourceName
                    source_role = $sourceRoleHint
                    source_category = $sourceCategoryHint
                    default_weight = $defaultWeight
                    full_text_allowed = $fullTextAllowedHint
                    source_priority = $sourcePriority
                })
            }
        }
    }
}

if ($candidates.Count -eq 0) {
    throw "No article-like links were found. Try passing -IncludePattern with a regex that matches the article URLs you want."
}

$rows = New-Object System.Collections.Generic.List[object]
$limit = [Math]::Min($MaxArticles, $candidates.Count)

for ($i = 0; $i -lt $limit; $i++) {
    if ($i -gt 0 -and $Delay -gt 0) {
        Start-Sleep -Seconds $Delay
    }

    $candidate = $candidates[$i]
    Write-Information "Fetching article $($i + 1) of ${limit}: $($candidate.url)" -InformationAction Continue

    try {
        $extract = Get-ArticleExtract `
            -Url $candidate.url `
            -SourceName $candidate.source_name `
            -SourceRoleHint $candidate.source_role `
            -SourceCategoryHint $candidate.source_category `
            -DefaultWeight $candidate.default_weight `
            -FullTextAllowedHint $candidate.full_text_allowed `
            -SourcePriorityHint $candidate.source_priority `
            -Timeout $TimeoutSec `
            -MaxChars $MaxArticleChars `
            -Agent $UserAgent

        $isLowQuality = $false
        if ($extract.access_status -eq "full_text" -and $extract.text_length -lt $MinArticleChars) {
            $isLowQuality = $true
            Write-Warning "Fetched article text is short for '$($candidate.url)' ($($extract.text_length) chars; minimum is $MinArticleChars)."
        }
        if ($extract.title -match "(?i)\b404\b|page not found|not found") {
            $isLowQuality = $true
            Write-Warning "Fetched page looks like an error page for '$($candidate.url)' (title: $($extract.title))."
        }
        if (Test-BoilerplateText -Text (($extract.title, $extract.description, $extract.article_text) -join " ")) {
            $isLowQuality = $true
            Write-Warning "Fetched page looks like boilerplate or site navigation for '$($candidate.url)'."
        }

        if ($isLowQuality -and $SkipLowQuality) {
            Write-Warning "Skipping low-quality article '$($candidate.url)'."
            continue
        }

        $rows.Add($extract)
    }
    catch {
        Write-Warning "Could not fetch article '$($candidate.url)': $($_.Exception.Message)"
        $sourceRole = Get-SourceRole -Url $candidate.url -SourceName $candidate.source_name -AccessStatus "failed" -SourceRoleHint $candidate.source_role
        $sourceCategory = if ($candidate.source_category) { $candidate.source_category } else { Get-DefaultSourceCategory -Url $candidate.url -SourceName $candidate.source_name }
        $rows.Add([pscustomobject][ordered]@{
            canonical_outlet = $candidate.source_name
            source_name = $candidate.source_name
            source_url = $candidate.url
            link = $candidate.url
            url = $candidate.url
            canonical_url = $candidate.url
            title = ""
            description = ""
            published_at = ""
            modified_at = ""
            access_status = "failed"
            source_role = $sourceRole
            source_category = $sourceCategory
            content_weight = 0.0
            full_text_allowed = $candidate.full_text_allowed
            source_priority = $candidate.source_priority
            article_text = ""
            text_length = 0
        })
    }
}

$outputFormat = Get-OutputFormat -RequestedFormat $Format -Path $OutputPath

if ($rows.Count -eq 0) {
    throw "No fetched articles passed the current URL and quality filters. Try lowering -MinArticleChars, using -IncludePattern, or omitting -SkipLowQuality."
}

if ($outputFormat -eq "Csv") {
    $rowArray = @($rows.ToArray())
    if ($OutputPath) {
        $rowArray | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8
    }
    else {
        $rowArray | ConvertTo-Csv -NoTypeInformation
    }
}
else {
    $json = ConvertTo-Json -InputObject @($rows.ToArray()) -Depth 10
    if ($OutputPath) {
        Set-Content -LiteralPath $OutputPath -Value $json -Encoding UTF8
    }
    else {
        $json
    }
}
