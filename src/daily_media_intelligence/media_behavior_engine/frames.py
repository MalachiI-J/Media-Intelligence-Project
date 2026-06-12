"""Frame classification rules for historical media behavior analysis."""

from __future__ import annotations

import re
from dataclasses import dataclass, field


# Historical source grouping mirrors the daily report source groups for consistent comparisons.
SOURCE_GROUPS: tuple[tuple[tuple[str, ...], str], ...] = (
    (("AP News", "Associated Press", "Reuters"), "wire_institutional"),
    (("CNN", "NBC News"), "us_mainstream"),
    (("Fox News",), "security_political"),
    (("BBC News", "France24", "The Guardian", "Deutsche Welle"), "international_governance"),
    (("Al Jazeera",), "regional_humanitarian"),
    (("CNBC", "Bloomberg", "Financial Times", "Wall Street Journal", "Yahoo Finance"), "financial_market"),
    (("Politico", "Axios"), "policy_signal"),
)

SOURCE_GROUP_ORDER = (
    "wire_institutional",
    "us_mainstream",
    "security_political",
    "international_governance",
    "regional_humanitarian",
    "financial_market",
    "policy_signal",
    "other",
)

# Historical frame rules measure emphasis over time without left/right or motive labels.
FRAME_RULES: dict[str, tuple[str, ...]] = {
    "Security": (
        "national security",
        "security",
        "intelligence",
        "deterrence",
        "threat",
        "force",
        "air base",
        "radar",
        "border security",
    ),
    "Military": (
        "war",
        "strike",
        "airstrike",
        "missile",
        "drone",
        "troops",
        "military",
        "defense",
        "attack",
        "battlefield",
        "irgc",
        "hezbollah",
        "nato",
    ),
    "Diplomatic": (
        "talks",
        "negotiation",
        "negotiations",
        "ceasefire",
        "mediator",
        "envoy",
        "treaty",
        "agreement",
        "deal",
        "sanctions relief",
        "memorandum",
        "summit",
        "foreign minister",
    ),
    "Humanitarian": (
        "civilian",
        "civilians",
        "displacement",
        "displaced",
        "aid",
        "refugee",
        "refugees",
        "famine",
        "hospital",
        "hospitals",
        "casualty",
        "casualties",
        "detainee",
        "detainees",
        "abuse",
        "shelter",
        "food access",
        "humanitarian crisis",
    ),
    "Economic": (
        "inflation",
        "tariff",
        "tariffs",
        "trade",
        "retail",
        "consumer",
        "investment",
        "rate",
        "rates",
        "recession",
        "supply chain",
        "economic",
        "economy",
    ),
    "Market": (
        "oil",
        "gas",
        "crude",
        "opec",
        "market",
        "markets",
        "stock",
        "stocks",
        "fed",
        "central bank",
    ),
    "Political Process": (
        "election",
        "campaign",
        "president",
        "prime minister",
        "congress",
        "parliament",
        "administration",
        "party",
        "polling",
        "approval",
        "leadership",
        "candidate",
    ),
    "Institutional": (
        "officials said",
        "government agency",
        "un",
        "nato",
        "eu",
        "court filing",
        "report",
        "ministry",
        "regulator",
        "public institution",
        "official",
        "statement",
    ),
    "Legal": (
        "court",
        "judge",
        "lawsuit",
        "doj",
        "supreme court",
        "indictment",
        "ruling",
        "investigation",
        "constitutional",
        "prosecutor",
        "legal challenge",
    ),
    "Technology": (
        "ai",
        "artificial intelligence",
        "chip",
        "cyber",
        "data center",
        "data centre",
        "software",
        "model",
        "automation",
        "surveillance",
        "algorithm",
    ),
    "Public Health": (
        "outbreak",
        "virus",
        "disease",
        "infection",
        "epidemic",
        "quarantine",
        "vaccine",
        "public health",
        "cases",
        "deaths",
    ),
    "Domestic Governance": (
        "administration",
        "congress",
        "government",
        "legislation",
        "policy",
        "reform",
        "agency",
        "federal",
        "state",
    ),
    "Regional Stability": (
        "regional",
        "middle east",
        "red sea",
        "hormuz",
        "gaza",
        "lebanon",
        "iran",
        "israel",
        "kuwait",
        "proxy",
        "border",
    ),
    "Immigration": (
        "border",
        "asylum",
        "migrant",
        "migrants",
        "deportation",
        "deport",
        "refugee",
        "immigration court",
        "ice",
        "visa",
        "detention",
    ),
    "Climate": (
        "climate",
        "emissions",
        "heatwave",
        "wildfire",
        "flood",
        "drought",
        "carbon",
        "renewable",
        "extreme weather",
    ),
    "Culture / Social Issues": (
        "education",
        "gender",
        "religion",
        "race",
        "lgbtq",
        "speech",
        "protest",
        "culture war",
        "social policy",
    ),
}


@dataclass
class FrameProfile:
    frames: list[str] = field(default_factory=list)
    primary_frame: str = "Low-confidence"
    confidence: float = 0.0
    evidence_terms: list[str] = field(default_factory=list)


# Source normalization keeps aliases from splitting the same outlet across profiles.
def canonical_source(value: str) -> str:
    text = (value or "").lower()
    mapping = (
        ("reuters", "Reuters"),
        ("associated press", "AP News"),
        ("ap news", "AP News"),
        ("apnews", "AP News"),
        ("cnn", "CNN"),
        ("nbc", "NBC News"),
        ("fox", "Fox News"),
        ("bbc", "BBC News"),
        ("al jazeera", "Al Jazeera"),
        ("deutsche welle", "Deutsche Welle"),
        ("dw.com", "Deutsche Welle"),
        ("france24", "France24"),
        ("france 24", "France24"),
        ("guardian", "The Guardian"),
        ("cnbc", "CNBC"),
        ("bloomberg", "Bloomberg"),
        ("financial times", "Financial Times"),
        ("ft.com", "Financial Times"),
        ("wall street journal", "Wall Street Journal"),
        ("wsj", "Wall Street Journal"),
        ("yahoo finance", "Yahoo Finance"),
        ("finance.yahoo", "Yahoo Finance"),
        ("politico", "Politico"),
        ("axios", "Axios"),
    )
    for needle, source in mapping:
        if needle in text:
            return source
    return value.strip() if value else "Unknown"


def source_group(source: str) -> str:
    canonical = canonical_source(source)
    for sources, group in SOURCE_GROUPS:
        if canonical in sources:
            return group
    return "other"


def _count_terms(text: str, terms: tuple[str, ...]) -> tuple[int, list[str]]:
    score = 0
    found: list[str] = []
    for term in terms:
        escaped = re.escape(term)
        pattern = rf"\b{escaped}\b" if len(term) <= 3 else escaped
        matches = re.findall(pattern, text, re.IGNORECASE)
        if matches:
            score += len(matches) * (2 if " " in term else 1)
            found.append(term)
    return score, found


# Frame classification is reused by the 30/90-day behavior metrics.
def classify_frames(text: str) -> FrameProfile:
    scored: list[tuple[int, str, list[str]]] = []
    for frame, terms in FRAME_RULES.items():
        score, evidence = _count_terms(text or "", terms)
        if score > 0:
            scored.append((score, frame, evidence))

    if not scored:
        return FrameProfile()

    scored.sort(key=lambda item: (item[0], item[1]), reverse=True)
    top_score = scored[0][0]
    confidence = min(95.0, 45.0 + (top_score * 8.0))
    if confidence < 60.0:
        return FrameProfile(confidence=round(confidence, 1), evidence_terms=scored[0][2])

    frames = [frame for score, frame, _ in scored if score >= 1][:6]
    evidence_terms: list[str] = []
    for _, _, evidence in scored[:5]:
        evidence_terms.extend(evidence)

    return FrameProfile(
        frames=frames,
        primary_frame=scored[0][1],
        confidence=round(confidence, 1),
        evidence_terms=sorted(set(evidence_terms))[:12],
    )
