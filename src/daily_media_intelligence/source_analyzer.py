"""Future Python analysis helpers for the news pipeline.

The active production workflow is still PowerShell-driven. This module gives the
project an installable Python package target for upcoming work such as entity
extraction, deduplication, clustering, and graph analysis.
"""

from __future__ import annotations

from dataclasses import dataclass, field


# Pipeline stage names document the intended end-to-end flow for future Python migration work.
PIPELINE_STAGES = (
    "deduplicate",
    "entity_extraction",
    "topic_classification",
    "narrative_clustering",
    "coverage_density",
    "momentum_analysis",
    "ai_synthesis",
)


# SourceRecord is a minimal placeholder model for future source-level analysis helpers.
@dataclass(frozen=True)
class SourceRecord:
    """Minimal record shape shared by future Python analyzers."""

    title: str
    source: str
    url: str = ""
    description: str = ""
    article_text: str = ""
    published_at: str = ""
    topics: tuple[str, ...] = field(default_factory=tuple)
    entities: tuple[str, ...] = field(default_factory=tuple)


def normalize_title(title: str) -> str:
    """Normalize a title for duplicate detection and fuzzy matching."""

    return " ".join(title.lower().strip().split())
