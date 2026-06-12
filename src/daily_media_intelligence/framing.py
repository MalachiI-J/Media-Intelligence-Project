"""Frame classification and source-group framing helpers."""

from __future__ import annotations

import re
from collections import Counter
from dataclasses import dataclass, field
from typing import Any


# Source groups let the report compare outlet families without inventing ideological labels.
SOURCE_GROUPS: tuple[tuple[tuple[str, ...], str], ...] = (
    (("Reuters", "AP News"), "AP/Reuters"),
    (("CNN", "NBC News"), "CNN/NBC"),
    (("Fox News",), "Fox"),
    (("BBC News", "France24", "The Guardian", "Deutsche Welle"), "BBC/France24/Guardian"),
    (("Al Jazeera",), "Al Jazeera"),
    (("CNBC", "Bloomberg", "Financial Times", "Wall Street Journal", "Yahoo Finance"), "CNBC/Bloomberg/FT/WSJ"),
)

SOURCE_GROUP_ORDER = (
    "AP/Reuters",
    "CNN/NBC",
    "Fox",
    "BBC/France24/Guardian",
    "Al Jazeera",
    "CNBC/Bloomberg/FT/WSJ",
    "Other",
)

# Frame rules are observable emphasis categories, not claims about outlet motive.
FRAME_RULES: dict[str, tuple[str, ...]] = {
    "Security": (
        "national security",
        "security",
        "intelligence",
        "threat",
        "risk",
        "deterrence",
        "radar",
        "air base",
        "border security",
    ),
    "Military": (
        "war",
        "strike",
        "airstrike",
        "bombing",
        "drone",
        "missile",
        "troops",
        "defense",
        "military",
        "attack",
        "irgc",
        "hezbollah",
        "nato",
        "idf",
        "houthi",
    ),
    "Diplomatic": (
        "talks",
        "deal",
        "ceasefire",
        "negotiations",
        "negotiation",
        "envoy",
        "mediator",
        "agreement",
        "sanctions relief",
        "memorandum",
        "treaty",
        "diplomacy",
    ),
    "Humanitarian": (
        "civilians",
        "civilian",
        "displacement",
        "displaced",
        "aid",
        "refugees",
        "famine",
        "hospitals",
        "casualties",
        "abuse",
        "detainees",
        "humanitarian crisis",
    ),
    "Economic": (
        "inflation",
        "tariffs",
        "trade",
        "retail",
        "consumer",
        "investment",
        "economic",
        "economy",
        "spending",
        "fiscal",
        "sanctions",
    ),
    "Market": (
        "oil",
        "gas",
        "crude",
        "opec",
        "markets",
        "market",
        "stock",
        "stocks",
        "fed",
        "central bank",
        "shipping",
        "tanker",
    ),
    "Energy": (
        "oil",
        "gas",
        "crude",
        "opec",
        "hormuz",
        "tanker",
        "refinery",
        "energy",
        "fuel",
    ),
    "Political": (
        "election",
        "president",
        "prime minister",
        "congress",
        "parliament",
        "administration",
        "campaign",
        "reform",
        "party",
        "government",
    ),
    "Domestic Governance": (
        "congress",
        "administration",
        "government",
        "legislation",
        "policy",
        "reform",
        "federal",
        "state",
        "agency",
    ),
    "Institutional": (
        "official",
        "statement",
        "ministry",
        "agency",
        "government",
        "institution",
        "committee",
        "reported",
        "announced",
    ),
    "Legal": (
        "court",
        "lawsuit",
        "judge",
        "doj",
        "supreme court",
        "indictment",
        "ruling",
        "investigation",
        "constitutional",
        "prosecutor",
        "legal",
    ),
    "Technology": (
        "ai",
        "artificial intelligence",
        "data center",
        "data centre",
        "chip",
        "cyber",
        "software",
        "model",
        "automation",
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
}


# FrameResult carries both the assigned frame and evidence terms for transparency/debugging.
@dataclass
class FrameResult:
    frames: list[str] = field(default_factory=list)
    primary_frame: str = "Low-confidence"
    confidence: float = 0.0
    evidence_terms: list[str] = field(default_factory=list)


def _count_terms(text: str, terms: tuple[str, ...]) -> tuple[int, list[str]]:
    found: list[str] = []
    score = 0
    for term in terms:
        pattern = re.escape(term)
        if len(term) <= 3:
            pattern = rf"\b{pattern}\b"
        matches = re.findall(pattern, text, re.IGNORECASE)
        if matches:
            score += len(matches) * (2 if " " in term else 1)
            found.append(term)
    return score, found


# Article-level frame classification powers cross-source narrative analysis.
def classify_frames(text: str) -> FrameResult:
    text = text or ""
    scored: list[tuple[int, str, list[str]]] = []
    for frame, terms in FRAME_RULES.items():
        score, evidence = _count_terms(text, terms)
        if score > 0:
            scored.append((score, frame, evidence))

    if not scored:
        return FrameResult()

    scored.sort(key=lambda item: (item[0], item[1]), reverse=True)
    top_score = scored[0][0]
    confidence = min(95.0, 45.0 + (top_score * 8.0))
    frames = [frame for score, frame, _ in scored if confidence >= 60.0 and score >= 1]
    if confidence < 60.0:
        return FrameResult(evidence_terms=scored[0][2])

    evidence_terms: list[str] = []
    for _, _, evidence in scored[:4]:
        evidence_terms.extend(evidence)

    return FrameResult(
        frames=frames[:5],
        primary_frame=scored[0][1],
        confidence=round(confidence, 1),
        evidence_terms=sorted(set(evidence_terms))[:10],
    )


def get_source_group(source: str) -> str:
    for sources, group in SOURCE_GROUPS:
        if source in sources:
            return group
    return "Other"


def _record_weight(record: Any) -> float:
    try:
        return float(getattr(record, "content_weight", 1.0) or 1.0)
    except (TypeError, ValueError):
        return 1.0


def frame_counts(records: list[Any]) -> dict[str, float]:
    counter: Counter[str] = Counter()
    for record in records:
        if getattr(record, "primary_frame", "Low-confidence") == "Low-confidence":
            continue
        weight = _record_weight(record)
        for frame in getattr(record, "frames", []) or []:
            counter[frame] += weight
    return {frame: round(counter[frame], 2) for frame, _ in counter.most_common()}


def summarize_frame_counts(counts: dict[str, float], limit: int = 3) -> list[str]:
    return [frame for frame, _ in sorted(counts.items(), key=lambda item: item[1], reverse=True)[:limit]]


def source_group_summary(group: str, dominant_frames: list[str], records: list[Any], metadata_only: int = 0) -> str:
    if not records:
        return "Not represented in the current dataset."
    if records and metadata_only == len(records):
        return "Limited metadata-only signal."

    joined = " ".join(
        f"{getattr(record, 'title', '')} {getattr(record, 'description', '')} {getattr(record, 'text', '')[:500]}"
        for record in records
    ).lower()
    frames = set(dominant_frames)

    if group == "AP/Reuters":
        if "Diplomatic" in frames:
            return "Focused on official statements, negotiation timelines, and verified institutional developments."
        return "Focused on verified operational developments, official statements, and procedural facts."
    if group == "CNN/NBC":
        if {"Security", "Military"} & frames:
            return "Emphasized U.S. decision-making, military risk, and regional security consequences."
        if {"Political", "Legal", "Domestic Governance"} & frames:
            return "Emphasized domestic political consequences, governance disputes, and institutional pressure."
        return "Emphasized U.S. mainstream context and practical consequences for domestic audiences."
    if group == "Fox":
        if {"Security", "Military"} & frames:
            return "Emphasized deterrence, threat posture, military risk, and adversarial security framing."
        return "Emphasized political conflict, accountability claims, and security-oriented implications."
    if group == "BBC/France24/Guardian":
        if re.search(r"\b(hungary|orban|magyar|colombia|election|runoff|political transition)\b", joined):
            return "Emphasized political transition, institutional control, and international implications."
        if "Humanitarian" in frames or "civilian" in joined:
            return "Emphasized international consequences, civilian impact, and institutional responses."
        return "Emphasized international context, regional stability, and institutional consequences."
    if group == "Al Jazeera":
        if "Humanitarian" in frames:
            return "Emphasized humanitarian displacement, civilian impact, and regional consequences."
        return "Emphasized regional impact, local reactions, and consequences outside U.S. domestic politics."
    if group == "CNBC/Bloomberg/FT/WSJ":
        if re.search(r"\b(retail|consumer|tax refunds|household spending|sales)\b", joined):
            return "Focused on consumer spending, retail demand, household finances, and economic outlook."
        if {"Market", "Energy", "Economic"} & frames:
            return "Focused on oil, sanctions, shipping, corporate exposure, and market or economic risk."
        return "Focused on financial, economic, and institutional market implications."

    return "Provided supporting context within the current dataset."


def shared_facts(records: list[Any], limit: int = 4) -> list[str]:
    facts: list[str] = []
    seen: set[str] = set()
    for record in sorted(records, key=lambda item: _record_weight(item), reverse=True):
        title = str(getattr(record, "title", "") or "").strip()
        if not title:
            continue
        normalized = re.sub(r"\W+", " ", title.lower()).strip()
        if normalized in seen:
            continue
        seen.add(normalized)
        facts.append(title)
        if len(facts) >= limit:
            break
    return facts


# Story-level framing aggregates represented source groups only; missing groups are not invented.
def source_group_framing(records: list[Any]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for group in SOURCE_GROUP_ORDER:
        group_records = [record for record in records if getattr(record, "source_group", get_source_group(getattr(record, "source", ""))) == group]
        if not group_records:
            continue
        counts = frame_counts(group_records)
        dominant = summarize_frame_counts(counts)
        metadata_only = sum(1 for record in group_records if getattr(record, "access_status", "") == "metadata_only")
        rows.append(
            {
                "source_group": group,
                "represented_count": len(group_records),
                "metadata_only_count": metadata_only,
                "dominant_frames": dominant,
                "summary": source_group_summary(group, dominant, group_records, metadata_only),
                "example_headlines": [getattr(record, "title", "") for record in group_records[:3] if getattr(record, "title", "")],
            }
        )
    return rows


def framing_intensity(records: list[Any]) -> dict[str, float]:
    counts = frame_counts(records)
    political_legal = round(counts.get("Political", 0) + counts.get("Legal", 0) + counts.get("Domestic Governance", 0), 2)
    return {
        "Security": round(counts.get("Security", 0) + counts.get("Military", 0) + counts.get("Regional Stability", 0), 2),
        "Diplomatic": counts.get("Diplomatic", 0),
        "Humanitarian": counts.get("Humanitarian", 0),
        "Economic": round(counts.get("Economic", 0) + counts.get("Market", 0) + counts.get("Energy", 0), 2),
        "Political/Legal": political_legal,
    }


def narrative_ownership(records: list[Any]) -> dict[str, list[str]]:
    by_group: dict[str, float] = {}
    represented = set()
    metadata_only_groups = set()
    for record in records:
        group = getattr(record, "source_group", get_source_group(getattr(record, "source", "")))
        represented.add(group)
        by_group[group] = by_group.get(group, 0.0) + _record_weight(record)
        if getattr(record, "access_status", "") == "metadata_only":
            metadata_only_groups.add(group)

    ranked = [group for group, _ in sorted(by_group.items(), key=lambda item: item[1], reverse=True)]
    primary = ranked[:2]
    secondary = ranked[2:5]
    thin = [
        group
        for group in SOURCE_GROUP_ORDER
        if group != "Other" and (group not in represented or (group in metadata_only_groups and group not in primary))
    ]
    return {
        "primary_drivers": primary,
        "secondary_sources": secondary,
        "thin_or_absent_coverage": thin,
    }


def coverage_gaps(records: list[Any]) -> list[str]:
    ownership = narrative_ownership(records)
    gaps = []
    for group in ownership["thin_or_absent_coverage"]:
        if group in {get_source_group(getattr(record, "source", "")) for record in records}:
            gaps.append(f"{group}: limited metadata-only signal within the current dataset.")
        else:
            gaps.append(f"{group}: not represented in the current dataset.")
    return gaps[:5]
