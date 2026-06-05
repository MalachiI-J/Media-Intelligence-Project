"""Diagnostics output for pre-AI filtering decisions."""

from __future__ import annotations

import csv
from pathlib import Path
from typing import Any


DEBUG_COLUMNS = (
    "title",
    "outlet",
    "url",
    "access_status",
    "source_role",
    "source_category",
    "relevance_score",
    "positive_signals",
    "negative_signals",
    "category_label",
    "category_confidence",
    "kept_or_rejected",
    "reject_reason",
    "cluster_id",
    "cluster_name",
    "cluster_confidence",
    "matched_entities",
    "matched_topics",
    "matched_frames",
    "semantic_similarity",
    "cluster_validation_signal_count",
    "cluster_reject_reason",
    "dedupe_group",
    "content_weight",
    "primary_frame",
    "frames",
    "frame_confidence",
    "frame_evidence_terms",
    "source_group",
    "assembly_pool_eligible",
    "assembly_pool_reason",
    "assembly_rejection_reason",
    "candidate_id",
    "canonical_story_name",
    "promotion_status",
    "evidence_strength",
    "source_mix_status",
    "source_mix_reason",
    "source_mix_round",
    "used_in_framing_analysis",
    "used_in_narrative",
    "included_in_appendix",
    "exclude_from_narrative",
)


def write_quality_debug_csv(path: str | Path, records: list[Any]) -> None:
    target = Path(path)
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=DEBUG_COLUMNS)
        writer.writeheader()
        for record in records:
            writer.writerow(
                {
                    "title": getattr(record, "title", ""),
                    "outlet": getattr(record, "source", ""),
                    "url": getattr(record, "url", ""),
                    "access_status": getattr(record, "access_status", ""),
                    "source_role": getattr(record, "source_role", ""),
                    "source_category": getattr(record, "source_category", ""),
                    "relevance_score": getattr(record, "quality_score", 0),
                    "positive_signals": "; ".join(getattr(record, "positive_signals", [])),
                    "negative_signals": "; ".join(getattr(record, "negative_signals", [])),
                    "category_label": getattr(record, "article_category", ""),
                    "category_confidence": getattr(record, "article_category_confidence", 0),
                    "kept_or_rejected": getattr(record, "kept_or_rejected", ""),
                    "reject_reason": getattr(record, "reject_reason", ""),
                    "cluster_id": getattr(record, "cluster_id", ""),
                    "cluster_name": getattr(record, "cluster_name", ""),
                    "cluster_confidence": getattr(record, "cluster_confidence", 0),
                    "matched_entities": "; ".join(getattr(record, "matched_entities", [])),
                    "matched_topics": "; ".join(getattr(record, "matched_topics", [])),
                    "matched_frames": "; ".join(getattr(record, "matched_frames", [])),
                    "semantic_similarity": getattr(record, "semantic_similarity", 0),
                    "cluster_validation_signal_count": getattr(record, "cluster_validation_signal_count", 0),
                    "cluster_reject_reason": getattr(record, "cluster_reject_reason", ""),
                    "dedupe_group": getattr(record, "dedupe_group", ""),
                    "content_weight": getattr(record, "content_weight", 0),
                    "primary_frame": getattr(record, "primary_frame", ""),
                    "frames": "; ".join(getattr(record, "frames", [])),
                    "frame_confidence": getattr(record, "frame_confidence", 0),
                    "frame_evidence_terms": "; ".join(getattr(record, "frame_evidence_terms", [])),
                    "source_group": getattr(record, "source_group", ""),
                    "assembly_pool_eligible": bool(getattr(record, "assembly_pool_eligible", False)),
                    "assembly_pool_reason": getattr(record, "assembly_pool_reason", ""),
                    "assembly_rejection_reason": getattr(record, "assembly_rejection_reason", ""),
                    "candidate_id": getattr(record, "candidate_id", ""),
                    "canonical_story_name": getattr(record, "canonical_story_name", ""),
                    "promotion_status": getattr(record, "promotion_status", ""),
                    "evidence_strength": getattr(record, "evidence_strength", ""),
                    "source_mix_status": getattr(record, "source_mix_status", ""),
                    "source_mix_reason": getattr(record, "source_mix_reason", ""),
                    "source_mix_round": getattr(record, "source_mix_round", 0),
                    "used_in_framing_analysis": bool(getattr(record, "used_in_framing_analysis", False)),
                    "used_in_narrative": bool(getattr(record, "used_for_analysis", False) and getattr(record, "cluster_id", "") and not getattr(record, "exclude_from_narrative", False)),
                    "included_in_appendix": bool(getattr(record, "used_for_analysis", False) and getattr(record, "cluster_id", "") and not getattr(record, "exclude_from_narrative", False)),
                    "exclude_from_narrative": bool(getattr(record, "exclude_from_narrative", False)),
                }
            )


def write_narrative_assembly_pool_debug_csv(path: str | Path, records: list[Any]) -> None:
    target = Path(path)
    columns = ("Article", "Source", "Eligible", "Reason", "Entities", "Countries", "Frames")
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for record in records:
            entities = getattr(record, "entities", [])
            writer.writerow(
                {
                    "Article": getattr(record, "title", ""),
                    "Source": getattr(record, "source", ""),
                    "Eligible": bool(getattr(record, "assembly_pool_eligible", False)),
                    "Reason": getattr(record, "assembly_pool_reason", "") or getattr(record, "assembly_rejection_reason", ""),
                    "Entities": "; ".join(entity.get("text", "") for entity in entities if entity.get("text")),
                    "Countries": "; ".join(entity.get("text", "") for entity in entities if entity.get("label") == "COUNTRY"),
                    "Frames": "; ".join(getattr(record, "frames", [])),
                }
            )


def write_candidate_narratives_debug_csv(path: str | Path, candidates: list[dict[str, Any]]) -> None:
    target = Path(path)
    columns = (
        "Candidate",
        "Articles",
        "Sources",
        "Shared Entities",
        "Shared Countries",
        "Evidence Strength",
        "Promotion",
    )
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for candidate in candidates:
            writer.writerow(
                {
                    "Candidate": candidate.get("display_title", ""),
                    "Articles": candidate.get("article_count", 0),
                    "Sources": ", ".join(candidate.get("sources", [])),
                    "Shared Entities": "; ".join(item.get("text", "") for item in candidate.get("shared_entities", []) if item.get("text")),
                    "Shared Countries": "; ".join(item.get("text", "") for item in candidate.get("shared_countries", []) if item.get("text")),
                    "Evidence Strength": candidate.get("evidence_strength", ""),
                    "Promotion": candidate.get("promotion_status", ""),
                }
            )


def write_rescued_articles_debug_csv(path: str | Path, rescued: list[dict[str, Any]]) -> None:
    target = Path(path)
    columns = ("Article", "Original Issue", "Rescued Into Narrative", "Reason")
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for row in rescued:
            writer.writerow(
                {
                    "Article": row.get("title", ""),
                    "Original Issue": row.get("original_issue", ""),
                    "Rescued Into Narrative": row.get("rescued_into_narrative", ""),
                    "Reason": row.get("reason", ""),
                }
            )


def write_rejected_after_assembly_debug_csv(path: str | Path, rejected: list[dict[str, Any]]) -> None:
    target = Path(path)
    columns = ("Article", "Source", "Reason")
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for row in rejected:
            writer.writerow(
                {
                    "Article": row.get("title", ""),
                    "Source": row.get("source", ""),
                    "Reason": row.get("reason", ""),
                }
            )


def write_cluster_assignment_debug_csv(path: str | Path, records: list[Any]) -> None:
    target = Path(path)
    columns = (
        "article_title",
        "source",
        "assigned_cluster",
        "cluster_confidence",
        "matched_entities",
        "matched_topics",
        "matched_frames",
        "semantic_similarity",
        "kept_or_rejected",
        "reject_reason",
    )
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for record in records:
            reject_reason = getattr(record, "cluster_reject_reason", "") or getattr(record, "reject_reason", "")
            writer.writerow(
                {
                    "article_title": getattr(record, "title", ""),
                    "source": getattr(record, "source", ""),
                    "assigned_cluster": getattr(record, "cluster_name", ""),
                    "cluster_confidence": getattr(record, "cluster_confidence", 0),
                    "matched_entities": "; ".join(getattr(record, "matched_entities", [])),
                    "matched_topics": "; ".join(getattr(record, "matched_topics", [])),
                    "matched_frames": "; ".join(getattr(record, "matched_frames", [])),
                    "semantic_similarity": getattr(record, "semantic_similarity", 0),
                    "kept_or_rejected": getattr(record, "kept_or_rejected", ""),
                    "reject_reason": reject_reason,
                }
            )
