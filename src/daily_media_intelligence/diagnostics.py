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
                    "source_mix_status": getattr(record, "source_mix_status", ""),
                    "source_mix_reason": getattr(record, "source_mix_reason", ""),
                    "source_mix_round": getattr(record, "source_mix_round", 0),
                    "used_in_framing_analysis": bool(getattr(record, "used_in_framing_analysis", False)),
                    "used_in_narrative": bool(getattr(record, "used_for_analysis", False) and getattr(record, "cluster_id", "") and not getattr(record, "exclude_from_narrative", False)),
                    "included_in_appendix": bool(getattr(record, "used_for_analysis", False) and getattr(record, "cluster_id", "") and not getattr(record, "exclude_from_narrative", False)),
                    "exclude_from_narrative": bool(getattr(record, "exclude_from_narrative", False)),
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
