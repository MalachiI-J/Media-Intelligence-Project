"""Command-line pre-AI quality layer for daily media intelligence reports.

This CLI is the bridge between raw combined CSV records and the PowerShell
report builder. It normalizes article fields, removes boilerplate, scores
relevance, validates categories, deduplicates repeats, extracts entities,
clusters narratives, computes source density, and writes both the AI-ready JSON
and the quality-debug CSV used by the dashboard.

The output is intentionally conservative: low-confidence, duplicate,
boilerplate, and low-value records are documented for debugging but excluded
from narrative/report lanes before local AI sees the data.
"""

from __future__ import annotations

import argparse
import csv
import json
import math
import re
from collections import Counter
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Any

from .clustering import (
    DEFAULT_MODEL,
    build_embeddings,
    classify_topics,
    cluster_records,
    coverage_density,
    narrative_domain,
    summarize_clusters,
    topic_counts,
)
from .dedupe import dedupe_records, normalize_title
from .diagnostics import (
    write_candidate_narratives_debug_csv,
    write_category_regression_debug_csv,
    write_cluster_assignment_debug_csv,
    write_identity_rescue_debug_csv,
    write_narrative_identity_debug_csv,
    write_narrative_assembly_pool_debug_csv,
    write_quality_debug_csv,
    write_rejected_after_assembly_debug_csv,
    write_rescued_articles_debug_csv,
)
from .entities import entity_counts, extract_entities, load_spacy_pipeline, split_entity_tables
from .framing import SOURCE_GROUP_ORDER, classify_frames, get_source_group
from .relevance import clean_text, relevance_score, strip_boilerplate, validate_category


@dataclass
class SemanticRecord:
    index: int
    title: str
    source: str
    canonical_outlet: str
    url: str
    published_at: str
    description: str
    article_text: str
    text: str
    access_status: str
    source_role: str
    source_category: str
    content_weight: float
    quality_score: float
    positive_signals: list[str]
    negative_signals: list[str]
    used_for_analysis: bool
    low_value_reason: str
    kept_or_rejected: str
    reject_reason: str
    article_category: str
    article_category_confidence: float
    article_category_signals: list[str]
    entities: list[dict[str, str]]
    topics: list[str]
    narrative_domain: str
    frames: list[str]
    primary_frame: str
    frame_confidence: float
    frame_evidence_terms: list[str]
    source_group: str
    used_in_framing_analysis: bool
    duplicate_key: str
    assembly_pool_eligible: bool = False
    assembly_pool_reason: str = ""
    assembly_rejection_reason: str = ""
    candidate_id: str = ""
    canonical_story_name: str = ""
    identity_category: str = ""
    identity_confidence: str = ""
    identity_warning_flags: list[str] = field(default_factory=list)
    identity_reject_reason: str = ""
    identity_rescued_article: bool = False
    identity_rescue_reason: str = ""
    title_supported_terms_count: int = 0
    title_unsupported_terms_count: int = 0
    title_validation_passed: bool = True
    promotion_status: str = ""
    evidence_strength: str = ""
    source_mix_status: str = "not_evaluated"
    source_mix_reason: str = ""
    source_mix_round: int = 0
    dedupe_group: str = ""
    cluster_id: str = ""
    cluster_name: str = ""
    cluster_confidence: float = 0.0
    matched_entities: list[str] = field(default_factory=list)
    matched_topics: list[str] = field(default_factory=list)
    matched_frames: list[str] = field(default_factory=list)
    semantic_similarity: float = 0.0
    cluster_validation_signal_count: int = 0
    cluster_reject_reason: str = ""
    exclude_from_narrative: bool = False
    extra: dict[str, Any] = field(default_factory=dict)


def parse_bool(value: Any) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return False
    return str(value).strip().lower() in {"1", "true", "yes", "y", "on"}


def row_value(row: dict[str, Any], *names: str) -> str:
    lowered = {key.lower(): value for key, value in row.items()}
    for name in names:
        value = clean_text(lowered.get(name.lower(), ""))
        if value:
            return value
    return ""


def canonical_outlet(outlet: str, source_name: str = "", url: str = "") -> str:
    text = " ".join([outlet, source_name, url]).lower()
    mapping = (
        ("reuters", "Reuters"),
        ("associated press", "AP News"),
        ("apnews", "AP News"),
        ("cnn", "CNN"),
        ("fox", "Fox News"),
        ("bbc", "BBC News"),
        ("al jazeera", "Al Jazeera"),
        ("cnbc", "CNBC"),
        ("nbc", "NBC News"),
        ("guardian", "The Guardian"),
        ("dw.com", "Deutsche Welle"),
        ("deutsche welle", "Deutsche Welle"),
        ("france24", "France24"),
        ("yahoo finance", "Yahoo Finance"),
        ("finance.yahoo", "Yahoo Finance"),
        ("financial times", "Financial Times"),
        ("ft.com", "Financial Times"),
        ("bloomberg", "Bloomberg"),
        ("wsj", "Wall Street Journal"),
        ("wall street journal", "Wall Street Journal"),
        ("politico", "Politico"),
        ("axios", "Axios"),
    )
    for needle, name in mapping:
        if needle in text:
            return name
    return clean_text(outlet or source_name) or "Unknown"


def parse_content_weight(access_status: str, value: str, source_role: str) -> float:
    try:
        return max(0.0, min(1.0, float(value)))
    except (TypeError, ValueError):
        pass
    if access_status == "full_text" and source_role == "primary_grounding":
        return 1.0
    if access_status == "full_text":
        return 0.85
    if access_status == "metadata_only":
        return 0.35
    if access_status == "blocked":
        return 0.2
    return 0.0


def load_csv_rows(path: Path) -> list[dict[str, Any]]:
    with path.open("r", encoding="utf-8-sig", newline="") as handle:
        return list(csv.DictReader(handle))


def entity_values(entities: list[dict[str, str]], labels: set[str] | None = None) -> list[str]:
    values: list[str] = []
    for entity in entities:
        label = str(entity.get("label", ""))
        text = clean_text(str(entity.get("text", "")))
        if not text:
            continue
        if labels and label not in labels:
            continue
        values.append(text)
    return sorted(set(values))


def assembly_signal_count(
    entities: list[dict[str, str]],
    topics: list[str],
    frames: list[str],
    relevance_positive_signals: list[str],
    text: str,
) -> int:
    countries = entity_values(entities, {"COUNTRY"})
    named_entities = entity_values(entities, {"COUNTRY", "ORGANIZATION", "MILITARY_GROUP", "PERSON", "COMPANY"})
    useful_topics = [topic for topic in topics if topic and topic != "General News"]
    useful_frames = [frame for frame in frames if frame and frame != "Low-confidence"]
    event_terms = re.findall(
        r"\b(ceasefire|negotiation|talks|sanctions|strike|missile|drone|war|election|court|lawsuit|oil|hormuz|opec|outbreak|immigration|nato|hezbollah|gaza|ukraine|russia|iran|israel)\b",
        text,
        flags=re.IGNORECASE,
    )
    count = 0
    if countries:
        count += 1
    if len(named_entities) >= 2:
        count += 1
    if useful_topics:
        count += 1
    if useful_frames:
        count += 1
    if relevance_positive_signals:
        count += 1
    if event_terms:
        count += 1
    return count


# Assembly-pool rules decide whether borderline records deserve a narrative-building chance.
def assembly_pool_decision(
    blocking_reasons: list[str],
    delayed_reasons: list[str],
    signal_count: int,
    relevance_value: float,
    min_score: float,
) -> tuple[bool, str, str]:
    if blocking_reasons:
        return False, "Rejected before assembly: " + "; ".join(blocking_reasons), "; ".join(blocking_reasons)
    if relevance_value >= min_score:
        if delayed_reasons:
            return True, "Assembly eligible; delayed final validation for " + "; ".join(delayed_reasons), ""
        return True, "Assembly eligible: passed relevance/category gates", ""
    if signal_count >= 2:
        reason = f"Assembly eligible: entity/geography/frame signal count {signal_count} preserved article below normal relevance threshold"
        if delayed_reasons:
            reason += "; delayed final validation for " + "; ".join(delayed_reasons)
        return True, reason, ""
    rejection = "Rejected before assembly: relevance below minimal floor and insufficient entity/geography/frame signal"
    if delayed_reasons:
        rejection += "; " + "; ".join(delayed_reasons)
    return False, rejection, rejection


# Per-row normalization performs cleanup, relevance scoring, category validation, entities, and frames.
def normalize_record(row: dict[str, Any], index: int, nlp: Any, min_score: float) -> SemanticRecord | None:
    title = row_value(row, "title", "headline")
    description = row_value(row, "description", "summary", "content")
    article_text = row_value(row, "article_text", "text")
    url = row_value(row, "canonical_url", "link", "url")
    source_name = row_value(row, "source_name", "source")
    outlet = canonical_outlet(row_value(row, "canonical_outlet", "outlet"), source_name, url)

    npr_text = " ".join([outlet, source_name, row_value(row, "source_id"), url])
    if re.search(r"\bnpr\b|national public radio|npr\.org|national-public-radio", npr_text, re.IGNORECASE):
        return None

    published_at = row_value(row, "published_at", "publishedAt", "date")
    access_status = (row_value(row, "access_status") or ("full_text" if len(article_text) > 900 else "metadata_only")).lower()
    source_role = row_value(row, "source_role") or ("metadata_signal" if access_status != "full_text" else "supporting_source")
    source_category = row_value(row, "source_category")
    content_weight = parse_content_weight(access_status, row_value(row, "content_weight"), source_role)

    description, stripped_description_boilerplate = strip_boilerplate(description)
    cleaned_article_text, stripped_boilerplate = strip_boilerplate(article_text)
    article_text = cleaned_article_text
    if len(article_text) < 160 and (title or description):
        access_status = "metadata_only"
        content_weight = min(content_weight if content_weight else 0.35, 0.35)
        article_text, fallback_stripped_boilerplate = strip_boilerplate(description)
        stripped_boilerplate = stripped_boilerplate or fallback_stripped_boilerplate

    title_description_text = clean_text(" ".join(part for part in (title, description) if part))
    text = clean_text(" ".join(part for part in (title, description, article_text[:4500]) if part))
    classification_text = title_description_text if len(title_description_text) >= 40 else clean_text(
        " ".join(part for part in (title_description_text, article_text[:900]) if part)
    )
    entities = extract_entities(nlp, " ".join(part for part in (title, description, article_text[:2200]) if part))
    topics = classify_topics(title_description_text)
    if topics == ["General News"]:
        topics = classify_topics(classification_text)
    category = validate_category(classification_text, entities)
    frame_profile = classify_frames(classification_text)
    source_group = get_source_group(outlet)
    relevance = relevance_score(
        text,
        url=url,
        category=row_value(row, "category", "source_category"),
        access_status=access_status,
        content_weight=content_weight,
    )

    blocking_reasons: list[str] = []
    delayed_reasons: list[str] = []
    if re.search(r"\b(trump'?s health|reason to worry about trump|opinion|commentary|profile)\b", title, re.IGNORECASE) and re.search(
        r"\b(health|age|fitness|medical)\b", title_description_text, re.IGNORECASE
    ):
        blocking_reasons.append("low-value health/opinion commentary")
    if relevance.hard_rejected:
        blocking_reasons.append(relevance.reject_reason or "hard reject")
    if stripped_boilerplate and len(text) < 220:
        blocking_reasons.append("boilerplate/short content")
    if stripped_description_boilerplate and len(article_text) < 220:
        blocking_reasons.append("boilerplate description")
    minimal_floor = max(3.0, min_score * 0.5)
    if relevance.score < minimal_floor:
        blocking_reasons.append(f"relevance below minimal floor {minimal_floor:g}")
    elif relevance.score < min_score:
        delayed_reasons.append(f"relevance below {min_score:g}")
    if not category.validated:
        delayed_reasons.append("low-confidence category")
    elif category.confidence < 70.0:
        delayed_reasons.append("category confidence below 70")

    signal_count = assembly_signal_count(
        entities=entities,
        topics=topics,
        frames=frame_profile.frames,
        relevance_positive_signals=relevance.positive_signals,
        text=classification_text,
    )
    assembly_eligible, assembly_reason, assembly_rejection = assembly_pool_decision(
        blocking_reasons=blocking_reasons,
        delayed_reasons=delayed_reasons,
        signal_count=signal_count,
        relevance_value=relevance.score,
        min_score=min_score,
    )
    used = assembly_eligible
    record = SemanticRecord(
        index=index,
        title=title,
        source=outlet,
        canonical_outlet=outlet,
        url=url,
        published_at=published_at,
        description=description,
        article_text=article_text,
        text=text,
        access_status=access_status,
        source_role=source_role,
        source_category=source_category,
        content_weight=content_weight,
        quality_score=relevance.score,
        positive_signals=relevance.positive_signals,
        negative_signals=relevance.negative_signals,
        used_for_analysis=used,
        low_value_reason="; ".join(relevance.negative_signals),
        kept_or_rejected="kept" if used else "rejected",
        reject_reason=assembly_rejection,
        article_category=category.label,
        article_category_confidence=category.confidence,
        article_category_signals=category.signals,
        entities=entities,
        topics=topics,
        narrative_domain=narrative_domain(text, topics),
        frames=frame_profile.frames,
        primary_frame=frame_profile.primary_frame,
        frame_confidence=frame_profile.confidence,
        frame_evidence_terms=frame_profile.evidence_terms,
        source_group=source_group,
        used_in_framing_analysis=bool(used and frame_profile.confidence >= 60.0),
        duplicate_key=normalize_title(title) or url.lower(),
        assembly_pool_eligible=assembly_eligible,
        assembly_pool_reason=assembly_reason,
        assembly_rejection_reason=assembly_rejection,
        cluster_confidence=100.0,
        extra=dict(row),
    )
    return record


def load_records(path: Path, nlp: Any, min_score: float, max_records: int = 0) -> list[SemanticRecord]:
    records: list[SemanticRecord] = []
    for index, row in enumerate(load_csv_rows(path), start=1):
        record = normalize_record(row, index, nlp, min_score=min_score)
        if record:
            records.append(record)
        if max_records > 0 and len(records) >= max_records:
            break
    return records


def assign_cluster_metadata(records: list[SemanticRecord], clusters: list[Any]) -> None:
    by_index = {record.index: record for record in records}
    for cluster_number, cluster in enumerate(clusters, start=1):
        cluster_id = f"C{cluster_number}"
        evidence_strength = cluster_evidence_strength([by_index[index] for index in cluster.record_indices if index in by_index])
        promotion_status = cluster_promotion_status([by_index[index] for index in cluster.record_indices if index in by_index], evidence_strength, contamination_rate=0.0)
        for record_index in cluster.record_indices:
            record = by_index.get(record_index)
            if record:
                record.cluster_id = cluster_id
                if not record.identity_category:
                    record.cluster_name = cluster.name
                    record.candidate_id = cluster_id
                if not record.identity_category:
                    record.canonical_story_name = cluster.name
                    record.promotion_status = promotion_status
                    record.evidence_strength = evidence_strength
                if not record.cluster_confidence:
                    record.cluster_confidence = 100.0 if len(cluster.record_indices) == 1 else 75.0

    for record in records:
        if record.assembly_pool_eligible and not record.cluster_id:
            record.exclude_from_narrative = True
            record.cluster_reject_reason = record.cluster_reject_reason or "No validated narrative cluster"
            record.used_for_analysis = False
            record.kept_or_rejected = "rejected"
            record.reject_reason = "rejected after assembly: no validated narrative cluster"
            record.assembly_rejection_reason = record.reject_reason


def cluster_evidence_strength(items: list[SemanticRecord]) -> str:
    if not items:
        return "Weak"
    sources = {record.source for record in items if record.source}
    source_groups = {record.source_group for record in items if record.source_group}
    countries = set().union(*(entity_values(record.entities, {"COUNTRY"}) for record in items))
    entities = set().union(*(entity_values(record.entities, {"COUNTRY", "ORGANIZATION", "MILITARY_GROUP", "PERSON", "COMPANY"}) for record in items))
    has_shared_signal = bool(countries or entities)
    if len(items) >= 5 and len(source_groups) >= 3 and has_shared_signal:
        return "Very Strong"
    if len(items) >= 3 and len(source_groups) >= 2 and has_shared_signal:
        return "Strong"
    if len(items) >= 2 and len(sources) >= 2 and has_shared_signal:
        return "Moderate"
    return "Weak"


def cluster_promotion_status(items: list[SemanticRecord], evidence_strength: str, contamination_rate: float = 0.0) -> str:
    sources = {record.source for record in items if record.source}
    source_groups = {record.source_group for record in items if record.source_group}
    countries = set().union(*(entity_values(record.entities, {"COUNTRY"}) for record in items))
    entities = set().union(*(entity_values(record.entities, {"COUNTRY", "ORGANIZATION", "MILITARY_GROUP", "PERSON", "COMPANY"}) for record in items))
    avg_relevance = sum(record.quality_score for record in items) / max(1, len(items))
    if evidence_strength in {"Strong", "Very Strong"} and len(sources) >= 2 and len(source_groups) >= 2 and contamination_rate <= 25.0:
        return "Top Story Candidate"
    if evidence_strength == "Moderate" and len(sources) >= 2 and (countries or entities):
        return "Other Notable Development"
    if evidence_strength == "Weak" and avg_relevance >= 30:
        return "Emerging Signal"
    if len(items) >= 2 or avg_relevance >= 25:
        return "Near-Miss"
    return "Rejected After Assembly"


# Narrative identity rules prevent generic/broad terms from becoming misleading story names.
IDENTITY_BROAD_TERMS = {
    "ap",
    "ap news",
    "associated press",
    "bbc",
    "bbc news",
    "cnn",
    "fox news",
    "news",
    "reuters",
    "the guardian",
    "nbc news",
    "financial times",
}

IDENTITY_RULES: dict[str, tuple[str, ...]] = {
    "Legal / Judicial Conflict": (
        "court",
        "judge",
        "appeal",
        "verdict",
        "grand jury",
        "grand jurors",
        "fake elector",
        "fake electors",
        "indictment",
        "attorney general",
        "lawsuit",
        "ruling",
        "trial",
        "prosecutor",
        "charges",
    ),
    "Immigration / Civil Rights": (
        "ice",
        "migrant",
        "asylum",
        "border",
        "deportation",
        "deport",
        "detainee",
        "undocumented",
        "refugee",
        "immigration court",
        "civil rights",
    ),
    "Military Escalation": (
        "strike",
        "missile",
        "drone",
        "attack",
        "attacks",
        "troops",
        "war",
        "killed",
        "casualties",
        "battlefield",
        "military",
        "ceasefire violation",
        "hezbollah",
        "houthi",
        "airstrike",
        "bombing",
    ),
    "Diplomatic Negotiation": (
        "talks",
        "negotiation",
        "negotiations",
        "ceasefire",
        "mediator",
        "envoy",
        "treaty",
        "deal",
        "truce",
        "peace",
        "summit",
        "sanctions relief",
    ),
    "Consumer Economy / Monetary Policy": (
        "jobs",
        "payrolls",
        "unemployment",
        "fed",
        "federal reserve",
        "inflation",
        "rates",
        "rate hikes",
        "labor market",
        "wages",
        "consumer spending",
        "retail",
        "recession",
    ),
    "Energy / Oil Markets": (
        "oil",
        "gas",
        "crude",
        "opec",
        "refinery",
        "fuel",
        "tanker",
        "hormuz",
        "energy prices",
        "gas prices",
        "supply shock",
        "shipping",
    ),
    "Public Health": (
        "outbreak",
        "virus",
        "disease",
        "infection",
        "cdc",
        "who",
        "vaccine",
        "epidemic",
        "quarantine",
        "cases",
        "deaths",
        "pathogen",
    ),
    "Technology / AI Regulation": (
        "ai",
        "openai",
        "ipo",
        "artificial intelligence",
        "model",
        "algorithm",
        "regulation",
        "tech company",
        "chip",
        "semiconductor",
        "cybersecurity",
        "data center",
    ),
    "Election / Political Transition": (
        "election",
        "runoff",
        "vote",
        "voters",
        "presidency",
        "presidential",
        "campaign",
        "parliament",
        "prime minister",
        "government",
        "political transition",
    ),
}

ARTICLE_CATEGORY_TO_IDENTITY = {
    "Military escalation": "Military Escalation",
    "Energy market volatility": "Energy / Oil Markets",
    "Election / political transition": "Election / Political Transition",
    "Consumer spending / retail economy": "Consumer Economy / Monetary Policy",
    "Epidemic warning": "Public Health",
    "Judicial/political conflict": "Legal / Judicial Conflict",
    "Diplomacy/sanctions signal": "Diplomatic Negotiation",
    "Immigration enforcement pressure": "Immigration / Civil Rights",
    "Technology / AI Regulation": "Technology / AI Regulation",
}

GENERAL_TITLE_TERMS = {
    "pressure",
    "conflict",
    "crisis",
    "risk",
    "risks",
    "development",
    "developments",
    "transition",
    "outlook",
    "volatility",
    "enforcement",
    "regional",
    "policy",
    "markets",
    "market",
    "economy",
    "economic",
    "legal",
    "judicial",
    "diplomacy",
    "diplomatic",
    "negotiation",
    "negotiations",
    "military",
    "escalation",
    "public",
    "health",
}

TITLE_TERMS_BY_CATEGORY = {
    "Consumer Economy / Monetary Policy": {"labor", "market", "jobs", "payroll", "payrolls", "rate", "rates", "expectations", "fed", "consumer", "spending", "retail", "monetary"},
    "Legal / Judicial Conflict": {"legal", "judicial", "court", "courts", "fake", "elector", "electors", "appeal", "trial", "charges"},
    "Military Escalation": {"regional", "military", "escalation", "conflict", "pressure", "hezbollah", "houthi"},
    "Diplomatic Negotiation": {"diplomacy", "diplomatic", "negotiation", "negotiations", "ceasefire", "talks", "pressure"},
    "Immigration / Civil Rights": {"immigration", "enforcement", "civil", "rights", "border", "asylum", "deportation"},
    "Energy / Oil Markets": {"oil", "energy", "market", "markets", "supply", "volatility", "shipping", "hormuz"},
    "Public Health": {"public", "health", "outbreak", "warning", "epidemic", "disease"},
    "Technology / AI Regulation": {"technology", "regulation", "artificial", "intelligence", "ai", "openai", "ipo", "model", "chip", "semiconductor", "cybersecurity", "data center"},
    "Election / Political Transition": {"election", "runoff", "political", "transition", "presidency", "government"},
}

TITLE_STOPWORDS = {
    "after",
    "amid",
    "and",
    "between",
    "from",
    "into",
    "near",
    "over",
    "that",
    "this",
    "today",
    "with",
    "while",
}


def evidence_text(items: list[SemanticRecord]) -> str:
    return clean_text(
        " ".join(
            part
            for record in items
            for part in (record.title, record.description, record.article_text[:1600], " ".join(record.topics), " ".join(record.frames))
            if part
        )
    )


def count_identity_terms(text: str, terms: tuple[str, ...]) -> Counter[str]:
    lower = text.lower()
    counts: Counter[str] = Counter()
    for term in terms:
        pattern = rf"\b{re.escape(term.lower())}\b"
        hits = re.findall(pattern, lower)
        if hits:
            counts[term] += len(hits)
    return counts


def identity_term_article_count(items: list[SemanticRecord], terms: tuple[str, ...]) -> int:
    return sum(1 for record in items if count_identity_terms(evidence_text([record]), terms))


def meaningful_entity_values(items: list[SemanticRecord], labels: set[str] | None = None, limit: int = 10) -> list[str]:
    weighted: Counter[str] = Counter()
    title_hits: Counter[str] = Counter()
    source_sets: dict[str, set[str]] = {}
    for record in items:
        title_lower = record.title.lower()
        for value in entity_values(record.entities, labels):
            key = value.strip()
            if not key or key.lower() in IDENTITY_BROAD_TERMS:
                continue
            weighted[key] += max(0.5, record.content_weight or 0.5)
            source_sets.setdefault(key, set()).add(record.source)
            if key.lower() in title_lower:
                title_hits[key] += 1
    scored = [
        (score + len(source_sets.get(value, set())) + (title_hits[value] * 1.5), value)
        for value, score in weighted.items()
    ]
    return [value for _, value in sorted(scored, reverse=True)[:limit]]


def mapped_article_identity_category(record: SemanticRecord) -> str:
    return ARTICLE_CATEGORY_TO_IDENTITY.get(record.article_category, "")


def dominant_identity_category(items: list[SemanticRecord], text: str) -> dict[str, Any]:
    candidates: list[dict[str, Any]] = []
    source_groups = {record.source_group for record in items if record.source_group}
    for category, terms in IDENTITY_RULES.items():
        term_counts = count_identity_terms(text, terms)
        if not term_counts:
            candidates.append(
                {
                    "category": category,
                    "confidence_score": 20.0,
                    "matched_terms": [],
                    "article_count": 0,
                    "source_count": 0,
                }
            )
            continue
        article_count = identity_term_article_count(items, terms)
        source_count = sum(1 for record in items if count_identity_terms(evidence_text([record]), terms) and record.source)
        score = min(
            95.0,
            35.0
            + min(5, len(term_counts)) * 7.0
            + min(5, article_count) * 5.0
            + min(4, len(source_groups)) * 3.0
            + min(6, sum(term_counts.values())) * 2.0,
        )
        candidates.append(
            {
                "category": category,
                "confidence_score": round(score, 1),
                "matched_terms": [term for term, _ in term_counts.most_common(10)],
                "article_count": article_count,
                "source_count": source_count,
            }
        )

    best = max(candidates, key=lambda item: (item["confidence_score"], item["article_count"], len(item["matched_terms"])))

    mapped_counts: Counter[str] = Counter()
    for record in items:
        mapped = mapped_article_identity_category(record)
        if mapped and record.article_category_confidence >= 70:
            mapped_counts[mapped] += 1
    if mapped_counts:
        mapped_category, mapped_count = mapped_counts.most_common(1)[0]
        mapped_terms = count_identity_terms(text, IDENTITY_RULES.get(mapped_category, ()))
        best_terms = count_identity_terms(text, IDENTITY_RULES.get(best["category"], ()))
        if (
            mapped_category != best["category"]
            and mapped_terms
            and (best["confidence_score"] < 70.0 or mapped_count >= max(2, math.ceil(len(items) * 0.5)) or sum(mapped_terms.values()) > sum(best_terms.values()))
        ):
            best = {
                "category": mapped_category,
                "confidence_score": max(70.0, min(92.0, 45.0 + mapped_count * 10.0 + len(mapped_terms) * 5.0)),
                "matched_terms": [term for term, _ in mapped_terms.most_common(10)],
                "article_count": mapped_count,
                "source_count": len({record.source for record in items if mapped_article_identity_category(record) == mapped_category}),
                "warning": "category_regression_prevented",
            }

    if not best["matched_terms"]:
        best["confidence_score"] = min(40.0, best["confidence_score"])
    return best


def build_identity_title(category: str, text: str, countries: list[str], entities: list[str], organizations: list[str]) -> str:
    lower = text.lower()
    entity_set = {item.lower() for item in entities + countries + organizations}

    if category == "Consumer Economy / Monetary Policy":
        if re.search(r"\b(fed|federal reserve|jobs|payrolls|unemployment|labor market|rate hikes|rates)\b", lower):
            return "U.S. Labor Market and Fed Rate Expectations"
        if re.search(r"\b(retail|consumer spending|consumer|sales)\b", lower):
            return "Consumer Spending and Retail Economy Outlook"
        return "U.S. Economic Policy and Markets"

    if category == "Legal / Judicial Conflict":
        if "arizona" in lower and re.search(r"\bfake electors?\b", lower):
            return "Arizona Fake-Elector Legal Conflict"
        lead = countries[0] if countries else (entities[0] if entities else "")
        return f"{lead} Legal/Judicial Conflict".strip() if lead else "Legal/Judicial Conflict"

    if category == "Military Escalation":
        if ("ukraine" in lower or "ukrainian" in lower) and ("russia" in lower or "russian" in lower):
            return "Ukraine-Russia Conflict and Military Pressure"
        if "israel" in lower and "hezbollah" in lower and "lebanon" in lower:
            return "Israel-Hezbollah Escalation in Lebanon"
        if "gaza" in lower and "israel" in lower:
            return "Gaza Military Escalation and Civilian Pressure"
        if "iran" in lower:
            return "Iran-Linked Regional Military Escalation"
        lead = countries[0] if countries else (organizations[0] if organizations else "")
        return f"{lead} Military Escalation".strip() if lead else "Regional Military Escalation"

    if category == "Diplomatic Negotiation":
        if ("ukraine" in lower or "zelenskyy" in lower) and ("russia" in lower or "putin" in lower):
            return "Ukraine-Russia Conflict and Negotiation Pressure"
        if "iran" in lower and re.search(r"\b(united states|u\.s\.|nuclear|talks|negotiation)\b", lower):
            return "Iran-U.S. Nuclear Diplomacy"
        if "gaza" in lower and re.search(r"\b(ceasefire|talks|negotiation|truce)\b", lower):
            return "Gaza Ceasefire and Regional Diplomacy"
        if len(countries) >= 2:
            return f"{countries[0]}-{countries[1]} Diplomatic Negotiation"
        lead = countries[0] if countries else (entities[0] if entities else "")
        return f"{lead} Diplomatic Negotiation".strip() if lead else "Diplomatic Negotiation"

    if category == "Immigration / Civil Rights":
        if "civil rights" in lower:
            return "Immigration Enforcement and Civil Rights Conflict"
        return "Immigration Enforcement and Border Policy"

    if category == "Energy / Oil Markets":
        if re.search(r"\b(oil|crude|opec|hormuz|tanker|shipping|fuel)\b", lower):
            return "Oil Supply and Energy Market Volatility"
        return "Energy Market Volatility"

    if category == "Public Health":
        disease = next((term for term in ("Ebola", "Virus", "Disease") if term.lower() in lower), "")
        return f"{disease} Public Health Outbreak Warning".strip() if disease else "Public Health Outbreak Warning"

    if category == "Technology / AI Regulation":
        if re.search(r"\b(ai|artificial intelligence)\b", lower):
            return "AI and Technology Regulation"
        return "Technology Security and Infrastructure"

    if category == "Election / Political Transition":
        if "colombia" in lower:
            return "Colombia Election Runoff and Political Transition"
        if "hungary" in lower or "orban" in lower or "magyar" in lower:
            return "Hungarian Political Transition"
        lead = countries[0] if countries else ""
        return f"{lead} Election and Political Transition".strip() if lead else "Election and Political Transition"

    return entities[0] if entities else "Validated Narrative"


def title_validation(title: str, category: str, text: str) -> dict[str, Any]:
    evidence_lower = text.lower()
    allowed_terms = set(GENERAL_TITLE_TERMS) | TITLE_TERMS_BY_CATEGORY.get(category, set())
    words = [
        word
        for word in re.findall(r"[A-Za-z][A-Za-z-]{2,}", title.lower())
        if word not in TITLE_STOPWORDS and len(word) >= 4
    ]
    supported: list[str] = []
    unsupported: list[str] = []
    for word in sorted(set(words)):
        if word in allowed_terms or re.search(rf"\b{re.escape(word)}\b", evidence_lower):
            supported.append(word)
        else:
            unsupported.append(word)
    return {
        "supported_terms": supported,
        "unsupported_terms": unsupported,
        "title_supported_terms_count": len(supported),
        "title_unsupported_terms_count": len(unsupported),
        "title_validation_passed": len(unsupported) == 0,
    }


def identity_confidence_label(
    items: list[SemanticRecord],
    category_score: float,
    title_passed: bool,
    shared_signal_count: int,
) -> str:
    sources = {record.source for record in items if record.source}
    source_groups = {record.source_group for record in items if record.source_group}
    if not title_passed:
        return "Low" if items else "Invalid"
    if len(items) >= 3 and len(sources) >= 2 and len(source_groups) >= 2 and shared_signal_count >= 2 and category_score >= 70:
        return "High"
    if len(items) >= 2 and len(sources) >= 2 and shared_signal_count >= 1 and category_score >= 60:
        return "Moderate"
    if len(items) == 1 and category_score >= 75:
        return "Low"
    if category_score < 40:
        return "Invalid"
    return "Low"


# Narrative identity converts compatible clusters into evidence-backed story titles and categories.
def build_narrative_identity(cluster: Any, candidate_id: str, items: list[SemanticRecord]) -> dict[str, Any]:
    text = evidence_text(items)
    countries = meaningful_entity_values(items, {"COUNTRY"}, 8)
    entities = meaningful_entity_values(items, {"COUNTRY", "ORGANIZATION", "MILITARY_GROUP", "PERSON", "COMPANY"}, 12)
    organizations = meaningful_entity_values(items, {"ORGANIZATION", "MILITARY_GROUP", "COMPANY"}, 8)
    frames = [frame for frame, _ in Counter(frame for record in items for frame in record.frames if frame != "Low-confidence").most_common(6)]
    category_result = dominant_identity_category(items, text)
    category = category_result["category"]
    warning_flags: list[str] = []
    if category_result.get("warning"):
        warning_flags.append(str(category_result["warning"]))
    event_terms = category_result.get("matched_terms", [])
    title = build_identity_title(category, text, countries, entities, organizations)
    validation = title_validation(title, category, text)
    if not validation["title_validation_passed"]:
        warning_flags.append("title_regenerated_after_unsupported_terms")
        title = build_identity_title(category, text, countries, entities, organizations)
        validation = title_validation(title, category, text)
    shared_signal_count = sum(
        1
        for value in (
            bool(countries),
            bool(organizations),
            bool(event_terms),
            bool(frames),
        )
        if value
    )
    confidence = identity_confidence_label(items, float(category_result["confidence_score"]), bool(validation["title_validation_passed"]), shared_signal_count)
    reject_reason = ""
    if confidence == "Invalid":
        reject_reason = "No shared evidence supported a narrative identity"
    elif not validation["title_validation_passed"]:
        reject_reason = "Generated title contained unsupported terms"

    regression_checks: list[dict[str, Any]] = []
    for record in items:
        article_category = mapped_article_identity_category(record)
        conflict = bool(article_category and article_category != category and record.article_category_confidence >= 70)
        action = "none"
        reason = ""
        if conflict:
            own_terms = count_identity_terms(evidence_text([record]), IDENTITY_RULES.get(article_category, ()))
            candidate_terms = count_identity_terms(evidence_text([record]), IDENTITY_RULES.get(category, ()))
            if own_terms and not candidate_terms:
                action = "preserved article final_category"
                reason = "candidate identity lacks article-level category evidence"
                if "category_regression_prevented" not in warning_flags:
                    warning_flags.append("category_regression_prevented")
            else:
                action = "allowed mixed-category narrative"
                reason = "candidate and article both have supporting evidence"
        regression_checks.append(
            {
                "article_title": record.title,
                "article_final_category": record.article_category,
                "candidate_identity_category": category,
                "conflict_detected": conflict,
                "action_taken": action,
                "reason": reason,
            }
        )

    rescue_rows: list[dict[str, Any]] = []
    for record in items:
        original_issue = record.assembly_pool_reason if "delayed final validation" in record.assembly_pool_reason else ""
        shared_entities = [item for item in entities if item.lower() in evidence_text([record]).lower()]
        shared_countries = [item for item in countries if item.lower() in evidence_text([record]).lower()]
        record_event_terms = [term for term in event_terms if re.search(rf"\b{re.escape(term.lower())}\b", evidence_text([record]).lower())]
        if original_issue and (shared_entities or shared_countries or record_event_terms):
            record.identity_rescued_article = True
            record.identity_rescue_reason = "shared dominant entity/geography/event"
            rescue_rows.append(
                {
                    "article_title": record.title,
                    "original_status": original_issue,
                    "rescued_into_candidate": candidate_id,
                    "shared_entities": shared_entities,
                    "shared_countries": shared_countries,
                    "shared_event_types": record_event_terms,
                    "rescue_reason": record.identity_rescue_reason,
                }
            )

    return {
        "candidate_id": candidate_id,
        "old_title": getattr(cluster, "name", "") or "",
        "canonical_story_name": title,
        "display_title": title,
        "identity_category": category,
        "identity_confidence": confidence,
        "identity_confidence_score": round(float(category_result["confidence_score"]), 1),
        "dominant_entities": entities[:10],
        "dominant_countries": countries[:8],
        "dominant_organizations": organizations[:8],
        "dominant_event_types": event_terms[:10],
        "dominant_frames": frames[:6],
        "identity_reject_reason": reject_reason,
        "identity_warning_flags": sorted(set(warning_flags)),
        **validation,
        "category_regression_checks": regression_checks,
        "identity_rescues": rescue_rows,
    }


def candidate_narratives_from_clusters(clusters: list[Any], records: list[SemanticRecord]) -> list[dict[str, Any]]:
    by_index = {record.index: record for record in records}
    candidates: list[dict[str, Any]] = []
    for cluster_number, cluster in enumerate(clusters, start=1):
        items = [by_index[index] for index in cluster.record_indices if index in by_index]
        if not items:
            continue
        sources = sorted({record.source for record in items if record.source})
        source_groups = sorted({record.source_group for record in items if record.source_group})
        shared_entities = entity_counts(items)[:10]
        shared_countries = entity_counts(items, {"COUNTRY"}, 10)
        shared_organizations = entity_counts(items, {"ORGANIZATION", "MILITARY_GROUP", "COMPANY"}, 10)
        frames = Counter(frame for record in items for frame in record.frames if frame != "Low-confidence")
        avg_relevance = round(sum(record.quality_score for record in items) / max(1, len(items)), 1)
        evidence_strength = cluster_evidence_strength(items)
        candidate_id = f"C{cluster_number}"
        identity = build_narrative_identity(cluster, candidate_id, items)
        promotion_status = cluster_promotion_status(items, evidence_strength, contamination_rate=0.0)
        if identity["identity_confidence"] == "Invalid":
            promotion_status = "Rejected After Assembly"
        elif identity["identity_confidence"] == "Low" and promotion_status == "Top Story Candidate":
            promotion_status = "Near-Miss"
        elif not identity["title_validation_passed"] and promotion_status == "Top Story Candidate":
            promotion_status = "Other Notable Development"
        for record in items:
            record.cluster_name = identity["display_title"]
            record.canonical_story_name = identity["canonical_story_name"]
            record.identity_category = identity["identity_category"]
            record.identity_confidence = identity["identity_confidence"]
            record.identity_warning_flags = list(identity["identity_warning_flags"])
            record.identity_reject_reason = identity["identity_reject_reason"]
            record.title_supported_terms_count = identity["title_supported_terms_count"]
            record.title_unsupported_terms_count = identity["title_unsupported_terms_count"]
            record.title_validation_passed = bool(identity["title_validation_passed"])
            record.promotion_status = promotion_status
            if promotion_status == "Rejected After Assembly":
                record.used_for_analysis = False
                record.kept_or_rejected = "rejected"
                record.exclude_from_narrative = True
                record.cluster_reject_reason = identity["identity_reject_reason"] or "Invalid narrative identity"
                record.reject_reason = "rejected after assembly: invalid narrative identity"
        candidates.append(
            {
                "candidate_id": candidate_id,
                "old_title": identity["old_title"],
                "canonical_story_name": identity["canonical_story_name"],
                "display_title": identity["display_title"],
                "identity_category": identity["identity_category"],
                "identity_confidence": identity["identity_confidence"],
                "identity_confidence_score": identity["identity_confidence_score"],
                "dominant_entities": identity["dominant_entities"],
                "dominant_countries": identity["dominant_countries"],
                "dominant_organizations": identity["dominant_organizations"],
                "dominant_event_types": identity["dominant_event_types"],
                "identity_reject_reason": identity["identity_reject_reason"],
                "identity_warning_flags": identity["identity_warning_flags"],
                "supported_title_terms": identity["supported_terms"],
                "unsupported_title_terms": identity["unsupported_terms"],
                "title_supported_terms_count": identity["title_supported_terms_count"],
                "title_unsupported_terms_count": identity["title_unsupported_terms_count"],
                "title_validation_passed": identity["title_validation_passed"],
                "category_regression_checks": identity["category_regression_checks"],
                "identity_rescues": identity["identity_rescues"],
                "articles": [
                    {
                        "index": record.index,
                        "title": record.title,
                        "source": record.source,
                        "relevance_score": record.quality_score,
                        "original_issue": record.assembly_pool_reason if "delayed final validation" in record.assembly_pool_reason else "",
                    }
                    for record in sorted(items, key=quality_sort_key, reverse=True)
                ],
                "article_count": len(items),
                "source_count": len(sources),
                "source_group_count": len(source_groups),
                "sources": sources,
                "source_groups": source_groups,
                "shared_entities": shared_entities,
                "shared_countries": shared_countries,
                "shared_organizations": shared_organizations,
                "dominant_frames": [{"frame": frame, "count": count} for frame, count in frames.most_common(6)],
                "average_relevance": avg_relevance,
                "evidence_strength": evidence_strength,
                "contamination_rate": 0.0,
                "promotion_status": promotion_status,
                "rejection_reason": "" if promotion_status != "Rejected After Assembly" else (identity["identity_reject_reason"] or "No narrative fit or insufficient shared signal"),
            }
        )
    return candidates


def record_to_json(record: SemanticRecord) -> dict[str, Any]:
    return {
        "index": record.index,
        "title": record.title,
        "source": record.source,
        "canonical_outlet": record.canonical_outlet,
        "url": record.url,
        "published_at": record.published_at,
        "description": record.description,
        "article_text": record.article_text[:1200],
        "excerpt": record.description or record.article_text[:360],
        "access_status": record.access_status,
        "source_role": record.source_role,
        "source_category": record.source_category,
        "content_weight": record.content_weight,
        "relevance_score": record.quality_score,
        "quality_score": record.quality_score,
        "positive_signals": record.positive_signals,
        "negative_signals": record.negative_signals,
        "used_for_analysis": record.used_for_analysis,
        "kept_or_rejected": record.kept_or_rejected,
        "reject_reason": record.reject_reason,
        "article_category": record.article_category,
        "article_category_confidence": record.article_category_confidence,
        "article_category_signals": record.article_category_signals,
        "entities": record.entities,
        "topics": record.topics,
        "narrative_domain": record.narrative_domain,
        "primary_frame": record.primary_frame,
        "frames": record.frames,
        "frame_confidence": record.frame_confidence,
        "frame_evidence_terms": record.frame_evidence_terms,
        "source_group": record.source_group,
        "used_in_framing_analysis": record.used_in_framing_analysis,
        "assembly_pool_eligible": record.assembly_pool_eligible,
        "assembly_pool_reason": record.assembly_pool_reason,
        "assembly_rejection_reason": record.assembly_rejection_reason,
        "candidate_id": record.candidate_id,
        "canonical_story_name": record.canonical_story_name,
        "identity_category": record.identity_category,
        "identity_confidence": record.identity_confidence,
        "identity_warning_flags": record.identity_warning_flags,
        "identity_reject_reason": record.identity_reject_reason,
        "identity_rescued_article": record.identity_rescued_article,
        "identity_rescue_reason": record.identity_rescue_reason,
        "title_supported_terms_count": record.title_supported_terms_count,
        "title_unsupported_terms_count": record.title_unsupported_terms_count,
        "title_validation_passed": record.title_validation_passed,
        "promotion_status": record.promotion_status,
        "evidence_strength": record.evidence_strength,
        "source_mix_status": record.source_mix_status,
        "source_mix_reason": record.source_mix_reason,
        "source_mix_round": record.source_mix_round,
        "cluster_id": record.cluster_id,
        "cluster_name": record.cluster_name,
        "cluster_confidence": record.cluster_confidence,
        "matched_entities": record.matched_entities,
        "matched_topics": record.matched_topics,
        "matched_frames": record.matched_frames,
        "semantic_similarity": record.semantic_similarity,
        "cluster_validation_signal_count": record.cluster_validation_signal_count,
        "cluster_reject_reason": record.cluster_reject_reason,
        "exclude_from_narrative": record.exclude_from_narrative,
        "used_in_narrative": bool(record.used_for_analysis and record.cluster_id and not record.exclude_from_narrative),
        "included_in_appendix": bool(record.used_for_analysis and record.cluster_id and not record.exclude_from_narrative),
    }


# Source-mix caps prevent one outlet or metadata-heavy records from dominating the AI input.
SOURCE_GROUP_MAX_SHARE = {
    "AP/Reuters": 0.40,
    "CNN/NBC": 0.30,
    "Fox": 0.30,
    "BBC/France24/Guardian": 0.35,
    "Al Jazeera": 0.25,
    "CNBC/Bloomberg/FT/WSJ": 0.30,
    "Other": 0.20,
}
SOURCE_MAX_SHARE = 0.25
METADATA_ONLY_MAX_SHARE = 0.35


def source_role_priority(record: SemanticRecord) -> float:
    score = 0.0
    if record.source_role == "primary_grounding":
        score += 2.0
    elif record.source_role == "supporting_source":
        score += 1.0
    if record.access_status == "full_text":
        score += 1.0
    return score


def quality_sort_key(record: SemanticRecord) -> tuple[float, float, float, int]:
    return (
        record.quality_score,
        source_role_priority(record),
        record.content_weight,
        len(record.text),
    )


def source_group_cap(group: str, limit: int) -> int:
    share = SOURCE_GROUP_MAX_SHARE.get(group, SOURCE_GROUP_MAX_SHARE["Other"])
    return max(1, math.ceil(limit * share))


def source_cap(limit: int) -> int:
    return max(2, math.ceil(limit * SOURCE_MAX_SHARE))


def metadata_cap(limit: int) -> int:
    return max(1, math.ceil(limit * METADATA_ONLY_MAX_SHARE))


def selected_mix_counts(records: list[SemanticRecord]) -> dict[str, Any]:
    return {
        "source_groups": dict(Counter(record.source_group for record in records)),
        "sources": dict(Counter(record.source for record in records)),
        "metadata_only": sum(1 for record in records if record.access_status == "metadata_only"),
        "full_text": sum(1 for record in records if record.access_status == "full_text"),
    }


# Balanced selection keeps the strongest records while preserving source diversity.
def select_quality_records_balanced(records: list[SemanticRecord], limit: int) -> tuple[list[SemanticRecord], dict[str, Any]]:
    ordered = sorted(records, key=quality_sort_key, reverse=True)
    if limit <= 0 or len(ordered) <= limit:
        for record in ordered:
            record.source_mix_status = "selected"
            record.source_mix_reason = "within quality limit; balance cap not needed"
            record.source_mix_round = 0
        return ordered, {
            "applied": False,
            "max_quality_records": limit,
            "selected_records": len(ordered),
            "excluded_by_balance": 0,
            "relaxed_fill_count": 0,
            "counts": selected_mix_counts(ordered),
        }

    group_caps = {group: source_group_cap(group, limit) for group in SOURCE_GROUP_ORDER}
    per_source_cap = source_cap(limit)
    per_metadata_cap = metadata_cap(limit)
    selected: list[SemanticRecord] = []
    selected_ids: set[int] = set()
    group_counts: Counter[str] = Counter()
    source_counts: Counter[str] = Counter()
    metadata_count = 0
    relaxed_fill_count = 0

    def add_record(record: SemanticRecord, reason: str, round_number: int) -> bool:
        nonlocal metadata_count
        if record.index in selected_ids:
            return False
        selected.append(record)
        selected_ids.add(record.index)
        group_counts[record.source_group] += 1
        source_counts[record.source] += 1
        if record.access_status == "metadata_only":
            metadata_count += 1
        record.source_mix_status = "selected"
        record.source_mix_reason = reason
        record.source_mix_round = round_number
        return True

    def can_add(record: SemanticRecord, relaxed: bool = False) -> tuple[bool, str]:
        group = record.source_group or "Other"
        source = record.source or "Unknown"
        group_limit = group_caps.get(group, group_caps["Other"])
        source_limit = per_source_cap
        metadata_limit = per_metadata_cap
        if relaxed:
            group_limit = max(group_limit, math.ceil(limit * 0.45))
            source_limit = max(source_limit, math.ceil(limit * 0.40))
            metadata_limit = max(metadata_limit, math.ceil(limit * 0.50))
        if group_counts[group] >= group_limit:
            return False, f"source group cap reached: {group}"
        if source_counts[source] >= source_limit:
            return False, f"source cap reached: {source}"
        if record.access_status == "metadata_only" and metadata_count >= metadata_limit:
            return False, "metadata-only cap reached"
        return True, ""

    # Seed the set with the strongest record from each represented source group.
    for group in SOURCE_GROUP_ORDER:
        if len(selected) >= limit:
            break
        group_records = [record for record in ordered if record.source_group == group and record.index not in selected_ids]
        if not group_records:
            continue
        candidate = group_records[0]
        ok, _ = can_add(candidate)
        if ok:
            add_record(candidate, "source mix seed: represented source group", 1)

    # Fill by quality while preserving source-group and source caps.
    for record in ordered:
        if len(selected) >= limit:
            break
        ok, _ = can_add(record)
        if ok:
            add_record(record, "selected by quality within source mix caps", 2)

    # If the archive is narrow, relax caps enough to avoid sending too little data.
    for record in ordered:
        if len(selected) >= limit:
            break
        ok, _ = can_add(record, relaxed=True)
        if ok:
            relaxed_fill_count += 1
            add_record(record, "selected during relaxed source mix fill", 3)

    for record in ordered:
        if record.index in selected_ids:
            continue
        _, reason = can_add(record)
        record.source_mix_status = "excluded"
        record.source_mix_reason = reason or "outside max-quality-records after source mix balancing"
        record.source_mix_round = 0

    return selected, {
        "applied": True,
        "max_quality_records": limit,
        "selected_records": len(selected),
        "candidate_records": len(ordered),
        "excluded_by_balance": len(ordered) - len(selected),
        "relaxed_fill_count": relaxed_fill_count,
        "group_caps": group_caps,
        "source_cap": per_source_cap,
        "metadata_only_cap": per_metadata_cap,
        "counts": selected_mix_counts(selected),
        "rule": "Seed represented source groups, then fill by quality while capping dominant source groups, individual sources, and metadata-only records.",
    }


# Output builder writes the structured JSON contract consumed by PowerShell and Ollama.
def build_output(args: argparse.Namespace) -> tuple[dict[str, Any], list[SemanticRecord]]:
    input_path = Path(args.input_csv)
    nlp, spacy_pipeline = load_spacy_pipeline()
    records = load_records(input_path, nlp=nlp, min_score=args.min_score, max_records=args.max_records)

    assembly_records = [record for record in records if record.assembly_pool_eligible]
    deduped, duplicate_groups = dedupe_records(assembly_records)
    duplicate_indices = {record.index for record in assembly_records} - {record.index for record in deduped}
    for record in records:
        if record.index in duplicate_indices:
            record.used_for_analysis = False
            record.kept_or_rejected = "rejected"
            record.reject_reason = "duplicate"
            record.assembly_pool_eligible = False
            record.assembly_rejection_reason = "duplicate"

    assembly_texts = [f"{record.title}. {record.description}. {record.text[:1800]}" for record in deduped]
    assembly_embeddings, embedding_backend = build_embeddings(
        texts=assembly_texts,
        model_name=args.model,
        allow_model_download=args.allow_model_download,
    )
    raw_assembly_clusters = cluster_records(deduped, assembly_embeddings, threshold=args.cluster_threshold) if deduped else []
    assembly_clusters = summarize_clusters(raw_assembly_clusters, top_n=max(args.top_n, 12))
    assign_cluster_metadata(records, assembly_clusters)
    candidate_narratives = candidate_narratives_from_clusters(assembly_clusters, records)

    validated_after_assembly = sorted(
        [
            record
            for record in deduped
            if record.used_for_analysis and record.cluster_id and not record.exclude_from_narrative and record.promotion_status != "Rejected After Assembly"
        ],
        key=quality_sort_key,
        reverse=True,
    )
    analysis_records, source_mix_summary = select_quality_records_balanced(
        validated_after_assembly,
        args.max_quality_records,
    )
    selected_ids = {record.index for record in analysis_records}
    for record in validated_after_assembly:
        if record.index in selected_ids:
            continue
        record.used_for_analysis = False
        record.kept_or_rejected = "rejected"
        if record.source_mix_reason:
            record.reject_reason = f"source mix balance: {record.source_mix_reason}"
        else:
            record.reject_reason = "outside max-quality-records cutoff"

    texts = [f"{record.title}. {record.description}. {record.text[:1800]}" for record in analysis_records]
    embeddings, final_embedding_backend = build_embeddings(
        texts=texts,
        model_name=args.model,
        allow_model_download=args.allow_model_download,
    )
    if final_embedding_backend != "none":
        embedding_backend = final_embedding_backend
    raw_clusters = cluster_records(analysis_records, embeddings, threshold=args.cluster_threshold) if analysis_records else []
    narrative_clusters = summarize_clusters(raw_clusters, top_n=args.top_n)
    assign_cluster_metadata(records, narrative_clusters)
    clustered_record_ids = {
        int(record_index)
        for cluster in narrative_clusters
        for record_index in cluster.record_indices
        if record_index is not None
    }
    category_regression_checks = [
        row
        for candidate in candidate_narratives
        for row in candidate.get("category_regression_checks", [])
    ]
    identity_rescues = [
        row
        for candidate in candidate_narratives
        for row in candidate.get("identity_rescues", [])
    ]
    title_validation_failures = sum(1 for candidate in candidate_narratives if not candidate.get("title_validation_passed", False))
    category_regression_count = sum(1 for row in category_regression_checks if row.get("conflict_detected"))

    output = {
        "available": True,
        "metadata": {
            "mode": "python_pre_ai_quality_layer",
            "input_file": input_path.name,
            "records_input": len(records),
            "records_used_for_analysis": len(analysis_records),
            "records_in_assembly_pool": len(deduped),
            "records_downweighted_or_excluded": len(records) - len(analysis_records),
            "records_clustered": len(clustered_record_ids),
            "records_sent_to_ollama": len(analysis_records),
            "spacy_pipeline": spacy_pipeline,
            "embedding_backend": embedding_backend,
            "cluster_threshold": args.cluster_threshold,
            "min_score": args.min_score,
            "max_quality_records": args.max_quality_records,
            "source_mix_balanced": bool(source_mix_summary.get("applied")),
        },
        "guidance": {
            "usage": "Use this pre-AI quality layer as the filtered source of narrative, relevance, entity, dedupe, and density signals.",
            "density_rule": "Coverage density is precomputed from source records; do not estimate density from prose.",
            "evidence_rule": "Metadata-only records support entity/topic/narrative detection but are weaker evidence for detailed claims.",
            "category_confidence_rule": "Records marked Low-confidence miscellaneous article are excluded from narrative generation.",
            "narrative_assembly_rule": "Hard junk is rejected first, then entity/geography/frame signals build a narrative assembly pool before category-based final rejection.",
            "narrative_identity_rule": "Candidate narratives are renamed and categorized from article evidence before validation, promotion, and report generation.",
            "source_mix_rule": "Records sent to Ollama are balanced across source groups; dominant outlets are capped so one source cannot flood narrative generation.",
            "appendix_rule": "Only records with used_for_analysis=true should appear in the final appendix.",
        },
        "entity_intelligence": {
            "top_entities": entity_counts(analysis_records),
            **split_entity_tables(analysis_records),
        },
        "topic_intelligence": {
            "top_topics": topic_counts(analysis_records),
        },
        "duplicate_groups": duplicate_groups,
        "semantic_narrative_clusters": [asdict(cluster) for cluster in narrative_clusters],
        "narrative_identity": {
            "available": True,
            "identity_count": len(candidate_narratives),
            "title_validation_failures": title_validation_failures,
            "category_regression_count": category_regression_count,
            "rescued_article_count": len(identity_rescues),
            "identities": [
                {
                    "candidate_id": candidate.get("candidate_id", ""),
                    "old_title": candidate.get("old_title", ""),
                    "canonical_story_name": candidate.get("canonical_story_name", ""),
                    "display_title": candidate.get("display_title", ""),
                    "identity_category": candidate.get("identity_category", ""),
                    "identity_confidence": candidate.get("identity_confidence", ""),
                    "identity_confidence_score": candidate.get("identity_confidence_score", 0),
                    "dominant_entities": candidate.get("dominant_entities", []),
                    "dominant_countries": candidate.get("dominant_countries", []),
                    "dominant_organizations": candidate.get("dominant_organizations", []),
                    "dominant_event_types": candidate.get("dominant_event_types", []),
                    "dominant_frames": candidate.get("dominant_frames", []),
                    "identity_reject_reason": candidate.get("identity_reject_reason", ""),
                    "identity_warning_flags": candidate.get("identity_warning_flags", []),
                    "supported_title_terms": candidate.get("supported_title_terms", []),
                    "unsupported_title_terms": candidate.get("unsupported_title_terms", []),
                    "title_supported_terms_count": candidate.get("title_supported_terms_count", 0),
                    "title_unsupported_terms_count": candidate.get("title_unsupported_terms_count", 0),
                    "title_validation_passed": candidate.get("title_validation_passed", False),
                }
                for candidate in candidate_narratives
            ],
            "category_regression_checks": category_regression_checks,
            "identity_rescues": identity_rescues,
        },
        "narrative_assembly": {
            "available": True,
            "assembly_pool_count": len(deduped),
            "candidate_narrative_count": len(candidate_narratives),
            "rescued_article_count": sum(
                1
                for record in records
                if record.used_for_analysis and record.cluster_id and "delayed final validation" in record.assembly_pool_reason
            ),
            "rejected_after_assembly_count": sum(
                1
                for record in records
                if record.assembly_pool_eligible and not record.used_for_analysis and "source mix balance" not in record.reject_reason
            ),
            "assembly_pool": [record_to_json(record) for record in records if record.assembly_pool_eligible or record.assembly_rejection_reason],
            "candidate_narratives": candidate_narratives,
            "rescued_articles": [
                {
                    "title": record.title,
                    "source": record.source,
                    "original_issue": record.assembly_pool_reason,
                    "rescued_into_narrative": record.cluster_name,
                    "reason": record.identity_rescue_reason or "Entity/geography/frame overlap kept this article after delayed category validation.",
                }
                for record in records
                if record.used_for_analysis and record.cluster_id and ("delayed final validation" in record.assembly_pool_reason or record.identity_rescued_article)
            ],
            "rejected_after_assembly": [
                {
                    "title": record.title,
                    "source": record.source,
                    "reason": record.reject_reason or record.cluster_reject_reason or record.assembly_rejection_reason,
                }
                for record in records
                if record.assembly_pool_eligible and not record.used_for_analysis and "source mix balance" not in record.reject_reason
            ],
        },
        "source_density": coverage_density(analysis_records),
        "source_mix_balance": source_mix_summary,
        "records": [record_to_json(record) for record in records],
        "used_records": [record_to_json(record) for record in analysis_records],
    }
    return output, records


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Pre-AI quality, entity, dedupe, and narrative analysis")
    parser.add_argument("legacy_input_csv", nargs="?", help="Legacy positional combined article CSV")
    parser.add_argument("--input", dest="input_csv", help="Combined article CSV")
    parser.add_argument("--output-json", dest="output_json", help="Path to write structured JSON")
    parser.add_argument("--output", dest="legacy_output", help="Legacy alias for --output-json")
    parser.add_argument("--debug-csv", dest="debug_csv", help="Path to write quality debug CSV")
    parser.add_argument("--max-quality-records", type=int, default=35, help="Maximum quality records to keep for AI")
    parser.add_argument("--min-score", type=float, default=6.0, help="Minimum relevance score for narrative generation")
    parser.add_argument("--cluster-threshold", type=float, default=0.50, help="Semantic clustering threshold")
    parser.add_argument("--allow-model-download", nargs="?", const="true", default="false", help="Allow model download if not cached")
    parser.add_argument("--model", default=DEFAULT_MODEL, help="Sentence-transformers model name")
    parser.add_argument("--top-n", type=int, default=10, help="Maximum semantic clusters to output")
    parser.add_argument("--max-records", type=int, default=0, help="Optional max records to read")
    args = parser.parse_args(argv)

    args.input_csv = args.input_csv or args.legacy_input_csv
    args.output_json = args.output_json or args.legacy_output
    args.allow_model_download = parse_bool(args.allow_model_download)
    if not args.input_csv:
        parser.error("--input is required")
    if not args.output_json:
        parser.error("--output-json is required")
    return args


def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    output, records = build_output(args)
    output_path = Path(args.output_json)
    output_path.write_text(json.dumps(output, indent=2, ensure_ascii=False), encoding="utf-8")
    if args.debug_csv:
        write_quality_debug_csv(args.debug_csv, records)
        debug_path = Path(args.debug_csv)
        cluster_name = debug_path.name.replace("quality_debug", "cluster_assignment_debug")
        if cluster_name == debug_path.name:
            cluster_name = f"{debug_path.stem}_cluster_assignment{debug_path.suffix}"
        cluster_debug_path = debug_path.with_name(cluster_name)
        write_cluster_assignment_debug_csv(cluster_debug_path, records)

        def sibling_debug_path(prefix: str) -> Path:
            name = debug_path.name.replace("quality_debug", prefix)
            if name == debug_path.name:
                name = f"{debug_path.stem}_{prefix}{debug_path.suffix}"
            return debug_path.with_name(name)

        narrative_assembly = output.get("narrative_assembly", {})
        write_narrative_assembly_pool_debug_csv(
            sibling_debug_path("narrative_assembly_pool_debug"),
            records,
        )
        write_candidate_narratives_debug_csv(
            sibling_debug_path("candidate_narratives_debug"),
            list(narrative_assembly.get("candidate_narratives", [])),
        )
        narrative_identity = output.get("narrative_identity", {})
        write_narrative_identity_debug_csv(
            sibling_debug_path("narrative_identity_debug"),
            list(narrative_identity.get("identities", [])),
        )
        write_category_regression_debug_csv(
            sibling_debug_path("category_regression_debug"),
            list(narrative_identity.get("category_regression_checks", [])),
        )
        write_identity_rescue_debug_csv(
            sibling_debug_path("identity_rescue_debug"),
            list(narrative_identity.get("identity_rescues", [])),
        )
        write_rescued_articles_debug_csv(
            sibling_debug_path("rescued_articles_debug"),
            list(narrative_assembly.get("rescued_articles", [])),
        )
        write_rejected_after_assembly_debug_csv(
            sibling_debug_path("rejected_after_assembly_debug"),
            list(narrative_assembly.get("rejected_after_assembly", [])),
        )
    print(
        "Python pre-AI analysis complete: "
        f"{output['metadata']['records_used_for_analysis']} records, "
        f"{len(output['semantic_narrative_clusters'])} semantic clusters, "
        f"{output['metadata']['embedding_backend']}"
    )


if __name__ == "__main__":
    main()
