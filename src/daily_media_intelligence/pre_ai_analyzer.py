"""Command-line pre-AI quality layer for daily media intelligence reports."""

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
    write_cluster_assignment_debug_csv,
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
                record.cluster_name = cluster.name
                record.candidate_id = cluster_id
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
        return "Near-Miss Narrative"
    return "Rejected After Assembly"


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
        promotion_status = cluster_promotion_status(items, evidence_strength, contamination_rate=0.0)
        candidates.append(
            {
                "candidate_id": f"C{cluster_number}",
                "canonical_story_name": cluster.name,
                "display_title": cluster.name,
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
                "rejection_reason": "" if promotion_status != "Rejected After Assembly" else "No narrative fit or insufficient shared signal",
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
                    "reason": "Entity/geography/frame overlap kept this article after delayed category validation.",
                }
                for record in records
                if record.used_for_analysis and record.cluster_id and "delayed final validation" in record.assembly_pool_reason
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
