"""Input normalization for historical media behavior records."""

from __future__ import annotations

import csv
import json
import re
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from pathlib import Path
from typing import Any

from .frames import canonical_source, classify_frames, source_group


# BehaviorRecord is the normalized historical article shape used by all behavior metrics.
@dataclass
class BehaviorRecord:
    id: str
    source: str
    source_group: str
    title: str
    description: str
    article_text: str
    text: str
    url: str
    published_at: datetime | None
    topic: str
    topics: list[str]
    cluster_name: str
    narrative: str
    frames: list[str]
    primary_frame: str
    frame_confidence: float
    frame_evidence_terms: list[str]
    entities: list[str]
    people: list[str]
    countries: list[str]
    organizations: list[str]
    access_status: str
    source_role: str
    source_category: str
    relevance_score: float
    content_weight: float
    word_count: int
    raw: dict[str, Any] = field(default_factory=dict)


def clean_text(value: Any) -> str:
    if value is None:
        return ""
    return re.sub(r"\s+", " ", str(value)).strip()


def parse_date(value: Any) -> datetime | None:
    text = clean_text(value)
    if not text:
        return None
    text = text.replace("Z", "+00:00")
    for candidate in (text, text[:19], text[:10]):
        try:
            parsed = datetime.fromisoformat(candidate)
            if parsed.tzinfo is None:
                parsed = parsed.replace(tzinfo=timezone.utc)
            return parsed.astimezone(timezone.utc)
        except ValueError:
            continue
    return None


def parse_float(value: Any, default: float = 0.0) -> float:
    try:
        if value is None or value == "":
            return default
        return float(value)
    except (TypeError, ValueError):
        return default


def listify(value: Any) -> list[str]:
    if value is None:
        return []
    if isinstance(value, list):
        items = []
        for item in value:
            if isinstance(item, dict):
                text = clean_text(item.get("text") or item.get("name") or item.get("entity"))
                if text:
                    items.append(text)
            else:
                text = clean_text(item)
                if text:
                    items.append(text)
        return list(dict.fromkeys(items))
    if isinstance(value, dict):
        items = []
        for item in value.values():
            items.extend(listify(item))
        return list(dict.fromkeys(items))
    text = clean_text(value)
    if not text:
        return []
    if text.startswith("[") and text.endswith("]"):
        try:
            return listify(json.loads(text))
        except json.JSONDecodeError:
            pass
    parts = re.split(r";|\||,", text)
    return [part.strip() for part in parts if part.strip()]


def row_value(row: dict[str, Any], *names: str) -> Any:
    lowered = {key.lower(): value for key, value in row.items()}
    for name in names:
        value = lowered.get(name.lower())
        if value not in (None, ""):
            return value
    return ""


# JSON readers handle several daily-project output shapes so old archives remain usable.
def rows_from_json_object(obj: Any) -> list[dict[str, Any]]:
    if isinstance(obj, list):
        return [item for item in obj if isinstance(item, dict)]
    if not isinstance(obj, dict):
        return []
    for key in ("used_records", "ai_ready_records", "records", "articles", "items"):
        value = obj.get(key)
        if isinstance(value, list):
            return [item for item in value if isinstance(item, dict)]
    rows: list[dict[str, Any]] = []
    for value in obj.values():
        if isinstance(value, list):
            rows.extend(item for item in value if isinstance(item, dict))
    return rows


def read_rows_from_file(path: Path) -> list[dict[str, Any]]:
    suffix = path.suffix.lower()
    if suffix == ".csv":
        with path.open("r", encoding="utf-8-sig", newline="") as handle:
            return list(csv.DictReader(handle))
    if suffix == ".json":
        with path.open("r", encoding="utf-8-sig") as handle:
            return rows_from_json_object(json.load(handle))
    return []


def is_likely_record_file(path: Path) -> bool:
    name = path.name.lower()
    if path.suffix.lower() not in {".csv", ".json"}:
        return False

    reject_fragments = (
        "archive_manifest",
        "news_archive_manifest",
        "pre_ai_summary",
        "final_report_stats",
        "ai_prompt",
        "ai_input",
        "raw_ollama",
        "programmatic_tables",
        "programmatic_appendix",
        "final_report_before_pdf",
        "_home_",
        "home_sources",
    )
    if any(fragment in name for fragment in reject_fragments):
        return False

    accept_fragments = (
        "combined_articles_",
        "quality_debug_",
        "daily_news_intelligence_",
        "daily_news_pre_ai_",
        "newsapi_headlines_",
        "_articles_",
    )
    return any(fragment in name for fragment in accept_fragments)


# File discovery walks archive folders while skipping generated reports/debug files that are not article records.
def discover_input_files(input_dir: str | None, input_files: list[str] | None) -> list[Path]:
    files: list[Path] = []
    if input_dir:
        root = Path(input_dir)
        if root.exists():
            files.extend(
                path
                for path in root.rglob("*")
                if path.is_file() and is_likely_record_file(path)
            )
    for file_name in input_files or []:
        path = Path(file_name)
        if path.exists() and path.is_file():
            files.append(path)
    unique: dict[str, Path] = {}
    for path in files:
        unique[str(path.resolve()).lower()] = path
    return sorted(unique.values())


# Record normalization fills missing fields, applies frames, and prepares entities/topics for metrics.
def normalize_record(row: dict[str, Any], source_path: Path, index: int) -> BehaviorRecord | None:
    title = clean_text(row_value(row, "title", "headline"))
    description = clean_text(row_value(row, "description", "summary", "excerpt", "content"))
    article_text = clean_text(row_value(row, "article_text", "text"))
    text = clean_text(" ".join(part for part in (title, description, article_text) if part))
    if not text:
        return None

    source = canonical_source(
        clean_text(row_value(row, "canonical_outlet", "outlet", "source", "source_name"))
        or clean_text(row_value(row, "source_id"))
    )
    profile = classify_frames(text)
    raw_frames = listify(row_value(row, "frames"))
    frames = raw_frames or profile.frames
    primary_frame = clean_text(row_value(row, "primary_frame")) or profile.primary_frame
    frame_confidence = parse_float(row_value(row, "frame_confidence"), profile.confidence)
    frame_evidence_terms = listify(row_value(row, "frame_evidence_terms")) or profile.evidence_terms
    published_at = parse_date(row_value(row, "published_at", "publishedAt", "date"))

    topics = listify(row_value(row, "topics", "topic_labels", "secondary_topics"))
    topic = clean_text(row_value(row, "topic", "primary_topic", "article_category", "category"))
    if topic and topic not in topics:
        topics.insert(0, topic)
    if not topic and topics:
        topic = topics[0]
    if not topic:
        topic = primary_frame if primary_frame != "Low-confidence" else "Unclassified"

    cluster_name = clean_text(row_value(row, "cluster_name", "python_cluster_name", "narrative_domain"))
    narrative = clean_text(row_value(row, "narrative", "story_cluster", "narrative_label")) or cluster_name or topic
    entities = listify(row_value(row, "entities", "top_entities"))
    people = listify(row_value(row, "people"))
    countries = listify(row_value(row, "countries", "regions"))
    organizations = listify(row_value(row, "organizations", "companies"))

    return BehaviorRecord(
        id=f"{source_path.name}:{index}",
        source=source,
        source_group=source_group(source),
        title=title,
        description=description,
        article_text=article_text,
        text=text,
        url=clean_text(row_value(row, "url", "link", "canonical_url")),
        published_at=published_at,
        topic=topic,
        topics=topics,
        cluster_name=cluster_name,
        narrative=narrative,
        frames=frames,
        primary_frame=primary_frame,
        frame_confidence=frame_confidence,
        frame_evidence_terms=frame_evidence_terms,
        entities=entities,
        people=people,
        countries=countries,
        organizations=organizations,
        access_status=clean_text(row_value(row, "access_status")),
        source_role=clean_text(row_value(row, "source_role")),
        source_category=clean_text(row_value(row, "source_category")),
        relevance_score=parse_float(
            row_value(row, "relevance_score", "intelligence_relevance_score", "news_quality_score", "quality_score"),
            0.0,
        ),
        content_weight=parse_float(row_value(row, "content_weight"), 1.0),
        word_count=len(text.split()),
        raw=row,
    )


# Loader applies the lookback window and returns only normalized behavior records.
def load_records(input_dir: str | None, input_files: list[str] | None, lookback_days: int) -> list[BehaviorRecord]:
    files = discover_input_files(input_dir, input_files)
    now = datetime.now(timezone.utc)
    cutoff = now - timedelta(days=lookback_days) if lookback_days > 0 else None
    records: list[BehaviorRecord] = []
    seen: set[str] = set()
    for path in files:
        for index, row in enumerate(read_rows_from_file(path), start=1):
            record = normalize_record(row, path, index)
            if not record:
                continue
            if cutoff and record.published_at and record.published_at < cutoff:
                continue
            key = (record.url or f"{record.source}|{record.title}").lower()
            if key in seen:
                continue
            seen.add(key)
            records.append(record)
    return records
