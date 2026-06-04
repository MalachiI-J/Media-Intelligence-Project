"""Command-line pre-AI quality layer for daily media intelligence reports."""

from __future__ import annotations

import argparse
import csv
import json
import re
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
from .diagnostics import write_cluster_assignment_debug_csv, write_quality_debug_csv
from .entities import entity_counts, extract_entities, load_spacy_pipeline, split_entity_tables
from .framing import classify_frames, get_source_group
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

    reject_reasons: list[str] = []
    if re.search(r"\b(trump'?s health|reason to worry about trump|opinion|commentary|profile)\b", title, re.IGNORECASE) and re.search(
        r"\b(health|age|fitness|medical)\b", title_description_text, re.IGNORECASE
    ):
        reject_reasons.append("low-value health/opinion commentary")
    if relevance.hard_rejected:
        reject_reasons.append(relevance.reject_reason or "hard reject")
    if stripped_boilerplate and len(text) < 220:
        reject_reasons.append("boilerplate/short content")
    if stripped_description_boilerplate and len(article_text) < 220:
        reject_reasons.append("boilerplate description")
    if relevance.score < min_score:
        reject_reasons.append(f"relevance below {min_score:g}")
    if not category.validated:
        reject_reasons.append("low-confidence category")
    elif category.confidence < 70.0:
        reject_reasons.append("category confidence below 70")

    used = not reject_reasons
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
        reject_reason="; ".join(reason for reason in reject_reasons if reason),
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
        for record_index in cluster.record_indices:
            record = by_index.get(record_index)
            if record:
                record.cluster_id = cluster_id
                record.cluster_name = cluster.name
                if not record.cluster_confidence:
                    record.cluster_confidence = 100.0 if len(cluster.record_indices) == 1 else 75.0

    for record in records:
        if record.used_for_analysis and not record.cluster_id:
            record.exclude_from_narrative = True
            record.cluster_reject_reason = record.cluster_reject_reason or "No validated narrative cluster"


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


def build_output(args: argparse.Namespace) -> tuple[dict[str, Any], list[SemanticRecord]]:
    input_path = Path(args.input_csv)
    nlp, spacy_pipeline = load_spacy_pipeline()
    records = load_records(input_path, nlp=nlp, min_score=args.min_score, max_records=args.max_records)

    preliminary = [record for record in records if record.used_for_analysis]
    deduped, duplicate_groups = dedupe_records(preliminary)
    duplicate_indices = {record.index for record in preliminary} - {record.index for record in deduped}
    for record in records:
        if record.index in duplicate_indices:
            record.used_for_analysis = False
            record.kept_or_rejected = "rejected"
            record.reject_reason = "duplicate"

    quality_records = sorted(
        [record for record in deduped if record.used_for_analysis],
        key=lambda item: (item.quality_score, item.content_weight, len(item.text)),
        reverse=True,
    )
    if args.max_quality_records > 0:
        selected_ids = {record.index for record in quality_records[: args.max_quality_records]}
        for record in quality_records[args.max_quality_records :]:
            record.used_for_analysis = False
            record.kept_or_rejected = "rejected"
            record.reject_reason = "outside max-quality-records cutoff"
        analysis_records = [record for record in quality_records if record.index in selected_ids]
    else:
        analysis_records = quality_records

    texts = [f"{record.title}. {record.description}. {record.text[:1800]}" for record in analysis_records]
    embeddings, embedding_backend = build_embeddings(
        texts=texts,
        model_name=args.model,
        allow_model_download=args.allow_model_download,
    )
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
            "records_downweighted_or_excluded": len(records) - len(analysis_records),
            "records_clustered": len(clustered_record_ids),
            "records_sent_to_ollama": len(analysis_records),
            "spacy_pipeline": spacy_pipeline,
            "embedding_backend": embedding_backend,
            "cluster_threshold": args.cluster_threshold,
            "min_score": args.min_score,
            "max_quality_records": args.max_quality_records,
        },
        "guidance": {
            "usage": "Use this pre-AI quality layer as the filtered source of narrative, relevance, entity, dedupe, and density signals.",
            "density_rule": "Coverage density is precomputed from source records; do not estimate density from prose.",
            "evidence_rule": "Metadata-only records support entity/topic/narrative detection but are weaker evidence for detailed claims.",
            "category_confidence_rule": "Records marked Low-confidence miscellaneous article are excluded from narrative generation.",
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
        "source_density": coverage_density(analysis_records),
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
    print(
        "Python pre-AI analysis complete: "
        f"{output['metadata']['records_used_for_analysis']} records, "
        f"{len(output['semantic_narrative_clusters'])} semantic clusters, "
        f"{output['metadata']['embedding_backend']}"
    )


if __name__ == "__main__":
    main()
