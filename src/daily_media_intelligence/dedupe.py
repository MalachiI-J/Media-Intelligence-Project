"""Deduplication helpers for source records."""

from __future__ import annotations

import re
from collections import defaultdict
from typing import Any
from urllib.parse import urlparse

from rapidfuzz import fuzz


# Title and URL normalization make near-duplicate detection stable across outlets and feeds.
def normalize_title(title: str) -> str:
    normalized = re.sub(r"[^a-z0-9]+", " ", (title or "").lower())
    return re.sub(r"\s+", " ", normalized).strip()


def canonical_url(url: str) -> str:
    try:
        parsed = urlparse(url or "")
        return f"{parsed.netloc}{parsed.path}".lower().rstrip("/")
    except Exception:
        return (url or "").lower().rstrip("/")


def is_liveblog_title(title: str, url: str = "") -> bool:
    text = f"{title} {url}".lower()
    return "live" in text and ("updates" in text or "liveblog" in text or "/live" in text)


# Dedupe preserves the strongest representative while documenting duplicate groups for diagnostics.
def dedupe_records(records: list[Any], title_threshold: int = 88, url_threshold: int = 92) -> tuple[list[Any], list[dict[str, Any]]]:
    groups: list[list[Any]] = []
    used: set[int] = set()

    by_url: dict[str, list[Any]] = defaultdict(list)
    for record in records:
        url_key = canonical_url(getattr(record, "url", ""))
        if url_key:
            by_url[url_key].append(record)

    for items in by_url.values():
        if len(items) > 1:
            groups.append(items)
            used.update(getattr(item, "index", id(item)) for item in items)

    ordered = list(records)
    for left_index, left in enumerate(ordered):
        left_id = getattr(left, "index", id(left))
        if left_id in used:
            continue
        left_key = normalize_title(getattr(left, "title", ""))
        if not left_key:
            continue
        matches = [left]
        for right in ordered[left_index + 1 :]:
            right_id = getattr(right, "index", id(right))
            if right_id in used:
                continue
            right_key = normalize_title(getattr(right, "title", ""))
            if not right_key:
                continue
            same_source = getattr(left, "source", "") == getattr(right, "source", "")
            liveblog_pair = is_liveblog_title(getattr(left, "title", ""), getattr(left, "url", "")) and is_liveblog_title(
                getattr(right, "title", ""), getattr(right, "url", "")
            )
            threshold = url_threshold if same_source or liveblog_pair else title_threshold
            if fuzz.token_set_ratio(left_key, right_key) >= threshold:
                matches.append(right)
        if len(matches) > 1:
            groups.append(matches)
            used.update(getattr(item, "index", id(item)) for item in matches)

    representative_ids: set[int] = set()
    duplicate_ids: set[int] = set()
    debug_groups: list[dict[str, Any]] = []
    for group_index, group in enumerate(groups, start=1):
        ranked = sorted(
            group,
            key=lambda item: (
                getattr(item, "used_for_analysis", False),
                getattr(item, "quality_score", 0.0),
                getattr(item, "content_weight", 0.0),
                len(getattr(item, "text", "")),
            ),
            reverse=True,
        )
        representative = ranked[0]
        representative_ids.add(getattr(representative, "index", id(representative)))
        for item in ranked[1:]:
            duplicate_ids.add(getattr(item, "index", id(item)))
            setattr(item, "kept_or_rejected", "rejected")
            setattr(item, "reject_reason", "duplicate")
        for item in ranked:
            setattr(item, "dedupe_group", f"D{group_index}")
        debug_groups.append(
            {
                "dedupe_group": f"D{group_index}",
                "representative_index": getattr(representative, "index", None),
                "size": len(group),
                "titles": [
                    {
                        "index": getattr(item, "index", None),
                        "source": getattr(item, "source", ""),
                        "title": getattr(item, "title", ""),
                    }
                    for item in ranked
                ],
            }
        )

    kept = []
    for record in records:
        record_id = getattr(record, "index", id(record))
        if record_id in duplicate_ids:
            continue
        kept.append(record)

    return kept, debug_groups
