"""Entity extraction helpers for the pre-AI analyzer."""

from __future__ import annotations

import re
from collections import Counter
from typing import Any

import spacy

from .relevance import clean_text


KNOWN_ENTITIES: dict[str, tuple[str, ...]] = {
    "PERSON": (
        "Donald Trump",
        "Joe Biden",
        "Benjamin Netanyahu",
        "Netanyahu",
        "Vladimir Putin",
        "Viktor Orban",
        "Orban",
        "Peter Magyar",
        "Magyar",
        "Ken Paxton",
        "John Cornyn",
    ),
    "COUNTRY": (
        "Iran",
        "Israel",
        "Gaza",
        "Ukraine",
        "Russia",
        "China",
        "United States",
        "Kuwait",
        "Lebanon",
        "Hungary",
        "Colombia",
        "Laos",
        "Mexico",
        "Saudi Arabia",
    ),
    "ORGANIZATION": (
        "Reuters",
        "AP News",
        "CNN",
        "Fox News",
        "BBC News",
        "Al Jazeera",
        "OPEC",
        "Financial Times",
        "NATO",
        "DOJ",
        "Supreme Court",
        "Federal Reserve",
        "WHO",
        "CDC",
        "Congress",
    ),
    "COMPANY": (
        "Microsoft",
        "Apple",
        "Nvidia",
        "Tesla",
        "Amazon",
        "Google",
        "Meta",
        "OpenAI",
        "Bloomberg",
    ),
    "MILITARY_GROUP": (
        "Houthis",
        "Houthi",
        "Hamas",
        "Hezbollah",
        "IRGC",
        "Islamic Revolutionary Guard Corps",
        "IDF",
        "Israeli Defense Forces",
    ),
}

# spaCy labels are normalized into the project entity buckets used by reports and clustering.
SPACY_LABEL_MAP = {
    "GPE": "COUNTRY",
    "LOC": "COUNTRY",
    "ORG": "ORGANIZATION",
    "PERSON": "PERSON",
    "NORP": "ORGANIZATION",
    "PRODUCT": "COMPANY",
}


# spaCy is optional; the pipeline falls back gracefully instead of blocking daily reports.
def load_spacy_pipeline() -> tuple[Any, str]:
    try:
        return spacy.load("en_core_web_sm"), "en_core_web_sm"
    except OSError:
        nlp = spacy.blank("en")
        nlp.add_pipe("sentencizer")
        ruler = nlp.add_pipe("entity_ruler")
        patterns = []
        for label, values in KNOWN_ENTITIES.items():
            patterns.extend({"label": label, "pattern": value} for value in values)
        ruler.add_patterns(patterns)
        return nlp, "blank_en_with_entity_ruler"


def normalize_label(label: str) -> str:
    return SPACY_LABEL_MAP.get(label, label)


# Entity extraction feeds narrative overlap, entity intelligence tables, and source behavior comparisons.
def extract_entities(nlp: Any, text: str, limit: int = 24) -> list[dict[str, str]]:
    doc = nlp(text[:6000])
    entities: dict[str, str] = {}
    for ent in doc.ents:
        value = clean_text(ent.text.strip(" ,.;:()[]"))
        if len(value) < 2:
            continue
        entities[value] = normalize_label(ent.label_)

    for label, values in KNOWN_ENTITIES.items():
        for value in values:
            if re.search(rf"\b{re.escape(value)}\b", text, re.IGNORECASE):
                entities.setdefault(value, label)

    if len(entities) < 4:
        for match in re.finditer(r"\b[A-Z][a-z]+(?:\s+[A-Z][a-z]+){0,3}\b", text):
            value = clean_text(match.group(0))
            if value.lower() in {"the", "this", "that", "after", "before", "latest"}:
                continue
            entities.setdefault(value, "MISC")
            if len(entities) >= limit:
                break

    return [
        {"text": key, "label": entities[key]}
        for key in sorted(entities, key=lambda item: (-len(item), item.lower()))[:limit]
    ]


def entity_counts(records: list[Any], label_filter: set[str] | None = None, limit: int = 30) -> list[dict[str, Any]]:
    counter: Counter[tuple[str, str]] = Counter()
    for record in records:
        for entity in getattr(record, "entities", []):
            label = entity.get("label", "")
            if label_filter and label not in label_filter:
                continue
            counter[(entity.get("text", ""), label)] += getattr(record, "content_weight", 1.0)
    return [
        {"text": text, "label": label, "weighted_count": round(count, 2)}
        for (text, label), count in counter.most_common(limit)
        if text
    ]


def split_entity_tables(records: list[Any]) -> dict[str, list[dict[str, Any]]]:
    return {
        "countries": entity_counts(records, {"COUNTRY"}, 20),
        "organizations": entity_counts(records, {"ORGANIZATION", "MILITARY_GROUP"}, 20),
        "people": entity_counts(records, {"PERSON"}, 20),
        "companies": entity_counts(records, {"COMPANY"}, 20),
    }
