"""Historical behavior metrics for source profiles and daily comparison."""

from __future__ import annotations

import csv
import json
import math
import re
from collections import Counter, defaultdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from sklearn.metrics.pairwise import cosine_similarity

from .frames import FRAME_RULES, SOURCE_GROUP_ORDER, canonical_source, classify_frames
from .io import BehaviorRecord, clean_text


# Simple lexicons support cautious entity-sentiment counts when sample size is sufficient.
POSITIVE_TERMS = {
    "win",
    "wins",
    "victory",
    "strong",
    "success",
    "successful",
    "growth",
    "gain",
    "gains",
    "agreement",
    "rescue",
    "safe",
    "improved",
    "progress",
}
NEGATIVE_TERMS = {
    "war",
    "crisis",
    "threat",
    "risk",
    "attack",
    "strike",
    "deadly",
    "death",
    "killed",
    "violence",
    "fail",
    "failed",
    "scandal",
    "abuse",
    "lawsuit",
    "indictment",
    "collapse",
}


def ensure_dir(path: Path) -> None:
    path.mkdir(parents=True, exist_ok=True)


def write_json(path: Path, data: Any) -> None:
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False), encoding="utf-8")


def write_csv(path: Path, rows: list[dict[str, Any]], fields: list[str]) -> None:
    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=fields)
        writer.writeheader()
        writer.writerows(rows)


def weighted_total(records: list[BehaviorRecord]) -> float:
    return round(sum(max(0.0, record.content_weight or 0.0) for record in records), 4)


# Frame distributions are weighted by content quality so metadata-only records count lightly.
def frame_distribution(records: list[BehaviorRecord]) -> tuple[dict[str, float], dict[str, float], dict[str, int]]:
    weighted_counts: Counter[str] = Counter()
    article_counts: Counter[str] = Counter()
    for record in records:
        usable_frames = record.frames if record.frame_confidence >= 60 else []
        for frame in usable_frames:
            weighted_counts[frame] += record.content_weight or 1.0
            article_counts[frame] += 1
    total = sum(weighted_counts.values()) or 1.0
    percentages = {
        frame: round((weighted_counts.get(frame, 0.0) / total) * 100.0, 2)
        for frame in FRAME_RULES
        if weighted_counts.get(frame, 0.0) > 0
    }
    return percentages, dict(weighted_counts), dict(article_counts)


# Source emphasis profiles answer what each source consistently emphasizes over the archive window.
def source_emphasis_profiles(records: list[BehaviorRecord]) -> tuple[dict[str, Any], list[dict[str, Any]]]:
    profiles: dict[str, Any] = {}
    rows: list[dict[str, Any]] = []
    by_source: dict[str, list[BehaviorRecord]] = defaultdict(list)
    for record in records:
        by_source[record.source].append(record)
    for source, items in sorted(by_source.items()):
        percentages, weighted_counts, article_counts = frame_distribution(items)
        dominant = sorted(percentages, key=percentages.get, reverse=True)[:5]
        profiles[source] = {
            "article_count": len(items),
            "weighted_article_count": weighted_total(items),
            "dominant_frames": dominant,
            "frame_distribution": percentages,
            "source_group": items[0].source_group if items else "other",
        }
        for frame, percentage in percentages.items():
            rows.append(
                {
                    "source": source,
                    "frame": frame,
                    "percentage": percentage,
                    "article_count": article_counts.get(frame, 0),
                    "weighted_score": round(weighted_counts.get(frame, 0.0), 4),
                }
            )
    return profiles, rows


def top_counter(values: list[str], limit: int = 10) -> list[dict[str, Any]]:
    counts = Counter(value for value in values if value)
    return [{"name": name, "count": count} for name, count in counts.most_common(limit)]


def story_selection_patterns(records: list[BehaviorRecord]) -> dict[str, Any]:
    by_source: dict[str, list[BehaviorRecord]] = defaultdict(list)
    for record in records:
        by_source[record.source].append(record)
    output: dict[str, Any] = {}
    for source, items in sorted(by_source.items()):
        frame_percentages, _, _ = frame_distribution(items)
        underrepresented = sorted(
            FRAME_RULES,
            key=lambda frame: (frame_percentages.get(frame, 0.0), frame),
        )[:5]
        output[source] = {
            "source_group": items[0].source_group if items else "other",
            "top_topics": top_counter([topic for record in items for topic in (record.topics or [record.topic])], 12),
            "top_regions": top_counter([entity for record in items for entity in record.countries], 12),
            "top_entities": top_counter([entity for record in items for entity in record.entities], 12),
            "top_frames": [{"name": frame, "percentage": pct} for frame, pct in sorted(frame_percentages.items(), key=lambda item: item[1], reverse=True)[:8]],
            "underrepresented_frames": underrepresented,
        }
    return output


def coverage_intensity(records: list[BehaviorRecord]) -> list[dict[str, Any]]:
    total_by_source: Counter[str] = Counter(record.source for record in records)
    grouped: dict[tuple[str, str], list[BehaviorRecord]] = defaultdict(list)
    for record in records:
        grouped[(record.source, record.topic or record.narrative or "Unclassified")].append(record)
    rows: list[dict[str, Any]] = []
    for (source, topic), items in sorted(grouped.items()):
        article_count = len(items)
        rows.append(
            {
                "source": source,
                "topic": topic,
                "article_count": article_count,
                "weighted_count": weighted_total(items),
                "avg_relevance": round(sum(record.relevance_score for record in items) / max(1, article_count), 2),
                "total_words": sum(record.word_count for record in items),
                "coverage_share": round((article_count / max(1, total_by_source[source])) * 100.0, 2),
            }
        )
    return rows


# Underrepresentation metrics describe available-data gaps without claiming intentional omission.
def omission_patterns(records: list[BehaviorRecord], min_story_source_groups: int) -> list[dict[str, Any]]:
    grouped: dict[str, list[BehaviorRecord]] = defaultdict(list)
    for record in records:
        story = record.narrative or record.cluster_name or record.topic or "Unclassified"
        grouped[story].append(record)
    all_groups = set(SOURCE_GROUP_ORDER) - {"other"}
    output: list[dict[str, Any]] = []
    for story, items in sorted(grouped.items()):
        covered_groups = sorted({record.source_group for record in items if record.source_group != "other"})
        if len(covered_groups) < min_story_source_groups:
            continue
        absent = sorted(all_groups - set(covered_groups))
        output.append(
            {
                "story": story,
                "covered_by_source_groups": covered_groups,
                "covered_by_sources": sorted({record.source for record in items}),
                "limited_or_absent": absent,
                "note": "Absence means not observed in the available dataset, not proof of intentional omission.",
            }
        )
    return output


def entity_candidates(record: BehaviorRecord) -> list[str]:
    combined = record.entities + record.people + record.countries + record.organizations
    return list(dict.fromkeys(entity for entity in combined if entity))


def sentence_windows(text: str, entity: str) -> list[str]:
    sentences = re.split(r"(?<=[.!?])\s+", text)
    pattern = re.compile(rf"\b{re.escape(entity)}\b", re.IGNORECASE)
    return [sentence for sentence in sentences if pattern.search(sentence)]


def score_sentiment(text: str) -> str:
    tokens = {token.lower() for token in re.findall(r"\b[a-zA-Z][a-zA-Z-]+\b", text)}
    positive = len(tokens & POSITIVE_TERMS)
    negative = len(tokens & NEGATIVE_TERMS)
    if positive > negative:
        return "positive"
    if negative > positive:
        return "negative"
    return "neutral"


# Entity sentiment uses nearby sentence windows and minimum sample sizes to avoid overclaiming.
def entity_sentiment_profiles(records: list[BehaviorRecord], min_mentions: int) -> dict[str, Any]:
    counts: dict[str, dict[str, Counter[str]]] = defaultdict(lambda: defaultdict(Counter))
    mentions: dict[tuple[str, str], int] = Counter()
    for record in records:
        for entity in entity_candidates(record):
            windows = sentence_windows(record.text, entity)
            for window in windows:
                sentiment = score_sentiment(window)
                counts[entity][record.source][sentiment] += 1
                mentions[(entity, record.source)] += 1
    output: dict[str, Any] = {}
    for entity, source_map in sorted(counts.items()):
        source_output = {}
        for source, sentiment_counts in sorted(source_map.items()):
            if mentions[(entity, source)] < min_mentions:
                continue
            total = sum(sentiment_counts.values())
            source_output[source] = {
                "positive": sentiment_counts.get("positive", 0),
                "neutral": sentiment_counts.get("neutral", 0),
                "negative": sentiment_counts.get("negative", 0),
                "mentions": total,
                "confidence": "High" if total >= min_mentions * 2 else "Moderate",
            }
        if source_output:
            output[entity] = source_output
    return output


def vector_for_source(source: str, records: list[BehaviorRecord], vocabulary: list[str]) -> list[float]:
    source_records = [record for record in records if record.source == source]
    frame_percentages, _, _ = frame_distribution(source_records)
    counts = Counter()
    for record in source_records:
        for value in (record.topics or [record.topic]):
            counts[f"topic:{value}"] += record.content_weight or 1.0
        for value in entity_candidates(record):
            counts[f"entity:{value}"] += record.content_weight or 1.0
        if record.narrative:
            counts[f"narrative:{record.narrative}"] += record.content_weight or 1.0
    vector = []
    for item in vocabulary:
        if item.startswith("frame:"):
            vector.append(frame_percentages.get(item[6:], 0.0) / 100.0)
        else:
            vector.append(float(counts.get(item, 0.0)))
    norm = math.sqrt(sum(value * value for value in vector)) or 1.0
    return [value / norm for value in vector]


# Source similarity compares observable topic/frame/entity overlap, not ideology.
def source_similarity_matrix(records: list[BehaviorRecord]) -> list[dict[str, Any]]:
    sources = sorted({record.source for record in records})
    vocabulary = [f"frame:{frame}" for frame in FRAME_RULES]
    feature_counts = Counter()
    by_source: dict[str, list[BehaviorRecord]] = defaultdict(list)
    for record in records:
        by_source[record.source].append(record)
        for topic in record.topics or [record.topic]:
            if topic:
                feature_counts[f"topic:{topic}"] += 1
        for entity in entity_candidates(record):
            feature_counts[f"entity:{entity}"] += 1
        if record.narrative:
            feature_counts[f"narrative:{record.narrative}"] += 1
    vocabulary.extend([name for name, _ in feature_counts.most_common(120)])
    vectors = {source: vector_for_source(source, records, vocabulary) for source in sources}
    rows: list[dict[str, Any]] = []
    for i, source_a in enumerate(sources):
        for source_b in sources[i + 1 :]:
            score = float(cosine_similarity([vectors[source_a]], [vectors[source_b]])[0][0])
            records_a = by_source[source_a]
            records_b = by_source[source_b]
            topics_a = {topic for record in records_a for topic in (record.topics or [record.topic]) if topic}
            topics_b = {topic for record in records_b for topic in (record.topics or [record.topic]) if topic}
            entities_a = {entity for record in records_a for entity in entity_candidates(record)}
            entities_b = {entity for record in records_b for entity in entity_candidates(record)}
            days_a = {record.published_at.date().isoformat() for record in records_a if record.published_at}
            days_b = {record.published_at.date().isoformat() for record in records_b if record.published_at}
            shared_topics = len(topics_a & topics_b)
            shared_entities = len(entities_a & entities_b)
            archive_days = min(len(days_a), len(days_b))
            if len(records_a) >= 20 and len(records_b) >= 20 and shared_topics >= 5 and shared_entities >= 5 and archive_days >= 30:
                confidence = "High"
            elif len(records_a) >= 10 and len(records_b) >= 10 and shared_topics >= 3 and shared_entities >= 3 and archive_days >= 14:
                confidence = "Moderate"
            else:
                confidence = "Low"
            rows.append(
                {
                    "source_a": source_a,
                    "source_b": source_b,
                    "similarity_score": round(score, 4),
                    "articles_a": len(records_a),
                    "articles_b": len(records_b),
                    "shared_topics": shared_topics,
                    "shared_entities": shared_entities,
                    "archive_days": archive_days,
                    "similarity_confidence": confidence,
                    "sample_size_note": (
                        f"{source_a}: {len(records_a)} articles/{len(days_a)} days; "
                        f"{source_b}: {len(records_b)} articles/{len(days_b)} days; "
                        f"{shared_topics} shared topics; {shared_entities} shared entities."
                    ),
                }
            )
    return rows


# Baselines summarize each source so daily reports can spot normal versus unusual framing.
def historical_framing_baselines(records: list[BehaviorRecord], lookback_days: int) -> dict[str, Any]:
    by_source: dict[str, list[BehaviorRecord]] = defaultdict(list)
    for record in records:
        by_source[record.source].append(record)
    baselines: dict[str, Any] = {}
    for source, items in sorted(by_source.items()):
        distribution, _, _ = frame_distribution(items)
        dominant = sorted(distribution, key=distribution.get, reverse=True)[:5]
        dated = [record.published_at.date().isoformat() for record in items if record.published_at]
        active_days = max(1, len(set(dated)) or lookback_days)
        if len(items) >= 60 and active_days >= 45:
            baseline_confidence = "High"
        elif len(items) >= 25 and active_days >= 20:
            baseline_confidence = "Moderate"
        else:
            baseline_confidence = "Low"
        baselines[source] = {
            "source": source,
            "source_group": items[0].source_group if items else "other",
            "lookback_days": lookback_days,
            "article_count": len(items),
            "weighted_article_count": weighted_total(items),
            "days_represented": active_days,
            "baseline_confidence": baseline_confidence,
            "dominant_frames": dominant,
            "frame_distribution": distribution,
            "top_topics": top_counter([topic for record in items for topic in (record.topics or [record.topic])], 8),
            "top_entities": top_counter([entity for record in items for entity in entity_candidates(record)], 10),
            "average_relevance": round(sum(record.relevance_score for record in items) / max(1, len(items)), 2),
            "average_article_count_per_day": round(len(items) / active_days, 2),
        }
    return baselines


def baseline_export(
    baselines: dict[str, Any],
    similarity_rows: list[dict[str, Any]],
    entity_sentiment: dict[str, Any],
    lookback_days: int,
) -> dict[str, Any]:
    return {
        "generated_at": datetime.now(timezone.utc).isoformat(),
        "lookback_days": lookback_days,
        "source_profiles": {
            source: {
                "dominant_frame": (profile.get("dominant_frames") or ["Unclassified"])[0],
                "dominant_frames": profile.get("dominant_frames", []),
                "frame_distribution": profile.get("frame_distribution", {}),
                "source_group": profile.get("source_group", "other"),
                "article_count": profile.get("article_count", 0),
                "weighted_article_count": profile.get("weighted_article_count", 0),
                "days_represented": profile.get("days_represented", 0),
                "baseline_confidence": profile.get("baseline_confidence", "Low"),
            }
            for source, profile in baselines.items()
        },
        "source_similarity": similarity_rows,
        "entity_sentiment": entity_sentiment,
        "methodology_note": "These metrics reflect observed framing and source selection patterns in the available archive, not proof of motive or ideology.",
    }


def distribution_from_today(today: dict[str, Any]) -> dict[str, dict[str, float]]:
    rows = []
    if isinstance(today, dict):
        for key in ("used_records", "ai_ready_records", "records"):
            if isinstance(today.get(key), list):
                rows = today[key]
                break
    by_source: dict[str, Counter[str]] = defaultdict(Counter)
    for row in rows:
        source = canonical_source(clean_text(row.get("canonical_outlet") or row.get("outlet") or row.get("source")))
        if not source:
            continue
        frames = row.get("frames") or []
        if isinstance(frames, str):
            frames = [item.strip() for item in re.split(r";|\||,", frames) if item.strip()]
        if not frames and row.get("primary_frame"):
            frames = [row["primary_frame"]]
        if not frames:
            text = clean_text(
                " ".join(
                    str(row.get(name) or "")
                    for name in ("title", "description", "excerpt", "article_text", "text")
                )
            )
            profile = classify_frames(text)
            frames = profile.frames or ([profile.primary_frame] if profile.primary_frame != "Low-confidence" else [])
        for frame in frames:
            by_source[source][frame] += 1
    output: dict[str, dict[str, float]] = {}
    for source, counts in by_source.items():
        total = sum(counts.values()) or 1
        output[source] = {frame: round((count / total) * 100.0, 2) for frame, count in counts.items()}
    return output


# Daily comparison turns today-vs-baseline differences into report-ready interpretations.
def compare_today_to_baseline(today_json: dict[str, Any], baseline_json: dict[str, Any]) -> dict[str, Any]:
    today_profiles = distribution_from_today(today_json)
    baseline_profiles = baseline_json.get("source_profiles", {})
    output: dict[str, Any] = {}
    for source, today_distribution in sorted(today_profiles.items()):
        baseline = baseline_profiles.get(source)
        if not baseline:
            continue
        baseline_distribution = baseline.get("frame_distribution", {})
        frames = set(today_distribution) | set(baseline_distribution)
        absolute_diff = sum(abs(today_distribution.get(frame, 0.0) - baseline_distribution.get(frame, 0.0)) for frame in frames) / max(1, len(frames))
        deviation = "High" if absolute_diff >= 25 else "Moderate" if absolute_diff >= 12 else "Low"
        today_dominant = max(today_distribution, key=today_distribution.get) if today_distribution else "Unclassified"
        baseline_dominant = baseline.get("dominant_frame", "Unclassified")
        note = (
            f"{source} showed {deviation.lower()} deviation today: today's dominant emphasis was "
            f"{today_dominant}, compared with its {baseline_json.get('lookback_days', 90)}-day "
            f"{baseline_dominant} baseline."
        )
        output[source] = {
            "baseline_dominant_frame": baseline_dominant,
            "today_dominant_frame": today_dominant,
            "deviation": deviation,
            "absolute_percentage_difference": round(absolute_diff, 2),
            "note": note,
        }
    return output


def comparison_markdown(comparison: dict[str, Any]) -> str:
    lines = [
        "# Historical Source Behavior Comparison",
        "",
        "| Source | Historical Dominant Emphasis | Today's Dominant Emphasis | Deviation | Interpretation |",
        "| --- | --- | --- | --- | --- |",
    ]
    for source, item in sorted(comparison.items()):
        lines.append(
            "| {source} | {base} | {today} | {deviation} | {note} |".format(
                source=source.replace("|", "/"),
                base=str(item.get("baseline_dominant_frame", "")).replace("|", "/"),
                today=str(item.get("today_dominant_frame", "")).replace("|", "/"),
                deviation=str(item.get("deviation", "")).replace("|", "/"),
                note=str(item.get("note", "")).replace("|", "/"),
            )
        )
    return "\n".join(lines) + "\n"


def research_orientation(records: list[BehaviorRecord]) -> dict[str, Any]:
    profiles, _ = source_emphasis_profiles(records)
    indexes: dict[str, Any] = {}
    for source, profile in profiles.items():
        dist = profile.get("frame_distribution", {})
        indexes[source] = {
            "Security Orientation Index": round(dist.get("Security", 0) + dist.get("Military", 0), 2),
            "Humanitarian Orientation Index": dist.get("Humanitarian", 0),
            "Institutional Orientation Index": dist.get("Institutional", 0),
            "Economic Orientation Index": round(dist.get("Economic", 0) + dist.get("Market", 0), 2),
            "Political Process Index": dist.get("Political Process", 0),
            "Regional Perspective Index": dist.get("Regional Stability", 0),
        }
    return {
        "warning": "Experimental. This is a heuristic orientation model based on observed framing, topic selection, omission patterns, and entity sentiment. It does not prove intent or ideology.",
        "indexes": indexes,
    }


def summary_markdown(
    records: list[BehaviorRecord],
    profiles: dict[str, Any],
    omission_rows: list[dict[str, Any]],
    lookback_days: int,
) -> str:
    lines = [
        f"# {lookback_days}-Day Media Behavior Intelligence Summary",
        "",
        f"Generated: {datetime.now(timezone.utc).isoformat()}",
        f"Lookback Days: {lookback_days}",
        f"Records Analyzed: {len(records)}",
        "",
        "These outputs describe observed patterns in the available article archive. They do not prove outlet intent, political motive, or editorial ideology.",
        "",
        "## Source Emphasis Profiles",
        "",
    ]
    for source, profile in sorted(profiles.items()):
        dominant = ", ".join(profile.get("dominant_frames", [])[:3]) or "Unclassified"
        lines.append(f"- {source}: {dominant} ({profile.get('article_count', 0)} records)")
    lines.extend(["", "## Underrepresentation Signals", ""])
    if not omission_rows:
        lines.append("- No multi-source-group narratives met the omission threshold.")
    else:
        for item in omission_rows[:10]:
            lines.append(
                f"- {item['story']}: limited/absent groups in available data: {', '.join(item['limited_or_absent']) or 'none'}."
            )
    lines.extend(
        [
            "",
            "## Integration Note",
            "",
            "Use `daily_report_baseline_export.json` as the compact input for future daily-report comparison. Interpret deviations as observed behavior changes, not motive.",
        ]
    )
    return "\n".join(lines) + "\n"


def methodology_text() -> str:
    return """# Media Behavior Engine Methodology

These outputs describe observed patterns in the available article archive. They do not prove outlet intent, political motive, or editorial ideology.

## What Is Measured

- Frame distribution by source.
- Story selection patterns by topic, region, entity, and frame.
- Coverage intensity by source and topic.
- Underrepresentation patterns for narratives covered by multiple source groups.
- Entity sentiment using sentence windows around entity mentions.
- Source similarity using frame, topic, entity, and narrative vectors.
- Historical framing baselines for daily comparison.

## What Is Not Measured

- Intentional bias.
- Political motive.
- Propaganda.
- Truthfulness of claims.
- Editorial intent behind omissions.

## Frame Classification

Frames are assigned using transparent keyword/entity rules. Articles may receive multiple frames. Low-confidence frame assignments are retained only as weak signals.

## Omission / Underrepresentation

An omission means a source or source group was not observed covering a narrative in the available archive. It is not proof of intentional omission.

## Source Similarity

Similarity is calculated with cosine similarity over normalized vectors containing frame distribution, topic distribution, entity distribution, and narrative overlap.

## Entity Sentiment

Entity sentiment is calculated from sentence windows around entity mentions using a compact positive/negative lexicon. Results are exported only when the source/entity pair meets the configured minimum sample size.
"""
