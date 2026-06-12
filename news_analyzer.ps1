<#
Builds the structured intelligence analysis JSON used by the daily report.

This script receives the filtered combined CSV plus optional Python pre-AI JSON,
then turns article records into topics, narratives, entities, source framing,
historical trend context, and appendix-ready structures. It is the main bridge
between raw evidence and the final report renderer.
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [string] $InputPath,

  [string] $OutputPath,
  [string] $JsonOutputPath,
  [string] $PreAiJsonPath,
  [switch] $Append,
  [double] $StorySimilarityThreshold = 0.18,
  [int] $TopItems = 8,
  [string] $ArchiveRoot = "Archive",
  [int] $HistoricalDays = 30,
  [switch] $NoHistoricalTrends
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$pythonPreAiAnalysis = $null
if ($PreAiJsonPath) {
  if (Test-Path -LiteralPath $PreAiJsonPath -PathType Leaf) {
    try {
      $pythonPreAiAnalysis = Get-Content -LiteralPath $PreAiJsonPath -Raw | ConvertFrom-Json
    }
    catch {
      Write-Warning "Unable to read Python pre-AI analysis '$PreAiJsonPath': $($_.Exception.Message)"
      $pythonPreAiAnalysis = $null
    }
  }
  else {
    Write-Warning "Python pre-AI analysis path was provided but not found: $PreAiJsonPath"
  }
}

# Keyword, sentiment, framing, and entity dictionaries used by the lightweight PowerShell analyzer.
$stopWords = @(
  "about", "after", "again", "against", "also", "amid", "among", "and", "are", "because",
  "been", "before", "being", "but", "can", "could", "did", "does", "for", "from",
  "had", "has", "have", "her", "his", "how", "into", "its", "may", "more",
  "new", "not", "now", "off", "one", "out", "over", "said", "says", "she",
  "that", "the", "their", "them", "then", "there", "they", "this", "those", "through",
  "too", "under", "was", "were", "what", "when", "where", "which", "while", "who",
  "will", "with", "would", "you", "your", "cnn", "fox", "news", "live", "updates",
  "digital", "channel", "video"
)

$topicKeywords = [ordered]@{
  Politics = @("trump", "biden", "congress", "senate", "house", "election", "primary", "runoff", "campaign", "vote", "governor", "president", "administration", "democrat", "republican", "doj", "court", "judge", "law", "redistricting")
  World = @("iran", "kuwait", "ukraine", "russia", "china", "israel", "gaza", "nato", "europe", "foreign", "war", "conflict", "military", "strike", "border", "diplomat", "hormuz", "strait", "laos", "cave", "rescue", "village")
  Economy = @("economy", "market", "stocks", "inflation", "recession", "tariff", "jobs", "fed", "rates", "business", "trade", "price", "tax", "budget", "ceo", "chairman", "oil", "crude", "energy", "hormuz", "shipping")
  Technology = @("technology", "tech", "ai", "openai", "cyber", "software", "chip", "nvidia", "tesla", "space", "robot", "data", "app")
  Crime = @("crime", "police", "trial", "lawsuit", "charges", "shooting", "investigation", "arrest", "prison", "murder", "fraud", "victim", "suicide", "dies")
  Health = @("health", "disease", "outbreak", "ebola", "covid", "medical", "hospital", "drug", "cdc", "vaccine", "doctor", "flu", "patient", "virus", "teen", "doomscrolling", "fish", "seafood")
  Entertainment = @("movie", "music", "celebrity", "hollywood", "tv", "netflix", "actor", "film", "show", "star", "album", "mayoral", "spencer", "pratt", "carey")
  Sports = @("sports", "nfl", "nba", "mlb", "nhl", "soccer", "olympic", "game", "team", "coach", "season", "player", "packers")
  Climate = @("climate", "heatwave", "heat", "weather", "storm", "hurricane", "wildfire", "temperature", "emissions", "energy", "flood", "drought", "carbon", "avalanche")
}

$topicStrongKeywords = [ordered]@{
  Politics = @("election", "primary", "runoff", "redistricting", "senate", "congress", "doj", "supreme court", "immigration judge")
  World = @("iran", "kuwait", "ukraine", "russia", "israel", "gaza", "nato", "houthi", "hormuz", "laos", "cave rescue", "foreign")
  Economy = @("inflation", "recession", "stocks", "market", "tariff", "fed", "ceo", "chairman", "oil", "crude", "energy", "hormuz")
  Technology = @("ai", "openai", "cyber", "software", "chip", "nvidia", "data")
  Crime = @("police", "charges", "shooting", "murder", "fraud", "investigation", "suicide", "dies")
  Health = @("health", "medical", "hospital", "cdc", "vaccine", "doctor", "patient", "teen", "seafood", "ebola", "outbreak")
  Entertainment = @("celebrity", "hollywood", "movie", "music", "netflix", "actor", "spencer pratt", "drew carey")
  Sports = @("nfl", "nba", "mlb", "nhl", "soccer", "olympic", "packers", "player", "coach")
  Climate = @("climate", "heatwave", "weather", "hurricane", "wildfire", "temperature", "flood", "drought")
}

$topicExclusions = [ordered]@{
  Sports = @("war", "iran", "ukraine", "court", "senate", "election", "doomscrolling", "cave", "rescue", "avalanche", "arrested", "charges", "domestic", "abuse", "investigation")
  Entertainment = @("senate", "war", "court", "police", "shooting")
}

$positiveWords = @("gain", "gains", "good", "great", "improve", "improved", "success", "successful", "win", "wins", "victory", "strong", "boost", "safe", "growth", "deal", "peace", "agreement", "rescue", "rescued", "recover")
$negativeWords = @("bad", "crisis", "critical", "controversial", "danger", "deadly", "death", "decline", "fail", "failed", "fear", "loss", "negative", "risk", "scandal", "threat", "violence", "war", "weak", "missing", "killed", "dies")
$contextNeutralWords = @("record", "records", "high", "lows", "heat", "temperature", "temperatures")

$framingGroups = [ordered]@{
  Emotional = @("controversial", "crisis", "shocking", "explosive", "outrage", "chaotic", "backlash", "fury", "feud", "slams", "lashes", "blasts")
  Partisan = @("maga", "far-right", "left-wing", "radical", "conservative", "liberal", "progressive", "socialist", "woke", "extreme")
  Conflict = @("clash", "fight", "attack", "retaliation", "threatens", "battle", "criticizes", "blasts", "slams", "war", "strike")
  Institutional = @("court", "judge", "justice", "congress", "senate", "law", "administration", "official", "investigation", "hearing", "ruling")
  Procedural = @("court", "judge", "ruling", "hearing", "committee", "official", "according", "statement", "announced", "reported", "filed", "voted")
  Fear = @("fear", "threat", "danger", "dangerous", "warning", "risk", "alarm", "catastrophe", "collapse", "deadly", "violence")
  Outrage = @("outrage", "furious", "anger", "backlash", "slams", "blasts", "lashes", "explosive", "scandal", "chaos")
  Certainty = @("clearly", "definitely", "undeniable", "proved", "confirmed", "will", "must", "guaranteed")
  Speculation = @("could", "may", "might", "possibly", "appears", "suggests", "expected", "likely", "unclear", "reportedly")
  Immigration = @("immigration", "border", "migrant", "asylum", "deport", "deportation", "illegal")
  War = @("iran", "war", "ukraine", "israel", "gaza", "conflict", "military", "strike", "missile")
}

$impactTerms = @("election", "primary", "runoff", "war", "strike", "court", "supreme", "congress", "senate", "president", "recession", "inflation", "crisis", "border", "investigation", "lawsuit", "ruling", "deal", "iran", "kuwait", "military", "pentagon", "readiness", "missile", "houthi", "red sea", "hormuz", "oil", "energy", "gaza", "ebola", "outbreak")
$geopoliticalTerms = @("iran", "kuwait", "houthi", "red sea", "hormuz", "strait of hormuz", "khamenei", "tehran", "missile", "proxy", "proxy warfare", "military", "pentagon", "readiness", "deterrence", "strike", "war", "israel", "gaza", "ukraine", "russia", "china", "nato", "foreign policy")
$nationalSignificanceTerms = @("president", "congress", "senate", "supreme court", "doj", "federal", "administration", "military", "pentagon", "immigration", "border", "deportation", "election", "primary", "runoff", "redistricting", "ruling")
$legalProcessTerms = @("court", "judge", "lawsuit", "ruling", "legal", "hearing", "filed", "injunction", "appeal", "justice", "order")
$sensationalTerms = @("shocking", "explosive", "viral", "slams", "blasts", "lashes", "outrage", "chaos", "stuns", "jaw-dropping", "scandal")
$ideologicalRightTerms = @("maga", "conservative", "border", "illegal", "woke", "radical left", "socialist")
$ideologicalLeftTerms = @("far-right", "extreme", "authoritarian", "rights", "democracy", "progressive")

$trumpPositive = @("victory", "wins", "strong", "success", "delivers", "touts", "boost", "leader", "deal", "strength")
$trumpNegative = @("controversial", "charges", "trial", "scandal", "crisis", "extreme", "lashes", "sues", "threat", "chaos")
$bidenPositive = @("victory", "wins", "strong", "success", "delivers", "boost", "leader", "deal")
$bidenNegative = @("controversial", "crisis", "weak", "failure", "decline", "scandal", "age", "concerns", "threat")

$coreOutlets = @("Reuters", "AP News", "CNN", "Fox News", "BBC News", "Al Jazeera", "CNBC", "Financial Times")

$sourceGroupMap = [ordered]@{
  "AP/Reuters" = @("AP News", "Reuters")
  "CNN/NBC" = @("CNN", "NBC News")
  "Fox" = @("Fox News")
  "BBC/France24/Guardian" = @("BBC News", "France24", "The Guardian", "Deutsche Welle")
  "Al Jazeera" = @("Al Jazeera")
  "CNBC/Bloomberg/FT/WSJ" = @("CNBC", "Bloomberg", "Financial Times", "Wall Street Journal", "Yahoo Finance")
}
$sourceGroupOrder = @("AP/Reuters", "CNN/NBC", "Fox", "BBC/France24/Guardian", "Al Jazeera", "CNBC/Bloomberg/FT/WSJ", "Other")
$frameKeywordRules = [ordered]@{
  Security = @("national security", "security", "intelligence", "threat", "risk", "deterrence", "radar", "air base", "border security")
  Military = @("war", "strike", "airstrike", "bombing", "bombardment", "drone", "missile", "troops", "defense", "military", "attack", "irgc", "hezbollah", "nato", "idf", "houthi")
  Diplomatic = @("talks", "deal", "ceasefire", "negotiations", "negotiation", "envoy", "mediator", "agreement", "sanctions relief", "memorandum", "treaty", "diplomacy")
  Humanitarian = @("civilians", "civilian", "displacement", "displaced", "aid", "refugees", "famine", "hospitals", "casualties", "abuse", "detainees", "humanitarian crisis")
  Economic = @("inflation", "tariffs", "trade", "retail", "consumer", "investment", "economic", "economy", "spending", "fiscal", "sanctions")
  Market = @("oil", "gas", "crude", "opec", "markets", "market", "stock", "stocks", "fed", "central bank", "shipping", "tanker")
  Energy = @("oil", "gas", "crude", "opec", "hormuz", "tanker", "refinery", "energy", "fuel")
  Political = @("election", "president", "prime minister", "congress", "parliament", "administration", "campaign", "reform", "party", "government")
  "Domestic Governance" = @("congress", "administration", "government", "legislation", "policy", "reform", "federal", "state", "agency")
  Institutional = @("official", "statement", "ministry", "agency", "government", "institution", "committee", "reported", "announced")
  Legal = @("court", "lawsuit", "judge", "doj", "supreme court", "indictment", "ruling", "investigation", "constitutional", "prosecutor", "legal")
  Technology = @("ai", "artificial intelligence", "data center", "data centre", "chip", "cyber", "software", "model", "automation")
  "Public Health" = @("outbreak", "virus", "disease", "infection", "epidemic", "quarantine", "vaccine", "public health")
  "Regional Stability" = @("regional", "middle east", "red sea", "hormuz", "gaza", "lebanon", "iran", "israel", "kuwait", "proxy", "border")
}

$entityStop = @(
  "Associated Press", "CNN", "Fox News", "News", "The Associated Press", "United States",
  "White House", "Supreme Court", "House", "Senate", "Tuesday", "Wednesday", "Thursday",
  "Friday", "Saturday", "Sunday", "Monday", "January", "February", "March", "April", "May",
  "June", "July", "August", "September", "October", "November", "December", "The", "A",
  "An", "On", "On Monday", "Several", "Follow", "Draft", "Experts", "And", "But",
  "Can", "Some", "Others", "Live", "Fox", "Fox News Channel", "Tuesday President Donald Trump"
)

$knownPeople = @("Donald Trump", "Trump", "Joe Biden", "Biden", "Benjamin Netanyahu", "Netanyahu", "Peter Magyar", "Magyar", "Viktor Orban", "Orban", "Ken Paxton", "Paxton", "John Cornyn", "Cornyn", "Vladimir Putin", "Putin", "Volodymyr Zelensky", "Zelensky")
$knownCountries = @("United States", "Iran", "Kuwait", "Ukraine", "Russia", "China", "Israel", "Gaza", "France", "Britain", "United Kingdom", "Mexico", "Canada", "Germany", "Japan", "India", "Congo", "Uganda", "Hungary", "Colombia", "Lebanon")
$knownOrganizations = @("NATO", "DOJ", "FBI", "CDC", "CNN", "Fox News", "NBC News", "AP", "BBC", "BBC News", "Al Jazeera", "Reuters", "Financial Times", "Bloomberg", "Wall Street Journal", "Politico", "Axios", "Supreme Court", "White House", "Congress", "Senate", "House")
$knownParties = @("Republican", "Republicans", "Democrat", "Democrats", "GOP", "MAGA")
$knownCompanies = @("OpenAI", "Microsoft", "Apple", "Google", "Meta", "Amazon", "Tesla", "Nvidia", "CNN", "Fox", "BBC", "Reuters", "Financial Times", "Bloomberg", "Wall Street Journal", "CNBC", "Yahoo Finance")
$knownMilitaryGroups = @("Houthi", "Houthis", "Hamas", "Hezbollah", "IRGC", "Islamic Revolutionary Guard Corps", "IDF", "Israeli Defense Forces")
$broadClusterEntities = @("Trump", "Donald Trump", "President Donald Trump", "Biden", "Joe Biden", "President Biden", "Senate", "House", "Congress", "CNN", "Fox", "Fox News", "Fox News Channel", "NBC News", "AP", "BBC", "BBC News", "Al Jazeera", "Reuters", "Financial Times", "Bloomberg", "Wall Street Journal", "CNBC", "Yahoo Finance", "Politico", "Axios", "Live", "News", "Republican", "Republicans", "Democrat", "Democrats", "GOP", "MAGA", "Sen", "White House")
$broadClusterTokens = @("trump", "biden", "senate", "house", "congress", "republican", "republicans", "democrat", "democrats", "gop", "maga", "president", "court", "justice")

$boilerplatePatterns = @(
  "fox news channel offers",
  "fox news media",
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
  "reject additional cookies",
  "jennifer jett is the asia digital editor",
  "is the asia digital editor for nbc news",
  "is a breaking news reporter for nbc news",
  "platforms editor for nbc news",
  "is nbc news.?s senior white house correspondent",
  "is (a|an|the)?\s*(senior\s+)?(white house\s+)?(breaking news\s+)?(political\s+)?(national\s+)?(foreign\s+)?(correspondent|reporter|editor|producer|writer)\s+(for|at|with)\s+(nbc news|cnn|fox news|ap|the associated press|bbc news|reuters)",
  "contributed reporting",
  "contributed to this report"
)

$lowValueFillerPattern = "(?i)\b(facelift|girlfriend|tiktok|celebrity|hollywood|viral|royal family|country star|ufo|alien|extraterrestrial|portnoy|barstool|media personality|podcast|tv host|influencer|bikini|wedding|divorce|makeup|fashion|actor|actress|singer|shark attack|shark attacks|tattoo|tattoo controversy|route 66|drag queen story hour|lara croft|rifle post|instagram post|social media post|ferrari|road trip|travel guide|tourist|tourism|wellness|gift ideas|shopping|coupon|deals|affiliate|weight loss|diet hack|skincare|beauty routine|workout routine|recipe|horoscope|paul mccartney|album interview|french cheese|cheese influencer|cruise ship|world cup influencer|arsenal fan|comedy interview|spelling bee|national spelling bee|bee winner|lucian freud|art auction|painting auction|bodybuilding|performance-enhancing|performance enhancing|peds?|steroid|apartment explosion|minor explosion|local explosion)\b"

# StrictMode-safe record access helpers for mixed CSV/JSON objects.
function Get-RecordValue {
  param(
    [object] $Row,
    [string] $Name
  )

  $property = $Row.PSObject.Properties[$Name]
  if ($null -eq $property -or $null -eq $property.Value) {
    return ""
  }

  return ([string]$property.Value).Trim()
}

function Get-NumericRecordValue {
  param(
    [object] $Row,
    [string] $Name,
    [double] $Default = 0.0
  )

  $value = Get-RecordValue -Row $Row -Name $Name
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

# Boilerplate cleanup protects downstream summaries and appendix excerpts from publisher/author filler.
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

function Clean-AnalysisText {
  param([AllowNull()][string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return ""
  }

  $normalized = $Text.Trim() -replace "`r`n", "`n" -replace "`r", "`n"
  if (-not (Test-BoilerplateText -Text $normalized)) {
    return ([regex]::Replace($normalized, "[ \t]+", " ")).Trim()
  }

  $parts = New-Object System.Collections.Generic.List[string]
  foreach ($part in @($normalized -split "(`n\s*){2,}")) {
    $cleanPart = [regex]::Replace($part, "\s+", " ").Trim()
    if ($cleanPart -and -not (Test-BoilerplateText -Text $cleanPart)) {
      $parts.Add($cleanPart)
    }
  }

  return ($parts -join "`n`n").Trim()
}

function Normalize-Url {
  param([string] $Url)

  if ([string]::IsNullOrWhiteSpace($Url)) {
    return ""
  }

  try {
    $builder = [System.UriBuilder]::new($Url.Trim())
    $builder.Query = ""
    $builder.Fragment = ""
    return $builder.Uri.AbsoluteUri.TrimEnd("/").ToLowerInvariant()
  }
  catch {
    return $Url.Trim().TrimEnd("/").ToLowerInvariant()
  }
}

function Normalize-Title {
  param([string] $Title)

  if ([string]::IsNullOrWhiteSpace($Title)) {
    return ""
  }

  $clean = $Title.ToLowerInvariant()
  $clean = $clean -replace "[^a-z0-9\s]", " "
  $clean = $clean -replace "\s+", " "
  return $clean.Trim()
}

function Get-Tokens {
  param([string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return @()
  }

  $matches = [regex]::Matches($Text.ToLowerInvariant(), "[a-z][a-z0-9-]+")
  return @(
    foreach ($match in $matches) {
      $token = $match.Value.Trim("-")
      if ($token.Length -ge 3 -and $stopWords -notcontains $token) {
        $token
      }
    }
  ) | Select-Object -Unique | Select-Object -First 160
}

function Get-JaccardSimilarity {
  param(
    [string[]] $Left,
    [string[]] $Right
  )

  $leftSet = @($Left | Where-Object { $_ } | Select-Object -Unique)
  $rightSet = @($Right | Where-Object { $_ } | Select-Object -Unique)

  if ($leftSet.Count -eq 0 -or $rightSet.Count -eq 0) {
    return 0.0
  }

  $intersection = @($leftSet | Where-Object { $rightSet -contains $_ }).Count
  $union = @($leftSet + $rightSet | Select-Object -Unique).Count

  if ($union -eq 0) {
    return 0.0
  }

  return [Math]::Round(($intersection / $union), 3)
}

function Get-TermCount {
  param(
    [string] $Text,
    [string[]] $Terms
  )

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return 0
  }

  $count = 0
  $lower = $Text.ToLowerInvariant()
  foreach ($term in $Terms) {
    $pattern = "\b" + [regex]::Escape($term.ToLowerInvariant()) + "\b"
    $count += [regex]::Matches($lower, $pattern).Count
  }

  return $count
}

function Get-CompactText {
  param(
    [string] $Text,
    [int] $MaxChars = 420
  )

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return ""
  }

  $clean = [regex]::Replace($Text, "\s+", " ").Trim()
  if ($MaxChars -gt 0 -and $clean.Length -gt $MaxChars) {
    return $clean.Substring(0, $MaxChars).TrimEnd() + " ..."
  }

  return $clean
}

# Boilerplate cleanup protects downstream summaries and appendix excerpts from publisher/author filler.
function Test-BoilerplateText {
  param([string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return $false
  }

  return ($Text -match "(?i)(fox news channel offers|newsletter signup|subscribe to continue|cookie settings|enable javascript|contributed reporting|contributed to this report|is\s+[^.]{0,90}nbc news\W?s?\s+senior white house correspondent|is nbc news.?s senior white house correspondent|is\s+(?:a|an|the)?\s*[^.]{0,90}\b(correspondent|reporter|editor|producer|writer)\b\s+(for|at|with)\s+(nbc news|cnn|fox news|ap|the associated press|bbc news|reuters)|platforms editor for nbc news|asia digital editor for nbc news|breaking news reporter for nbc news)")
}

function Get-CleanBriefExcerpt {
  param(
    [object] $Record,
    [int] $MaxChars = 420
  )

  $candidates = @(
    if ($Record.PSObject.Properties["description"]) { [string]$Record.description }
    if ($Record.PSObject.Properties["article_text"]) { [string]$Record.article_text }
    if ($Record.PSObject.Properties["text"]) { [string]$Record.text }
    if ($Record.PSObject.Properties["title"]) { [string]$Record.title }
  )

  foreach ($candidate in @($candidates | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })) {
    $compact = Get-CompactText -Text $candidate -MaxChars $MaxChars
    if ($compact -and -not (Test-BoilerplateText -Text $compact)) {
      return $compact
    }
  }

  $title = if ($Record.PSObject.Properties["title"]) { [string]$Record.title } else { "" }
  return Get-CompactText -Text $title -MaxChars $MaxChars
}

# Category profiling assigns intelligence labels with confidence and fallback protection.
function Get-ArticleCategoryProfile {
  param(
    [string] $Text,
    [string] $Topic = "",
    [string[]] $Entities = @(),
    [string[]] $Regions = @()
  )

  $combined = if ($Text) { $Text } else { "" }
  $entityContext = ((@($Entities) + @($Regions)) | Where-Object { $_ }) -join " "
  $candidateList = New-Object System.Collections.Generic.List[object]

  function Add-CategoryCandidate {
    param(
      [string] $Name,
      [double] $BaseConfidence,
      [string[]] $Signals
    )

    $cleanSignals = @($Signals | Where-Object { $_ } | Select-Object -Unique)
    $confidence = [Math]::Min(95.0, ($BaseConfidence + ([Math]::Min(3, $cleanSignals.Count) * 4.0)))
    $candidateList.Add([pscustomobject][ordered]@{
        category = $Name
        confidence = [Math]::Round($confidence, 2)
        signals = $cleanSignals
      })
  }

  $militaryActorPattern = "(?i)\b(iran|israel|gaza|hamas|houthi|hezbollah|lebanon|beirut|netanyahu|red sea|ukraine|russia|china|kuwait|nato|pentagon|troops?|militia|proxy|idf|irgc|defense ministry|military)\b"
  $militaryActionPattern = "(?i)\b(missile|strike|airstrike|bombing|bombardment|drone|warship|troop movement|mobilization|military posture|defense|readiness|attack|proxy attack|deterrence|combat|operation|operations)\b"
  if ($combined -match $militaryActionPattern -and (($combined -match $militaryActorPattern) -or ($entityContext -match $militaryActorPattern))) {
    Add-CategoryCandidate -Name "Military escalation" -BaseConfidence 66.0 -Signals @("military action keyword", "actor/entity validation")
  }

  $energyTermPattern = "(?i)\b(oil|crude|opec|gas prices|fuel|petroleum|tanker|shipping lane|strait of hormuz|hormuz|energy prices|energy market|energy markets|energy supply)\b"
  $energyContextPattern = "(?i)\b(market|markets|volatility|price|prices|supply|reserve|shipping|tanker|opec|hormuz|gulf|fuel|crude|energy)\b"
  if ($combined -match $energyTermPattern -and (($combined -match $energyContextPattern) -or ($entityContext -match "(?i)\b(opec|hormuz|saudi arabia|iran|gulf)\b"))) {
    Add-CategoryCandidate -Name "Energy market volatility" -BaseConfidence 64.0 -Signals @("energy keyword", "market/shipping/entity validation")
  }

  $judicialTermPattern = "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|injunction|federal authority|legal challenge|appeals court)\b"
  $judicialContextPattern = "(?i)\b(congress|senate|house|election|redistricting|voting rights|immigration|deportation|policy|administration|federal|state|government|justice department)\b"
  if ($combined -match $judicialTermPattern -and (($combined -match $judicialContextPattern) -or ($entityContext -match "(?i)\b(supreme court|doj|congress|justice department)\b"))) {
    Add-CategoryCandidate -Name "Judicial conflict" -BaseConfidence 66.0 -Signals @("legal-process keyword", "institution/policy validation")
  }

  $epidemicTermPattern = "(?i)\b(ebola|outbreak|epidemic|pandemic|infectious disease|virus|disease spread|hemorrhagic fever|measles)\b"
  $epidemicContextPattern = "(?i)\b(public health|health ministry|cdc|who\b|cases|infections|deaths|hospital|quarantine|regional spread|warning|alert)\b"
  if ($combined -match $epidemicTermPattern -and (($combined -match $epidemicContextPattern) -or ($entityContext -match "(?i)\b(cdc|who|health ministry)\b"))) {
    Add-CategoryCandidate -Name "Epidemic warning" -BaseConfidence 66.0 -Signals @("disease/outbreak keyword", "public-health validation")
  }

  if ($combined -match "(?i)\b(diplomacy|diplomatic|negotiation|negotiations|talks|ceasefire|truce|summit|treaty|envoy|foreign minister|united nations)\b" -and (($combined -match "(?i)\b(iran|israel|gaza|ukraine|russia|china|united states|u\.s\.|eu|nato|un\b)\b") -or $entityContext)) {
    Add-CategoryCandidate -Name "Diplomatic negotiation" -BaseConfidence 62.0 -Signals @("diplomacy keyword", "actor/entity validation")
  }

  if ($combined -match "(?i)\b(inflation|recession|market|markets|stocks|jobs|tariff|tariffs|trade|fed|rates|budget|spending|earnings|bond|treasury|currency)\b" -and (($combined -match "(?i)\b(economy|economic|market|trade|federal reserve|company|government|policy|prices|supply)\b") -or $Topic -eq "Economy")) {
    Add-CategoryCandidate -Name "Economic pressure" -BaseConfidence 60.0 -Signals @("economic keyword", "market/policy validation")
  }

  if ($combined -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|refugee)\b" -and ($combined -match "(?i)\b(court|policy|government|federal|mexico|border|enforcement|humanitarian|legal|agency)\b")) {
    Add-CategoryCandidate -Name "Immigration policy conflict" -BaseConfidence 61.0 -Signals @("immigration keyword", "policy/legal/humanitarian validation")
  }

  if ($combined -match "(?i)\b(gaza|humanitarian|aid access|famine|displacement|civilian casualties|refugee|aid convoy)\b" -and ($combined -match "(?i)\b(civilian|aid|humanitarian|displacement|famine|refugee|un\b|israel|gaza)\b")) {
    Add-CategoryCandidate -Name "Humanitarian crisis" -BaseConfidence 61.0 -Signals @("humanitarian keyword", "affected-population/entity validation")
  }

  $politicalTransitionMatch = (
    $combined -match "(?i)\b(election|primary|runoff|vote|voting|senate race|party realignment|trump-backed|gop|republican|democrat|presidency|presidential|constitutional amendment|political transition)\b" -and
    $combined -match "(?i)\b(candidate|senate|house|governor|state|party|election|primary|campaign|voters|president|parliament|government|colombia|hungary|orban|magyar)\b"
  )
  $hungaryTransitionMatch = (
    $combined -match "(?i)\b(hungary|hungarian|orban|magyar)\b" -and
    $combined -match "(?i)\b(president|prime minister|constitutional amendment|government|parliament|resign|resignation|party)\b"
  )
  if ($politicalTransitionMatch -or $hungaryTransitionMatch) {
    Add-CategoryCandidate -Name "Election / political transition" -BaseConfidence 68.0 -Signals @("election keyword", "political-actor validation")
  }

  if ($combined -match "(?i)\b(retail|consumer spending|consumer weakness|sales|profits|tax refunds|buy now, pay later|household spending)\b" -and ($combined -match "(?i)\b(retail|consumer|sales|profits|quarter|tax refunds|spending|economy|economic|outlook)\b")) {
    Add-CategoryCandidate -Name "Consumer spending / retail economy" -BaseConfidence 68.0 -Signals @("retail/consumer keyword", "economic validation")
  }

  $best = @($candidateList.ToArray() | Sort-Object confidence -Descending | Select-Object -First 1)
  if ($best.Count -eq 0 -or [double]$best[0].confidence -lt 70.0) {
    return [pscustomobject][ordered]@{
      category = "Low-confidence miscellaneous article"
      confidence = 0.0
      confidence_label = "Low"
      validated = $false
      signals = @()
    }
  }

  $confidenceLabel = if ([double]$best[0].confidence -ge 82.0) { "High" } elseif ([double]$best[0].confidence -ge 70.0) { "Moderate" } else { "Low" }
  return [pscustomobject][ordered]@{
    category = $best[0].category
    confidence = [double]$best[0].confidence
    confidence_label = $confidenceLabel
    validated = $true
    signals = @($best[0].signals)
  }
}

function Get-InclusionReason {
  param([object] $Record)

  if ($Record.PSObject.Properties["article_category"] -and $Record.article_category -and $Record.article_category -ne "Low-confidence miscellaneous article") {
    switch ($Record.article_category) {
      "Military escalation" { return "Military escalation signal." }
      "Energy volatility" { return "Energy market volatility." }
      "Energy market volatility" { return "Energy market volatility." }
      "Judicial conflict" { return "Judicial/political conflict." }
      "Judicial/political conflict" { return "Judicial/political conflict." }
      "Epidemic warning" { return "Epidemic warning." }
      "Election / political transition" { return "Election or political transition signal." }
      "Consumer spending / retail economy" { return "Consumer spending and retail outlook." }
    }
  }

  $text = (($Record.title, $Record.description, $Record.article_text, $Record.text) | Where-Object { $_ }) -join " "
  if ($text -match "(?i)\b(ceasefire|nuclear talks|nuclear deal|diplomatic talks|negotiation|peace talks)\b") {
    return "Ceasefire negotiation signal."
  }
  if ($text -match "(?i)\b(internet shutdown|internet blackout|censorship|vpn|connectivity|online suppression|digital crackdown)\b") {
    return "Internet suppression signal."
  }
  if ($text -match "(?i)\b(strategic petroleum reserve|oil reserve|fuel reserve|supply reserve)\b") {
    return "Oil reserve pressure."
  }
  if ($text -match "(?i)\b(mobilization|troop movement|warship|missile launch|proxy attack|airstrike|military posture)\b") {
    return "Regional military mobilization."
  }
  if ($text -match "(?i)\b(hormuz|strait of hormuz|oil|crude|energy market|shipping lane|tanker|oil price|oil prices)\b") {
    return "Energy market volatility."
  }
  if ($text -match "(?i)\b(sanction|sanctions|export control|asset freeze|economic penalty)\b") {
    return "Sanctions escalation."
  }
  if ($text -match "(?i)\b(iran|kuwait|red sea|houthi|missile|strike|military escalation|proxy|deterrence|warship|airstrike)\b") {
    return "Military escalation signal."
  }
  if ($text -match "(?i)\b(gaza|humanitarian|aid access|unrest|famine|displacement|civilian casualties|refugee)\b") {
    return "Humanitarian unrest."
  }
  if ($text -match "(?i)\b(ebola|outbreak|epidemic|infectious disease|virus|public health alert|disease spread)\b") {
    return "Epidemic warning."
  }
  if ($text -match "(?i)\b(nato|alliance|troop deployment|military alignment|defense pact|joint exercise|security alliance)\b") {
    return "NATO alignment shift."
  }
  if ($text -match "(?i)\b(court|judge|lawsuit|ruling|supreme court|doj|redistricting|voting rights|election law|injunction|federal authority)\b") {
    return "Judicial/political conflict."
  }
  if ($text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|removal flight)\b") {
    return "Immigration enforcement pressure."
  }
  if ($text -match "(?i)\b(hungary|hungarian|orban|magyar|tamas sulyok)\b") {
    return "Hungarian political transition."
  }
  if ($text -match "(?i)\b(colombia|colombian|presidency|presidential|runoff|election)\b") {
    return "Election or political transition signal."
  }
  if ($text -match "(?i)\b(election|primary|runoff|campaign|paxton|cornyn|trump-backed|maga|party realignment)\b") {
    return "Electoral power shift."
  }
  if ($text -match "(?i)\b(retail|consumer spending|consumer weakness|sales|profits|tax refunds|buy now, pay later|household spending)\b") {
    return "Consumer spending and retail outlook."
  }
  if ($text -match "(?i)\b(inflation|recession|market|stocks|fed|tariff|budget|spending|trade|jobs)\b") {
    return "Economic pressure signal."
  }

  if ($Record.canonical_outlet -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance") -and $Record.access_status -eq "metadata_only") {
    return "Financial metadata signal."
  }
  if ($Record.canonical_outlet -eq "Axios" -and $Record.access_status -eq "metadata_only") {
    return "Policy metadata signal."
  }

  if ($Record.access_status -eq "metadata_only") {
    return "Metadata/snippet signal retained for entity, topic, and source-diversity context."
  }

  if ($Record.content_type -ne "News" -and $Record.content_type -ne "Analysis") {
    return "Lower-priority article type retained only if needed for context."
  }

  if (@($Record.regions).Count -gt 0 -and ($Record.topic -eq "World" -or $Record.topic -eq "Politics")) {
    return "Geopolitical or institutional signal."
  }

  switch ($Record.topic) {
    "Politics" { return "Institutional or electoral significance." }
    "World" { return "International or security significance." }
    "Economy" { return "Economic or trade significance." }
    "Crime" { return "Legal or public-safety significance." }
    "Health" { return "Public-health significance." }
    "Climate" { return "Climate or public-safety significance." }
    default { return "Filtered intelligence signal." }
  }
}

function Get-NarrativeDomainFromText {
  param(
    [string] $Text,
    [string] $Topic = ""
  )

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return "General"
  }

  if ($Text -match "(?i)\b(ebola|hemorrhagic fever|health outbreak|disease outbreak|virus outbreak|infectious disease)\b") {
    return "Ebola regional outbreak"
  }
  if ($Text -match "(?i)\b(iran|tehran|khamenei)\b" -and $Text -match "(?i)\b(internet shutdown|internet blackout|internet outage|connectivity|censorship|vpn|social media blackout|online suppression|digital crackdown)\b") {
    return "Internet suppression in Iran"
  }
  if ($Text -match "(?i)\b(hungary|hungarian|orban|magyar|tamas sulyok)\b") {
    return "Hungarian political transition"
  }
  if ($Text -match "(?i)\b(colombia|colombian)\b" -and $Text -match "(?i)\b(election|runoff|presidency|presidential|candidate|vote|voters)\b") {
    return "Colombian election runoff"
  }
  if ($Text -match "(?i)\b(retail|consumer spending|consumer weakness|tax refunds|buy now, pay later|sales|profits)\b") {
    return "Consumer spending and retail outlook"
  }
  if ($Text -match "(?i)\b(iran|tehran|khamenei|u\.s\.|us|united states)\b" -and $Text -match "(?i)\b(ceasefire|nuclear talks|nuclear deal|negotiation|negotiations|diplomacy|diplomatic talks|peace talks)\b") {
    return "Iran-US ceasefire and nuclear diplomacy"
  }
  if ($Text -match "(?i)\b(iran|tehran|khamenei|russia|china|north korea|sanction|sanctions)\b" -and $Text -match "(?i)\b(sanction|sanctions|export control|asset freeze|economic penalty|secondary sanctions)\b") {
    return "Sanctions escalation and economic pressure"
  }
  if ($Text -match "(?i)\b(lebanon|beirut|hezbollah)\b" -and $Text -match "(?i)\b(strike|airstrike|bombing|bombardment|attack|military operation|ceasefire)\b") {
    return "Regional military escalation"
  }
  if ($Text -match "(?i)\b(gaza|palestinian|palestinians|hamas)\b" -and $Text -match "(?i)\b(unrest|protest|humanitarian|aid|ceasefire|strike|airstrike|war|hostage|displacement|famine)\b") {
    if ($Text -match "(?i)\b(territory|territorial|buffer zone|occupation|settlement|annexation|ground operation|incursion|displacement)\b") {
      return "Gaza territorial escalation"
    }
    return "Gaza humanitarian displacement and aid pressure"
  }
  if ($Text -match "(?i)\b(hormuz|strait of hormuz|oil|crude|energy market|shipping lane|tanker|gulf shipping|oil price|oil prices)\b") {
    return "Oil supply and Hormuz instability"
  }
  if ($Text -match "(?i)\b(houthi|red sea|missile|deterrence|airstrike|warship|proxy warfare|military mobilization|troop movement|regional military)\b") {
    return "Regional military escalation"
  }
  if ($Text -match "(?i)\b(iran|kuwait|tehran|khamenei|houthi|red sea|proxy warfare|missile|deterrence|nuclear talks)\b") {
    return "Iran and Kuwait escalation"
  }
  if ($Text -match "(?i)\b(nato|military alignment|alliance|troops|defense pact|security alliance|global military|defense ministers|joint exercises)\b") {
    return "Global military alignment shifts"
  }
  if ($Text -match "(?i)\b(paxton|cornyn|texas runoff|texas senate|texas primary|senate primary|trump-backed|maga|redistricting|voting rights|supreme court|doj|federal court|judge|lawsuit|ruling|election law)\b") {
    return "US domestic legal and political conflict"
  }
  if ($Text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|ice|dhs|removal flight)\b") {
    return "US immigration enforcement and legal pressure"
  }
  if ($Topic -eq "Economy" -or $Text -match "(?i)\b(inflation|recession|tariff|market|fed|budget|spending|trade)\b") {
    return "Economic pressure and fiscal consequences"
  }
  if ($Topic -eq "Health") {
    return "Health and public safety"
  }

  return "General"
}

function Get-DefaultAccessStatus {
  param(
    [string] $CanonicalOutlet,
    [string] $Title,
    [string] $Description,
    [string] $ArticleText
  )

  if ($CanonicalOutlet -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance", "Axios") -and ($Title -or $Description -or $ArticleText)) {
    return "metadata_only"
  }
  if ($ArticleText) {
    return "full_text"
  }
  if ($Description) {
    return "metadata_only"
  }
  if ($Title) {
    return "blocked"
  }

  return "failed"
}

function Get-DefaultSourceRole {
  param(
    [string] $CanonicalOutlet,
    [string] $AccessStatus
  )

  if ($CanonicalOutlet -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance", "Axios")) {
    return "metadata_signal"
  }
  if ($CanonicalOutlet -in @("Reuters", "AP News") -and $AccessStatus -ne "failed") {
    return "primary_grounding"
  }
  if ($AccessStatus -eq "failed") {
    return "supporting_source"
  }

  return "supporting_source"
}

function Get-DefaultContentWeight {
  param(
    [string] $AccessStatus,
    [string] $SourceRole = "",
    [string] $CanonicalOutlet = ""
  )

  switch ($AccessStatus) {
    "full_text" {
      if ($SourceRole -eq "primary_grounding" -or $CanonicalOutlet -in @("Reuters", "AP News")) { return 1.0 }
      if ($CanonicalOutlet -match "(?i)deutsche welle|france24|cnbc|politico") { return 0.8 }
      if ($CanonicalOutlet -match "(?i)guardian") { return 0.75 }
      return 0.85
    }
    "metadata_only" { return 0.35 }
    "blocked" { return 0.2 }
    "failed" { return 0.0 }
    default { return 0.0 }
  }
}

function Get-DefaultSourceCategory {
  param([string] $CanonicalOutlet)

  if ($CanonicalOutlet -in @("Reuters", "AP News")) { return "primary_grounding" }
  if ($CanonicalOutlet -in @("CNN", "Fox News", "NBC News")) { return "us_mainstream" }
  if ($CanonicalOutlet -in @("BBC News", "Al Jazeera", "Deutsche Welle", "France24", "The Guardian")) { return "international_geopolitical" }
  if ($CanonicalOutlet -in @("CNBC", "Yahoo Finance", "Financial Times", "Bloomberg", "Wall Street Journal")) { return "financial_economic" }
  if ($CanonicalOutlet -in @("Politico", "Axios")) { return "policy_signal" }

  return ""
}

function Get-NormalizedOutlet {
  param(
    [string] $Outlet,
    [string] $SourceName
  )

  $value = (($Outlet, $SourceName) | Where-Object { $_ } | Select-Object -First 1)
  if ([string]::IsNullOrWhiteSpace($value)) {
    return "Unknown"
  }

  $value = $value.Trim()
  $value = $value -replace "^NewsAPI:\s*", ""

  if ($value -match "(?i)associated press|ap news|\bap\b") {
    return "AP News"
  }
  if ($value -match "(?i)\bcnn\b") {
    return "CNN"
  }
  if ($value -match "(?i)fox") {
    return "Fox News"
  }
  if ($value -match "(?i)\bbbc\b|bbc news") {
    return "BBC News"
  }
  if ($value -match "(?i)al jazeera|al-jazeera") {
    return "Al Jazeera"
  }
  if ($value -match "(?i)deutsche welle|\bdw\b|dw\.com") {
    return "Deutsche Welle"
  }
  if ($value -match "(?i)france24|france 24") {
    return "France24"
  }
  if ($value -match "(?i)guardian") {
    return "The Guardian"
  }
  if ($value -match "(?i)reuters") {
    return "Reuters"
  }
  if ($value -match "(?i)cnbc") {
    return "CNBC"
  }
  if ($value -match "(?i)nbc") {
    return "NBC News"
  }
  if ($value -match "(?i)yahoo finance|finance\.yahoo") {
    return "Yahoo Finance"
  }
  if ($value -match "(?i)financial times|ft\.com") {
    return "Financial Times"
  }
  if ($value -match "(?i)bloomberg") {
    return "Bloomberg"
  }
  if ($value -match "(?i)wall street journal|wsj") {
    return "Wall Street Journal"
  }
  if ($value -match "(?i)politico") {
    return "Politico"
  }
  if ($value -match "(?i)axios") {
    return "Axios"
  }

  return $value
}

function Test-IsNprInputRow {
  param([object] $Row)

  $combined = @(
    Get-RecordValue -Row $Row -Name "outlet"
    Get-RecordValue -Row $Row -Name "source_name"
    Get-RecordValue -Row $Row -Name "canonical_outlet"
    Get-RecordValue -Row $Row -Name "source_id"
    Get-RecordValue -Row $Row -Name "link"
    Get-RecordValue -Row $Row -Name "url"
    Get-RecordValue -Row $Row -Name "canonical_url"
  ) -join " "

  return ($combined -match "(?i)\bnpr\b|national public radio|npr\.org|national-public-radio")
}

function Get-ContentType {
  param(
    [string] $Title,
    [string] $Link
  )

  $combined = (($Title, $Link) | Where-Object { $_ }) -join " "

  if ($combined -match "(?i)live updates|live-news|/live/") {
    return "Live"
  }

  if ($combined -match "(?i)/opinion/|\bopinion\b|\beditorial\b|guest essay|commentary|jonathan turley|hot take|columnist") {
    return "Opinion"
  }

  if ($combined -match "(?i)analysis:|\banalysis\b|takeaways|what we know|fact check") {
    return "Analysis"
  }

  if ($combined -match "(?i)/entertainment/|/film/|/music/|celebrity|celebrity deportation|hollywood|movie|music|album|paul mccartney|comedian|comedy interview|actor|actress|netflix|singer|royal family|kate middleton|prince harry|neil mcdonough|ella langley|bikini|wedding|divorce|makeup|fashion|tattoo|tattoo controversy|spelling bee|national spelling bee") {
    return "Entertainment"
  }

  if ($combined -match "(?i)/sports/|/sport/|/football/|/soccer/|/outkick(?:/|-)|outkick|world cup|arsenal|nfl|nba|mlb|nhl|soccer|golf|wyndham clark|girlfriend|coach|player|game\b|barstool|portnoy") {
    return "Sports"
  }

  if ($combined -match "(?i)/lifestyle/|/life-and-style/|/food/|/food-drink/|travel|style|fashion|cruise ship|cruise|french cheese|cheese influencer|restaurant|recipe|cooking|chef|homeowner|house owner|personality|relationships|route 66|road trip|tourist|tourism|ferrari.*pope|pope.*ferrari|lucian freud|art auction|painting auction|bodybuilding|performance-enhancing|performance enhancing|ped\b|peds\b|steroid") {
    return "Lifestyle"
  }

  if ($combined -match "(?i)/wellness/|wellness|weight loss|diet hack|skincare|beauty routine|workout routine|sleep tips|healthy habits|recipe|nutrition tips") {
    return "Wellness"
  }

  if ($combined -match "(?i)\b(local police|county sheriff|minor crash|house fire|shoplifting|domestic dispute|man arrested|woman arrested|apartment explosion|house explosion|local explosion)\b" -and $combined -notmatch "(?i)\b(federal|supreme court|doj|congress|national|terror|mass shooting|election|immigration|military|pipeline|chemical plant|critical infrastructure)\b") {
    return "LocalIncident"
  }

  if ($combined -match "(?i)/media/|/culture(?:/|-)|outkick-culture|culture|culture-war|viral|viral tweet|viral post|social media post|instagram post|rocks rifle|rifle post|lara croft|drag queen story hour|drag queen|beautiful scenery|tv host|influencer|ufo|alien|extraterrestrial|podcast|media personality|/live-video/") {
    return "Culture"
  }

  return "News"
}

function Get-RecordWeight {
  param(
    [string] $ContentType,
    [string] $Topic
  )

  $weight = switch ($ContentType) {
    "News" { 1.0 }
    "Analysis" { 0.85 }
    "Live" { 0.65 }
    "Opinion" { 0.25 }
    "Entertainment" { 0.12 }
    "Sports" { 0.12 }
    "Culture" { 0.18 }
    "Lifestyle" { 0.12 }
    "Wellness" { 0.10 }
    "LocalIncident" { 0.18 }
    default { 0.75 }
  }

  if ($Topic -in @("Entertainment", "Sports") -or $ContentType -in @("Entertainment", "Sports", "Culture", "Lifestyle", "Wellness", "LocalIncident")) {
    $weight = [Math]::Min($weight, 0.15)
  }

  return [Math]::Round($weight, 2)
}

# Hard-news scoring ranks articles before narrative clustering and report selection.
function Get-HardNewsScore {
  param(
    [string] $Text,
    [string] $Topic,
    [string] $ContentType
  )

  $score = 0

  if ($Topic -eq "Politics") { $score += 7 }
  if ($Topic -eq "World") { $score += 8 }
  if ($Topic -eq "Economy") { $score += 8 }
  if ($Topic -eq "Crime") { $score += 3 }
  if ($Topic -eq "Climate") { $score += 4 }
  if ($Topic -eq "Health") { $score += 3 }
  if ($Topic -eq "Technology") { $score += 2 }
  if ($Topic -eq "Entertainment") { $score -= 8 }
  if ($Topic -eq "Sports") { $score -= 8 }

  if ($Text -match "(?i)\b(iran|ukraine|russia|china|israel|gaza|houthi|red sea|hormuz|sanction|sanctions|ceasefire|war|conflict|geopolitical conflict|military conflict)\b") { $score += 10 }
  if ($Text -match "(?i)\b(military|strike|missile|drone|troops|pentagon|defense|nato|proxy|readiness|airstrike|warship|mobilization|operations)\b") { $score += 10 }
  if ($Text -match "(?i)\b(inflation|recession|market|markets|stocks|jobs|tariff|tariffs|trade|fed|rates|budget|spending|earnings|bond|treasury|currency)\b") { $score += 8 }
  if ($Text -match "(?i)\b(oil|crude|energy|opec|shipping|strait of hormuz|hormuz|supply|reserve)\b") { $score += 8 }
  if ($Text -match "(?i)\b(diplomacy|diplomatic|negotiation|negotiations|talks|ceasefire|truce|summit|treaty|deal|united nations|envoy|foreign ministry)\b") { $score += 9 }
  if ($Text -match "(?i)\b(national security|homeland security|intelligence|cia|fbi|cyberattack|terrorism|border security)\b") { $score += 8 }
  if ($Text -match "(?i)\b(court|judge|lawsuit|supreme court|doj|ruling|congress|senate|house|legislation|policy|redistricting|voting rights|election|primary)\b") { $score += 7 }
  if ($Text -match "(?i)\b(immigration|border|migrant|deport|asylum|ice|dhs)\b") { $score += 7 }
  if ($Text -match "(?i)\b(outbreak|epidemic|pandemic|ebola|measles|virus|public health|cdc|who\b|humanitarian|famine|displacement|aid convoy|civilian casualties)\b") { $score += 7 }

  if ($ContentType -eq "Opinion") { $score -= 2 }
  if ($ContentType -in @("Entertainment", "Sports", "Culture", "Lifestyle", "Wellness", "LocalIncident")) { $score -= 10 }
  if ($Text -match $lowValueFillerPattern) { $score -= 12 }
  if (Test-BoilerplateText -Text $Text) { $score -= 12 }

  if ($Text -match "(?i)\b(cookie settings|privacy choices|terms of use|subscribe now|sign in to your account|publisher description|is not responsible for the content of external sites)\b") {
    $score -= 12
  }

  return [Math]::Max(-10, [Math]::Min(20, $score))
}

function Get-TopicHierarchy {
  param(
    [string] $Text,
    [string] $Topic
  )

  $primary = switch ($Topic) {
    "World" { "Geopolitics" }
    "Politics" { "Domestic politics and governance" }
    "Economy" { "Economy and markets" }
    "Crime" { "Public safety and justice" }
    "Climate" { "Climate and environment" }
    "Technology" { "Technology" }
    "Health" { "Health" }
    default { $Topic }
  }

  $secondary = New-Object System.Collections.Generic.List[string]
  if ($Text -match "(?i)\b(military|pentagon|readiness|strike|missile|houthi|red sea)\b") { $secondary.Add("Military and security") }
  if ($Text -match "(?i)\b(spending|budget|cost|market|inflation|tariff|jobs)\b") { $secondary.Add("Economic impact") }
  if ($Text -match "(?i)\b(court|judge|lawsuit|ruling|doj|supreme court|legal)\b") { $secondary.Add("Legal and institutional process") }
  if ($Text -match "(?i)\b(immigration|border|migrant|deport|asylum)\b") { $secondary.Add("Immigration and border policy") }
  if ($Text -match "(?i)\b(election|primary|runoff|campaign|trump-backed|maga)\b") { $secondary.Add("Electoral politics") }
  if ($Text -match "(?i)\b(diplomat|negotiation|talks|agreement|deal)\b") { $secondary.Add("Diplomacy") }

  if ($secondary.Count -eq 0) {
    $secondary.Add($Topic)
  }

  return [pscustomobject][ordered]@{
    Primary = $primary
    Secondary = @($secondary | Select-Object -Unique)
  }
}

function Get-TopicScores {
  param(
    [string[]] $Tokens,
    [string] $Text
  )

  $scores = @{}

  foreach ($topic in $topicKeywords.Keys) {
    $score = 0
    foreach ($keyword in $topicKeywords[$topic]) {
      if ($Tokens -contains $keyword) {
        $score += 1
      }
    }

    $score += Get-TermCount -Text $Text -Terms $topicKeywords[$topic]
    if ($topicStrongKeywords.Contains($topic)) {
      $score += ((Get-TermCount -Text $Text -Terms $topicStrongKeywords[$topic]) * 3)
    }
    if ($topicExclusions.Contains($topic)) {
      $score -= ((Get-TermCount -Text $Text -Terms $topicExclusions[$topic]) * 3)
    }

    if ($score -gt 0) {
      $scores[$topic] = $score
    }
  }

  return $scores
}

# Topic helpers map article text into major intelligence domains and topic hierarchies.
function Get-TopicResult {
  param(
    [string[]] $Tokens,
    [string] $Text
  )

  $scores = Get-TopicScores -Tokens $Tokens -Text $Text
  if ($scores.Count -eq 0) {
    return [pscustomobject]@{
      Primary = "Other"
      Confidence = 0.0
      Labels = @("Other")
      ScoreText = "Other:0"
    }
  }

  $items = @(
    foreach ($key in $scores.Keys) {
      [pscustomobject]@{ Topic = $key; Score = $scores[$key] }
    }
  ) | Sort-Object @{ Expression = "Score"; Descending = $true }, Topic

  $top = $items | Select-Object -First 1
  $total = ($items | Measure-Object Score -Sum).Sum
  $confidence = if ($total -gt 0) { [Math]::Round($top.Score / $total, 2) } else { 0.0 }

  if ($top.Score -lt 3 -or $confidence -lt 0.30) {
    return [pscustomobject]@{
      Primary = "Other"
      Confidence = $confidence
      Labels = @($items | Where-Object { $_.Score -ge 3 } | Select-Object -ExpandProperty Topic)
      ScoreText = (($items | Select-Object -First 4 | ForEach-Object { "$($_.Topic):$($_.Score)" }) -join ", ")
    }
  }

  $labels = @($items | Where-Object { $_.Score -ge [Math]::Max(3, $top.Score * 0.45) } | Select-Object -ExpandProperty Topic)
  if ($labels.Count -eq 0) {
    $labels = @($top.Topic)
  }

  return [pscustomobject]@{
    Primary = $top.Topic
    Confidence = $confidence
    Labels = $labels
    ScoreText = (($items | Select-Object -First 4 | ForEach-Object { "$($_.Topic):$($_.Score)" }) -join ", ")
  }
}

function Get-SentimentScore {
  param(
    [string] $Text,
    [string] $Topic = "Other",
    [string] $ContentType = "News"
  )

  $positive = Get-TermCount -Text $Text -Terms $positiveWords
  $negative = Get-TermCount -Text $Text -Terms $negativeWords
  $neutral = Get-TermCount -Text $Text -Terms $contextNeutralWords

  if ($Topic -eq "Climate") {
    $positive = [Math]::Max(0, $positive - $neutral)
  }

  if ($ContentType -in @("Opinion", "Analysis")) {
    $negative += [Math]::Ceiling((Get-TermCount -Text $Text -Terms $framingGroups.Outrage) * 0.5)
    $negative += [Math]::Ceiling((Get-TermCount -Text $Text -Terms $framingGroups.Fear) * 0.25)
  }

  $total = $positive + $negative

  if ($total -eq 0) {
    return 0.0
  }

  return [Math]::Round((($positive - $negative) / ($total + 1)), 2)
}

function Get-EntityCategory {
  param([string] $Entity)

  if ($knownPeople -contains $Entity) {
    return "People"
  }
  if ($knownCountries -contains $Entity) {
    return "Countries"
  }
  if ($knownOrganizations -contains $Entity) {
    return "Organizations"
  }
  if ($knownMilitaryGroups -contains $Entity) {
    return "Military Groups"
  }
  if ($knownParties -contains $Entity) {
    return "Parties"
  }
  if ($knownCompanies -contains $Entity) {
    return "Companies"
  }

  if ($Entity -match "\b(Inc|Corp|LLC|Company|Technologies|Motors|Bank)\b") {
    return "Companies"
  }
  if ($Entity -match "\b(Party|GOP|Democrats|Republicans)\b") {
    return "Parties"
  }
  if ($Entity -match "\b(Court|Department|Agency|Administration|Congress|Senate|House|Ministry|NATO)\b") {
    return "Organizations"
  }
  if ($Entity -match "\b(Houthi|Houthis|Hamas|Hezbollah|IRGC|IDF|militia|brigade)\b") {
    return "Military Groups"
  }

  return "Other"
}

# Entity extraction supports narrative matching, topic intelligence, and source overlap checks.
function Get-EntitiesFromText {
  param([string] $Text)

  if ([string]::IsNullOrWhiteSpace($Text)) {
    return @()
  }

  $entities = New-Object System.Collections.Generic.List[string]

  foreach ($known in @($knownPeople + $knownCountries + $knownOrganizations + $knownParties + $knownCompanies + $knownMilitaryGroups | Select-Object -Unique)) {
    if ($Text -match ("\b" + [regex]::Escape($known) + "\b")) {
      $entities.Add($known)
    }
  }

  foreach ($match in [regex]::Matches($Text, "\b[A-Z][a-z]+(?:\s+[A-Z][a-z]+){0,3}\b")) {
    $entity = $match.Value.Trim()
    if ($entity.Length -lt 3 -or $entityStop -contains $entity) {
      continue
    }
    $entities.Add($entity)
  }

  return @($entities | Select-Object -Unique)
}

function Get-EntityCounts {
  param([object[]] $Records)

  $counts = @{}
  foreach ($record in $Records) {
    $weight = 1.0
    if ($record.PSObject.Properties["content_weight"] -and $null -ne $record.content_weight) {
      $weight = [double]$record.content_weight
    }

    foreach ($entity in $record.entities) {
      if (-not $counts.ContainsKey($entity)) {
        $counts[$entity] = 0
      }
      $counts[$entity] = [Math]::Round(([double]$counts[$entity] + $weight), 2)
    }
  }

  return $counts
}

function Get-SourceGroupName {
  param([string] $Outlet)

  foreach ($entry in $sourceGroupMap.GetEnumerator()) {
    if ($entry.Value -contains $Outlet) {
      return $entry.Key
    }
  }

  return "Other"
}

# Framing helpers classify how an outlet emphasizes security, diplomacy, economics, law, and humanitarian impact.
function Get-FrameProfile {
  param([string] $Text)

  $scores = New-Object System.Collections.Generic.List[object]
  foreach ($frameName in $frameKeywordRules.Keys) {
    $count = 0
    $evidence = New-Object System.Collections.Generic.List[string]
    foreach ($term in @($frameKeywordRules[$frameName])) {
      $pattern = if ($term.Length -le 3) { "\b$([regex]::Escape($term))\b" } else { [regex]::Escape($term) }
      $matches = [regex]::Matches($Text, $pattern, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
      if ($matches.Count -gt 0) {
        $count += ($matches.Count * $(if ($term -match "\s") { 2 } else { 1 }))
        $evidence.Add($term)
      }
    }
    if ($count -gt 0) {
      $scores.Add([pscustomobject][ordered]@{
          frame = $frameName
          score = $count
          evidence = @($evidence.ToArray() | Select-Object -Unique)
        })
    }
  }

  $ranked = @($scores.ToArray() | Sort-Object @{ Expression = "score"; Descending = $true }, @{ Expression = "frame"; Descending = $false })
  if ($ranked.Count -eq 0) {
    return [pscustomobject][ordered]@{
      primary_frame = "Low-confidence"
      frames = @()
      frame_confidence = 0.0
      frame_evidence_terms = @()
      used_in_framing_analysis = $false
    }
  }

  $topScore = [double]$ranked[0].score
  $confidence = [Math]::Min(95.0, 45.0 + ($topScore * 8.0))
  if ($confidence -lt 60.0) {
    return [pscustomobject][ordered]@{
      primary_frame = "Low-confidence"
      frames = @()
      frame_confidence = [Math]::Round($confidence, 1)
      frame_evidence_terms = @($ranked[0].evidence)
      used_in_framing_analysis = $false
    }
  }

  $frames = @($ranked | Where-Object { [double]$_.score -ge 1.0 } | Select-Object -ExpandProperty frame -First 5)
  $evidenceTerms = @($ranked | Select-Object -First 4 | ForEach-Object { $_.evidence } | ForEach-Object { $_ } | Where-Object { $_ } | Select-Object -Unique -First 10)
  return [pscustomobject][ordered]@{
    primary_frame = [string]$ranked[0].frame
    frames = @($frames)
    frame_confidence = [Math]::Round($confidence, 1)
    frame_evidence_terms = @($evidenceTerms)
    used_in_framing_analysis = $true
  }
}

function Get-FrameCounts {
  param([object[]] $Records)

  $counts = @{}
  foreach ($record in @($Records)) {
    if (-not $record.PSObject.Properties["primary_frame"] -or $record.primary_frame -eq "Low-confidence") {
      continue
    }
    $weight = if ($record.PSObject.Properties["content_weight"]) { [double]$record.content_weight } else { 1.0 }
    foreach ($frame in @($record.frames)) {
      if (-not $counts.ContainsKey($frame)) { $counts[$frame] = 0.0 }
      $counts[$frame] = [Math]::Round(([double]$counts[$frame] + $weight), 2)
    }
  }

  return $counts
}

function Get-DominantFrameNames {
  param(
    [hashtable] $Counts,
    [int] $Limit = 3
  )

  if ($Counts.Count -eq 0) { return @() }
  return @($Counts.GetEnumerator() | Sort-Object @{ Expression = "Value"; Descending = $true }, Name | Select-Object -First $Limit | ForEach-Object { $_.Name })
}

function Get-SourceGroupFrameSummary {
  param(
    [string] $SourceGroup,
    [string[]] $DominantFrames,
    [object[]] $Records
  )

  if ($Records.Count -eq 0) {
    return "Not represented in the current dataset."
  }
  $metadataOnly = @($Records | Where-Object { $_.access_status -eq "metadata_only" }).Count
  if ($metadataOnly -eq $Records.Count) {
    return "Limited metadata-only signal."
  }

  $frameSet = @{}
  foreach ($frame in $DominantFrames) { $frameSet[$frame] = $true }
  $joined = (($Records | Select-Object -ExpandProperty text) -join " ")

  switch ($SourceGroup) {
    "AP/Reuters" {
      if ($frameSet.ContainsKey("Diplomatic")) { return "Focused on official statements, negotiation timelines, and verified institutional developments." }
      return "Focused on verified operational developments, official statements, and procedural facts."
    }
    "CNN/NBC" {
      if ($frameSet.ContainsKey("Security") -or $frameSet.ContainsKey("Military")) { return "Emphasized U.S. decision-making, military risk, and regional security consequences." }
      if ($frameSet.ContainsKey("Political") -or $frameSet.ContainsKey("Legal") -or $frameSet.ContainsKey("Domestic Governance")) { return "Emphasized domestic political consequences, governance disputes, and institutional pressure." }
      return "Emphasized U.S. mainstream context and practical consequences for domestic audiences."
    }
    "Fox" {
      if ($frameSet.ContainsKey("Security") -or $frameSet.ContainsKey("Military")) { return "Emphasized deterrence, threat posture, military risk, and adversarial security framing." }
      return "Emphasized political conflict, accountability claims, and security-oriented implications."
    }
    "BBC/France24/Guardian" {
      if ($joined -match "(?i)\b(hungary|orban|magyar|colombia|election|runoff|political transition)\b") { return "Emphasized political transition, institutional control, and international implications." }
      if ($frameSet.ContainsKey("Humanitarian") -or $joined -match "(?i)\b(civilian|displacement|aid|humanitarian)\b") { return "Emphasized international consequences, civilian impact, and institutional responses." }
      return "Emphasized international context, regional stability, and institutional consequences."
    }
    "Al Jazeera" {
      if ($frameSet.ContainsKey("Humanitarian")) { return "Emphasized humanitarian displacement, civilian impact, and regional consequences." }
      return "Emphasized regional impact, local reactions, and consequences outside U.S. domestic politics."
    }
    "CNBC/Bloomberg/FT/WSJ" {
      if ($joined -match "(?i)\b(retail|consumer|tax refunds|household spending|sales)\b") { return "Focused on consumer spending, retail demand, household finances, and economic outlook." }
      if ($frameSet.ContainsKey("Market") -or $frameSet.ContainsKey("Energy") -or $frameSet.ContainsKey("Economic")) { return "Focused on oil, sanctions, shipping, corporate exposure, and market or economic risk." }
      return "Focused on financial, economic, and institutional market implications."
    }
  }

  return "Provided supporting context within the current dataset."
}

function Get-SourceGroupFramingRows {
  param([object[]] $Records)

  $rows = New-Object System.Collections.Generic.List[object]
  foreach ($groupName in $sourceGroupOrder) {
    $groupRecords = @($Records | Where-Object { $_.source_group -eq $groupName })
    if ($groupRecords.Count -eq 0) { continue }
    $frameCounts = Get-FrameCounts -Records $groupRecords
    $dominantFrames = @(Get-DominantFrameNames -Counts $frameCounts -Limit 3)
    $rows.Add([pscustomobject][ordered]@{
        source_group = $groupName
        represented_count = $groupRecords.Count
        metadata_only_count = @($groupRecords | Where-Object { $_.access_status -eq "metadata_only" }).Count
        dominant_frames = $dominantFrames
        summary = Get-SourceGroupFrameSummary -SourceGroup $groupName -DominantFrames $dominantFrames -Records $groupRecords
        example_headlines = @($groupRecords | Select-Object -First 3 | ForEach-Object { $_.title })
      })
  }
  return @($rows.ToArray())
}

function Get-SharedFacts {
  param(
    [object[]] $Records,
    [int] $Limit = 4
  )

  $facts = New-Object System.Collections.Generic.List[string]
  foreach ($record in @($Records | Sort-Object @{ Expression = "content_weight"; Descending = $true }, @{ Expression = "intelligence_relevance_score"; Descending = $true })) {
    if ($record.title -and $facts -notcontains $record.title) {
      $facts.Add($record.title)
    }
    if ($facts.Count -ge $Limit) { break }
  }
  return @($facts.ToArray())
}

function Get-FramingIntensity {
  param([object[]] $Records)

  $counts = Get-FrameCounts -Records $Records
  $get = {
    param([string] $Name)
    if ($counts.ContainsKey($Name)) { return [double]$counts[$Name] }
    return 0.0
  }

  return [pscustomobject][ordered]@{
    Security = [Math]::Round((& $get "Security") + (& $get "Military") + (& $get "Regional Stability"), 2)
    Diplomatic = [Math]::Round((& $get "Diplomatic"), 2)
    Humanitarian = [Math]::Round((& $get "Humanitarian"), 2)
    Economic = [Math]::Round((& $get "Economic") + (& $get "Market") + (& $get "Energy"), 2)
    "Political/Legal" = [Math]::Round((& $get "Political") + (& $get "Legal") + (& $get "Domestic Governance"), 2)
  }
}

function Get-NarrativeOwnership {
  param([object[]] $Records)

  $groupWeights = @{}
  foreach ($record in @($Records)) {
    $groupName = if ($record.PSObject.Properties["source_group"] -and $record.source_group) { $record.source_group } else { Get-SourceGroupName -Outlet $record.canonical_outlet }
    if (-not $groupWeights.ContainsKey($groupName)) { $groupWeights[$groupName] = 0.0 }
    $groupWeights[$groupName] = [Math]::Round(([double]$groupWeights[$groupName] + [double]$record.content_weight), 2)
  }

  $ranked = @($groupWeights.GetEnumerator() | Sort-Object @{ Expression = "Value"; Descending = $true } | ForEach-Object { $_.Name })
  $thin = @($sourceGroupOrder | Where-Object { $_ -ne "Other" -and $ranked -notcontains $_ })
  return [pscustomobject][ordered]@{
    primary_drivers = @($ranked | Select-Object -First 2)
    secondary_sources = @($ranked | Select-Object -Skip 2 -First 3)
    thin_or_absent_coverage = @($thin)
  }
}

function Get-FramingCoverageGaps {
  param([object[]] $Records)

  $represented = @($Records | Select-Object -ExpandProperty source_group -Unique)
  $gaps = New-Object System.Collections.Generic.List[string]
  foreach ($groupName in $sourceGroupOrder) {
    if ($groupName -eq "Other") { continue }
    if ($represented -notcontains $groupName) {
      $gaps.Add("${groupName}: not represented in the current dataset.")
    }
    else {
      $groupRecords = @($Records | Where-Object { $_.source_group -eq $groupName })
      if ($groupRecords.Count -gt 0 -and @($groupRecords | Where-Object { $_.access_status -eq "metadata_only" }).Count -eq $groupRecords.Count) {
        $gaps.Add("${groupName}: limited metadata-only signal within the current dataset.")
      }
    }
  }
  return @($gaps.ToArray() | Select-Object -First 5)
}

# Record model creation normalizes every article into the shape consumed by clustering and report JSON.
function New-RecordModel {
  param(
    [object] $Row,
    [int] $Index
  )

  $title = Clean-AnalysisText -Text (Get-RecordValue -Row $Row -Name "title")
  $description = Clean-AnalysisText -Text (Get-RecordValue -Row $Row -Name "description")
  $articleText = Clean-AnalysisText -Text (Get-RecordValue -Row $Row -Name "article_text")
  $content = Clean-AnalysisText -Text (Get-RecordValue -Row $Row -Name "content")
  $outlet = Get-RecordValue -Row $Row -Name "outlet"
  $sourceName = Get-RecordValue -Row $Row -Name "source_name"
  $link = Get-RecordValue -Row $Row -Name "link"
  if (-not $link) {
    $link = Get-RecordValue -Row $Row -Name "url"
  }

  if (-not $outlet -and $sourceName) {
    $outlet = $sourceName
  }
  if (-not $outlet) {
    $outlet = "Unknown"
  }
  $canonicalOutlet = Get-NormalizedOutlet -Outlet $outlet -SourceName $sourceName
  $contentType = Get-ContentType -Title $title -Link $link
  $accessStatus = Get-RecordValue -Row $Row -Name "access_status"
  if (-not $accessStatus) {
    $accessStatus = Get-DefaultAccessStatus -CanonicalOutlet $canonicalOutlet -Title $title -Description $description -ArticleText $articleText
  }
  $accessStatus = $accessStatus.ToLowerInvariant()
  if ($accessStatus -notin @("full_text", "metadata_only", "blocked", "failed")) {
    $accessStatus = Get-DefaultAccessStatus -CanonicalOutlet $canonicalOutlet -Title $title -Description $description -ArticleText $articleText
  }

  $sourceRole = Get-RecordValue -Row $Row -Name "source_role"
  if (-not $sourceRole) {
    $sourceRole = Get-DefaultSourceRole -CanonicalOutlet $canonicalOutlet -AccessStatus $accessStatus
  }
  if ($sourceRole -notin @("primary_grounding", "supporting_source", "metadata_signal")) {
    $sourceRole = Get-DefaultSourceRole -CanonicalOutlet $canonicalOutlet -AccessStatus $accessStatus
  }
  if ($accessStatus -eq "failed") {
    $sourceRole = "supporting_source"
  }

  $contentWeight = Get-NumericRecordValue -Row $Row -Name "content_weight" -Default (Get-DefaultContentWeight -AccessStatus $accessStatus -SourceRole $sourceRole -CanonicalOutlet $canonicalOutlet)
  $contentWeight = [Math]::Max(0.0, [Math]::Min(1.0, $contentWeight))
  $sourceCategory = Get-RecordValue -Row $Row -Name "source_category"
  if (-not $sourceCategory) {
    $sourceCategory = Get-DefaultSourceCategory -CanonicalOutlet $canonicalOutlet
  }

  $text = (($title, $description, $articleText, $content) | Where-Object { $_ }) -join " "
  if ([string]::IsNullOrWhiteSpace($text)) {
    $accessStatus = "failed"
    $sourceRole = Get-DefaultSourceRole -CanonicalOutlet $canonicalOutlet -AccessStatus $accessStatus
    $contentWeight = 0.0
  }
  $entityText = (($title, $description) | Where-Object { $_ }) -join " "
  if (-not $entityText) {
    $entityText = $text
  }
  $titleTokens = @(Get-Tokens -Text (Normalize-Title -Title $title))
  $allTokens = @(Get-Tokens -Text $text)
  $entities = @(Get-EntitiesFromText -Text $entityText)
  $regions = @(Get-RegionsFromText -Text $text)
  $topicResult = Get-TopicResult -Tokens $allTokens -Text $text
  $topic = $topicResult.Primary
  $baseAnalysisWeight = Get-RecordWeight -ContentType $contentType -Topic $topic
  $hardNewsScore = Get-HardNewsScore -Text $text -Topic $topic -ContentType $contentType
  $newsQualityScore = Get-NumericRecordValue -Row $Row -Name "news_quality_score" -Default 0.0
  $newsQualitySignalScore = Get-NumericRecordValue -Row $Row -Name "news_quality_signal_score" -Default 0.0
  $newsQualityNoiseScore = Get-NumericRecordValue -Row $Row -Name "news_quality_noise_score" -Default 0.0
  $newsQualityReason = Get-RecordValue -Row $Row -Name "news_quality_reason"
  $providedRelevanceScore = Get-NumericRecordValue -Row $Row -Name "intelligence_relevance_score" -Default ([double]::NaN)
  $providedRelevanceReason = Get-RecordValue -Row $Row -Name "intelligence_relevance_reason"
  $hasProvidedQuality = ($null -ne $Row.PSObject.Properties["news_quality_score"])
  $hasProvidedRelevance = ($null -ne $Row.PSObject.Properties["intelligence_relevance_score"])
  if ($newsQualityScore -gt 0) {
    $hardNewsScore = [Math]::Round(($hardNewsScore + [Math]::Min(8, $newsQualityScore / 4)), 2)
  }
  $intelligenceRelevanceScore = if ($hasProvidedRelevance -and -not [double]::IsNaN($providedRelevanceScore)) {
    $providedRelevanceScore
  }
  elseif ($hasProvidedQuality) {
    $newsQualityScore
  }
  else {
    $hardNewsScore
  }
  $intelligenceRelevanceReason = if ($providedRelevanceReason) {
    $providedRelevanceReason
  }
  elseif ($newsQualityReason) {
    $newsQualityReason
  }
  else {
    "hard-news relevance inferred from article topic, entities, and source text"
  }
  if ($contentType -eq "Opinion" -and $hardNewsScore -ge 8) {
    $baseAnalysisWeight = [Math]::Max($baseAnalysisWeight, 0.35)
  }
  if ($contentType -in @("Entertainment", "Sports", "Culture", "Lifestyle") -and $hardNewsScore -ge 10) {
    $baseAnalysisWeight = [Math]::Max($baseAnalysisWeight, 0.32)
  }
  $analysisWeight = [Math]::Round(($baseAnalysisWeight * $contentWeight), 2)
  $topicHierarchy = Get-TopicHierarchy -Text $text -Topic $topic
  $sentiment = Get-SentimentScore -Text $text -Topic $topic -ContentType $contentType
  $narrativeDomain = Get-NarrativeDomainFromText -Text $text -Topic $topic
  $articleCategoryProfile = Get-ArticleCategoryProfile -Text $text -Topic $topic -Entities $entities -Regions $regions
  $frameProfile = Get-FrameProfile -Text $text
  $sourceGroup = Get-SourceGroupName -Outlet $canonicalOutlet

  $publishedRaw = Get-RecordValue -Row $Row -Name "published_at"
  $publishedAt = $null
  if ($publishedRaw) {
    try {
      $publishedAt = [datetime]::Parse($publishedRaw)
    }
    catch {
      $publishedAt = $null
    }
  }

  [pscustomobject][ordered]@{
    index = $Index
    outlet = $outlet
    canonical_outlet = $canonicalOutlet
    source_name = $sourceName
    content_type = $contentType
    access_status = $accessStatus
    source_role = $sourceRole
    source_category = $sourceCategory
    content_weight = [Math]::Round($contentWeight, 2)
    base_analysis_weight = $baseAnalysisWeight
    analysis_weight = $analysisWeight
    hard_news_score = $hardNewsScore
    intelligence_relevance_score = [Math]::Round($intelligenceRelevanceScore, 2)
    intelligence_relevance_reason = $intelligenceRelevanceReason
    news_quality_score = [Math]::Round($newsQualityScore, 2)
    news_quality_signal_score = [Math]::Round($newsQualitySignalScore, 2)
    news_quality_noise_score = [Math]::Round($newsQualityNoiseScore, 2)
    news_quality_reason = $newsQualityReason
    title = $title
    description = $description
    article_text = $articleText
    link = $link
    normalized_url = Normalize-Url -Url $link
    normalized_title = Normalize-Title -Title $title
    text = $text
    title_tokens = $titleTokens
    tokens = $allTokens
    entities = $entities
    regions = $regions
    narrative_domain = $narrativeDomain
    article_category = $articleCategoryProfile.category
    article_category_confidence = [Math]::Round([double]$articleCategoryProfile.confidence, 2)
    article_category_confidence_label = $articleCategoryProfile.confidence_label
    article_category_validated = [bool]$articleCategoryProfile.validated
    article_category_signals = @($articleCategoryProfile.signals)
    low_confidence_misc = -not [bool]$articleCategoryProfile.validated
    primary_frame = $frameProfile.primary_frame
    frames = @($frameProfile.frames)
    frame_confidence = [Math]::Round([double]$frameProfile.frame_confidence, 2)
    frame_evidence_terms = @($frameProfile.frame_evidence_terms)
    source_group = $sourceGroup
    used_in_framing_analysis = [bool]$frameProfile.used_in_framing_analysis
    topic = $topic
    primary_topic = $topicHierarchy.Primary
    secondary_topics = @($topicHierarchy.Secondary)
    topic_labels = @($topicResult.Labels)
    topic_confidence = $topicResult.Confidence
    topic_scores = $topicResult.ScoreText
    sentiment = $sentiment
    published_raw = $publishedRaw
    published_at = $publishedAt
  }
}

function Get-TimeProximityScore {
  param(
    [object] $Left,
    [object] $Right
  )

  if ($null -eq $Left -or $null -eq $Right) {
    return 0.0
  }

  $hours = [Math]::Abs(($Left - $Right).TotalHours)
  if ($hours -le 24) {
    return 0.08
  }
  if ($hours -le 72) {
    return 0.04
  }

  return 0.0
}

function Get-PrimaryClusterDomain {
  param([object] $Cluster)

  $domains = @()
  if ($Cluster.PSObject.Properties["narrative_domains"]) {
    $domains = @($Cluster.narrative_domains | Where-Object { $_ -and $_ -ne "General" })
  }

  if ($domains.Count -eq 0) {
    return "General"
  }

  return (@($domains | Group-Object | Sort-Object @{ Expression = "Count"; Descending = $true }, Name | Select-Object -First 1).Name)
}

function Get-StorySimilarity {
  param(
    [object] $Record,
    [object] $Cluster
  )

  $recordTitleTokens = @($Record.title_tokens | Where-Object { $broadClusterTokens -notcontains $_ })
  $clusterTitleTokens = @($Cluster.title_tokens | Where-Object { $broadClusterTokens -notcontains $_ })
  $recordTokens = @($Record.tokens | Where-Object { $broadClusterTokens -notcontains $_ })
  $clusterTokens = @($Cluster.tokens | Where-Object { $broadClusterTokens -notcontains $_ })

  $titleScore = Get-JaccardSimilarity -Left $recordTitleTokens -Right $clusterTitleTokens
  $tokenScore = Get-JaccardSimilarity -Left $recordTokens -Right $clusterTokens
  $entityScore = Get-JaccardSimilarity -Left $Record.entities -Right $Cluster.entities
  $topicScore = if (($Cluster.topics -contains $Record.topic) -and ($titleScore -ge 0.10 -or $tokenScore -ge 0.08 -or $entityScore -ge 0.20)) { 0.04 } else { 0.0 }
  $timeScore = Get-TimeProximityScore -Left $Record.published_at -Right $Cluster.latest_published_at
  $specificSharedEntities = @($Record.entities | Where-Object { $Cluster.entities -contains $_ -and $broadClusterEntities -notcontains $_ })
  $entityBoost = if ($specificSharedEntities.Count -gt 0) { [Math]::Min(0.12, $specificSharedEntities.Count * 0.04) } else { 0.0 }
  $impactOverlap = @($Record.tokens | Where-Object { $Cluster.tokens -contains $_ -and $impactTerms -contains $_ }).Count
  $impactBoost = if ($impactOverlap -gt 0) { [Math]::Min(0.08, $impactOverlap * 0.03) } else { 0.0 }
  $recordDomain = if ($Record.PSObject.Properties["narrative_domain"]) { $Record.narrative_domain } else { Get-NarrativeDomainFromText -Text $Record.text -Topic $Record.topic }
  $clusterDomain = Get-PrimaryClusterDomain -Cluster $Cluster

  if ($recordDomain -ne "General" -and $clusterDomain -ne "General" -and $recordDomain -ne $clusterDomain) {
    $hasStrongSharedEvidence = ($specificSharedEntities.Count -ge 2 -and $titleScore -ge 0.18 -and $tokenScore -ge 0.12)
    if (-not $hasStrongSharedEvidence) {
      return 0.0
    }
  }

  if ($titleScore -lt 0.12 -and $tokenScore -lt 0.10 -and $specificSharedEntities.Count -eq 0) {
    return 0.0
  }

  $score = ($titleScore * 0.40) + ($entityScore * 0.20) + ($tokenScore * 0.18) + $topicScore + $timeScore + $entityBoost + $impactBoost
  return [Math]::Min(1.0, [Math]::Round($score, 3))
}

function New-StoryClusters {
  param(
    [object[]] $Records,
    [double] $Threshold
  )

  $clusters = New-Object System.Collections.Generic.List[object]

  foreach ($record in $Records) {
    $bestCluster = $null
    $bestScore = 0.0

    foreach ($cluster in $clusters) {
      $score = Get-StorySimilarity -Record $record -Cluster $cluster
      if ($score -gt $bestScore) {
        $bestScore = $score
        $bestCluster = $cluster
      }
    }

    if ($bestCluster -and $bestScore -ge $Threshold) {
      $bestCluster.records.Add($record)
      $bestCluster.tokens = @($bestCluster.tokens + $record.tokens | Select-Object -Unique)
      $bestCluster.title_tokens = @($bestCluster.title_tokens + $record.title_tokens | Select-Object -Unique)
      $bestCluster.entities = @($bestCluster.entities + $record.entities | Select-Object -Unique)
      $bestCluster.topics = @($bestCluster.topics + $record.topic | Select-Object -Unique)
      $bestCluster.narrative_domains = @($bestCluster.narrative_domains + $record.narrative_domain | Where-Object { $_ } | Select-Object -Unique)
      $bestCluster.match_scores.Add($bestScore)
      if ($null -ne $record.published_at) {
        if ($null -eq $bestCluster.latest_published_at -or $record.published_at -gt $bestCluster.latest_published_at) {
          $bestCluster.latest_published_at = $record.published_at
        }
        if ($null -eq $bestCluster.earliest_published_at -or $record.published_at -lt $bestCluster.earliest_published_at) {
          $bestCluster.earliest_published_at = $record.published_at
        }
      }
      if ($record.title.Length -gt $bestCluster.title.Length) {
        $bestCluster.title = $record.title
      }
    }
    else {
      $recordsList = New-Object System.Collections.Generic.List[object]
      $recordsList.Add($record)
      $matchScores = New-Object System.Collections.Generic.List[double]
      $clusters.Add([pscustomobject]@{
        title = if ($record.title) { $record.title } else { "Untitled story" }
        tokens = @($record.tokens)
        title_tokens = @($record.title_tokens)
        entities = @($record.entities)
        topics = @($record.topic)
        narrative_domains = @($record.narrative_domain)
        earliest_published_at = $record.published_at
        latest_published_at = $record.published_at
        match_scores = $matchScores
        records = $recordsList
      })
    }
  }

  return @($clusters.ToArray())
}

function Format-Score {
  param([double] $Value)
  return ("{0:N2}" -f $Value)
}

function Add-TableSeparator {
  param([System.Collections.Generic.List[string]] $Lines, [int] $Columns)

  $parts = New-Object System.Collections.Generic.List[string]
  for ($i = 0; $i -lt $Columns; $i++) {
    $parts.Add("---")
  }
  $Lines.Add("| " + ($parts -join " | ") + " |")
}

function Get-ClusterImportance {
  param([object] $Cluster)

  $outletCount = @($Cluster.records | Select-Object -ExpandProperty canonical_outlet -Unique).Count
  $recordCount = $Cluster.records.Count
  $weightedRecordCount = Get-RecordWeightSum -Records ($Cluster.records | ForEach-Object { $_ })
  $joined = (($Cluster.records | Select-Object -ExpandProperty text) -join " ")
  $impactCount = Get-TermCount -Text $joined -Terms $impactTerms
  $geopoliticalCount = Get-TermCount -Text $joined -Terms $geopoliticalTerms
  $nationalCount = Get-TermCount -Text $joined -Terms $nationalSignificanceTerms
  $legalCount = Get-TermCount -Text $joined -Terms $legalProcessTerms
  $sensationalCount = Get-TermCount -Text $joined -Terms $sensationalTerms
  $specificEntityCount = @($Cluster.entities | Where-Object { $_ -and $broadClusterEntities -notcontains $_ }).Count
  $avgWeight = ($Cluster.records | Measure-Object analysis_weight -Average).Average
  if ($null -eq $avgWeight) {
    $avgWeight = 1.0
  }
  $avgHardNews = ($Cluster.records | Measure-Object hard_news_score -Average).Average
  if ($null -eq $avgHardNews) {
    $avgHardNews = 0
  }

  $topicImpact = 3
  if ($Cluster.topics -contains "World") { $topicImpact += 22 }
  if ($Cluster.topics -contains "Politics") { $topicImpact += 9 }
  if ($Cluster.topics -contains "Economy") { $topicImpact += 8 }
  if ($Cluster.topics -contains "Crime") { $topicImpact += 4 }
  if ($Cluster.topics -contains "Climate") { $topicImpact += 5 }
  if ($Cluster.topics -contains "Health") { $topicImpact += 3 }
  if ($Cluster.topics -contains "Technology") { $topicImpact += 3 }
  if ($Cluster.topics -contains "Entertainment") { $topicImpact -= 10 }
  if ($Cluster.topics -contains "Sports") { $topicImpact -= 10 }

  $emotionalCount = (Get-TermCount -Text $joined -Terms $framingGroups.Emotional) + (Get-TermCount -Text $joined -Terms $framingGroups.Outrage)
  $crossSourceScore = if ($outletCount -ge 3) { 70 } elseif ($outletCount -eq 2) { 45 } else { 6 }
  $coverageScore = if ($outletCount -eq 1) { [Math]::Min($weightedRecordCount, 3) * 3 } else { [Math]::Min($weightedRecordCount, 8) * 6 }
  $impactScore = [Math]::Min(16, $impactCount * 1.2)
  $geopoliticalScore = [Math]::Min(36, $geopoliticalCount * 3.0)
  $nationalScore = [Math]::Min(18, $nationalCount * 1.4)
  $entityScore = [Math]::Min(24, $specificEntityCount * 3.5)
  $qualityScore = [Math]::Round($avgWeight * 10, 1)
  $hardNewsScore = [Math]::Max(-8, [Math]::Min(18, $avgHardNews * 1.5))
  $emotionalPenalty = if ($outletCount -eq 1) { [Math]::Min(18, $emotionalCount * 1.8) } else { [Math]::Min(8, $emotionalCount * 0.4) }
  $sensationalPenalty = [Math]::Min(16, $sensationalCount * 1.8)
  $legalPenalty = if ($geopoliticalCount -eq 0 -and $outletCount -le 2) { [Math]::Min(14, $legalCount * 0.8) } else { [Math]::Min(5, $legalCount * 0.25) }
  $singleSourcePenalty = if ($outletCount -eq 1) { 0.62 } else { 1.0 }
  $lowSignalPenalty = if ($avgWeight -lt 0.45) { 0.45 } elseif ($avgWeight -lt 0.75) { 0.75 } else { 1.0 }
  $legalOnlyPenalty = if ($geopoliticalCount -eq 0 -and $legalCount -gt $nationalCount -and $outletCount -eq 1) { 0.72 } else { 1.0 }

  $score = (($crossSourceScore + $coverageScore + $topicImpact + $impactScore + $geopoliticalScore + $nationalScore + $entityScore + $qualityScore + $hardNewsScore) * $singleSourcePenalty * $lowSignalPenalty * $legalOnlyPenalty) - $emotionalPenalty - $sensationalPenalty - $legalPenalty
  return [Math]::Round([Math]::Max(0, $score), 1)
}

function Get-ClusterConfidence {
  param([object] $Cluster)

  $outletCount = @($Cluster.records | Select-Object -ExpandProperty canonical_outlet -Unique).Count
  $recordCount = $Cluster.records.Count
  $weightedRecordCount = Get-RecordWeightSum -Records ($Cluster.records | ForEach-Object { $_ })
  $avgWeight = ($Cluster.records | Measure-Object analysis_weight -Average).Average
  if ($null -eq $avgWeight) { $avgWeight = 1.0 }

  if ($outletCount -ge 3 -and $recordCount -ge 3 -and $weightedRecordCount -ge 2.0 -and $avgWeight -ge 0.65) {
    return [pscustomobject]@{ Level = "High"; Reason = "covered across all three outlets with multiple higher-signal records" }
  }
  if ($outletCount -ge 2 -and $avgWeight -ge 0.55) {
    return [pscustomobject]@{ Level = "Moderate"; Reason = "covered by more than one outlet, but evidence is narrower than a full three-outlet cluster" }
  }
  if ($recordCount -ge 2 -and $avgWeight -ge 0.65) {
    return [pscustomobject]@{ Level = "Moderate"; Reason = "multiple higher-signal records, but mostly from one outlet" }
  }

  return [pscustomobject]@{ Level = "Low"; Reason = "single-source, low-signal, or limited-record cluster" }
}

function Get-NarrativeLabel {
  param([object] $Cluster)

  $joined = (($Cluster.records | Select-Object -ExpandProperty text) -join " ")
  $domain = Get-NarrativeDomainFromText -Text $joined
  if ($domain -ne "General") {
    return $domain
  }
  $entities = @($Cluster.entities)

  if ($joined -match "(?i)military readiness|pentagon|defense spending|war spending|strategic fatigue|military cost|sustainability") {
    return "Military readiness and strategic cost"
  }
  if ($joined -match "(?i)\biran\b|houthi|red sea|missile|war|strike") {
    return "Geopolitical escalation"
  }
  if ($joined -match "(?i)paxton|cornyn|primary|runoff|maga|trump-backed") {
    return "Republican realignment"
  }
  if ($joined -match "(?i)immigration|migrant|deport|deportation|asylum|border|ice|dhs|due process|human rights") {
    return "Immigration enforcement and legal pressure"
  }
  if ($joined -match "(?i)redistricting|supreme court|judge|doj|lawsuit|ruling|injunction|federal authority|court order") {
    return "Institutional and legal conflict"
  }
  if ($joined -match "(?i)heatwave|climate|storm|wildfire|weather|temperature") {
    return "Public safety and climate risk"
  }
  if ($Cluster.topics -contains "Economy") {
    return "Economic uncertainty"
  }
  if ($Cluster.topics -contains "Crime") {
    return "Public safety and criminal justice"
  }
  if ($Cluster.topics -contains "Technology") {
    return "Technology and platform change"
  }

  return "General news development"
}

function Get-SuperclusterName {
  param([object] $Cluster)

  $joined = (($Cluster.records | Select-Object -ExpandProperty text) -join " ")
  return Get-NarrativeNameFromText -Text $joined -Fallback $Cluster.narrative_label
}

function Test-RecordFitsNarrativeName {
  param(
    [string] $NarrativeName,
    [object] $Record
  )

  if ([string]::IsNullOrWhiteSpace($NarrativeName) -or $null -eq $Record) {
    return $false
  }

  $text = (($Record.title, $Record.description, $Record.article_category, $Record.topic, $Record.primary_frame, (@($Record.frames) -join " "), (@($Record.entities) -join " "), (@($Record.regions) -join " ")) | Where-Object { $_ }) -join " "
  if ([string]::IsNullOrWhiteSpace($text)) {
    $text = [string]$Record.text
  }

  $evidence = @(Get-NarrativeAssignmentEvidence -NarrativeName $NarrativeName -Record $Record -Text $text)
  $contentEvidence = @($evidence | Where-Object { $_ -notin @("semantic_similarity", "source_cluster_similarity") })
  if ($contentEvidence.Count -eq 0) {
    return $false
  }

  if ($NarrativeName -match "(?i)Gaza|Palestinian|Hamas") {
    return (
      $evidence -contains "shared_major_entity" -and
      $evidence -contains "shared_keyword_family" -and
      $evidence.Count -ge 2
    )
  }

  if ($NarrativeName -match "(?i)Health|outbreak|Ebola|public safety|Oil|Hormuz|energy|immigration|asylum|border|deport") {
    return ($evidence -contains "shared_keyword_family" -and $evidence.Count -ge 2)
  }

  return ($evidence.Count -ge 2)
}

function Get-NarrativeAssignmentEvidence {
  param(
    [string] $NarrativeName,
    [object] $Record,
    [string] $Text
  )

  $signals = New-Object System.Collections.Generic.List[string]
  if ([string]::IsNullOrWhiteSpace($Text)) {
    $Text = [string]$Record.text
  }
  $text = [string]$Text
  $narrative = [string]$NarrativeName
  $semanticSimilarity = 0.0
  try { $semanticSimilarity = [double]$Record.semantic_similarity } catch {}
  $clusterConfidence = 0.0
  try { $clusterConfidence = [double]$Record.cluster_confidence } catch {}

  if ($semanticSimilarity -ge 0.50) { $signals.Add("semantic_similarity") }
  if ($clusterConfidence -ge 70) { $signals.Add("source_cluster_similarity") }

  $frames = ((@($Record.primary_frame) + @($Record.frames)) | Where-Object { $_ } | ForEach-Object { [string]$_ }) -join " "
  $categoryText = (($Record.article_category, $Record.topic, (@($Record.secondary_topics) -join " "), (@($Record.topic_labels) -join " ")) | Where-Object { $_ }) -join " "

  switch -Regex ($narrative) {
    "Iran|Kuwait|nuclear diplomacy|ceasefire" {
      if ($text -match "(?i)\b(iran|tehran|khamenei|kuwait|hormuz|u\.s\.|united states|israel|lebanon|hezbollah)\b") { $signals.Add("shared_major_entity") }
      if ($text -match "(?i)\b(nuclear|ceasefire|missile|strike|attack|sanctions|diplomacy|negotiations|military|regional conflict)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)diplomatic|security|military|regional stability") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)diplom|military|regional|sanction|security") { $signals.Add("shared_topic_category") }
      break
    }
    "Gaza|Palestinian|Hamas" {
      if ($text -match "(?i)\b(gaza|palestinian|palestinians|hamas|israel)\b") { $signals.Add("shared_major_entity") }
      if ($NarrativeName -match "(?i)humanitarian") {
        if ($text -match "(?i)\b(aid|humanitarian|displacement|displaced|civilian|famine|hospital|refugee|food|shelter|casualties)\b") { $signals.Add("shared_keyword_family") }
      }
      elseif ($NarrativeName -match "(?i)territorial") {
        if ($text -match "(?i)\b(territory|territorial|buffer zone|occupation|settlement|annexation|ground operation|incursion|displacement)\b") { $signals.Add("shared_keyword_family") }
      }
      else {
        if ($text -match "(?i)\b(aid|humanitarian|displacement|civilian|famine|hostage|strike|war|ceasefire)\b") { $signals.Add("shared_keyword_family") }
      }
      if ($frames -match "(?i)humanitarian|military|security|regional stability") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)humanitarian|military|regional|conflict") { $signals.Add("shared_topic_category") }
      break
    }
    "Hungarian|Hungary|Orban|Magyar" {
      if ($text -match "(?i)\b(hungary|hungarian|orban|magyar|tamas sulyok)\b") { $signals.Add("shared_major_entity") }
      if ($text -match "(?i)\b(prime minister|constitutional amendment|election|parliament|government|opposition|transition|party)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)political|domestic governance|institutional|legal") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)political|govern|election|institutional|legal") { $signals.Add("shared_topic_category") }
      break
    }
    "Colombian|Colombia" {
      if ($text -match "(?i)\b(colombia|colombian)\b") { $signals.Add("shared_country_region") }
      if ($text -match "(?i)\b(runoff|presidency|presidential election|candidate|campaign|vote|election)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)political|domestic governance|institutional") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)election|political|govern") { $signals.Add("shared_topic_category") }
      break
    }
    "Consumer spending|retail" {
      if ($text -match "(?i)\b(retail|consumer|spending|sales|profits|tax refunds|stores|quarter|earnings)\b") { $signals.Add("shared_keyword_family") }
      if ($text -match "(?i)\b(economy|economic outlook|market|inflation|fed|federal reserve)\b") { $signals.Add("shared_topic_category") }
      if ($frames -match "(?i)economic|market") { $signals.Add("shared_frame_tag") }
      break
    }
    "Oil|Hormuz|energy" {
      if ($text -match "(?i)\b(oil|hormuz|crude|tanker|shipping|opec|gas|fuel|energy|refinery|supply disruption)\b") { $signals.Add("shared_keyword_family") }
      if ($text -match "(?i)\b(iran|saudi|opec|hormuz|red sea)\b") { $signals.Add("shared_country_region") }
      if ($frames -match "(?i)economic|market|energy|regional stability") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)energy|economic|market") { $signals.Add("shared_topic_category") }
      break
    }
    "Health|outbreak|Ebola|public safety" {
      if ($text -match "(?i)\b(ebola|outbreak|virus|infection|disease|public health|who|cdc|cases|deaths|quarantine)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)public health|humanitarian") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)epidemic|public health|health|outbreak") { $signals.Add("shared_topic_category") }
      break
    }
    "immigration|asylum|border|deport" {
      if ($text -match "(?i)\b(immigration|asylum|border|deport|deportation|migrant|ice|dhs|refugee|visa|detention)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)immigration|domestic governance|legal|political") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)immigration|border|legal|govern") { $signals.Add("shared_topic_category") }
      break
    }
    "legal|court|judicial|election-law|domestic" {
      if ($text -match "(?i)\b(court|judge|lawsuit|doj|supreme court|ruling|law|congress|redistricting|election|government|investigation)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)legal|domestic governance|political|institutional") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)legal|judicial|political|govern|election") { $signals.Add("shared_topic_category") }
      break
    }
    "Regional military|military escalation|Lebanon|Beirut|Houthi|Red Sea" {
      if ($text -match "(?i)\b(lebanon|beirut|hezbollah|houthi|red sea|iran|israel)\b") { $signals.Add("shared_major_entity") }
      if ($text -match "(?i)\b(missile|strike|airstrike|bombing|military|warship|attack|drone|troops|defense)\b") { $signals.Add("shared_keyword_family") }
      if ($frames -match "(?i)military|security|regional stability") { $signals.Add("shared_frame_tag") }
      if ($categoryText -match "(?i)military|security|regional|conflict") { $signals.Add("shared_topic_category") }
      break
    }
    default {
      if ($narrative -match "(?i)general news|miscellaneous|various") { break }
      $tokens = @($narrative.ToLowerInvariant() -split "[^a-z0-9]+" | Where-Object { $_.Length -ge 5 } | Select-Object -Unique)
      $matchedTokens = @($tokens | Where-Object { $text -match "(?i)\b$([regex]::Escape($_))\b" })
      if ($matchedTokens.Count -ge 1) { $signals.Add("shared_keyword_family") }
      if ($matchedTokens.Count -ge 2) { $signals.Add("shared_topic_category") }
      if ($frames -and $categoryText -and $narrative -match "(?i)$([regex]::Escape($frames.Split(' ')[0]))") { $signals.Add("shared_frame_tag") }
    }
  }

  return @($signals.ToArray() | Select-Object -Unique)
}

function Test-IsValidNarrativeRecord {
  param(
    [object] $Record,
    [string] $NarrativeName
  )

  if ($null -eq $Record) { return $false }
  $assemblyValidated = Test-IsAssemblyValidatedRecord -Record $Record
  if ($Record.PSObject.Properties["exclude_from_narrative"] -and [bool]$Record.exclude_from_narrative) { return $false }
  if ($Record.PSObject.Properties["cluster_reject_reason"] -and -not [string]::IsNullOrWhiteSpace([string]$Record.cluster_reject_reason)) { return $false }
  if (-not $assemblyValidated -and $Record.PSObject.Properties["article_category"] -and [string]$Record.article_category -match "(?i)^Low-confidence miscellaneous article$") { return $false }
  if ($Record.PSObject.Properties["article_category_confidence"]) {
    try {
      if (-not $assemblyValidated -and [double]$Record.article_category_confidence -lt 70) { return $false }
    }
    catch {}
  }
  return (Test-RecordFitsNarrativeName -NarrativeName $NarrativeName -Record $Record)
}

function Get-ValidatedSuperclusterRecords {
  param([object] $Supercluster)

  $records = @($Supercluster.related_clusters | ForEach-Object { $_.records } | ForEach-Object { $_ })
  $validated = @(
    foreach ($record in @($records)) {
      if (Test-IsValidNarrativeRecord -Record $record -NarrativeName $Supercluster.name) {
        $record | Add-Member -NotePropertyName "exclude_from_narrative" -NotePropertyValue $false -Force
        $record | Add-Member -NotePropertyName "cluster_reject_reason" -NotePropertyValue "" -Force
        $record
      }
      else {
        $record | Add-Member -NotePropertyName "exclude_from_narrative" -NotePropertyValue $true -Force
        $record | Add-Member -NotePropertyName "cluster_reject_reason" -NotePropertyValue "Entity/topic mismatch" -Force
      }
    }
  )
  return @($validated)
}

function Test-EntityFitsTopic {
  param(
    [string] $Topic,
    [string] $Entity
  )

  if ([string]::IsNullOrWhiteSpace($Entity)) { return $false }
  if ([string]::IsNullOrWhiteSpace($Topic)) { return $true }

  $topicText = [string]$Topic
  $entityText = [string]$Entity

  if ($topicText -match "(?i)humanitarian|gaza|displacement|palestinian") {
    return ($entityText -match "(?i)\b(gaza|israel|palestine|palestinian|hamas|un|unrwa|red cross|egypt|jordan|lebanon)\b")
  }
  if ($topicText -match "(?i)epidemic|public health|health|outbreak|ebola") {
    return ($entityText -match "(?i)\b(ebola|who|cdc|congo|drc|uganda|health ministry|africa|virus|disease)\b")
  }
  if ($topicText -match "(?i)immigration|asylum|border|deport") {
    return ($entityText -match "(?i)\b(ice|dhs|homeland security|border|mexico|migrant|asylum|immigration|refugee|visa)\b")
  }
  if ($topicText -match "(?i)energy|oil|hormuz|market volatility") {
    return ($entityText -match "(?i)\b(opec|hormuz|iran|saudi|qatar|kuwait|red sea|oil|gas|energy|cnbc|bloomberg|financial times)\b")
  }
  if ($topicText -match "(?i)colombian|colombia") {
    return ($entityText -match "(?i)\b(colombia|colombian|abelardo|espriella|ivan cepeda|cepeda|gustavo petro|petro)\b")
  }
  if ($topicText -match "(?i)regional military|military escalation|security") {
    return ($entityText -match "(?i)\b(iran|iranian|israel|israeli|kuwait|lebanon|hezbollah|houthi|red sea|space force|pentagon|u\.s\.|us|united states|nato|irgc)\b")
  }
  if ($topicText -match "(?i)consumer|retail|economic|fiscal|inflation|trade") {
    return ($entityText -match "(?i)\b(federal reserve|fed|jerome powell|treasury|commerce|cnbc|retail|walmart|target|united states|u\.s\.|us)\b")
  }
  if ($topicText -match "(?i)election|political|governance|transition|legal|judicial") {
    return ($entityText -match "(?i)\b(colombia|hungary|orban|magyar|trump|congress|parliament|supreme court|doj|court|president|prime minister|government|party)\b")
  }

  return $true
}

function Get-NarrativeNameFromText {
  param(
    [string] $Text,
    [string] $Fallback = "General news development"
  )

  if ($Text -match "(?i)\b(iran|houthi|red sea|khamenei|tehran|missile|proxy warfare|internet blackout)\b") {
    $domain = Get-NarrativeDomainFromText -Text $Text
    if ($domain -ne "General") {
      return $domain
    }
    return "Iran and Kuwait escalation"
  }
  $domain = Get-NarrativeDomainFromText -Text $Text
  if ($domain -ne "General") {
    return $domain
  }
  if ($Text -match "(?i)\b(military readiness|pentagon|defense spending|war spending|strategic fatigue|military cost|sustainability)\b") {
    return "Military readiness and strategic cost"
  }
  if ($Text -match "(?i)\b(paxton|cornyn|texas runoff|texas senate|texas primary|senate primary|trump-backed|maga|texas gop)\b") {
    return "Texas GOP power struggle"
  }
  if ($Text -match "(?i)\b(immigration|migrant|deport|deportation|asylum|border|mexico|ice|dhs|due process|human rights|removal flight)\b") {
    return "US immigration crackdown and legal pressure"
  }
  if ($Text -match "(?i)\b(redistricting|voting rights|supreme court|judge|doj|ruling|lawsuit|injunction|federal authority|court order)\b") {
    return "Federal courts and election-law disputes"
  }
  if ($Text -match "(?i)\b(hungary|hungarian|orban|magyar|tamas sulyok)\b") {
    return "Hungarian political transition"
  }
  if ($Text -match "(?i)\b(colombia|colombian)\b" -and $Text -match "(?i)\b(election|runoff|presidency|presidential|candidate|vote|voters)\b") {
    return "Colombian election runoff"
  }
  if ($Text -match "(?i)\b(retail|consumer spending|consumer weakness|tax refunds|buy now, pay later|sales|profits)\b") {
    return "Consumer spending and retail outlook"
  }
  if ($Text -match "(?i)\b(heatwave|climate|temperature|storm|wildfire|flood)\b") {
    return "Climate and public-safety stress"
  }
  if ($Text -match "(?i)\b(inflation|recession|tariff|jobs|market|fed|budget|spending)\b") {
    return "Economic pressure and fiscal consequences"
  }

  return $Fallback
}

function Get-WhyThisMatters {
  param([string] $SuperclusterName)

  switch -Regex ($SuperclusterName) {
    "Iran-US ceasefire|nuclear diplomacy" { return "This narrative tracks negotiation and diplomacy signals separately from military escalation so diplomatic movement is not buried inside broader conflict coverage." }
    "Internet suppression" { return "This narrative isolates information-control and infrastructure restrictions as a distinct pressure point inside Iran-related coverage." }
    "Sanctions escalation" { return "This narrative separates economic coercion and sanctions pressure from kinetic military or diplomatic reporting." }
    "Gaza territorial" { return "This narrative tracks territorial control, displacement, and ground-operation signals separately from wider regional conflict coverage." }
    "Gaza humanitarian" { return "This narrative keeps aid access, civilian displacement, and humanitarian pressure distinct from direct military reporting." }
    "Regional military escalation" { return "This narrative tracks mobilization, proxy threats, missile activity, and military posture as a distinct escalation lane." }
    "Oil supply|Hormuz" { return "This narrative separates energy supply, shipping, and market volatility from direct military coverage." }
    "Iran and Kuwait" { return "This narrative centers on military escalation, regional deterrence, diplomatic uncertainty, and security pressure around Iran-linked developments." }
    "Hormuz|oil market" { return "This narrative separates energy-market and shipping consequences from direct military reporting so economic impact does not get buried inside conflict coverage." }
    "Ebola" { return "This narrative tracks a health outbreak as a distinct regional stability and public-health concern, separate from conflict or economic narratives." }
    "Gaza" { return "This narrative keeps Gaza unrest and humanitarian pressure distinct from Iran-centered security reporting." }
    "US domestic legal" { return "This narrative captures domestic court, election, and political-power disputes without merging them into foreign-policy coverage." }
    "Global military alignment" { return "This narrative tracks alliance, deployment, and military posture changes as distinct from single-theater conflict reporting." }
    "Iran" { return "This narrative links military readiness, regional deterrence, diplomatic uncertainty, and the costs of sustained security pressure." }
    "Military readiness|strategic cost" { return "This narrative links defense capacity, fiscal pressure, and the sustainability of extended security commitments." }
    "Texas GOP" { return "This narrative indicates how Trump-aligned politics may be reshaping Republican candidate selection and party incentives." }
    "Hungarian political" { return "This narrative tracks a political transition in Hungary through leadership turnover, constitutional pressure, and institutional control." }
    "Colombian election" { return "This narrative tracks electoral uncertainty, runoff dynamics, and the political direction of Colombia's presidency." }
    "Consumer spending|retail outlook" { return "This narrative tracks whether consumer demand, tax-refund timing, credit behavior, and retail earnings point to durable or fragile economic momentum." }
    "immigration" { return "This narrative connects enforcement policy, humanitarian pressure, court oversight, and cross-border diplomatic consequences." }
    "courts|election-law" { return "This narrative affects institutional authority, voting rules, and the legal boundaries of federal and state power." }
    "Climate" { return "This narrative highlights public-safety risk, infrastructure stress, and the growing operational impact of extreme weather." }
    "Economic" { return "This narrative points to downstream fiscal, market, or household consequences beyond the immediate headline." }
    default { return "This narrative matters because repeated coverage suggests a broader development rather than an isolated headline." }
  }
}

function Get-IntelligenceTopicName {
  param([string] $Narrative)

  switch -Regex ($Narrative) {
    "Iran-US ceasefire|nuclear diplomacy" { return "Iran Nuclear Diplomacy" }
    "Sanctions escalation" { return "Sanctions Pressure" }
    "Internet suppression" { return "Internet Suppression" }
    "Regional military escalation|Red Sea|Houthi|missile" { return "Regional Military Escalation" }
    "Gaza territorial" { return "Gaza Territorial Escalation" }
    "Gaza humanitarian|humanitarian displacement" { return "Humanitarian Displacement" }
    "Iran|Kuwait|Middle East|regional security" { return "Iran-Linked Security Pressure" }
    "Hormuz|oil market|crude|energy|Oil supply" { return "Oil Supply Instability" }
    "Ebola|epidemic|outbreak|Health" { return "Epidemic Risk" }
    "US domestic legal|Federal courts|election-law|Judicial|court" { return "US Domestic Legal Conflict" }
    "Global military alignment|NATO|alliance" { return "Global Military Alignment" }
    "Military readiness|strategic cost" { return "Military Readiness" }
    "immigration" { return "US Immigration Conflict" }
    "Texas GOP|Republican realignment|power struggle" { return "US Political Realignment" }
    "Economic pressure|fiscal" { return "Economic Pressure" }
    "Climate|public-safety stress" { return "Climate/Public Safety Risk" }
    default { return $Narrative }
  }
}

function Get-PresenceLevel {
  param(
    [double] $WeightedCount,
    [double] $Score,
    [int] $OutletCount
  )

  if ($WeightedCount -ge 4 -or $Score -ge 230 -or $OutletCount -ge 4) {
    return "Very High"
  }
  if ($WeightedCount -ge 2 -or $Score -ge 160 -or $OutletCount -ge 3) {
    return "High"
  }
  if ($WeightedCount -ge 1 -or $Score -ge 70 -or $OutletCount -ge 2) {
    return "Moderate"
  }

  return "Low"
}

function Get-TopicMomentum {
  param(
    [string[]] $Narratives,
    [double] $WeightedCount,
    [string[]] $Statuses
  )

  $joinedNarratives = (@($Narratives | Where-Object { $_ }) -join " ")
  if ($joinedNarratives -match "(?i)\b(iran|kuwait|hormuz|oil market|crude|red sea|global military alignment|nato|ebola|gaza)\b") {
    return "Rising"
  }

  $cleanStatuses = @($Statuses | Where-Object { $_ })
  if ($cleanStatuses -contains "Rising" -or $cleanStatuses -contains "Emerging") {
    return "Rising"
  }
  if ($cleanStatuses.Count -gt 0 -and @($cleanStatuses | Where-Object { $_ -eq "Declining" }).Count -eq $cleanStatuses.Count) {
    return "Declining"
  }
  if ($cleanStatuses -contains "Stable") {
    return "Stable"
  }
  if ($WeightedCount -ge 2) {
    return "Rising"
  }

  return "Stable"
}

function Get-CurrentCycleMomentum {
  param([object] $Supercluster)

  $name = [string]$Supercluster.name
  $weightedCount = [double]$Supercluster.weighted_record_count
  $sourceDiversity = @($Supercluster.outlets).Count
  $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $Supercluster)
  $fullTextCount = @($recordsInSupercluster | Where-Object { $_.access_status -eq "full_text" }).Count
  $metadataCount = @($recordsInSupercluster | Where-Object { $_.access_status -eq "metadata_only" }).Count

  $status = "Stable"
  $evidence = "current-cycle coverage is present but not expanding enough to mark as rising."

  if ($name -match "(?i)iran|kuwait|red sea|military readiness|global military alignment|nato") {
    $status = "Rising"
    $evidence = "active military, escalation, readiness, or alignment signal in current coverage."
  }
  elseif ($name -match "(?i)hormuz|oil market|crude|energy") {
    $status = "Rising"
    $evidence = "energy-market or shipping-risk signal tied to current regional pressure."
  }
  elseif ($name -match "(?i)ebola|epidemic|outbreak") {
    $status = "Rising"
    $evidence = "health-outbreak signal with regional public-safety relevance."
  }
  elseif ($name -match "(?i)gaza|humanitarian") {
    $status = "Rising"
    $evidence = "humanitarian unrest signal in current coverage."
  }
  elseif ($sourceDiversity -ge 2 -or $weightedCount -ge 2.0 -or $Supercluster.score -ge 120) {
    $status = "Rising"
    $evidence = "multiple source or repeated weighted coverage in the current dataset."
  }

  [pscustomobject][ordered]@{
    narrative = $name
    current_records = $weightedCount
    archive_window_records = $null
    percent_change = $null
    status = $status
    source_diversity = $sourceDiversity
    full_text_records = $fullTextCount
    metadata_records = $metadataCount
    evidence = $evidence
    method = "current-cycle heuristic"
  }
}

function Get-RegionsFromText {
  param([string] $Text)

  $regions = New-Object System.Collections.Generic.List[string]
  if ($Text -match "(?i)\b(iran|houthi|red sea|israel|gaza|tehran)\b") { $regions.Add("Middle East") }
  if ($Text -match "(?i)\b(texas|paxton|cornyn)\b") { $regions.Add("Texas") }
  if ($Text -match "(?i)\b(mexico|border|migrant|deport|asylum)\b") { $regions.Add("US-Mexico border") }
  if ($Text -match "(?i)\b(europe|france|uk|britain|heatwave)\b") { $regions.Add("Europe") }
  if ($Text -match "(?i)\b(ukraine|russia)\b") { $regions.Add("Eastern Europe") }
  if ($Text -match "(?i)\b(china|beijing)\b") { $regions.Add("China") }
  if ($Text -match "(?i)\b(washington|white house|congress|supreme court|doj)\b") { $regions.Add("Washington, DC") }

  return @($regions | Select-Object -Unique)
}

function Get-FramingDescription {
  param(
    [string] $Text,
    [string] $Outlet
  )

  if ($Outlet -match "(?i)^CNN$|NBC News") {
    if ($Text -match "(?i)\b(iran|israel|lebanon|gaza|missile|strike|military|ceasefire|war|drone)\b") {
      return "emphasized military escalation, strategic implications, and U.S. policy uncertainty"
    }
    if ($Text -match "(?i)\b(court|election|runoff|congress|administration|legal|political)\b") {
      return "emphasized domestic political consequences and institutional pressure"
    }
  }
  if ($Outlet -match "(?i)^AP News$|Associated Press") {
    return "focused on verified operational developments, official statements, and procedural facts"
  }
  if ($Outlet -match "(?i)^Al Jazeera$") {
    if ($Text -match "(?i)\b(gaza|lebanon|palestinian|civilian|humanitarian|displacement|aid|israel)\b") {
      return "emphasized humanitarian displacement, civilian impact, and regional consequences"
    }
    return "emphasized regional context and affected-population consequences"
  }
  if ($Outlet -match "(?i)^CNBC$|Bloomberg|Financial Times|Wall Street Journal|Yahoo Finance") {
    return "focused on market, fiscal, corporate, and economic consequences"
  }
  if ($Outlet -match "(?i)^Fox News$") {
    return "emphasized security-oriented framing, political conflict, and adversarial threat language"
  }
  if ($Outlet -match "(?i)BBC|France24|Guardian|Deutsche Welle") {
    if ($Text -match "(?i)\b(gaza|lebanon|israel|humanitarian|civilian|displacement|aid)\b") {
      return "emphasized international consequences, regional stability, and humanitarian impact"
    }
    if ($Text -match "(?i)\b(election|orban|magyar|hungary|colombia|constitutional amendment|president refuses)\b") {
      return "emphasized political transition, institutional control, and international implications"
    }
    return "emphasized international context and institutional consequences"
  }

  $frame = Get-DominantFramingGroup -Text $Text
  switch ($frame.Name) {
    "Institutional" { return "institutional/legal-process framing" }
    "Procedural" { return "procedural and official-statement framing" }
    "Conflict" { return "conflict-oriented framing" }
    "War" { return "military/security framing" }
    "Fear" { return "higher security- and urgency-focused framing" }
    "Outrage" { return "higher emotional-intensity framing" }
    "Partisan" { return "ideological or partisan-reference framing" }
    "Speculation" { return "uncertainty and possible-outcome framing" }
    "Certainty" { return "high-certainty declarative framing" }
    default { return "lower-intensity descriptive framing" }
  }
}

function Get-ContributionLevel {
  param(
    [int] $OutletCount,
    [int] $TotalCount
  )

  if ($OutletCount -le 0 -or $TotalCount -le 0) {
    return "Minimal Direct Coverage"
  }

  $share = $OutletCount / [double]$TotalCount
  if ($OutletCount -ge 4 -or $share -ge 0.60) {
    return "Very High Contribution"
  }
  if ($OutletCount -ge 3 -or $share -ge 0.40) {
    return "High Contribution"
  }
  if ($OutletCount -ge 2 -or $share -ge 0.20) {
    return "Moderate Contribution"
  }

  return "Low Contribution"
}

function Get-RecordWeightSum {
  param([AllowNull()][object] $Records)

  $sum = 0.0
  foreach ($record in @($Records | ForEach-Object { $_ })) {
    if ($record.PSObject.Properties["content_weight"] -and $null -ne $record.content_weight) {
      $sum += [double]$record.content_weight
    }
    else {
      $sum += 1.0
    }
  }

  return [Math]::Round($sum, 2)
}

function Get-ContributionLevelFromRecords {
  param(
    [AllowNull()][object] $OutletRecords,
    [AllowNull()][object] $AllRecords
  )

  $outletWeight = Get-RecordWeightSum -Records $OutletRecords
  $totalWeight = Get-RecordWeightSum -Records $AllRecords
  if ($outletWeight -le 0 -or $totalWeight -le 0) {
    return "Minimal Direct Coverage"
  }

  $share = $outletWeight / [double]$totalWeight
  if ($outletWeight -ge 4 -or $share -ge 0.60) {
    return "Very High Contribution"
  }
  if ($outletWeight -ge 3 -or $share -ge 0.40) {
    return "High Contribution"
  }
  if ($outletWeight -ge 1.5 -or $share -ge 0.20) {
    return "Moderate Contribution"
  }

  return "Low Contribution"
}

function Get-AccessMix {
  param([AllowNull()][object] $Records)

  $recordItems = @($Records | ForEach-Object { $_ })

  [pscustomobject][ordered]@{
    full = @($recordItems | Where-Object { $_.access_status -eq "full_text" }).Count
    metadata = @($recordItems | Where-Object { $_.access_status -eq "metadata_only" }).Count
    full_text = @($recordItems | Where-Object { $_.access_status -eq "full_text" }).Count
    metadata_only = @($recordItems | Where-Object { $_.access_status -eq "metadata_only" }).Count
    blocked = @($recordItems | Where-Object { $_.access_status -eq "blocked" }).Count
    failed = @($recordItems | Where-Object { $_.access_status -eq "failed" }).Count
    total = $recordItems.Count
    weighted_total = Get-RecordWeightSum -Records $recordItems
  }
}

function Get-CoverageDensityExactCounts {
  param([AllowNull()][object] $Records)

  $recordsList = @($Records | ForEach-Object { $_ })
  [pscustomobject][ordered]@{
    CNN = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "CNN" })
    FOX = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Fox News" })
    AP = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "AP News" })
    BBC = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "BBC News" })
    AJ = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Al Jazeera" })
    NBC = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "NBC News" })
    CNBC = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "CNBC" })
    Guardian = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "The Guardian" })
    DW = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Deutsche Welle" })
    France24 = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "France24" })
    Reuters = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Reuters" })
    YahooFinance = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Yahoo Finance" })
    FT = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Financial Times" })
    Bloomberg = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Bloomberg" })
    WSJ = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Wall Street Journal" })
    Politico = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Politico" })
    Axios = Get-AccessMix -Records @($recordsList | Where-Object { $_.canonical_outlet -eq "Axios" })
  }
}

function Format-CoverageMix {
  param([AllowNull()][object] $Records)

  $mix = Get-AccessMix -Records $Records
  $parts = New-Object System.Collections.Generic.List[string]
  if ($mix.full_text -gt 0) { $parts.Add("$($mix.full_text) full") }
  if ($mix.metadata_only -gt 0) { $parts.Add("$($mix.metadata_only) metadata") }
  if ($mix.blocked -gt 0) { $parts.Add("$($mix.blocked) headline-only") }
  if ($mix.failed -gt 0) { $parts.Add("$($mix.failed) failed") }

  if ($parts.Count -eq 0) {
    return "0"
  }

  return ($parts -join "; ")
}

function Get-RecurringEntityGroupCount {
  param([AllowNull()][object] $Records)

  $counts = @{}
  foreach ($record in @($Records | ForEach-Object { $_ })) {
    foreach ($entity in @($record.entities | Where-Object { $_ -and $broadClusterEntities -notcontains $_ })) {
      if (-not $counts.ContainsKey($entity)) {
        $counts[$entity] = 0
      }
      $counts[$entity]++
    }
  }

  return @($counts.GetEnumerator() | Where-Object { $_.Value -ge 2 }).Count
}

function Get-RecurringNarrativeDomainCount {
  param([AllowNull()][object] $Records)

  return @(
    $Records |
      Where-Object { $_.narrative_domain -and $_.narrative_domain -ne "General" } |
      Group-Object narrative_domain |
      Where-Object { $_.Count -ge 2 }
  ).Count
}

function Get-MinimumNarrativeDiversityCount {
  param(
    [AllowNull()][object] $Records,
    [int] $RecurringEntityGroupCount,
    [int] $RecurringNarrativeDomainCount
  )

  $recordCount = @($Records | ForEach-Object { $_ }).Count
  $recurringGroupCount = [Math]::Max($RecurringEntityGroupCount, $RecurringNarrativeDomainCount)

  if ($recordCount -ge 25 -and $recurringGroupCount -ge 4) {
    return 4
  }
  if ($recordCount -ge 20 -and $recurringGroupCount -ge 3) {
    return 3
  }

  return 0
}

function Get-DiversityClusterName {
  param([object] $Cluster)

  $domains = @()
  if ($Cluster.PSObject.Properties["narrative_domains"]) {
    $domains = @($Cluster.narrative_domains | Where-Object { $_ -and $_ -ne "General" })
  }

  if ($domains.Count -gt 0) {
    return (@($domains | Group-Object | Sort-Object @{ Expression = "Count"; Descending = $true }, Name | Select-Object -First 1).Name)
  }

  $joined = (($Cluster.records | Select-Object -ExpandProperty text) -join " ")
  return Get-NarrativeNameFromText -Text $joined -Fallback $Cluster.narrative_label
}

function New-DiversitySupercluster {
  param(
    [string] $Name,
    [AllowNull()][object] $Clusters,
    [switch] $DiversityPromoted
  )

  $clusterItems = @($Clusters | ForEach-Object { $_ })
  $recordsInSupercluster = @($clusterItems | ForEach-Object { $_.records } | ForEach-Object { $_ })
  if ($recordsInSupercluster.Count -eq 0) {
    return $null
  }

  $outlets = @($recordsInSupercluster | Select-Object -ExpandProperty canonical_outlet -Unique)
  $entities = @($clusterItems | ForEach-Object { $_.entities } | Where-Object { $_ -and $broadClusterEntities -notcontains $_ } | Select-Object -Unique | Select-Object -First 10)
  $weightedRecordCount = Get-RecordWeightSum -Records $recordsInSupercluster
  $avgClusterImportance = ($clusterItems | Measure-Object importance_score -Average).Average
  if ($null -eq $avgClusterImportance) {
    $avgClusterImportance = 0
  }

  $crossSourceScore = if ($outlets.Count -ge 3) { 90 } elseif ($outlets.Count -eq 2) { 55 } else { 10 }
  $densityScore = [Math]::Min(70, $weightedRecordCount * 8)
  $recurrenceScore = [Math]::Min(40, $clusterItems.Count * 8)
  $entityScore = [Math]::Min(32, $entities.Count * 4)
  $score = [Math]::Round(($crossSourceScore + $densityScore + $recurrenceScore + $entityScore + ($avgClusterImportance * 0.35)), 1)
  $confidence = if ($outlets.Count -ge 3 -and $recordsInSupercluster.Count -ge 3) { "High" } elseif ($outlets.Count -ge 2) { "Moderate" } else { "Low" }

  [pscustomobject][ordered]@{
    name = $Name
    score = $score
    confidence = $confidence
    why_this_matters = Get-WhyThisMatters -SuperclusterName $Name
    outlets = $outlets
    missing_outlets = @($coreOutlets | Where-Object { $outlets -notcontains $_ })
    cluster_count = $clusterItems.Count
    record_count = $recordsInSupercluster.Count
    weighted_record_count = $weightedRecordCount
    shared_entities = $entities
    related_clusters = @($clusterItems | Sort-Object importance_score -Descending | Select-Object -First 6)
    diversity_promoted = [bool]$DiversityPromoted
  }
}

function Add-NarrativeDiversity {
  param(
    [AllowNull()][object] $Superclusters,
    [AllowNull()][object] $RankedClusters,
    [int] $MinimumNarratives
  )

  $superclusterList = @($Superclusters | ForEach-Object { $_ })
  $rankedClusterList = @($RankedClusters | ForEach-Object { $_ })

  if ($MinimumNarratives -le 0 -or $superclusterList.Count -eq 0) {
    return @($superclusterList)
  }

  $selected = New-Object System.Collections.Generic.List[object]
  $selectedNames = @{}

  foreach ($supercluster in $superclusterList) {
    if ($selected.Count -ge $MinimumNarratives) {
      break
    }

    $key = ([string]$supercluster.name).ToLowerInvariant()
    if (-not $selectedNames.ContainsKey($key)) {
      $selected.Add($supercluster)
      $selectedNames[$key] = $true
    }
  }

  if ($selected.Count -lt $MinimumNarratives) {
    $candidateGroups = @(
      foreach ($group in @($rankedClusterList | Group-Object { Get-DiversityClusterName -Cluster $_ })) {
        $clusterItems = @($group.Group)
        $recordsInGroup = @($clusterItems | ForEach-Object { $_.records } | ForEach-Object { $_ })
        if ([string]::IsNullOrWhiteSpace($group.Name) -or $group.Name -eq "General news development" -or $recordsInGroup.Count -eq 0) {
          continue
        }

        $maxImportance = ($clusterItems | Measure-Object importance_score -Maximum).Maximum
        if ($null -eq $maxImportance) {
          $maxImportance = 0
        }

        [pscustomobject][ordered]@{
          name = $group.Name
          clusters = $clusterItems
          score = [Math]::Round(([double]$maxImportance + (Get-RecordWeightSum -Records $recordsInGroup) * 8 + (@($recordsInGroup | Select-Object -ExpandProperty canonical_outlet -Unique).Count * 12)), 1)
        }
      }
    ) | Sort-Object @{ Expression = "score"; Descending = $true }, name

    foreach ($candidate in $candidateGroups) {
      if ($selected.Count -ge $MinimumNarratives) {
        break
      }

      $key = ([string]$candidate.name).ToLowerInvariant()
      if ($selectedNames.ContainsKey($key)) {
        continue
      }

      $promoted = New-DiversitySupercluster -Name $candidate.name -Clusters $candidate.clusters -DiversityPromoted
      if ($null -ne $promoted) {
        $selected.Add($promoted)
        $selectedNames[$key] = $true
      }
    }
  }

  $final = New-Object System.Collections.Generic.List[object]
  $finalNames = @{}
  foreach ($item in $selected) {
    $key = ([string]$item.name).ToLowerInvariant()
    if (-not $finalNames.ContainsKey($key)) {
      $final.Add($item)
      $finalNames[$key] = $true
    }
  }

  foreach ($item in $superclusterList) {
    $key = ([string]$item.name).ToLowerInvariant()
    if (-not $finalNames.ContainsKey($key)) {
      $final.Add($item)
      $finalNames[$key] = $true
    }
  }

  return @($final.ToArray())
}

function Get-DominantFramingGroup {
  param([string] $Text)

  $bestName = "Low signal"
  $bestCount = 0

  foreach ($name in $framingGroups.Keys) {
    $count = Get-TermCount -Text $Text -Terms $framingGroups[$name]
    if ($count -gt $bestCount) {
      $bestCount = $count
      $bestName = $name
    }
  }

  return [pscustomobject]@{
    Name = $bestName
    Count = $bestCount
  }
}

function Get-OutletToneProfile {
  param([object[]] $GroupRecords)

  $joined = (($GroupRecords | Select-Object -ExpandProperty text) -join " ")
  $trumpPos = if ($joined -match "\btrump\b") { Get-TermCount -Text $joined -Terms $trumpPositive } else { 0 }
  $trumpNeg = if ($joined -match "\btrump\b") { Get-TermCount -Text $joined -Terms $trumpNegative } else { 0 }
  $rightSignal = (Get-TermCount -Text $joined -Terms $ideologicalRightTerms) + $trumpPos
  $leftSignal = (Get-TermCount -Text $joined -Terms $ideologicalLeftTerms) + $trumpNeg
  $leanIndex = [Math]::Max(-5, [Math]::Min(5, $rightSignal - $leftSignal))

  [pscustomobject]@{
    Emotional = Get-TermCount -Text $joined -Terms $framingGroups.Emotional
    Fear = Get-TermCount -Text $joined -Terms $framingGroups.Fear
    Outrage = Get-TermCount -Text $joined -Terms $framingGroups.Outrage
    Certainty = Get-TermCount -Text $joined -Terms $framingGroups.Certainty
    Speculation = Get-TermCount -Text $joined -Terms $framingGroups.Speculation
    Procedural = Get-TermCount -Text $joined -Terms $framingGroups.Procedural
    Partisan = Get-TermCount -Text $joined -Terms $framingGroups.Partisan
    Conflict = Get-TermCount -Text $joined -Terms $framingGroups.Conflict
    Institutional = Get-TermCount -Text $joined -Terms $framingGroups.Institutional
    TrumpPositive = $trumpPos
    TrumpNegative = $trumpNeg
    LeanIndex = $leanIndex
    RightSignal = $rightSignal
    LeftSignal = $leftSignal
  }
}

function Format-LeanGraph {
  param([int] $Score)

  $positions = @("L", "-", "-", "-", "-", "C", "-", "-", "-", "-", "R")
  $index = [Math]::Max(0, [Math]::Min(10, $Score + 5))
  $positions[$index] = "X"
  return ($positions -join "")
}

function Convert-CountsToTopItems {
  param(
    [hashtable] $Counts,
    [int] $Limit = 10
  )

  return @(
    foreach ($key in $Counts.Keys) {
      [pscustomobject]@{ Name = $key; Count = $Counts[$key] }
    }
  ) | Sort-Object @{ Expression = "Count"; Descending = $true }, Name | Select-Object -First $Limit
}

function Get-HistoricalRecordModels {
  param(
    [string] $Root,
    [string] $CurrentInput,
    [int] $Days
  )

  $paths = New-Object System.Collections.Generic.List[string]

  if ($Root -and (Test-Path -LiteralPath $Root)) {
    foreach ($file in Get-ChildItem -LiteralPath $Root -Recurse -File -Filter "combined_articles_*.csv") {
      $paths.Add($file.FullName)
    }
  }

  if ($CurrentInput -and (Test-Path -LiteralPath $CurrentInput)) {
    $currentFullPath = (Resolve-Path -LiteralPath $CurrentInput).Path
    if ($paths -notcontains $currentFullPath) {
      $paths.Add($currentFullPath)
    }
  }

  $cutoff = (Get-Date).AddDays(-1 * $Days)
  $models = New-Object System.Collections.Generic.List[object]
  $index = 1

  foreach ($path in ($paths | Select-Object -Unique)) {
    $fileDate = $null
    if ((Split-Path -Path $path -Leaf) -match "(\d{4}-\d{2}-\d{2})") {
      try {
        $fileDate = [datetime]::Parse($Matches[1])
      }
      catch {
        $fileDate = $null
      }
    }

    if ($null -ne $fileDate -and $fileDate -lt $cutoff) {
      continue
    }

    foreach ($row in @(Import-Csv -LiteralPath $path)) {
      if (Test-IsNprInputRow -Row $row) {
        continue
      }
      $model = New-RecordModel -Row $row -Index $index
      $model | Add-Member -NotePropertyName archive_date -NotePropertyValue $fileDate -Force
      $model | Add-Member -NotePropertyName archive_file -NotePropertyValue (Split-Path -Path $path -Leaf) -Force
      $models.Add($model)
      $index++
    }
  }

  return @($models.ToArray())
}

$rows = @(Import-Csv -LiteralPath $InputPath | Where-Object { -not (Test-IsNprInputRow -Row $_) })
if ($rows.Count -eq 0) {
  throw "No non-NPR rows were loaded from '$InputPath'."
}

$records = New-Object System.Collections.Generic.List[object]
for ($i = 0; $i -lt $rows.Count; $i++) {
  $records.Add((New-RecordModel -Row $rows[$i] -Index ($i + 1)))
}

$allRecords = @($records.ToArray())
$pythonQualityByIndex = @{}
$pythonFilterAvailable = $false
if ($pythonPreAiAnalysis -and $pythonPreAiAnalysis.PSObject.Properties["records"]) {
  foreach ($preRecord in @($pythonPreAiAnalysis.records)) {
    if ($null -ne $preRecord.PSObject.Properties["index"] -and $null -ne $preRecord.index) {
      $pythonQualityByIndex[[int]$preRecord.index] = $preRecord
    }
  }
  $pythonFilterAvailable = ($pythonQualityByIndex.Count -gt 0)

  foreach ($record in $allRecords) {
    if ($pythonQualityByIndex.ContainsKey([int]$record.index)) {
      $preRecord = $pythonQualityByIndex[[int]$record.index]
      foreach ($pair in @(
          @{ Name = "python_used_for_analysis"; Value = if ($preRecord.PSObject.Properties["used_for_analysis"]) { [bool]$preRecord.used_for_analysis } else { $true } },
          @{ Name = "python_reject_reason"; Value = if ($preRecord.PSObject.Properties["reject_reason"]) { [string]$preRecord.reject_reason } else { "" } },
          @{ Name = "python_cluster_id"; Value = if ($preRecord.PSObject.Properties["cluster_id"]) { [string]$preRecord.cluster_id } else { "" } },
          @{ Name = "python_cluster_name"; Value = if ($preRecord.PSObject.Properties["cluster_name"]) { [string]$preRecord.cluster_name } else { "" } },
          @{ Name = "cluster_confidence"; Value = if ($preRecord.PSObject.Properties["cluster_confidence"]) { [double]$preRecord.cluster_confidence } else { 0.0 } },
          @{ Name = "matched_entities"; Value = if ($preRecord.PSObject.Properties["matched_entities"]) { @($preRecord.matched_entities) } else { @() } },
          @{ Name = "matched_topics"; Value = if ($preRecord.PSObject.Properties["matched_topics"]) { @($preRecord.matched_topics) } else { @() } },
          @{ Name = "matched_frames"; Value = if ($preRecord.PSObject.Properties["matched_frames"]) { @($preRecord.matched_frames) } else { @() } },
          @{ Name = "semantic_similarity"; Value = if ($preRecord.PSObject.Properties["semantic_similarity"]) { [double]$preRecord.semantic_similarity } else { 0.0 } },
          @{ Name = "cluster_validation_signal_count"; Value = if ($preRecord.PSObject.Properties["cluster_validation_signal_count"]) { [int]$preRecord.cluster_validation_signal_count } else { 0 } },
          @{ Name = "cluster_reject_reason"; Value = if ($preRecord.PSObject.Properties["cluster_reject_reason"]) { [string]$preRecord.cluster_reject_reason } else { "" } },
          @{ Name = "exclude_from_narrative"; Value = if ($preRecord.PSObject.Properties["exclude_from_narrative"]) { [bool]$preRecord.exclude_from_narrative } else { $false } },
          @{ Name = "python_relevance_score"; Value = if ($preRecord.PSObject.Properties["relevance_score"]) { [double]$preRecord.relevance_score } else { $record.intelligence_relevance_score } },
          @{ Name = "primary_frame"; Value = if ($preRecord.PSObject.Properties["primary_frame"]) { [string]$preRecord.primary_frame } else { $record.primary_frame } },
          @{ Name = "frames"; Value = if ($preRecord.PSObject.Properties["frames"]) { @($preRecord.frames) } else { @($record.frames) } },
          @{ Name = "frame_confidence"; Value = if ($preRecord.PSObject.Properties["frame_confidence"]) { [double]$preRecord.frame_confidence } else { [double]$record.frame_confidence } },
          @{ Name = "frame_evidence_terms"; Value = if ($preRecord.PSObject.Properties["frame_evidence_terms"]) { @($preRecord.frame_evidence_terms) } else { @($record.frame_evidence_terms) } },
          @{ Name = "source_group"; Value = if ($preRecord.PSObject.Properties["source_group"]) { [string]$preRecord.source_group } else { $record.source_group } },
          @{ Name = "used_in_framing_analysis"; Value = if ($preRecord.PSObject.Properties["used_in_framing_analysis"]) { [bool]$preRecord.used_in_framing_analysis } else { [bool]$record.used_in_framing_analysis } },
          @{ Name = "assembly_pool_eligible"; Value = if ($preRecord.PSObject.Properties["assembly_pool_eligible"]) { [bool]$preRecord.assembly_pool_eligible } else { $false } },
          @{ Name = "assembly_pool_reason"; Value = if ($preRecord.PSObject.Properties["assembly_pool_reason"]) { [string]$preRecord.assembly_pool_reason } else { "" } },
          @{ Name = "assembly_rejection_reason"; Value = if ($preRecord.PSObject.Properties["assembly_rejection_reason"]) { [string]$preRecord.assembly_rejection_reason } else { "" } },
          @{ Name = "candidate_id"; Value = if ($preRecord.PSObject.Properties["candidate_id"]) { [string]$preRecord.candidate_id } else { "" } },
          @{ Name = "canonical_story_name"; Value = if ($preRecord.PSObject.Properties["canonical_story_name"]) { [string]$preRecord.canonical_story_name } else { "" } },
          @{ Name = "promotion_status"; Value = if ($preRecord.PSObject.Properties["promotion_status"]) { [string]$preRecord.promotion_status } else { "" } },
          @{ Name = "evidence_strength"; Value = if ($preRecord.PSObject.Properties["evidence_strength"]) { [string]$preRecord.evidence_strength } else { "" } }
        )) {
        $record | Add-Member -NotePropertyName $pair.Name -NotePropertyValue $pair.Value -Force
      }
    }
    else {
      $record | Add-Member -NotePropertyName "python_used_for_analysis" -NotePropertyValue $true -Force
      $record | Add-Member -NotePropertyName "python_reject_reason" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "python_cluster_id" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "python_cluster_name" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "cluster_confidence" -NotePropertyValue 0.0 -Force
      $record | Add-Member -NotePropertyName "matched_entities" -NotePropertyValue @() -Force
      $record | Add-Member -NotePropertyName "matched_topics" -NotePropertyValue @() -Force
      $record | Add-Member -NotePropertyName "matched_frames" -NotePropertyValue @() -Force
      $record | Add-Member -NotePropertyName "semantic_similarity" -NotePropertyValue 0.0 -Force
      $record | Add-Member -NotePropertyName "cluster_validation_signal_count" -NotePropertyValue 0 -Force
      $record | Add-Member -NotePropertyName "cluster_reject_reason" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "exclude_from_narrative" -NotePropertyValue $false -Force
      $record | Add-Member -NotePropertyName "python_relevance_score" -NotePropertyValue $record.intelligence_relevance_score -Force
      $record | Add-Member -NotePropertyName "assembly_pool_eligible" -NotePropertyValue $false -Force
      $record | Add-Member -NotePropertyName "assembly_pool_reason" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "assembly_rejection_reason" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "candidate_id" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "canonical_story_name" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "promotion_status" -NotePropertyValue "" -Force
      $record | Add-Member -NotePropertyName "evidence_strength" -NotePropertyValue "" -Force
    }
  }
}
else {
  foreach ($record in $allRecords) {
    $record | Add-Member -NotePropertyName "python_used_for_analysis" -NotePropertyValue $true -Force
    $record | Add-Member -NotePropertyName "python_reject_reason" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "python_cluster_id" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "python_cluster_name" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "cluster_confidence" -NotePropertyValue 0.0 -Force
    $record | Add-Member -NotePropertyName "matched_entities" -NotePropertyValue @() -Force
    $record | Add-Member -NotePropertyName "matched_topics" -NotePropertyValue @() -Force
    $record | Add-Member -NotePropertyName "matched_frames" -NotePropertyValue @() -Force
    $record | Add-Member -NotePropertyName "semantic_similarity" -NotePropertyValue 0.0 -Force
    $record | Add-Member -NotePropertyName "cluster_validation_signal_count" -NotePropertyValue 0 -Force
    $record | Add-Member -NotePropertyName "cluster_reject_reason" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "exclude_from_narrative" -NotePropertyValue $false -Force
    $record | Add-Member -NotePropertyName "python_relevance_score" -NotePropertyValue $record.intelligence_relevance_score -Force
    $record | Add-Member -NotePropertyName "assembly_pool_eligible" -NotePropertyValue $false -Force
    $record | Add-Member -NotePropertyName "assembly_pool_reason" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "assembly_rejection_reason" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "candidate_id" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "canonical_story_name" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "promotion_status" -NotePropertyValue "" -Force
    $record | Add-Member -NotePropertyName "evidence_strength" -NotePropertyValue "" -Force
  }
}

function Test-IsAssemblyValidatedRecord {
  param([object] $Record)

  if ($null -eq $Record) {
    return $false
  }

  $assemblyEligible = $Record.PSObject.Properties["assembly_pool_eligible"] -and [bool]$Record.assembly_pool_eligible
  $clustered = $Record.PSObject.Properties["python_cluster_id"] -and -not [string]::IsNullOrWhiteSpace([string]$Record.python_cluster_id)
  $notExcluded = -not ($Record.PSObject.Properties["exclude_from_narrative"] -and [bool]$Record.exclude_from_narrative)
  $notRejected = -not ($Record.PSObject.Properties["promotion_status"] -and [string]$Record.promotion_status -match "(?i)^Rejected")
  $notAssemblyRejected = -not ($Record.PSObject.Properties["assembly_rejection_reason"] -and -not [string]::IsNullOrWhiteSpace([string]$Record.assembly_rejection_reason))
  $signalCount = if ($Record.PSObject.Properties["cluster_validation_signal_count"]) {
    try { [int]$Record.cluster_validation_signal_count } catch { 0 }
  }
  else {
    0
  }

  return ($assemblyEligible -and $clustered -and $notExcluded -and $notRejected -and $notAssemblyRejected -and $signalCount -ge 2)
}

$intelligenceRecords = @(
  $allRecords | Where-Object {
    $assemblyValidated = Test-IsAssemblyValidatedRecord -Record $_
    $_.python_used_for_analysis -and
    (-not $pythonFilterAvailable -or $_.python_cluster_id) -and
    -not $_.exclude_from_narrative -and
    $_.analysis_weight -ge 0.30 -and
    $_.intelligence_relevance_score -ge 6 -and
    $_.hard_news_score -ge 2 -and
    ($assemblyValidated -or (-not $_.low_confidence_misc -and $_.article_category_confidence -ge 70)) -and
    ($_.news_quality_noise_score -lt 8 -or $_.news_quality_signal_score -ge 15) -and
    $_.content_type -notin @("Entertainment", "Sports", "Culture", "Lifestyle", "Wellness", "LocalIncident") -and
    -not (Test-BoilerplateText -Text $_.text)
  }
)
if ($intelligenceRecords.Count -eq 0) {
  $intelligenceRecords = @(
    $allRecords |
      Where-Object {
        $assemblyValidated = Test-IsAssemblyValidatedRecord -Record $_
        $_.python_used_for_analysis -and
        (-not $pythonFilterAvailable -or $_.python_cluster_id) -and
        -not $_.exclude_from_narrative -and
        ($assemblyValidated -or (-not $_.low_confidence_misc -and $_.article_category_confidence -ge 70)) -and
        -not (Test-BoilerplateText -Text $_.text)
      } |
      Sort-Object `
        @{ Expression = "intelligence_relevance_score"; Descending = $true },
        @{ Expression = "hard_news_score"; Descending = $true },
        @{ Expression = "analysis_weight"; Descending = $true } |
      Select-Object -First ([Math]::Min(10, $allRecords.Count))
  )
  if ($intelligenceRecords.Count -eq 0) {
    Write-Warning "No records passed article-category confidence validation; narrative generation will run with no intelligence records."
  }
}

$downweightedRecords = @($allRecords | Where-Object { $intelligenceRecords -notcontains $_ })

$clusters = @(New-StoryClusters -Records $intelligenceRecords -Threshold $StorySimilarityThreshold)
$rankedClusters = @(
  foreach ($cluster in $clusters) {
    $cluster | Add-Member -NotePropertyName importance_score -NotePropertyValue (Get-ClusterImportance -Cluster $cluster) -Force
    $confidence = Get-ClusterConfidence -Cluster $cluster
    $cluster | Add-Member -NotePropertyName confidence -NotePropertyValue $confidence.Level -Force
    $cluster | Add-Member -NotePropertyName confidence_reason -NotePropertyValue $confidence.Reason -Force
    $cluster | Add-Member -NotePropertyName narrative_label -NotePropertyValue (Get-NarrativeLabel -Cluster $cluster) -Force
    $cluster
  }
) | Sort-Object importance_score -Descending
$crossSourceClusters = @(
  $clusters |
    Where-Object { @($_.records | Select-Object -ExpandProperty canonical_outlet -Unique).Count -ge 2 } |
    Sort-Object importance_score -Descending
)

$superclusters = @(
  foreach ($group in @($rankedClusters | Group-Object { Get-SuperclusterName -Cluster $_ })) {
    $clusterItems = @($group.Group)
    $rawRecordsInSupercluster = @($clusterItems | ForEach-Object { $_.records } | ForEach-Object { $_ })
    $recordsInSupercluster = @($rawRecordsInSupercluster | Where-Object { Test-IsValidNarrativeRecord -NarrativeName $group.Name -Record $_ })
    if ($recordsInSupercluster.Count -eq 0) { continue }
    $outlets = @($recordsInSupercluster | Select-Object -ExpandProperty canonical_outlet -Unique)
    $entities = @($recordsInSupercluster | ForEach-Object { $_.entities } | Where-Object { $_ -and $broadClusterEntities -notcontains $_ -and (Test-EntityFitsTopic -Topic $group.Name -Entity $_) } | Select-Object -Unique | Select-Object -First 10)
    $joinedSuperclusterText = (($recordsInSupercluster | Select-Object -ExpandProperty text) -join " ")
    $weightedRecordCount = Get-RecordWeightSum -Records $recordsInSupercluster
    $geopoliticalCount = Get-TermCount -Text $joinedSuperclusterText -Terms $geopoliticalTerms
    $nationalCount = Get-TermCount -Text $joinedSuperclusterText -Terms $nationalSignificanceTerms
    $legalCount = Get-TermCount -Text $joinedSuperclusterText -Terms $legalProcessTerms
    $sensationalCount = Get-TermCount -Text $joinedSuperclusterText -Terms $sensationalTerms
    $avgClusterImportance = ($clusterItems | Measure-Object importance_score -Average).Average
    if ($null -eq $avgClusterImportance) {
      $avgClusterImportance = 0
    }
    $crossSourceScore = if ($outlets.Count -ge 3) { 120 } elseif ($outlets.Count -eq 2) { 75 } else { 8 }
    $densityScore = [Math]::Min(70, $weightedRecordCount * 7)
    $recurrenceScore = [Math]::Min(48, $clusterItems.Count * 8)
    $entityScore = [Math]::Min(36, $entities.Count * 4)
    $geopoliticalScore = [Math]::Min(65, $geopoliticalCount * 3.5)
    $nationalScore = [Math]::Min(30, $nationalCount * 1.5)
    $averageImportanceScore = [Math]::Min(45, $avgClusterImportance * 0.35)
    $nameBoost = switch -Regex ($group.Name) {
      "Iran|Military readiness|regional security" { 35; break }
      "Texas GOP|power struggle" { 18; break }
      "immigration" { 4; break }
      "courts|election-law" { 0; break }
      default { 0 }
    }
    $legalPenalty = if ($geopoliticalCount -eq 0) { [Math]::Min(28, $legalCount * 0.75) } else { [Math]::Min(8, $legalCount * 0.2) }
    $sensationalPenalty = [Math]::Min(22, $sensationalCount * 1.8)
    $singleSourcePenalty = if ($outlets.Count -eq 1) { 0.55 } else { 1.0 }
    $score = (($crossSourceScore + $densityScore + $recurrenceScore + $entityScore + $geopoliticalScore + $nationalScore + $averageImportanceScore + $nameBoost) * $singleSourcePenalty) - $legalPenalty - $sensationalPenalty
    $confidence = if ($outlets.Count -ge 3 -and $recordsInSupercluster.Count -ge 3) { "High" } elseif ($outlets.Count -ge 2) { "Moderate" } else { "Low" }

    [pscustomobject][ordered]@{
      name = $group.Name
      score = [Math]::Round($score, 1)
      confidence = $confidence
      why_this_matters = Get-WhyThisMatters -SuperclusterName $group.Name
      outlets = $outlets
      missing_outlets = @($coreOutlets | Where-Object { $outlets -notcontains $_ })
      cluster_count = $clusterItems.Count
      record_count = $recordsInSupercluster.Count
      weighted_record_count = $weightedRecordCount
      shared_entities = $entities
      related_clusters = @($clusterItems | Sort-Object importance_score -Descending | Select-Object -First 6)
    }
  }
) | Sort-Object score -Descending

$recurringEntityGroupCount = Get-RecurringEntityGroupCount -Records $intelligenceRecords
$recurringNarrativeDomainCount = Get-RecurringNarrativeDomainCount -Records $intelligenceRecords
$minimumNarrativeCount = Get-MinimumNarrativeDiversityCount `
  -Records $intelligenceRecords `
  -RecurringEntityGroupCount $recurringEntityGroupCount `
  -RecurringNarrativeDomainCount $recurringNarrativeDomainCount

if ($minimumNarrativeCount -gt 0) {
  if ($minimumNarrativeCount -gt $TopItems) {
    $TopItems = $minimumNarrativeCount
  }
  $superclusters = @(Add-NarrativeDiversity `
      -Superclusters $superclusters `
      -RankedClusters $rankedClusters `
      -MinimumNarratives $minimumNarrativeCount)
}

$diversityPromotedCount = @($superclusters | Where-Object { $_.PSObject.Properties["diversity_promoted"] -and $_.diversity_promoted }).Count
$narrativeDiversityApplied = ($minimumNarrativeCount -gt 0)

$topStorySuperclusters = @(
  $superclusters |
    Where-Object { @(Get-ValidatedSuperclusterRecords -Supercluster $_).Count -gt 0 } |
    Where-Object { $_.confidence -in @("High", "Moderate") } |
    Select-Object -First 7
)
$topStoryNames = @($topStorySuperclusters | Select-Object -ExpandProperty name)
$otherNotableSuperclusters = @(
  $superclusters |
    Where-Object { $topStoryNames -notcontains $_.name } |
    Where-Object { @(Get-ValidatedSuperclusterRecords -Supercluster $_).Count -gt 0 } |
    Where-Object { $_.record_count -ge 1 -and $_.score -ge 45 } |
    Select-Object -First 6
)

$currentNarrativeCounts = @{}
foreach ($supercluster in $superclusters) {
  $currentNarrativeCounts[$supercluster.name] = $supercluster.weighted_record_count
}

$duplicateUrlGroups = @(
  $allRecords |
    Where-Object { $_.normalized_url } |
    Group-Object normalized_url |
    Where-Object { $_.Count -gt 1 }
)

$topicGroups = @($intelligenceRecords | Group-Object topic | Sort-Object Count -Descending)
$outletGroups = @($intelligenceRecords | Group-Object canonical_outlet | Sort-Object Name)
$newsRecords = @($intelligenceRecords | Where-Object { $_.content_type -eq "News" })
$newsOutletGroups = @($newsRecords | Group-Object canonical_outlet | Sort-Object Name)
$contentTypeGroups = @($allRecords | Group-Object content_type | Sort-Object Count -Descending)
$entityCounts = Get-EntityCounts -Records $intelligenceRecords
$historicalRecords = @()
if (-not $NoHistoricalTrends) {
  $historicalRecords = @(Get-HistoricalRecordModels -Root $ArchiveRoot -CurrentInput $InputPath -Days $HistoricalDays)
}

$lines = New-Object System.Collections.Generic.List[string]
$lines.Add("")
$lines.Add("---")
$lines.Add("")
$lines.Add("# Advanced News Analysis")
$lines.Add("")
$lines.Add("These sections use local keyword, entity, timing, and overlap heuristics. Treat the scores as directional signals, not formal ratings.")
$lines.Add("")

$lines.Add("## Narrative Superclusters")
$lines.Add("")
$lines.Add("| Rank | Narrative | Score | Confidence | Outlets | Why This Matters |")
Add-TableSeparator -Lines $lines -Columns 6
$superRank = 1
foreach ($supercluster in @($superclusters | Select-Object -First $TopItems)) {
  $lines.Add("| $superRank | $($supercluster.name -replace '\|', '/') | $(Format-Score $supercluster.score) | $($supercluster.confidence) | $($supercluster.outlets -join ', ') | $($supercluster.why_this_matters -replace '\|', '/') |")
  $superRank++
}
$lines.Add("")
if ($narrativeDiversityApplied) {
  $lines.Add("Narrative diversity guardrail applied: $($intelligenceRecords.Count) intelligence records, $recurringEntityGroupCount recurring entity groups, and $recurringNarrativeDomainCount recurring narrative domains required at least $minimumNarrativeCount distinct top narrative lanes.")
  $lines.Add("")
}

$narrativeMomentum = @()
if (-not $NoHistoricalTrends -and $historicalRecords.Count -gt 0) {
  $historicalNarrativeCounts = @{}
  foreach ($record in $historicalRecords) {
    $name = Get-NarrativeNameFromText -Text $record.text -Fallback $record.topic
    if (-not $historicalNarrativeCounts.ContainsKey($name)) {
      $historicalNarrativeCounts[$name] = 0
    }
    $historicalNarrativeCounts[$name] = [Math]::Round(([double]$historicalNarrativeCounts[$name] + [double]$record.content_weight), 2)
  }

  $narrativeMomentum = @(
    foreach ($name in @($currentNarrativeCounts.Keys | Sort-Object)) {
      $currentCount = $currentNarrativeCounts[$name]
      $historicalCount = if ($historicalNarrativeCounts.ContainsKey($name)) { $historicalNarrativeCounts[$name] } else { 0 }
      $change = if ($historicalCount -gt 0) { [Math]::Round((($currentCount - $historicalCount) / [double]$historicalCount) * 100, 0) } else { $null }
      $status = if ($historicalCount -eq 0) { "Rising" } elseif ($change -ge 50) { "Rising" } elseif ($change -le -50) { "Declining" } else { "Stable" }
      [pscustomobject][ordered]@{
        narrative = $name
        current_records = $currentCount
        archive_window_records = $historicalCount
        percent_change = $change
        status = $status
        source_diversity = @(@($superclusters | Where-Object { $_.name -eq $name } | Select-Object -First 1).outlets).Count
        evidence = if ($historicalCount -eq 0) { "new narrative in the current archive window." } elseif ($change -ge 50) { "current weighted coverage is at least 50% above the archive window." } elseif ($change -le -50) { "current weighted coverage is at least 50% below the archive window." } else { "current weighted coverage is broadly in line with the archive window." }
        method = "historical comparison"
      }
    }
  ) | Sort-Object @{ Expression = "current_records"; Descending = $true }, narrative
}

if ($narrativeMomentum.Count -eq 0) {
  $narrativeMomentum = @(
    foreach ($supercluster in @($superclusters | Select-Object -First $TopItems)) {
      Get-CurrentCycleMomentum -Supercluster $supercluster
    }
  ) | Sort-Object @{ Expression = { switch ($_.status) { "Rising" { 3 } "Stable" { 2 } "Declining" { 1 } default { 0 } } }; Descending = $true },
      @{ Expression = "current_records"; Descending = $true },
      narrative
}

$lines.Add("## Narrative Momentum")
$lines.Add("")
$lines.Add("| Momentum | Narrative | Current Signal | Source Diversity | Evidence |")
Add-TableSeparator -Lines $lines -Columns 5
foreach ($statusName in @("Rising", "Stable", "Declining")) {
  $items = @($narrativeMomentum | Where-Object { $_.status -eq $statusName } | Select-Object -First $TopItems)
  if ($items.Count -eq 0) {
    $lines.Add("| $statusName | None detected in current dataset | - | - | - |")
    continue
  }

  foreach ($item in $items) {
    $sourceDiversity = if ($item.PSObject.Properties["source_diversity"]) { $item.source_diversity } else { "-" }
    $evidence = if ($item.PSObject.Properties["evidence"]) { $item.evidence } else { "" }
    $lines.Add("| $statusName | $($item.narrative -replace '\|', '/') | $(Format-Score ([double]$item.current_records)) weighted records | $sourceDiversity | $($evidence -replace '\|', '/') |")
  }
}
$lines.Add("")

$topicIntelligenceRows = @(
  foreach ($supercluster in @($topStorySuperclusters + $otherNotableSuperclusters)) {
    $validatedTopicRecords = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    if ($validatedTopicRecords.Count -eq 0) { continue }
    $momentumItem = @($narrativeMomentum | Where-Object { $_.narrative -eq $supercluster.name } | Select-Object -First 1)
    $weightedTopicCount = Get-RecordWeightSum -Records $validatedTopicRecords
    $topicOutlets = @($validatedTopicRecords | Select-Object -ExpandProperty canonical_outlet -Unique)
    $topicEntities = @($validatedTopicRecords | ForEach-Object { $_.entities } | Where-Object { $_ -and $broadClusterEntities -notcontains $_ -and (Test-EntityFitsTopic -Topic $supercluster.name -Entity $_) } | Select-Object -Unique | Select-Object -First 5)
    [pscustomobject][ordered]@{
      topic = Get-IntelligenceTopicName -Narrative $supercluster.name
      narrative = $supercluster.name
      weighted_count = [double]$weightedTopicCount
      score = [double]$supercluster.score
      outlet_count = @($topicOutlets).Count
      momentum_status = if ($momentumItem) { $momentumItem.status } else { "" }
      entities = @($topicEntities)
    }
  }
)

$topicIntelligence = @(
  foreach ($group in @($topicIntelligenceRows | Group-Object topic)) {
    $weightedCount = [Math]::Round((($group.Group | Measure-Object weighted_count -Sum).Sum), 2)
    $maxScore = (($group.Group | Measure-Object score -Maximum).Maximum)
    $outletCount = (($group.Group | Measure-Object outlet_count -Maximum).Maximum)
    $statuses = @($group.Group | Select-Object -ExpandProperty momentum_status)
    $narratives = @($group.Group | Select-Object -ExpandProperty narrative)
    [pscustomobject][ordered]@{
      topic = $group.Name
      presence = Get-PresenceLevel -WeightedCount $weightedCount -Score $maxScore -OutletCount $outletCount
      momentum = Get-TopicMomentum -Narratives $narratives -WeightedCount $weightedCount -Statuses $statuses
      weighted_signal = $weightedCount
      source_diversity = $outletCount
      related_narratives = @($narratives | Select-Object -Unique)
      key_entities = @($group.Group | ForEach-Object { $_.entities } | Where-Object { $_ -and (Test-EntityFitsTopic -Topic $group.Name -Entity $_) } | Select-Object -Unique | Select-Object -First 8)
    }
  }
) | Sort-Object `
  @{ Expression = { switch ($_.presence) { "Very High" { 4 } "High" { 3 } "Moderate" { 2 } default { 1 } } }; Descending = $true },
  @{ Expression = "weighted_signal"; Descending = $true },
  topic

$lines.Add("## Top Stories Today")
$lines.Add("")
$lines.Add("| Rank | Story Cluster | Narrative Label | Importance | Confidence | Outlets | Topic | Shared Entities |")
Add-TableSeparator -Lines $lines -Columns 8
$rank = 1
foreach ($cluster in @($rankedClusters | Select-Object -First $TopItems)) {
  $outlets = @($cluster.records | Select-Object -ExpandProperty canonical_outlet -Unique)
  $topic = @($cluster.topics | Group-Object | Sort-Object Count -Descending | Select-Object -First 1).Name
  $entities = @($cluster.entities | Where-Object { $broadClusterEntities -notcontains $_ } | Select-Object -First 5)
  $confidence = ($cluster.records | Measure-Object topic_confidence -Average).Average
  $lines.Add("| $rank | $($cluster.title -replace '\|', '/') | $($cluster.narrative_label) | $(Format-Score $cluster.importance_score) | $($cluster.confidence) | $($outlets -join ', ') | $topic ($(Format-Score $confidence)) | $($entities -join ', ') |")
  $rank++
}
$lines.Add("")

if ($downweightedRecords.Count -gt 0) {
  $lines.Add("Lower-signal article types are downweighted or excluded from story ranking so entertainment, sports, culture, lifestyle, and opinion records do not dominate the intelligence summary.")
  $lines.Add("")
}

$lines.Add("## Topic Intelligence")
$lines.Add("")
$lines.Add("| Topic | Presence | Momentum | Source Diversity | Weighted Signal | Related Narratives |")
Add-TableSeparator -Lines $lines -Columns 6
foreach ($item in @($topicIntelligence | Select-Object -First $TopItems)) {
  $lines.Add("| $($item.topic -replace '\|', '/') | $($item.presence) | $($item.momentum) | $($item.source_diversity) | $(Format-Score $item.weighted_signal) | $(([string]::Join("<br>", @($item.related_narratives))) -replace "\|", "/") |")
}
$lines.Add("")

$lines.Add("## Taxonomy Breakdown")
$lines.Add("")
$lines.Add("| Taxonomy | Stories | Weighted Signal | Avg Confidence | Top Examples |")
Add-TableSeparator -Lines $lines -Columns 5
foreach ($group in $topicGroups) {
  $examples = @($group.Group | Select-Object -First 3 | ForEach-Object { "$($_.canonical_outlet): $($_.title)" })
  $avgConfidence = ($group.Group | Measure-Object topic_confidence -Average).Average
  $lines.Add("| $($group.Name) | $($group.Count) | $(Format-Score (Get-RecordWeightSum -Records @($group.Group))) | $(Format-Score $avgConfidence) | $(([string]::Join("<br>", $examples)) -replace "\|", "/") |")
}
$lines.Add("")

$lines.Add("## Content Type Mix")
$lines.Add("")
$lines.Add("| Type | Records | Notes |")
Add-TableSeparator -Lines $lines -Columns 3
foreach ($group in $contentTypeGroups) {
  $examples = @($group.Group | Select-Object -First 2 | ForEach-Object { "$($_.canonical_outlet): $($_.title)" })
  $lines.Add("| $($group.Name) | $($group.Count) | $(([string]::Join("<br>", $examples)) -replace "\|", "/") |")
}
$lines.Add("")

$lines.Add("## Cross-Source Story Matching")
$lines.Add("")
if ($crossSourceClusters.Count -eq 0) {
  $lines.Add("No cross-source story clusters were detected at the current similarity threshold. Try lowering `-StorySimilarityThreshold` to `0.14` if the day has related stories with very different headlines.")
}
else {
  foreach ($cluster in @($crossSourceClusters | Select-Object -First $TopItems)) {
    $outlets = @($cluster.records | Select-Object -ExpandProperty canonical_outlet -Unique)
    $topics = @($cluster.records | Select-Object -ExpandProperty topic -Unique)
    $entities = @($cluster.entities | Where-Object { $broadClusterEntities -notcontains $_ } | Select-Object -First 8)
    $missingOutlets = @($coreOutlets | Where-Object { $outlets -notcontains $_ })
    $avgMatch = if ($cluster.match_scores.Count -gt 0) { ($cluster.match_scores | Measure-Object -Average).Average } else { 1.0 }
    $lines.Add("### $($cluster.title)")
    $lines.Add("")
    $lines.Add("- Narrative label: $($cluster.narrative_label)")
    $lines.Add("- Outlets: $($outlets -join ', ')")
    if ($missingOutlets.Count -gt 0) {
      $lines.Add("- Minimal Direct Coverage in this story cluster: $($missingOutlets -join ', ')")
    }
    $lines.Add("- Topics: $($topics -join ', ')")
    $lines.Add("- Importance score: $(Format-Score $cluster.importance_score)")
    $lines.Add("- Confidence: $($cluster.confidence) - $($cluster.confidence_reason)")
    $lines.Add("- Avg match score: $(Format-Score $avgMatch)")
    if ($entities.Count -gt 0) {
      $lines.Add("- Shared entities/signals: $($entities -join ', ')")
    }
    foreach ($outletGroup in @($cluster.records | Group-Object canonical_outlet | Sort-Object Name)) {
      $joinedOutletText = (($outletGroup.Group | Select-Object -ExpandProperty text) -join " ")
      $framing = Get-FramingDescription -Text $joinedOutletText -Outlet $outletGroup.Name
      $titles = @($outletGroup.Group | Select-Object -First 2 | ForEach-Object { $_.title })
      $lines.Add("- $($outletGroup.Name): $framing; $($outletGroup.Count) record(s). Examples: $($titles -join ' / ')")
    }
    $lines.Add("")
  }
}
$lines.Add("")

$lines.Add("## Consensus vs Disagreement")
$lines.Add("")
$consensus = New-Object System.Collections.Generic.List[object]
$disagreement = New-Object System.Collections.Generic.List[object]
foreach ($cluster in $crossSourceClusters) {
  $claimRecords = @($cluster.records | Where-Object { $_.content_weight -ge 0.75 })
  $scores = @($claimRecords | Select-Object -ExpandProperty sentiment)
  if ($scores.Count -lt 2) {
    continue
  }
  $range = (($scores | Measure-Object -Maximum).Maximum - ($scores | Measure-Object -Minimum).Minimum)
  if ($range -le 0.2) {
    $consensus.Add([pscustomobject]@{ title = $cluster.title; range = $range; outlets = @($claimRecords | Select-Object -ExpandProperty canonical_outlet -Unique) -join ", "; evidence_weight = Get-RecordWeightSum -Records $claimRecords })
  }
  elseif ($range -ge 0.45) {
    $disagreement.Add([pscustomobject]@{ title = $cluster.title; range = $range; outlets = @($claimRecords | Select-Object -ExpandProperty canonical_outlet -Unique) -join ", "; evidence_weight = Get-RecordWeightSum -Records $claimRecords })
  }
}

$lines.Add("**Potential Consensus**")
$lines.Add("")
if ($consensus.Count -eq 0) {
  $lines.Add("- No clear consensus clusters detected.")
}
else {
  foreach ($item in @($consensus | Sort-Object range | Select-Object -First 5)) {
    $lines.Add("- $($item.title) across $($item.outlets) (sentiment range $(Format-Score $item.range))")
  }
}
$lines.Add("")
$lines.Add("**Potential Disagreement**")
$lines.Add("")
if ($disagreement.Count -eq 0) {
  $lines.Add("- No clear disagreement clusters detected.")
}
else {
  foreach ($item in @($disagreement | Sort-Object range -Descending | Select-Object -First 5)) {
    $lines.Add("- $($item.title) across $($item.outlets) (sentiment range $(Format-Score $item.range))")
  }
}
$lines.Add("")

$lines.Add("## What Was Missing")
$lines.Add("")
$missingSignals = @(
  foreach ($supercluster in @($superclusters | Select-Object -First $TopItems)) {
    $outlets = @($supercluster.outlets)
    $missingOutlets = @($supercluster.missing_outlets)
    if ($missingOutlets.Count -gt 0) {
      [pscustomobject]@{
        Story = $supercluster.name
        Narrative = $supercluster.name
        Present = ($outlets -join ", ")
        Missing = ($missingOutlets -join ", ")
        Confidence = $supercluster.confidence
      }
    }
  }
)
if ($missingSignals.Count -eq 0) {
  $lines.Add("- The top ranked clusters appeared across all configured outlets.")
}
else {
  foreach ($item in $missingSignals) {
    $lines.Add("- $($item.Narrative): higher contribution from $($item.Present); Minimal Direct Coverage from $($item.Missing). Confidence: $($item.Confidence).")
  }
}
$lines.Add("")

$lines.Add("## Media Contradiction Signals")
$lines.Add("")
$contradictionClusters = @(
  foreach ($cluster in $crossSourceClusters) {
    $scores = @($cluster.records | Select-Object -ExpandProperty sentiment)
    if ($scores.Count -lt 2) {
      continue
    }
    $range = (($scores | Measure-Object -Maximum).Maximum - ($scores | Measure-Object -Minimum).Minimum)
    $frames = @($cluster.records | ForEach-Object { (Get-DominantFramingGroup -Text $_.text).Name } | Select-Object -Unique)
    if ($range -ge 0.35 -or $frames.Count -ge 3) {
      [pscustomobject]@{ Cluster = $cluster; Range = $range; Frames = $frames }
    }
  }
)
if ($contradictionClusters.Count -eq 0) {
  $lines.Add("- No strong opposing-narrative signals detected.")
}
else {
  foreach ($item in @($contradictionClusters | Sort-Object Range -Descending | Select-Object -First 5)) {
    $lines.Add("### $($item.Cluster.title)")
    $lines.Add("")
    $lines.Add("- Sentiment range: $(Format-Score $item.Range)")
    $lines.Add("- Frames detected: $($item.Frames -join ', ')")
    foreach ($record in $item.Cluster.records) {
      $frame = Get-DominantFramingGroup -Text $record.text
      $lines.Add("- $($record.canonical_outlet) [$($record.content_type)]: $($frame.Name) framing, sentiment $(Format-Score $record.sentiment)")
    }
    $lines.Add("")
  }
}
$lines.Add("")

$lines.Add("## Duplicate Detection")
$lines.Add("")
$lines.Add("- Duplicate URLs detected: $($duplicateUrlGroups.Count)")
$similarDuplicateClusters = @($clusters | Where-Object { $_.records.Count -gt @($_.records | Select-Object -ExpandProperty canonical_outlet -Unique).Count })
$lines.Add("- Similar-title duplicate clusters: $($similarDuplicateClusters.Count)")
foreach ($cluster in @($similarDuplicateClusters | Select-Object -First 5)) {
  $lines.Add("- $($cluster.title) ($($cluster.records.Count) records)")
}
$lines.Add("")

$lines.Add("## Sentiment By Outlet")
$lines.Add("")
$lines.Add("News-only rows are shown here so opinion and analysis do not distort straight-news tone metrics.")
$lines.Add("")
$lines.Add("| Outlet | News Stories | Avg Sentiment | Negative | Neutral | Positive |")
Add-TableSeparator -Lines $lines -Columns 6
foreach ($group in $newsOutletGroups) {
  $avg = ($group.Group | Measure-Object sentiment -Average).Average
  $negative = @($group.Group | Where-Object { $_.sentiment -lt -0.15 }).Count
  $positive = @($group.Group | Where-Object { $_.sentiment -gt 0.15 }).Count
  $neutral = $group.Count - $negative - $positive
  $lines.Add("| $($group.Name) | $($group.Count) | $(Format-Score $avg) | $negative | $neutral | $positive |")
}
$lines.Add("")

$lines.Add("## Sentiment By Content Type")
$lines.Add("")
$lines.Add("| Content Type | Records | Avg Sentiment |")
Add-TableSeparator -Lines $lines -Columns 3
foreach ($group in $contentTypeGroups) {
  $avg = ($group.Group | Measure-Object sentiment -Average).Average
  $lines.Add("| $($group.Name) | $($group.Count) | $(Format-Score $avg) |")
}
$lines.Add("")

$lines.Add("## Outlet Tone Profile")
$lines.Add("")
$lines.Add("| Outlet | Security/Urgency | Outrage | Certainty | Speculation | Procedural | Dominant Tone |")
Add-TableSeparator -Lines $lines -Columns 7
foreach ($group in $outletGroups) {
  $profile = Get-OutletToneProfile -GroupRecords @($group.Group)
  $toneCounts = @{
    "Security/Urgency" = $profile.Fear
    Outrage = $profile.Outrage
    Certainty = $profile.Certainty
    Speculation = $profile.Speculation
    Procedural = $profile.Procedural
  }
  $dominantTone = (Convert-CountsToTopItems -Counts $toneCounts -Limit 1).Name
  $lines.Add("| $($group.Name) | $($profile.Fear) | $($profile.Outrage) | $($profile.Certainty) | $($profile.Speculation) | $($profile.Procedural) | $dominantTone |")
}
$lines.Add("")

$lines.Add("## Opinion And Analysis Tone")
$lines.Add("")
$opinionGroups = @($allRecords | Where-Object { $_.content_type -in @("Opinion", "Analysis") } | Group-Object canonical_outlet | Sort-Object Name)
if ($opinionGroups.Count -eq 0) {
  $lines.Add("- No opinion or analysis rows were detected.")
}
else {
  $lines.Add("| Outlet | Opinion/Analysis Rows | Avg Sentiment | Emotional | Partisan | Outrage |")
  Add-TableSeparator -Lines $lines -Columns 6
  foreach ($group in $opinionGroups) {
    $joined = (($group.Group | Select-Object -ExpandProperty text) -join " ")
    $avg = ($group.Group | Measure-Object sentiment -Average).Average
    $lines.Add("| $($group.Name) | $($group.Count) | $(Format-Score $avg) | $(Get-TermCount -Text $joined -Terms $framingGroups.Emotional) | $(Get-TermCount -Text $joined -Terms $framingGroups.Partisan) | $(Get-TermCount -Text $joined -Terms $framingGroups.Outrage) |")
  }
}
$lines.Add("")

$lines.Add("## Bias And Framing Signals")
$lines.Add("")
$lines.Add("| Outlet | Emotional | Partisan | Conflict | Institutional | Trump +/- | Biden +/- |")
Add-TableSeparator -Lines $lines -Columns 7
foreach ($group in $outletGroups) {
  $joined = (($group.Group | Select-Object -ExpandProperty text) -join " ")
  $trumpPos = if ($joined -match "\btrump\b") { Get-TermCount -Text $joined -Terms $trumpPositive } else { 0 }
  $trumpNeg = if ($joined -match "\btrump\b") { Get-TermCount -Text $joined -Terms $trumpNegative } else { 0 }
  $bidenPos = if ($joined -match "\bbiden\b") { Get-TermCount -Text $joined -Terms $bidenPositive } else { 0 }
  $bidenNeg = if ($joined -match "\bbiden\b") { Get-TermCount -Text $joined -Terms $bidenNegative } else { 0 }
  $lines.Add("| $($group.Name) | $(Get-TermCount -Text $joined -Terms $framingGroups.Emotional) | $(Get-TermCount -Text $joined -Terms $framingGroups.Partisan) | $(Get-TermCount -Text $joined -Terms $framingGroups.Conflict) | $(Get-TermCount -Text $joined -Terms $framingGroups.Institutional) | +$trumpPos / -$trumpNeg | +$bidenPos / -$bidenNeg |")
}
$lines.Add("")

$lines.Add("## Political Framing Heatmap")
$lines.Add("")
$lines.Add("| Outlet | Immigration | War/Conflict | Institutional | Partisan |")
Add-TableSeparator -Lines $lines -Columns 5
foreach ($group in $outletGroups) {
  $joined = (($group.Group | Select-Object -ExpandProperty text) -join " ")
  $lines.Add("| $($group.Name) | $(Get-TermCount -Text $joined -Terms $framingGroups.Immigration) | $(Get-TermCount -Text $joined -Terms $framingGroups.War) | $(Get-TermCount -Text $joined -Terms $framingGroups.Institutional) | $(Get-TermCount -Text $joined -Terms $framingGroups.Partisan) |")
}
$lines.Add("")

$lines.Add("## Political Framing Axes")
$lines.Add("")
$lines.Add("These axes are kept separate so ideology, institutional framing, emotional language, and Trump polarity do not collapse into one misleading score.")
$lines.Add("")
$lines.Add("| Outlet | Ideological Right Signal | Ideological Left Signal | Institutional | Emotional | Trump Positive | Trump Negative |")
Add-TableSeparator -Lines $lines -Columns 7
foreach ($group in $outletGroups) {
  $profile = Get-OutletToneProfile -GroupRecords @($group.Group)
  $lines.Add("| $($group.Name) | $($profile.RightSignal) | $($profile.LeftSignal) | $($profile.Institutional) | $($profile.Emotional) | $($profile.TrumpPositive) | $($profile.TrumpNegative) |")
}
$lines.Add("")

$lines.Add("## Timeline")
$lines.Add("")
$timelineRecords = @($intelligenceRecords | Where-Object { $null -ne $_.published_at } | Sort-Object published_at | Select-Object -First 25)
if ($timelineRecords.Count -eq 0) {
  $lines.Add("- No parseable publish timestamps were found.")
}
else {
  foreach ($record in $timelineRecords) {
    $lines.Add("- $($record.published_at.ToString('HH:mm')) - $($record.canonical_outlet): $($record.title)")
  }
}
$lines.Add("")

$lines.Add("## Most Mentioned Entities")
$lines.Add("")
if ($entityCounts.Count -eq 0) {
  $lines.Add("- No repeated entities were detected.")
}
else {
  $topEntities = @(
    foreach ($key in $entityCounts.Keys) {
      [pscustomobject]@{ entity = $key; count = $entityCounts[$key] }
    }
  ) | Sort-Object @{ Expression = "count"; Descending = $true }, entity | Select-Object -First 20

  foreach ($entity in $topEntities) {
    $lines.Add("- $($entity.entity): $($entity.count)")
  }

  $lines.Add("")
  $lines.Add("## Entity Categories")
  $lines.Add("")
  foreach ($category in @("People", "Countries", "Organizations", "Companies", "Military Groups", "Parties", "Other")) {
    $categoryCounts = @{}
    foreach ($key in $entityCounts.Keys) {
      if ((Get-EntityCategory -Entity $key) -eq $category) {
        $categoryCounts[$key] = $entityCounts[$key]
      }
    }

    if ($categoryCounts.Count -eq 0) {
      continue
    }

    $topCategoryItems = @(Convert-CountsToTopItems -Counts $categoryCounts -Limit 8)
    $lines.Add("**Most Discussed $category**")
    $lines.Add("")
    foreach ($item in $topCategoryItems) {
      $lines.Add("- $($item.Name): $($item.Count)")
    }
    $lines.Add("")
  }
}
$lines.Add("")

if (-not $NoHistoricalTrends) {
  $lines.Add("## Historical Trend Snapshot")
  $lines.Add("")

  if ($historicalRecords.Count -lt 2) {
    $lines.Add("- Not enough archived records yet for trend analysis. Run daily reports over multiple days to build this up.")
  }
  else {
    $historicalTopicGroups = @($historicalRecords | Group-Object topic | Sort-Object Count -Descending | Select-Object -First 8)
    $lines.Add("**Dominant Topics In Archive Window**")
    $lines.Add("")
    foreach ($group in $historicalTopicGroups) {
      $lines.Add("- $($group.Name): $($group.Count)")
    }
    $lines.Add("")

    $trackedTerms = @("trump", "biden", "iran", "ukraine", "immigration", "recession", "redistricting", "paxton", "cornyn")
    $lines.Add("**Tracked Term Mentions**")
    $lines.Add("")
    foreach ($term in $trackedTerms) {
      $count = 0
      foreach ($record in $historicalRecords) {
        if ($record.text -match ("\b" + [regex]::Escape($term) + "\b")) {
          $count++
        }
      }
      if ($count -gt 0) {
        $lines.Add("- ${term}: $count records")
      }
    }
    $lines.Add("")

    $lines.Add("**Trump Sentiment By Outlet In Archive Window**")
    $lines.Add("")
    $lines.Add("| Outlet | Trump Records | Avg Sentiment |")
    Add-TableSeparator -Lines $lines -Columns 3
    foreach ($group in @($historicalRecords | Where-Object { $_.text -match "\btrump\b" } | Group-Object canonical_outlet | Sort-Object Name)) {
      $avg = ($group.Group | Measure-Object sentiment -Average).Average
      $lines.Add("| $($group.Name) | $($group.Count) | $(Format-Score $avg) |")
    }
    $lines.Add("")

    $topCurrentEntities = @(
      Convert-CountsToTopItems -Counts $entityCounts -Limit 5 |
        Select-Object -ExpandProperty Name
    )

    $lines.Add("## Narrative Shift Signals")
    $lines.Add("")
    $datedRecords = @($historicalRecords | Where-Object { $null -ne $_.archive_date } | Sort-Object archive_date)
    if ($datedRecords.Count -lt 2 -or @($datedRecords | Select-Object -ExpandProperty archive_date -Unique).Count -lt 2) {
      $lines.Add("- Archive currently has fewer than two dates, so narrative shift detection will become more useful after multiple daily runs.")
    }
    else {
      foreach ($entity in $topCurrentEntities) {
        $entityRecords = @($datedRecords | Where-Object { $_.text -match ("\b" + [regex]::Escape($entity) + "\b") })
        if ($entityRecords.Count -lt 2) {
          continue
        }

        $first = $entityRecords | Select-Object -First 1
        $last = $entityRecords | Select-Object -Last 1
        $firstFrame = Get-DominantFramingGroup -Text $first.text
        $lastFrame = Get-DominantFramingGroup -Text $last.text
        $lines.Add("- ${entity}: earliest frame $($firstFrame.Name) on $($first.archive_date.ToString('yyyy-MM-dd')); latest frame $($lastFrame.Name) on $($last.archive_date.ToString('yyyy-MM-dd')).")
      }
    }
  }
  $lines.Add("")
}

$topEntityItems = @()
if ($entityCounts.Count -gt 0) {
  $topEntityItems = @(Convert-CountsToTopItems -Counts $entityCounts -Limit 20)
}

$entityCategoryObjects = @(
  foreach ($category in @("People", "Countries", "Organizations", "Companies", "Military Groups", "Parties", "Other")) {
    $categoryCounts = @{}
    foreach ($key in $entityCounts.Keys) {
      if ((Get-EntityCategory -Entity $key) -eq $category) {
        $categoryCounts[$key] = $entityCounts[$key]
      }
    }

    if ($categoryCounts.Count -eq 0) {
      continue
    }

    [pscustomobject][ordered]@{
      category = $category
      items = @(Convert-CountsToTopItems -Counts $categoryCounts -Limit 8)
    }
  }
)

$structuredTopStories = @(
  $rankNumber = 1
  foreach ($cluster in @($rankedClusters | Select-Object -First $TopItems)) {
    $outlets = @($cluster.records | Select-Object -ExpandProperty canonical_outlet -Unique)
    $missingOutlets = @($coreOutlets | Where-Object { $outlets -notcontains $_ })
    $topic = @($cluster.topics | Group-Object | Sort-Object Count -Descending | Select-Object -First 1).Name
    $entities = @($cluster.entities | Where-Object { $broadClusterEntities -notcontains $_ } | Select-Object -First 8)
    $clusterRecordItems = @($cluster.records | ForEach-Object { $_ })

    [pscustomobject][ordered]@{
      rank = $rankNumber
      story_cluster = $cluster.title
      narrative_label = $cluster.narrative_label
      importance_score = $cluster.importance_score
      confidence = $cluster.confidence
      confidence_reason = $cluster.confidence_reason
      topic = $topic
      outlets = $outlets
      limited_direct_coverage_in_current_cluster = $missingOutlets
      shared_entities = $entities
      shared_facts = @(Get-SharedFacts -Records $clusterRecordItems -Limit 4)
      source_group_framing = @(Get-SourceGroupFramingRows -Records $clusterRecordItems)
      framing_intensity = (Get-FramingIntensity -Records $clusterRecordItems)
      narrative_ownership = (Get-NarrativeOwnership -Records $clusterRecordItems)
      coverage_gaps = @(Get-FramingCoverageGaps -Records $clusterRecordItems)
      coverage_by_outlet = @(
        foreach ($outletGroup in @($cluster.records | Group-Object canonical_outlet | Sort-Object Name)) {
          $joinedOutletText = (($outletGroup.Group | Select-Object -ExpandProperty text) -join " ")
          [pscustomobject][ordered]@{
            outlet = $outletGroup.Name
            record_count = $outletGroup.Count
            framing = Get-FramingDescription -Text $joinedOutletText -Outlet $outletGroup.Name
            content_types = @($outletGroup.Group | Select-Object -ExpandProperty content_type -Unique)
            examples = @($outletGroup.Group | Select-Object -First 3 | ForEach-Object { $_.title })
          }
        }
      )
      articles = @(
        foreach ($record in @($cluster.records | Select-Object -First 6)) {
          [pscustomobject][ordered]@{
            outlet = $record.canonical_outlet
            content_type = $record.content_type
            title = $record.title
            topic = $record.topic
            link = $record.link
          }
        }
      )
    }
    $rankNumber++
  }
)

$structuredTone = @(
  foreach ($group in $outletGroups) {
    $profile = Get-OutletToneProfile -GroupRecords @($group.Group)
    $toneCounts = @{
      "Security/Urgency" = $profile.Fear
      Outrage = $profile.Outrage
      Certainty = $profile.Certainty
      Speculation = $profile.Speculation
      Procedural = $profile.Procedural
      Conflict = $profile.Conflict
      Institutional = $profile.Institutional
    }
    $dominantTone = (Convert-CountsToTopItems -Counts $toneCounts -Limit 1).Name
    [pscustomobject][ordered]@{
      outlet = $group.Name
      source_category = @($group.Group | Group-Object source_category | Sort-Object Count -Descending | Select-Object -First 1).Name
      record_count = $group.Count
      dominant_tone_signal = $dominantTone
      professional_language_guidance = "Use terms like higher conflict-oriented framing, higher emotional intensity, procedural framing, or institutional framing. Do not call an outlet sensationalist."
      emotional = $profile.Emotional
      conflict = $profile.Conflict
      institutional = $profile.Institutional
      procedural = $profile.Procedural
      partisan = $profile.Partisan
      security_urgency = $profile.Fear
      outrage = $profile.Outrage
      speculation = $profile.Speculation
      certainty = $profile.Certainty
      trump_positive_terms = $profile.TrumpPositive
      trump_negative_terms = $profile.TrumpNegative
    }
  }
)

$structuredMissing = @(
  foreach ($supercluster in @($superclusters | Select-Object -First $TopItems)) {
    $outlets = @($supercluster.outlets)
    $missingOutlets = @($supercluster.missing_outlets)
    if ($missingOutlets.Count -eq 0) {
      continue
    }
    [pscustomobject][ordered]@{
      narrative = $supercluster.name
      story_cluster = $supercluster.name
      present_in = $outlets
      limited_direct_coverage_in_current_dataset = $missingOutlets
      confidence = $supercluster.confidence
    }
  }
)

$structuredSuperclusters = @(
  foreach ($supercluster in @($superclusters | Select-Object -First $TopItems)) {
    $momentumItem = @($narrativeMomentum | Where-Object { $_.narrative -eq $supercluster.name } | Select-Object -First 1)
    $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    [pscustomobject][ordered]@{
      narrative = $supercluster.name
      score = $supercluster.score
      importance = if ($supercluster.score -ge 230) { "Very High" } elseif ($supercluster.score -ge 160) { "High" } elseif ($supercluster.score -ge 90) { "Medium" } else { "Low" }
      confidence = $supercluster.confidence
      momentum = if ($momentumItem) { $momentumItem.status } else { "Current dataset only" }
      why_this_matters = $supercluster.why_this_matters
      outlets = $supercluster.outlets
      limited_direct_coverage_in_current_dataset = $supercluster.missing_outlets
      record_count = $supercluster.record_count
      weighted_record_count = $supercluster.weighted_record_count
      diversity_promoted = if ($supercluster.PSObject.Properties["diversity_promoted"]) { [bool]$supercluster.diversity_promoted } else { $false }
      exact_coverage_counts = Get-CoverageDensityExactCounts -Records $recordsInSupercluster
      shared_entities = $supercluster.shared_entities
      shared_facts = @(Get-SharedFacts -Records $recordsInSupercluster -Limit 4)
      source_group_framing = @(Get-SourceGroupFramingRows -Records $recordsInSupercluster)
      framing_intensity = (Get-FramingIntensity -Records $recordsInSupercluster)
      narrative_ownership = (Get-NarrativeOwnership -Records $recordsInSupercluster)
      coverage_gaps = @(Get-FramingCoverageGaps -Records $recordsInSupercluster)
      related_coverage = @(
        foreach ($cluster in @($supercluster.related_clusters | Select-Object -First 5)) {
          [pscustomobject][ordered]@{
            story_cluster = $cluster.title
            narrative_label = $cluster.narrative_label
            importance_score = $cluster.importance_score
            outlets = @($cluster.records | Select-Object -ExpandProperty canonical_outlet -Unique)
          }
        }
      )
    }
  }
)

$mediaDifferences = @(
  foreach ($supercluster in @($superclusters | Select-Object -First $TopItems)) {
    $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    $row = [ordered]@{
      topic = $supercluster.name
    }
    foreach ($outletName in $coreOutlets) {
      $outletRecords = @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq $outletName })
      if ($outletRecords.Count -eq 0) {
        $row[$outletName] = "Not represented in the current dataset."
      }
      else {
        $joinedOutletText = (($outletRecords | Select-Object -ExpandProperty text) -join " ")
        $metadataNote = if ($outletName -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance", "Axios") -and @($outletRecords | Where-Object { $_.access_status -eq "metadata_only" }).Count -gt 0) { " Limited metadata-only signal." } else { "" }
        $row[$outletName] = "$(Get-FramingDescription -Text $joinedOutletText -Outlet $outletName)$metadataNote"
      }
    }
    [pscustomobject]$row
  }
)

$coverageDensity = @(
  foreach ($supercluster in @($topStorySuperclusters | Select-Object -First $TopItems)) {
    $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    $exactCounts = Get-CoverageDensityExactCounts -Records $recordsInSupercluster
    $accessMix = @(
      foreach ($outletName in $coreOutlets) {
        $outletRecords = @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq $outletName })
        $mix = Get-AccessMix -Records $outletRecords
        [pscustomobject][ordered]@{
          outlet = $outletName
          full_text = $mix.full_text
          metadata_only = $mix.metadata_only
          blocked = $mix.blocked
          failed = $mix.failed
          weighted_total = $mix.weighted_total
        }
      }
    )
    [pscustomobject][ordered]@{
      narrative = $supercluster.name
      Reuters = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "Reuters" })
      "AP News" = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "AP News" })
      CNN = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "CNN" })
      "Fox News" = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "Fox News" })
      "BBC News" = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "BBC News" })
      "Al Jazeera" = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "Al Jazeera" })
      CNBC = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "CNBC" })
      "Financial Times" = Format-CoverageMix -Records @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq "Financial Times" })
      total = $recordsInSupercluster.Count
      weighted_total = Get-RecordWeightSum -Records $recordsInSupercluster
      exact_counts = $exactCounts
      access_mix = $accessMix
    }
  }
)

if ($coverageDensity.Count -gt 0) {
  $lines.Add("## Coverage Density")
  $lines.Add("")
  $lines.Add("| Narrative | Reuters | AP News | CNN | Fox News | BBC News | Al Jazeera | CNBC | Financial Times | Total |")
  Add-TableSeparator -Lines $lines -Columns 10
  foreach ($item in $coverageDensity) {
    $lines.Add("| $($item.narrative -replace '\|', '/') | $($item.Reuters) | $($item.'AP News') | $($item.CNN) | $($item.'Fox News') | $($item.'BBC News') | $($item.'Al Jazeera') | $($item.CNBC) | $($item.'Financial Times') | $($item.total) raw / $($item.weighted_total) weighted |")
  }
  $lines.Add("")
}

$coverageGapAnalysis = @(
  foreach ($supercluster in @($topStorySuperclusters | Select-Object -First $TopItems)) {
    $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    [pscustomobject][ordered]@{
      narrative = $supercluster.name
      why_this_matters = $supercluster.why_this_matters
      gaps = @(
        foreach ($outletName in $coreOutlets) {
          $outletRecords = @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq $outletName })
          $contribution = Get-ContributionLevelFromRecords -OutletRecords $outletRecords -AllRecords $recordsInSupercluster
          if ($outletRecords.Count -eq 0) {
            [pscustomobject][ordered]@{
              outlet = $outletName
              contribution = $contribution
              emphasis = "Minimal Direct Coverage in current dataset for this narrative cluster."
            }
          }
          else {
            $joinedOutletText = (($outletRecords | Select-Object -ExpandProperty text) -join " ")
            $metadataOnlyCount = @($outletRecords | Where-Object { $_.access_status -eq "metadata_only" }).Count
            $emphasis = if ($outletName -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance", "Axios") -and $metadataOnlyCount -gt 0) {
              "$outletName representation was limited to metadata/snippet signals in the current dataset."
            }
            else {
              Get-FramingDescription -Text $joinedOutletText -Outlet $outletName
            }
            [pscustomobject][ordered]@{
              outlet = $outletName
              contribution = $contribution
              emphasis = $emphasis
              access_mix = Get-AccessMix -Records $outletRecords
              examples = @($outletRecords | Select-Object -First 2 | ForEach-Object { $_.title })
            }
          }
        }
      )
    }
  }
)

$sourceCoverage = @(
  foreach ($group in @($allRecords | Group-Object canonical_outlet | Sort-Object Name)) {
    $used = @($intelligenceRecords | Where-Object { $_.canonical_outlet -eq $group.Name })
    $downweighted = @($downweightedRecords | Where-Object { $_.canonical_outlet -eq $group.Name })
    $accessMix = Get-AccessMix -Records @($group.Group)
    [pscustomobject][ordered]@{
      outlet = $group.Name
      source_category = @($group.Group | Group-Object source_category | Sort-Object Count -Descending | Select-Object -First 1).Name
      total_records = $group.Count
      records_used_for_analysis = $used.Count
      lower_signal_records = $downweighted.Count
      full_text_records = $accessMix.full_text
      metadata_only_records = $accessMix.metadata_only
      blocked_records = $accessMix.blocked
      failed_records = $accessMix.failed
      weighted_record_total = $accessMix.weighted_total
      source_role_mix = @($group.Group | Group-Object source_role | Sort-Object Count -Descending | ForEach-Object { [pscustomobject][ordered]@{ role = $_.Name; count = $_.Count } })
      source_category_mix = @($group.Group | Group-Object source_category | Sort-Object Count -Descending | ForEach-Object { [pscustomobject][ordered]@{ category = $_.Name; count = $_.Count } })
      access_note = if ($group.Name -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance", "Axios") -and $accessMix.metadata_only -gt 0) { "$($group.Name) representation was limited to metadata/snippet signals in the current dataset." } elseif ($group.Name -eq "Reuters" -and $accessMix.full_text -gt 0) { "Reuters is available as primary full-text financial/economic grounding in this dataset." } elseif ($group.Name -eq "AP News" -and $accessMix.full_text -gt 0) { "AP News is available as primary full-text institutional grounding in this dataset." } else { "" }
      content_types = @($group.Group | Group-Object content_type | Sort-Object Count -Descending | ForEach-Object { [pscustomobject][ordered]@{ type = $_.Name; count = $_.Count } })
      primary_topics = @($used | Group-Object topic | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { [pscustomobject][ordered]@{ topic = $_.Name; count = $_.Count } })
    }
  }
)

$aiReadySourceRecords = @(
  $intelligenceRecords |
    Where-Object { -not ($_.PSObject.Properties["exclude_from_narrative"] -and [bool]$_.exclude_from_narrative) } |
    Where-Object { -not ($_.PSObject.Properties["cluster_reject_reason"] -and -not [string]::IsNullOrWhiteSpace([string]$_.cluster_reject_reason)) } |
    Where-Object {
      $assemblyValidated = Test-IsAssemblyValidatedRecord -Record $_
      $assemblyValidated -or -not ($_.PSObject.Properties["article_category"] -and [string]$_.article_category -match "(?i)^Low-confidence miscellaneous article$")
    } |
    Where-Object {
      $assemblyValidated = Test-IsAssemblyValidatedRecord -Record $_
      if ($assemblyValidated) { $true }
      elseif (-not $_.PSObject.Properties["article_category_confidence"]) { $true }
      else {
        try { [double]$_.article_category_confidence -ge 70 } catch { $true }
      }
    }
)

$aiReadyRecords = @(
  foreach ($record in @($aiReadySourceRecords | Sort-Object @{ Expression = "intelligence_relevance_score"; Descending = $true }, @{ Expression = "hard_news_score"; Descending = $true }, @{ Expression = "analysis_weight"; Descending = $true } | Select-Object -First 35)) {
    [pscustomobject][ordered]@{
      id = $record.index
      outlet = $record.canonical_outlet
      source = $record.canonical_outlet
      canonical_outlet = $record.canonical_outlet
      source_name = $record.source_name
      source_role = $record.source_role
      source_category = $record.source_category
      access_status = $record.access_status
      content_weight = $record.content_weight
      intelligence_relevance_score = $record.intelligence_relevance_score
      intelligence_relevance_reason = $record.intelligence_relevance_reason
      news_quality_score = $record.news_quality_score
      news_quality_reason = $record.news_quality_reason
      published_at = if ($record.published_at) { $record.published_at.ToString("s") } else { $record.published_raw }
      headline = $record.title
      title = $record.title
      excerpt = Get-CleanBriefExcerpt -Record $record -MaxChars 420
      description = if ($record.description -and -not (Test-BoilerplateText -Text $record.description)) { Get-CompactText -Text $record.description -MaxChars 420 } else { "" }
      article_text = if ($record.article_text -and -not (Test-BoilerplateText -Text $record.article_text)) { Get-CompactText -Text $record.article_text -MaxChars 900 } else { Get-CleanBriefExcerpt -Record $record -MaxChars 900 }
      content_type = $record.content_type
      article_category = $record.article_category
      article_category_confidence = $record.article_category_confidence
      article_category_confidence_label = $record.article_category_confidence_label
      article_category_validated = $record.article_category_validated
      article_category_signals = @($record.article_category_signals)
      python_cluster_id = $record.python_cluster_id
      python_cluster_name = $record.python_cluster_name
      cluster_confidence = $record.cluster_confidence
      matched_entities = @($record.matched_entities)
      matched_topics = @($record.matched_topics)
      matched_frames = @($record.matched_frames)
      semantic_similarity = $record.semantic_similarity
      cluster_validation_signal_count = $record.cluster_validation_signal_count
      cluster_reject_reason = $record.cluster_reject_reason
      exclude_from_narrative = $record.exclude_from_narrative
      python_relevance_score = $record.python_relevance_score
      primary_frame = $record.primary_frame
      frames = @($record.frames)
      frame_confidence = $record.frame_confidence
      frame_evidence_terms = @($record.frame_evidence_terms)
      source_group = $record.source_group
      used_in_framing_analysis = $record.used_in_framing_analysis
      assembly_pool_eligible = $record.assembly_pool_eligible
      assembly_pool_reason = $record.assembly_pool_reason
      assembly_rejection_reason = $record.assembly_rejection_reason
      candidate_id = $record.candidate_id
      canonical_story_name = $record.canonical_story_name
      promotion_status = $record.promotion_status
      evidence_strength = $record.evidence_strength
      used_in_narrative = (-not [bool]$record.exclude_from_narrative)
      included_in_appendix = (-not [bool]$record.exclude_from_narrative -and -not $record.cluster_reject_reason)
      topic = $record.topic
      topics = @(@($record.topic) + @($record.secondary_topics) | Where-Object { $_ } | Select-Object -Unique)
      secondary_topics = @($record.secondary_topics | Select-Object -First 5)
      topic_labels = @($record.topic_labels | Select-Object -First 5)
      entities = @($record.entities | Where-Object { $_ -and $broadClusterEntities -notcontains $_ } | Select-Object -First 8)
      regions = @($record.regions | Select-Object -First 6)
      framing_summary = Get-FramingDescription -Text $record.text -Outlet $record.canonical_outlet
      inclusion_reason = Get-InclusionReason -Record $record
      link = $record.link
      url = $record.link
    }
  }
)

$narrativeSuperclusterInputs = @(
  foreach ($supercluster in @($topStorySuperclusters | Select-Object -First $TopItems)) {
    $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    $momentumItem = @($narrativeMomentum | Where-Object { $_.narrative -eq $supercluster.name } | Select-Object -First 1)
    $densityItem = @($coverageDensity | Where-Object { $_.narrative -eq $supercluster.name } | Select-Object -First 1)
    [pscustomobject][ordered]@{
      narrative = $supercluster.name
      importance = if ($supercluster.score -ge 230) { "Very High" } elseif ($supercluster.score -ge 160) { "High" } elseif ($supercluster.score -ge 90) { "Moderate" } else { "Low" }
      confidence = $supercluster.confidence
      confidence_reason = if (@($supercluster.outlets).Count -ge 3) { "Strong source overlap and repeated narrative reinforcement." } elseif (@($supercluster.outlets).Count -eq 2) { "Partial cross-source overlap with recurring themes." } else { "Limited representation within the dataset." }
      momentum = if ($momentumItem) { $momentumItem.status } else { "Current dataset only" }
      diversity_promoted = if ($supercluster.PSObject.Properties["diversity_promoted"]) { [bool]$supercluster.diversity_promoted } else { $false }
      coverage_density = $densityItem
      exact_coverage_counts = if ($densityItem) { $densityItem.exact_counts } else { Get-CoverageDensityExactCounts -Records $recordsInSupercluster }
      shared_entities = @($supercluster.shared_entities | Select-Object -First 10)
      dominant_topics = @($recordsInSupercluster | Group-Object topic | Sort-Object Count -Descending | Select-Object -First 5 | ForEach-Object { [pscustomobject][ordered]@{ topic = $_.Name; count = $_.Count } })
      shared_facts = @(Get-SharedFacts -Records $recordsInSupercluster -Limit 4)
      source_group_framing = @(Get-SourceGroupFramingRows -Records $recordsInSupercluster)
      framing_intensity = (Get-FramingIntensity -Records $recordsInSupercluster)
      narrative_ownership = (Get-NarrativeOwnership -Records $recordsInSupercluster)
      coverage_gaps = @(Get-FramingCoverageGaps -Records $recordsInSupercluster)
      outlet_framing = @(
        foreach ($outletName in $coreOutlets) {
          $outletRecords = @($recordsInSupercluster | Where-Object { $_.canonical_outlet -eq $outletName })
          $metadataOnlyCount = @($outletRecords | Where-Object { $_.access_status -eq "metadata_only" }).Count
          [pscustomobject][ordered]@{
            outlet = $outletName
            contribution = Get-ContributionLevelFromRecords -OutletRecords $outletRecords -AllRecords $recordsInSupercluster
            access_mix = Get-AccessMix -Records $outletRecords
            framing = if ($outletName -in @("Financial Times", "Bloomberg", "Wall Street Journal", "Yahoo Finance", "Axios") -and $metadataOnlyCount -gt 0) { "$outletName representation was limited to metadata/snippet signals in the current dataset." } elseif ($outletRecords.Count -gt 0) { Get-FramingDescription -Text (($outletRecords | Select-Object -ExpandProperty text) -join " ") -Outlet $outletName } else { "Limited representation within the dataset." }
            example_headlines = @($outletRecords | Select-Object -First 2 | ForEach-Object { $_.title })
          }
        }
      )
      supporting_articles = @(
        foreach ($record in @($recordsInSupercluster | Select-Object -First 10)) {
          [pscustomobject][ordered]@{
            outlet = $record.canonical_outlet
            source_role = $record.source_role
            source_category = $record.source_category
            access_status = $record.access_status
            content_weight = $record.content_weight
            headline = $record.title
            published_at = if ($record.published_at) { $record.published_at.ToString("s") } else { $record.published_raw }
            excerpt = Get-CleanBriefExcerpt -Record $record -MaxChars 280
            link = $record.link
          }
        }
      )
      why_this_matters = $supercluster.why_this_matters
    }
  }
)

$otherNotableInputs = @(
  foreach ($supercluster in @($otherNotableSuperclusters | Select-Object -First 6)) {
    $recordsInSupercluster = @(Get-ValidatedSuperclusterRecords -Supercluster $supercluster)
    $topRecord = @($recordsInSupercluster | Sort-Object @{ Expression = "intelligence_relevance_score"; Descending = $true }, @{ Expression = "content_weight"; Descending = $true } | Select-Object -First 1)
    [pscustomobject][ordered]@{
      narrative = $supercluster.name
      confidence = $supercluster.confidence
      importance = if ($supercluster.score -ge 160) { "High" } elseif ($supercluster.score -ge 90) { "Moderate" } else { "Low" }
      source = if ($topRecord.Count -gt 0) { $topRecord[0].canonical_outlet } else { "" }
      why_this_matters = $supercluster.why_this_matters
      summary_signal = if ($topRecord.Count -gt 0) { $topRecord[0].title } else { "Single-source or emerging signal." }
      source_group_framing = @(Get-SourceGroupFramingRows -Records $recordsInSupercluster)
      supporting_articles = @(
        foreach ($record in @($recordsInSupercluster | Select-Object -First 3)) {
          [pscustomobject][ordered]@{
            outlet = $record.canonical_outlet
            headline = $record.title
            excerpt = Get-CleanBriefExcerpt -Record $record -MaxChars 220
            link = $record.link
          }
        }
      )
    }
  }
)

$pythonPreAiAvailable = $false
$pythonPreAiRecordCount = 0
$pythonPreAiClusterCount = 0
$pythonPreAiBackend = ""
if ($null -ne $pythonPreAiAnalysis) {
  $pythonPreAiAvailable = $true
  if ($pythonPreAiAnalysis.PSObject.Properties["metadata"]) {
    $pythonPreAiRecordCount = [int]$pythonPreAiAnalysis.metadata.records_used_for_analysis
    $pythonPreAiBackend = [string]$pythonPreAiAnalysis.metadata.embedding_backend
  }
  if ($pythonPreAiAnalysis.PSObject.Properties["semantic_narrative_clusters"]) {
    $pythonPreAiClusterCount = @($pythonPreAiAnalysis.semantic_narrative_clusters).Count
  }
}

$preprocessingPipeline = [pscustomobject][ordered]@{
  mode = "structured_json_preprocessing"
  ai_input_priority = "Use python_pre_ai_analysis.narrative_assembly and semantic_narrative_clusters when available as the semantic clustering signal. The narrative assembly engine rejects hard junk first, groups entity/geography/frame-compatible records into candidate narratives, and only then rejects or demotes weak signals. Use narrative_superclusters.source_group_framing, shared_facts, framing_intensity, and narrative_ownership for cross-source framing analysis. Use historical_source_behavior when available to distinguish normal outlet emphasis from unusual daily shifts. Use narrative_superclusters.exact_coverage_counts and exact_coverage_density_counts for source density. Use narrative_diversity when deciding how many top narrative lanes to keep visible. Use topic_intelligence for the Topic Intelligence section. Do not estimate source density from prose. Then use narrative_superclusters, coverage_density, source_coverage, entity_intelligence, narrative_momentum, and ai_ready_records before raw article text."
  stages = @(
    [pscustomobject][ordered]@{ step = 1; name = "load_combined_articles"; result = "$($allRecords.Count) records loaded from combined CSV." },
    [pscustomobject][ordered]@{ step = 2; name = "narrative_assembly_pool"; result = "$($intelligenceRecords.Count) records retained after hard-junk rejection, entity/geography/frame assembly, narrative validation, and final demotion/rejection; $($downweightedRecords.Count) lower-signal records separated." },
    $(if ($pythonPreAiAvailable) { [pscustomobject][ordered]@{ step = 3; name = "python_semantic_preprocessing"; result = "Python spaCy/entity and semantic clustering layer retained $pythonPreAiRecordCount records and produced $pythonPreAiClusterCount semantic clusters using $pythonPreAiBackend." } }),
    [pscustomobject][ordered]@{ step = 4; name = "entity_and_topic_extraction"; result = "Extracted entities, regions, narrative-topic intelligence, primary taxonomy topics, secondary topics, and outlet-normalized source names." },
    [pscustomobject][ordered]@{ step = 5; name = "narrative_clustering"; result = "$(@($clusters).Count) story clusters and $(@($superclusters).Count) narrative superclusters created. Minimum narrative diversity target: $minimumNarrativeCount." },
    [pscustomobject][ordered]@{ step = 6; name = "density_framing_and_gap_calculation"; result = "Calculated exact source coverage density counts and source-group framing by narrative, including full-text, metadata-only, blocked, failed, raw total, weighted total, dominant frames, narrative ownership, and coverage gaps." },
    [pscustomobject][ordered]@{ step = 7; name = "momentum_context"; result = if ($NoHistoricalTrends -or $historicalRecords.Count -eq 0) { "Generated current-cycle narrative momentum with Rising, Stable, and Declining buckets." } else { "Generated historical narrative momentum using archive comparison." } },
    [pscustomobject][ordered]@{ step = 8; name = "ai_ready_json"; result = "Built compact structured JSON for local AI synthesis." }
  )
  narrative_assembly_rule = "Do not reject an article solely because its category confidence is below 70 before narrative assembly. Hard junk and boilerplate are rejected first; entity, geography, event, frame, source, and semantic signals decide whether the article enters a candidate narrative. Final rejection or demotion happens only after assembly validation."
}

$regionCounts = @{}
foreach ($record in $intelligenceRecords) {
  foreach ($region in $record.regions) {
    if (-not $regionCounts.ContainsKey($region)) {
      $regionCounts[$region] = 0
    }
    $regionCounts[$region] = [Math]::Round(([double]$regionCounts[$region] + [double]$record.content_weight), 2)
  }
}

$structuredContext = [pscustomobject][ordered]@{
  preprocessing_pipeline = $preprocessingPipeline
  report_guidance = [pscustomobject][ordered]@{
    purpose = "Generate a narrative-first daily media intelligence brief from structured JSON preprocessing."
    primary_input = "Use this structured JSON as the main analytical context instead of raw article-by-article summarization."
    required_style = "Write like an OSINT geopolitical intelligence analyst. Optimize for a 30-second scan and a 5-minute read. Keep the full report around 2500-4500 words when the dataset size allows it."
    section_order = @("DAILY MEDIA INTELLIGENCE BRIEF", "1. Executive Summary", "2. Top Stories Today", "Other Notable Developments when supported", "3. Cross-Source Framing & Narrative Analysis", "4. Historical Source Behavior Comparison", "5. Framing Bias & Meaning Assessment", "6. Coverage Density and Source Comparison", "7. Topic and Entity Intelligence", "8. Neutral Combined Summary", "9. Appendix")
    length_targets = [pscustomobject][ordered]@{
      executive_summary = "300-450 words"
      top_stories = "Use 3-7 validated stories. Each story includes importance, confidence, 125-175 word summary, 3-5 topic-matched key-development bullets, 75-125 word why-it-matters section, and source counts. Move valid but low-confidence single-source items to Other Notable Developments."
      framing_analysis = "650-950 words total with a framing overview, story-by-story source-group comparison, consensus/divergence table, framing intensity matrix, and narrative ownership table."
      coverage_density = "tables only"
      topic_intelligence = "compact table"
      entity_intelligence = "three compact tables: Countries / Regions, Organizations / Institutions, People"
      neutral_combined_summary = "175-250 words"
    }
    prioritization_rule = "Use intelligence_relevance_score as the hard pre-AI relevance gate. Prioritize cross-source overlap, recurring entities, geopolitical conflict, military/security developments, diplomacy, energy markets, trade, national security, government/elections, legal/institutional conflict, health outbreaks, narrative density, and strategic consequence. Deprioritize celebrity, sports, entertainment, art auctions, lifestyle, viral, opinion-only, isolated local incidents, and weakly connected stories."
    relevance_gate_rule = "Only elevate records from ai_ready_records and narrative_superclusters. Treat excluded_or_downweighted examples as discarded context, not briefing evidence. If appendix records exist, they are traceability records only and should not override the relevance-filtered intelligence set."
    category_confidence_rule = "Use article_category_confidence and article_category_validated as category validation signals. Do not assign military escalation, energy market volatility, election/political transition, consumer spending/retail economy, judicial conflict, epidemic warning, or other narrative categories unless keyword/entity validation supports the category. Low-confidence miscellaneous articles are excluded unless the Narrative Assembly Engine validated them through shared entity/geography/frame evidence."
    grounding_rule = "Only use facts present in this JSON and the appended compact source records. Do not add outside context or speculate."
    semantic_preprocessing_rule = "When python_pre_ai_analysis is available, use its spaCy entities, semantic_narrative_clusters, duplicate_groups, and topic/entity intelligence as pre-AI signals. Treat it as supporting structure, while exact coverage counts and record metadata remain authoritative."
    historical_source_behavior_rule = "When historical_source_behavior is available, use it to compare today's source frame distribution against the recent behavior baseline. Explain whether framing is normal, moderately shifted, or sharply unusual without making claims about motive or ideology."
    coverage_density_rule = "Use exact_coverage_density_counts and narrative_superclusters.exact_coverage_counts as the authoritative source-density data. Do not estimate or smooth density counts."
    topic_intelligence_rule = "Use topic_intelligence as the authoritative Topic Intelligence table. Prefer narrative-topic labels such as Middle East Conflict, Oil Market Instability, Epidemic Risk, and US Domestic Legal Conflict over generic taxonomy labels like politics, health, or conflict."
    narrative_momentum_rule = "Always include Narrative Momentum. Use the precomputed narrative_momentum array and keep Rising, Stable, and Declining buckets visible, even when no declining narratives are detected."
    narrative_separation_rule = "Maintain narrative separation between military conflict, economic consequences, humanitarian crises, health outbreaks, domestic politics, immigration, legal disputes, infrastructure/internet suppression, sanctions, and diplomacy unless the records share strong recurring entities, the same event lane, and clear strategic coherence."
    narrative_diversity_rule = "When narrative_diversity.minimum_required is 4 or higher, keep at least that many distinct top narrative lanes visible. Do not let one dominant geopolitical story absorb adjacent economic, humanitarian, health, domestic, immigration, or legal narratives."
    financial_times_rule = "Financial Times records may be metadata/snippet-only. Treat them as signal sources, not full-text evidence. Do not claim FT fully covered or failed to cover a narrative unless supported by source data."
    metadata_signal_rule = "Metadata-only records from Financial Times, Bloomberg, Wall Street Journal, Yahoo Finance, and Axios are signal sources, not full-text evidence. Use them for entity detection, topic detection, source diversity, and narrative momentum, but do not rely on them for detailed factual claims."
    source_stack_rule = "Reuters and AP are primary grounding sources. CNN, Fox, and NBC are U.S. domestic framing sources. BBC, Al Jazeera, Deutsche Welle, France24, and The Guardian are international framing sources. CNBC, Yahoo Finance, FT, Bloomberg, and WSJ support financial narrative detection. Politico and Axios support policy signal detection."
    framing_analysis_rule = "Use primary_frame, frames, frame_confidence, source_group, source_group_framing, outlet_framing, shared_facts, framing_intensity, narrative_ownership, and coverage_gaps. Do not describe sources as contributing high/low without explaining what they emphasized. Do not present frame percentages as cross-source analysis by themselves. Prefer concrete source-emphasis language: AP emphasized official statements, CNN/NBC emphasized escalation risk or domestic decision-making, CNBC/Bloomberg/FT emphasized market consequences, Al Jazeera emphasized humanitarian or regional consequences. Only describe framing for represented source groups. Use limited metadata-only signal or not represented in current dataset where appropriate."
    appendix_rule = "The workflow appends # 9. Appendix after the AI brief. Do not generate duplicate appendix content."
  }
  python_pre_ai_analysis = if ($pythonPreAiAvailable) { $pythonPreAiAnalysis } else { [pscustomobject][ordered]@{ available = $false; note = "Python pre-AI semantic preprocessing was not provided for this run." } }
  narrative_assembly = if ($pythonPreAiAvailable -and $pythonPreAiAnalysis.PSObject.Properties["narrative_assembly"]) {
    $pythonPreAiAnalysis.narrative_assembly
  }
  else {
    [pscustomobject][ordered]@{
      available = $false
      note = "Narrative Assembly Engine v2 was not available for this run."
      assembly_pool_count = 0
      candidate_narrative_count = 0
      rescued_article_count = 0
      rejected_after_assembly_count = 0
      assembly_pool = @()
      candidate_narratives = @()
      rescued_articles = @()
      rejected_after_assembly = @()
    }
  }
  source_file = (Split-Path -Path $InputPath -Leaf)
  record_counts = [pscustomobject][ordered]@{
    total_records = $allRecords.Count
    intelligence_records = $intelligenceRecords.Count
    ai_ready_records = $aiReadyRecords.Count
    low_confidence_miscellaneous_records = @($allRecords | Where-Object { $_.low_confidence_misc }).Count
    downweighted_or_excluded_records = $downweightedRecords.Count
  }
  narrative_diversity = [pscustomobject][ordered]@{
    applied = $narrativeDiversityApplied
    minimum_required = $minimumNarrativeCount
    recurring_entity_groups = $recurringEntityGroupCount
    recurring_narrative_domains = $recurringNarrativeDomainCount
    promoted_narrative_count = $diversityPromotedCount
    rule = "If 25+ records and 4+ major recurring entity/domain groups are present, keep at least 4 distinct top narrative clusters. If 20+ records and 3+ groups are present, keep at least 3."
    top_narrative_lanes = @($topStorySuperclusters | Select-Object -First $TopItems | ForEach-Object { $_.name })
  }
  source_coverage = $sourceCoverage
  ai_ready_records = $aiReadyRecords
  narrative_superclusters = $narrativeSuperclusterInputs
  top_story_narratives = $narrativeSuperclusterInputs
  top_story_count = @($narrativeSuperclusterInputs).Count
  top_story_rule = "Use 3-7 validated stories. Do not force weak low-confidence narratives into the main Top Stories section."
  other_notable_developments = $otherNotableInputs
  excluded_or_downweighted = @(
    foreach ($group in @($downweightedRecords | Group-Object content_type | Sort-Object Count -Descending)) {
      [pscustomobject][ordered]@{
        content_type = $group.Name
        count = $group.Count
        examples = @($group.Group | Select-Object -First 5 | ForEach-Object { "$($_.canonical_outlet): $($_.title)" })
      }
    }
  )
  top_narratives = $structuredSuperclusters
  top_stories = $structuredTopStories
  cross_source_matches = @($structuredTopStories | Where-Object { $_.outlets.Count -ge 2 })
  media_differences_table = $mediaDifferences
  coverage_density = $coverageDensity
  exact_coverage_density_counts = @(
    foreach ($item in $coverageDensity) {
      [pscustomobject][ordered]@{
        narrative = $item.narrative
        counts = $item.exact_counts
        total = $item.total
        weighted_total = $item.weighted_total
      }
    }
  )
  coverage_gap_analysis = $coverageGapAnalysis
  consensus = @($consensus | Sort-Object range | Select-Object -First 5)
  disagreements = @($disagreement | Sort-Object range -Descending | Select-Object -First 5)
  what_was_missing = $structuredMissing
  outlet_tone = $structuredTone
  observed_framing_tendencies = $structuredTone
  topic_intelligence = $topicIntelligence
  topic_breakdown = @(
    foreach ($group in $topicGroups) {
      [pscustomobject][ordered]@{
        topic = $group.Name
        count = $group.Count
        weighted_count = Get-RecordWeightSum -Records @($group.Group)
        avg_confidence = [Math]::Round((($group.Group | Measure-Object topic_confidence -Average).Average), 2)
        examples = @($group.Group | Select-Object -First 3 | ForEach-Object { "$($_.canonical_outlet): $($_.title)" })
      }
    }
  )
  entity_intelligence = [pscustomobject][ordered]@{
    top_entities = $topEntityItems
    categories = $entityCategoryObjects
  }
  geographic_heatmap = @(Convert-CountsToTopItems -Counts $regionCounts -Limit 10)
  narrative_momentum = $narrativeMomentum
  timeline = @(
    foreach ($record in @($timelineRecords | Select-Object -First 15)) {
      [pscustomobject][ordered]@{
        time = $record.published_at.ToString("HH:mm")
        outlet = $record.canonical_outlet
        title = $record.title
        narrative_label = $record.topic
      }
    }
  )
  historical_trends = if ($NoHistoricalTrends -or $historicalRecords.Count -lt 2) {
    [pscustomobject][ordered]@{ available = $false; note = "Historical trend context was skipped or has too few records." }
  }
  else {
    [pscustomobject][ordered]@{
      available = $true
      dominant_topics = @($historicalRecords | Group-Object topic | Sort-Object Count -Descending | Select-Object -First 8 | ForEach-Object { [pscustomobject]@{ topic = $_.Name; count = $_.Count } })
    }
  }
  narrative_drift = if ($NoHistoricalTrends) {
    @()
  }
  else {
    @($lines | Where-Object { $_ -match "earliest frame|latest frame" } | Select-Object -First 8)
  }
}

if ($JsonOutputPath) {
  $structuredContext | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $JsonOutputPath -Encoding UTF8
}

$markdown = $lines -join "`n"

if ($OutputPath) {
  if ($Append) {
    Add-Content -LiteralPath $OutputPath -Value $markdown -Encoding UTF8
  }
  else {
    Set-Content -LiteralPath $OutputPath -Value $markdown -Encoding UTF8
  }
}
else {
  $markdown
}
