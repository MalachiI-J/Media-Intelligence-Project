"""Diagnostics output for pre-AI filtering decisions."""

from __future__ import annotations

import csv
from pathlib import Path
from typing import Any


# Shared debug schema explains every keep/reject and classification decision in quality_debug.csv.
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
    "identity_category",
    "identity_confidence",
    "identity_warning_flags",
    "identity_reject_reason",
    "identity_rescued_article",
    "identity_rescue_reason",
    "title_supported_terms_count",
    "title_unsupported_terms_count",
    "title_validation_passed",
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


# Quality debug writer is the first place to inspect when junk slips through or good records are rejected.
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
                    "identity_category": getattr(record, "identity_category", ""),
                    "identity_confidence": getattr(record, "identity_confidence", ""),
                    "identity_warning_flags": "; ".join(getattr(record, "identity_warning_flags", [])),
                    "identity_reject_reason": getattr(record, "identity_reject_reason", ""),
                    "identity_rescued_article": bool(getattr(record, "identity_rescued_article", False)),
                    "identity_rescue_reason": getattr(record, "identity_rescue_reason", ""),
                    "title_supported_terms_count": getattr(record, "title_supported_terms_count", 0),
                    "title_unsupported_terms_count": getattr(record, "title_unsupported_terms_count", 0),
                    "title_validation_passed": bool(getattr(record, "title_validation_passed", False)),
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


# Narrative assembly diagnostics show which records were eligible for clustering and why.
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
        "Old Title",
        "Identity Category",
        "Identity Confidence",
        "Articles",
        "Sources",
        "Shared Entities",
        "Shared Countries",
        "Dominant Signals",
        "Title Validation",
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
                    "Old Title": candidate.get("old_title", ""),
                    "Identity Category": candidate.get("identity_category", ""),
                    "Identity Confidence": candidate.get("identity_confidence", ""),
                    "Articles": candidate.get("article_count", 0),
                    "Sources": ", ".join(candidate.get("sources", [])),
                    "Shared Entities": "; ".join(item.get("text", "") for item in candidate.get("shared_entities", []) if item.get("text")),
                    "Shared Countries": "; ".join(item.get("text", "") for item in candidate.get("shared_countries", []) if item.get("text")),
                    "Dominant Signals": "; ".join(candidate.get("dominant_event_types", [])),
                    "Title Validation": "passed" if candidate.get("title_validation_passed") else "failed",
                    "Evidence Strength": candidate.get("evidence_strength", ""),
                    "Promotion": candidate.get("promotion_status", ""),
                }
            )


def write_narrative_identity_debug_csv(path: str | Path, candidates: list[dict[str, Any]]) -> None:
    target = Path(path)
    columns = (
        "candidate_id",
        "old_title",
        "new_title",
        "identity_category",
        "identity_confidence",
        "dominant_entities",
        "dominant_countries",
        "dominant_organizations",
        "dominant_event_types",
        "dominant_frames",
        "supported_title_terms",
        "unsupported_title_terms",
        "title_validation_passed",
        "identity_warning_flags",
    )
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for candidate in candidates:
            frame_values = []
            for frame in candidate.get("dominant_frames", []):
                if isinstance(frame, dict):
                    frame_values.append(str(frame.get("frame", "")))
                elif frame:
                    frame_values.append(str(frame))
            writer.writerow(
                {
                    "candidate_id": candidate.get("candidate_id", ""),
                    "old_title": candidate.get("old_title", ""),
                    "new_title": candidate.get("display_title", "") or candidate.get("canonical_story_name", ""),
                    "identity_category": candidate.get("identity_category", ""),
                    "identity_confidence": candidate.get("identity_confidence", ""),
                    "dominant_entities": "; ".join(candidate.get("dominant_entities", [])),
                    "dominant_countries": "; ".join(candidate.get("dominant_countries", [])),
                    "dominant_organizations": "; ".join(candidate.get("dominant_organizations", [])),
                    "dominant_event_types": "; ".join(candidate.get("dominant_event_types", [])),
                    "dominant_frames": "; ".join(frame_values),
                    "supported_title_terms": "; ".join(candidate.get("supported_title_terms", [])),
                    "unsupported_title_terms": "; ".join(candidate.get("unsupported_title_terms", [])),
                    "title_validation_passed": bool(candidate.get("title_validation_passed", False)),
                    "identity_warning_flags": "; ".join(candidate.get("identity_warning_flags", [])),
                }
            )


def write_category_regression_debug_csv(path: str | Path, rows: list[dict[str, Any]]) -> None:
    target = Path(path)
    columns = (
        "article_title",
        "article_final_category",
        "candidate_identity_category",
        "conflict_detected",
        "action_taken",
        "reason",
    )
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for row in rows:
            writer.writerow({column: row.get(column, "") for column in columns})


def write_identity_rescue_debug_csv(path: str | Path, rows: list[dict[str, Any]]) -> None:
    target = Path(path)
    columns = (
        "article_title",
        "original_status",
        "rescued_into_candidate",
        "shared_entities",
        "shared_countries",
        "shared_event_types",
        "rescue_reason",
    )
    with target.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=columns)
        writer.writeheader()
        for row in rows:
            writer.writerow(
                {
                    "article_title": row.get("article_title", ""),
                    "original_status": row.get("original_status", ""),
                    "rescued_into_candidate": row.get("rescued_into_candidate", ""),
                    "shared_entities": "; ".join(row.get("shared_entities", [])),
                    "shared_countries": "; ".join(row.get("shared_countries", [])),
                    "shared_event_types": "; ".join(row.get("shared_event_types", [])),
                    "rescue_reason": row.get("rescue_reason", ""),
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


# Cluster assignment diagnostics expose final narrative membership decisions.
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
