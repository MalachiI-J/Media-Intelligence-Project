"""Relevance scoring, boilerplate cleanup, and category validation."""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from typing import Any


# Boilerplate and hard-reject patterns remove weak/non-news pages before narrative generation.
BOILERPLATE_RE = re.compile(
    r"(fox news channel offers its audiences|marlene lenthang is a breaking news reporter|"
    r"jennifer jett is the asia digital editor|is the asia digital editor for nbc news|"
    r"is a breaking news reporter for nbc news|platforms editor for nbc news|"
    r"is\s+[^.]{0,90}nbc news[Ã¢â‚¬â„¢']?\s+senior white house correspondent|"
    r"is nbc news.?s\s+senior white house correspondent|"
    r"is\s+(?:a|an|the)?\s*[^.]{0,90}\b(?:correspondent|reporter|editor|producer|writer)\b\s+(?:for|at|with)\s+(?:nbc news|cnn|fox news|ap|the associated press|bbc news|reuters)|"
    r"contributed reporting|contributed to this report|"
    r"cookie settings|please check your cookie settings|usingthebbc/cookies|"
    r"privacy choices|terms of use|sign in to your account|subscribe now|"
    r"subscribe to continue|newsletter signup|publisher description|"
    r"is not responsible for the content of external sites|skip to main content|"
    r"accept additional cookies|reject additional cookies|enable javascript|"
    r"download the app|all rights reserved)",
    re.IGNORECASE,
)

HARD_REJECT_RE = re.compile(
    r"(/sports?/|/entertainment/|/music/|/film/|/travel/|/lifeandstyle/|"
    r"/life-and-style/|/wellness/|/food/|/shopping/|/gift|/celebrity/|"
    r"/style/|/cookies?/|/privacy/|/terms/|/account/|/help/|/usingthebbc/cookies/|"
    r"\bsports?\b|\bcelebrity\b|\bhollywood\b|\bpaul mccartney\b|\bspelling bee\b|"
    r"\blucian freud\b|\bart auction\b|\bpainting auction\b|\bbodybuilding\b|"
    r"\bperformance[- ]enhancing\b|\bpeds?\b|\bsteroid\b|\bcruise ship\b|"
    r"\bworld cup influencer\b|\barsenal fan\b|\bcomedy interview\b)",
    re.IGNORECASE,
)

CULTURE_RE = re.compile(r"(/culture/|\bculture war\b|\bviral culture\b)", re.IGNORECASE)

YAHOO_FINANCE_ALLOWED_RE = re.compile(r"^https?://finance\.yahoo\.com/news/", re.IGNORECASE)
YAHOO_JUNK_RE = re.compile(r"(shopping\.yahoo\.com|gift ideas|affiliate|lifestyle)", re.IGNORECASE)

# Positive/negative relevance rules score intelligence value before records reach Ollama.
POSITIVE_RULES: tuple[tuple[str, float, str], ...] = (
    (
        r"\b(war|missile|strike|airstrike|bombing|bombardment|drone|troops?|military|"
        r"army|conflict|attack|defense|readiness|warship|mobilization|irgc|nato|"
        r"houthi|hamas|hezbollah|idf)\b",
        10.0,
        "military conflict",
    ),
    (
        r"\b(diplomacy|diplomatic|ceasefire|truce|negotiation|negotiations|talks|"
        r"summit|treaty|sanction|sanctions|export control|asset freeze|envoy)\b",
        9.0,
        "diplomacy/ceasefire/sanctions",
    ),
    (
        r"\b(oil|gas|opec|hormuz|shipping lane|shipping lanes|tanker|refinery|crude|"
        r"energy prices|fuel|supply disruption|energy market|energy markets|energy supply)\b",
        8.0,
        "energy markets",
    ),
    (
        r"\b(trade|tariff|tariffs|inflation|central bank|central banks|federal reserve|"
        r"fed|rates|recession|markets?|stocks?|bonds?|treasury|currency)\b",
        8.0,
        "trade/economic pressure",
    ),
    (
        r"\b(national security|intelligence|cia|fbi|defense|pentagon|cyberattack|"
        r"terrorism|border security|classified)\b",
        8.0,
        "national security",
    ),
    (
        r"\b(government|election|elections|court|judge|lawsuit|doj|supreme court|"
        r"congress|senate|house|legislation|law|investigation|redistricting|ruling)\b",
        7.0,
        "government/elections/courts",
    ),
    (
        r"\b(ebola|outbreak|epidemic|pandemic|virus|infection|infections|disease|"
        r"public health|cases|deaths|quarantine|who\b|cdc)\b",
        7.0,
        "public health outbreak",
    ),
    (
        r"\b(humanitarian|famine|displacement|displaced|civilian casualties|aid convoy|"
        r"refugees?|asylum|food insecurity)\b",
        7.0,
        "humanitarian crisis",
    ),
    (
        r"\b(immigration|asylum|border enforcement|deportation|deport|migrant|ice|dhs|"
        r"removal flight)\b",
        6.0,
        "immigration/asylum/border enforcement",
    ),
    (
        r"\b(semiconductor|chips?|artificial intelligence|ai infrastructure|cybersecurity|"
        r"data center|data centres?|critical infrastructure)\b",
        5.0,
        "technology security/economic significance",
    ),
)

NEGATIVE_RULES: tuple[tuple[str, float, str], ...] = (
    (r"(/sports?/|\bsports?\b|\bnfl\b|\bnba\b|\bmlb\b|\bnhl\b|\bsoccer\b|\barsenal\b|\bworld cup\b)", 10.0, "sports"),
    (r"(/entertainment/|\bentertainment\b|\bcelebrity\b|\bhollywood\b)", 10.0, "entertainment/celebrity"),
    (r"(/music/|/film/|\bmusic\b|\bfilm\b|\bmovie\b|\btv\b|\btelevision\b|\balbum\b)", 9.0, "music/film/tv"),
    (r"(/lifestyle/|/lifeandstyle/|/life-and-style/|/wellness/|/food/|/travel/|\blifestyle\b|\bwellness\b|\brecipe\b|\btravel\b|\bcruise\b)", 8.0, "lifestyle/wellness/food/travel"),
    (r"\b(influencer|viral|tiktok|instagram|youtube star|social media personality)\b", 8.0, "influencer/viral culture"),
    (r"\b(local police|county sheriff|shoplifting|minor crash|house fire|apartment explosion|local explosion|domestic dispute)\b", 7.0, "isolated local incident"),
    (r"\b(lucian freud|art auction|painting auction|nostalgia|spelling bee|human-interest|feel-good|heartwarming)\b", 7.0, "art/nostalgia/human-interest filler"),
    (r"\b(opinion|commentary|column|profile)\b.*\b(health|age|fitness)\b|\btrump'?s health\b|\breason to worry about trump\b", 9.0, "low-value health/opinion commentary"),
    (r"(cookie settings|privacy choices|terms of use|account|help page|subscribe to continue|enable javascript)", 20.0, "site help/cookie/account page"),
    (r"(publisher description|fox news channel offers its audiences|generic publisher branding|navigation text)", 20.0, "publisher boilerplate"),
)


@dataclass
class RelevanceResult:
    score: float
    positive_signals: list[str] = field(default_factory=list)
    negative_signals: list[str] = field(default_factory=list)
    hard_rejected: bool = False
    reject_reason: str = ""


@dataclass
class CategoryResult:
    label: str
    confidence: float
    signals: list[str] = field(default_factory=list)
    validated: bool = False


def clean_text(value: Any) -> str:
    if value is None:
        return ""
    return re.sub(r"\s+", " ", str(value)).strip()


def strip_boilerplate(text: str) -> tuple[str, bool]:
    text = clean_text(text)
    if not text:
        return "", False
    if not BOILERPLATE_RE.search(text):
        return text, False

    parts = []
    for part in re.split(r"(?:\n\s*){2,}|(?<=[.!?])\s+", text):
        cleaned = clean_text(part)
        if cleaned and not BOILERPLATE_RE.search(cleaned):
            parts.append(cleaned)
    return clean_text(" ".join(parts)), True


def is_hard_reject(text: str, url: str = "", category: str = "") -> tuple[bool, str]:
    combined = f"{url} {category} {text}"
    lower_url = url.lower()

    if "yahoo" in lower_url:
        if YAHOO_JUNK_RE.search(combined):
            return True, "Yahoo junk/affiliate/lifestyle URL"
        if "finance.yahoo.com" in lower_url and not YAHOO_FINANCE_ALLOWED_RE.search(lower_url):
            return True, "Yahoo Finance URL outside finance.yahoo.com/news/"

    if CULTURE_RE.search(combined) and re.search(
        r"\b(election|court|congress|security|war|military|terror|immigration|policy|government)\b",
        combined,
        re.IGNORECASE,
    ):
        return False, ""

    if HARD_REJECT_RE.search(combined):
        if re.search(
            r"\b(geopolitical|national security|court|congress|government|military|war|election|"
            r"trade|inflation|oil|energy|diplomacy|sanctions|public health)\b",
            combined,
            re.IGNORECASE,
        ):
            return False, ""
        return True, "hard junk pattern"

    if re.search(r"\b(trump'?s health|reason to worry about trump|opinion|commentary|profile)\b", combined, re.IGNORECASE) and re.search(
        r"\b(health|age|fitness|medical)\b", combined, re.IGNORECASE
    ):
        if not re.search(r"\b(court|congress|election law|national security|military|war|sanctions|oil|market|public health outbreak)\b", combined, re.IGNORECASE):
            return True, "low-value health/opinion commentary"

    return False, ""


# Relevance scoring is the main hard-news gate for the Python pre-AI layer.
def relevance_score(
    text: str,
    *,
    url: str = "",
    category: str = "",
    access_status: str = "",
    content_weight: float = 1.0,
) -> RelevanceResult:
    cleaned, had_boilerplate = strip_boilerplate(text)
    hard_rejected, hard_reason = is_hard_reject(cleaned, url=url, category=category)

    score = 0.0
    positive: list[str] = []
    negative: list[str] = []

    for pattern, value, label in POSITIVE_RULES:
        if re.search(pattern, cleaned, re.IGNORECASE):
            score += value
            positive.append(label)

    for pattern, value, label in NEGATIVE_RULES:
        if re.search(pattern, f"{url} {category} {cleaned}", re.IGNORECASE):
            score -= value
            negative.append(label)

    if had_boilerplate:
        score -= 8.0
        negative.append("boilerplate stripped")

    if positive:
        score += min(1.5, max(0.0, content_weight) * 1.5)
        if access_status == "full_text":
            score += 1.0
        elif access_status == "metadata_only":
            score += 0.35

    if hard_rejected:
        score = min(score, 0.0)

    return RelevanceResult(
        score=round(max(0.0, score), 2),
        positive_signals=sorted(set(positive)),
        negative_signals=sorted(set(negative)),
        hard_rejected=hard_rejected,
        reject_reason=hard_reason,
    )


# Category validation requires supporting terms before high-value labels are trusted.
def validate_category(text: str, entities: list[dict[str, str]] | None = None) -> CategoryResult:
    lower = text.lower()
    entity_text = " ".join(entity.get("text", "") for entity in (entities or [])).lower()
    candidates: list[CategoryResult] = []

    def has(pattern: str, target: str = lower) -> bool:
        return bool(re.search(pattern, target, re.IGNORECASE))

    def add(label: str, base: float, signals: list[str]) -> None:
        confidence = min(95.0, base + min(3, len(set(signals))) * 4.0)
        candidates.append(CategoryResult(label, round(confidence, 1), sorted(set(signals)), True))

    military_actor = r"\b(iran|israel|gaza|hamas|houthi|hezbollah|lebanon|beirut|netanyahu|red sea|ukraine|russia|china|nato|pentagon|irgc|idf|army|military)\b"
    military_terms = r"\b(war|missile|strike|troops?|military|drone|ceasefire|army|conflict|attack|defense|airstrike|bombing|bombardment|warship|operation|operations)\b"
    if has(military_terms) and (has(military_actor) or has(military_actor, entity_text)):
        add("Military escalation", 66.0, ["military keyword", "actor/entity validation"])

    energy_terms = r"\b(oil|gas|opec|hormuz|tanker|refinery|crude|energy prices|fuel|supply disruption|energy market|energy markets|energy supply)\b"
    energy_context = r"\b(market|markets|price|prices|volatility|supply|reserve|shipping|tanker|opec|hormuz|gulf|fuel|crude|energy)\b"
    if has(energy_terms) and (has(energy_context) or has(r"\b(opec|hormuz|saudi arabia|iran|gulf)\b", entity_text)):
        add("Energy market volatility", 64.0, ["energy keyword", "market/shipping validation"])

    political_transition = has(
        r"\b(election|runoff|vote|voters|presidency|presidential|parliament|constitutional amendment|president refuses|political transition)\b"
    ) and has(
        r"\b(candidate|president|presidency|runoff|vote|voters|election|campaign|party|prime minister|parliament|government|colombia|hungary|orban|magyar)\b"
    )
    hungary_transition = has(r"\b(hungary|hungarian|orban|magyar)\b") and has(
        r"\b(president|prime minister|constitutional amendment|government|parliament|resign|resignation|party)\b"
    )
    if political_transition or hungary_transition:
        add("Election / political transition", 68.0, ["election/political transition keyword", "political actor validation"])

    if has(r"\b(retail|consumer spending|consumer weakness|sales|profits|tax refunds|buy now, pay later|household spending)\b") and has(
        r"\b(retail|consumer|sales|profits|quarter|tax refunds|spending|economy|economic|outlook)\b"
    ):
        add("Consumer spending / retail economy", 68.0, ["retail/consumer keyword", "economic validation"])

    epidemic_terms = r"\b(ebola|outbreak|virus|who\b|infection|infections|disease|public health|cases|deaths|quarantine)\b"
    epidemic_context = r"\b(health|ministry|cdc|who\b|hospital|cases|deaths|warning|alert|spread)\b"
    if has(epidemic_terms) and has(epidemic_context):
        add("Epidemic warning", 66.0, ["disease keyword", "public-health validation"])

    judicial_terms = r"\b(court|judge|lawsuit|doj|supreme court|election|redistricting|congress|law|investigation|ruling)\b"
    judicial_context = r"\b(policy|federal|state|government|administration|immigration|voting rights|justice department|senate|house)\b"
    if has(judicial_terms) and (has(judicial_context) or has(r"\b(supreme court|doj|congress)\b", entity_text)):
        add("Judicial/political conflict", 66.0, ["legal/political keyword", "institution validation"])

    if has(r"\b(diplomacy|diplomatic|ceasefire|negotiation|negotiations|talks|summit|treaty|sanctions?)\b") and (
        has(r"\b(iran|israel|gaza|ukraine|russia|china|united states|u\.s\.|eu|nato|un\b)\b") or entity_text
    ):
        add("Diplomacy/sanctions signal", 62.0, ["diplomatic keyword", "actor/entity validation"])

    if has(r"\b(immigration|asylum|border|deportation|deport|migrant|ice|dhs)\b") and has(
        r"\b(court|policy|government|federal|border|enforcement|humanitarian|legal|agency)\b"
    ):
        add("Immigration enforcement pressure", 61.0, ["immigration keyword", "policy/legal validation"])

    if has(r"\b(openai|ipo|artificial intelligence|ai\b|semiconductor|chip|chips|cybersecurity|cyber|data center|data centre|model|algorithm|tech regulation)\b") and has(
        r"\b(openai|ipo|market|markets|investment|regulation|security|infrastructure|model|technology|tech|chip|semiconductor|cyber|data center|data centre)\b"
    ):
        add("Technology / AI Regulation", 68.0, ["technology/AI keyword", "economic/security validation"])
    if not candidates:
        return CategoryResult("Low-confidence miscellaneous article", 0.0, [], False)

    best = max(candidates, key=lambda item: item.confidence)
    if best.confidence < 70.0:
        return CategoryResult("Low-confidence miscellaneous article", 0.0, [], False)
    return best
