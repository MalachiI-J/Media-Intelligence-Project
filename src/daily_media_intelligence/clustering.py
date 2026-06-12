"""Topic classification, semantic clustering, and source-density calculation."""

from __future__ import annotations

import math
import re
from collections import Counter
from dataclasses import dataclass, field
from typing import Any

import numpy as np
from sklearn.feature_extraction.text import TfidfVectorizer
from sklearn.metrics.pairwise import cosine_similarity

from .entities import entity_counts
from .framing import coverage_gaps, frame_counts, framing_intensity, narrative_ownership, shared_facts, source_group_framing


# Embedding model and outlet order define the preferred semantic clustering path and stable source displays.
DEFAULT_MODEL = "sentence-transformers/all-MiniLM-L6-v2"

BROAD_ENTITY_TERMS = {
    "ap",
    "ap news",
    "associated press",
    "bbc",
    "bbc news",
    "biden",
    "cnn",
    "congress",
    "donald trump",
    "fox",
    "fox news",
    "news",
    "reuters",
    "senate",
    "the",
    "trump",
    "united states",
    "white house",
}

OUTLET_ORDER = (
    "Reuters",
    "AP News",
    "CNN",
    "Fox News",
    "BBC News",
    "Al Jazeera",
    "NBC News",
    "CNBC",
    "The Guardian",
    "Deutsche Welle",
    "France24",
    "Yahoo Finance",
    "Financial Times",
    "Bloomberg",
    "Wall Street Journal",
    "Politico",
    "Axios",
)

TOPIC_RULES: dict[str, tuple[str, ...]] = {
    "Iran Nuclear Diplomacy": ("iran", "tehran", "khamenei", "nuclear", "negotiation", "negotiations", "deal", "talks"),
    "Sanctions Pressure": ("sanction", "sanctions", "export control", "asset freeze"),
    "Internet Suppression": ("internet", "blackout", "shutdown", "censorship", "online"),
    "Oil Supply Instability": ("oil", "crude", "hormuz", "strait", "shipping", "energy", "tanker"),
    "Gaza Territorial Escalation": ("gaza", "palestinian", "hamas", "territory", "strip", "incursion"),
    "Humanitarian Displacement": ("humanitarian", "displacement", "aid", "refugee", "famine"),
    "Regional Military Escalation": ("military", "strike", "airstrike", "bombing", "missile", "houthi", "hezbollah", "lebanon", "beirut", "red sea", "proxy", "war"),
    "US Immigration Conflict": ("immigration", "deport", "ice", "border", "asylum"),
    "US Domestic Legal Conflict": ("court", "judge", "doj", "lawsuit", "supreme court"),
    "Hungarian Political Transition": ("hungary", "hungarian", "orban", "magyar", "tamas sulyok", "constitutional amendment"),
    "Colombian Election Runoff": ("colombia", "colombian", "presidency", "presidential", "runoff", "election"),
    "Consumer Spending And Retail Outlook": ("retail", "consumer spending", "consumer weakness", "tax refunds", "sales", "profits"),
    "Economic Policy And Markets": ("inflation", "stocks", "fed", "rates", "market", "earnings", "tariff"),
    "Health Outbreak Risk": ("outbreak", "ebola", "virus", "disease", "cdc", "hospital"),
    "Elections And Political Power": ("election", "primary", "senate", "campaign", "vote", "gop"),
    "Technology Security And Infrastructure": ("cyberattack", "semiconductor", "chip", "data center", "ai infrastructure"),
}


@dataclass
class Cluster:
    name: str
    record_indices: list[int] = field(default_factory=list)
    score: float = 0.0
    confidence: str = "Low"
    momentum: str = "Stable"
    coverage_density: dict[str, dict[str, float]] = field(default_factory=dict)
    entities: list[dict[str, Any]] = field(default_factory=list)
    topics: list[dict[str, Any]] = field(default_factory=list)
    source_titles: list[dict[str, str]] = field(default_factory=list)
    shared_facts: list[str] = field(default_factory=list)
    source_group_framing: list[dict[str, Any]] = field(default_factory=list)
    framing_intensity: dict[str, float] = field(default_factory=dict)
    frame_counts: dict[str, float] = field(default_factory=dict)
    narrative_ownership: dict[str, list[str]] = field(default_factory=dict)
    coverage_gaps: list[str] = field(default_factory=list)
    name_strategy: str = "topic_fallback"
    name_evidence_terms: list[str] = field(default_factory=list)


# Topic classification provides a cheap keyword layer before semantic clustering.
def classify_topics(text: str) -> list[str]:
    lower = text.lower()
    scored: list[tuple[int, str]] = []
    for topic, keywords in TOPIC_RULES.items():
        score = 0
        for word in keywords:
            if " " in word:
                score += 2 if word in lower else 0
            else:
                score += len(re.findall(rf"\b{re.escape(word)}\b", lower))
        if score > 0:
            scored.append((score, topic))
    return [topic for _, topic in sorted(scored, reverse=True)[:4]] or ["General News"]


def narrative_domain(text: str, topics: list[str]) -> str:
    lower = text.lower()
    if "Hungarian Political Transition" in topics:
        return "Hungarian political transition"
    if "Colombian Election Runoff" in topics:
        return "Colombian election runoff"
    if "Consumer Spending And Retail Outlook" in topics:
        return "Consumer spending and retail outlook"
    if "Internet Suppression" in topics:
        return "Internet suppression"
    if "Regional Military Escalation" in topics and re.search(r"\b(lebanon|beirut|hezbollah|houthi|red sea)\b", lower):
        return "Regional military escalation"
    if "Oil Supply Instability" in topics:
        return "Oil supply instability"
    if "Gaza Territorial Escalation" in topics:
        return "Gaza territorial escalation"
    if "Iran Nuclear Diplomacy" in topics:
        return "Iran diplomacy"
    if "Sanctions Pressure" in topics:
        return "Sanctions and economic pressure"
    if "Regional Military Escalation" in topics:
        return "Regional military escalation"
    if "Humanitarian Displacement" in topics:
        return "Humanitarian displacement"
    if "US Immigration Conflict" in topics:
        return "US immigration conflict"
    if "US Domestic Legal Conflict" in topics:
        return "US legal conflict"
    if "Health Outbreak Risk" in topics:
        return "Health outbreak risk"
    if "Technology Security And Infrastructure" in topics:
        return "Technology and security infrastructure"
    if "iran" in lower:
        return "Iran-related security"
    return topics[0] if topics else "General news"


# Embedding builder uses sentence-transformers when available and TF-IDF fallback otherwise.
def build_embeddings(texts: list[str], model_name: str, allow_model_download: bool) -> tuple[np.ndarray, str]:
    if not texts:
        return np.zeros((0, 0)), "none"
    try:
        from sentence_transformers import SentenceTransformer

        model = SentenceTransformer(model_name, local_files_only=not allow_model_download)
        return np.asarray(model.encode(texts, normalize_embeddings=True)), f"sentence-transformers:{model_name}"
    except Exception as exc:
        try:
            vectorizer = TfidfVectorizer(max_features=2000, stop_words="english", ngram_range=(1, 2))
            matrix = vectorizer.fit_transform(texts)
            return matrix.toarray(), f"tfidf_fallback:{type(exc).__name__}"
        except ValueError:
            return np.eye(len(texts)), f"identity_fallback:{type(exc).__name__}"


def entity_texts(record: Any, labels: set[str] | None = None) -> set[str]:
    values: set[str] = set()
    for entity in getattr(record, "entities", []):
        label = str(entity.get("label", ""))
        text = str(entity.get("text", "")).strip().lower()
        if not text or text in BROAD_ENTITY_TERMS:
            continue
        if labels and label not in labels:
            continue
        values.add(text)
    return values


# Cluster compatibility checks keep unrelated records out of the same narrative.
def cluster_match_evidence(record: Any, cluster_records: list[Any], similarity: float, threshold: float = 0.50) -> dict[str, Any]:
    cluster_entities = set().union(*(entity_texts(item) for item in cluster_records)) if cluster_records else set()
    record_entities = entity_texts(record)
    shared_entities = sorted(record_entities & cluster_entities)

    cluster_countries = set().union(*(entity_texts(item, {"COUNTRY"}) for item in cluster_records)) if cluster_records else set()
    record_countries = entity_texts(record, {"COUNTRY"})
    shared_countries = sorted(record_countries & cluster_countries)

    record_topics = {topic for topic in getattr(record, "topics", []) if topic != "General News"}
    cluster_topics = {
        topic
        for item in cluster_records
        for topic in getattr(item, "topics", [])
        if topic != "General News"
    }
    shared_topics = sorted(record_topics & cluster_topics)

    record_frames = {frame for frame in getattr(record, "frames", []) if frame != "Low-confidence"}
    cluster_frames = {
        frame
        for item in cluster_records
        for frame in getattr(item, "frames", [])
        if frame != "Low-confidence"
    }
    shared_frames = sorted(record_frames & cluster_frames)

    record_domain = getattr(record, "narrative_domain", "")
    cluster_domains = {getattr(item, "narrative_domain", "") for item in cluster_records}
    keyword_family_match = bool(record_domain and record_domain != "General news" and record_domain in cluster_domains)

    signals: list[str] = []
    if shared_entities:
        signals.append("major_entity")
    if shared_countries:
        signals.append("country_region")
    if shared_topics:
        signals.append("topic_category")
    if shared_frames:
        signals.append("frame_tag")
    if keyword_family_match:
        signals.append("keyword_family")
    if similarity >= threshold:
        signals.append("semantic_similarity")
    if similarity >= max(0.68, threshold + 0.12):
        signals.append("strong_source_cluster_similarity")

    return {
        "signals": signals,
        "shared_entities": shared_entities,
        "shared_topics": shared_topics,
        "shared_frames": shared_frames,
        "similarity": round(float(similarity), 4),
        "signal_count": len(set(signals)),
    }


def compatible_cluster(record: Any, cluster_records: list[Any], similarity: float) -> bool:
    evidence = cluster_match_evidence(record, cluster_records, similarity)
    return evidence["signal_count"] >= 2


def cluster_records(records: list[Any], embeddings: np.ndarray, threshold: float) -> list[list[Any]]:
    if not records:
        return []
    similarity = cosine_similarity(embeddings)
    ordered = sorted(range(len(records)), key=lambda index: records[index].quality_score, reverse=True)
    clusters: list[list[int]] = []
    for record_index in ordered:
        record = records[record_index]
        best_cluster = -1
        best_score = -1.0
        best_evidence: dict[str, Any] | None = None
        best_rejected_score = -1.0
        best_rejected_evidence: dict[str, Any] | None = None
        for cluster_index, member_indices in enumerate(clusters):
            scores = [similarity[record_index][member_index] for member_index in member_indices]
            max_score = max(scores)
            member_records = [records[item] for item in member_indices]
            evidence = cluster_match_evidence(record, member_records, max_score, threshold=threshold)
            if max_score >= threshold and evidence["signal_count"] >= 2:
                if max_score > best_score:
                    best_score = max_score
                    best_cluster = cluster_index
                    best_evidence = evidence
            elif max_score >= threshold and max_score > best_rejected_score:
                best_rejected_score = max_score
                best_rejected_evidence = evidence
        if best_cluster >= 0:
            clusters[best_cluster].append(record_index)
            if best_evidence:
                record.cluster_validation_signal_count = best_evidence["signal_count"]
                record.matched_entities = best_evidence["shared_entities"]
                record.matched_topics = best_evidence["shared_topics"]
                record.matched_frames = best_evidence["shared_frames"]
                record.semantic_similarity = best_evidence["similarity"]
                record.cluster_confidence = min(100.0, round(best_evidence["similarity"] * 100.0, 1))
                record.cluster_reject_reason = ""
        else:
            if best_rejected_evidence:
                record.cluster_validation_signal_count = best_rejected_evidence["signal_count"]
                record.matched_entities = best_rejected_evidence["shared_entities"]
                record.matched_topics = best_rejected_evidence["shared_topics"]
                record.matched_frames = best_rejected_evidence["shared_frames"]
                record.semantic_similarity = best_rejected_evidence["similarity"]
                record.cluster_confidence = min(100.0, round(best_rejected_evidence["similarity"] * 100.0, 1))
                record.cluster_reject_reason = "Entity/topic mismatch"
            clusters.append([record_index])
    return [[records[index] for index in cluster] for cluster in clusters]


# Source-density calculations are deterministic so the report does not ask AI to estimate coverage.
def coverage_density(records: list[Any]) -> dict[str, dict[str, float]]:
    density: dict[str, dict[str, float]] = {}
    for outlet in OUTLET_ORDER + tuple(sorted({record.source for record in records} - set(OUTLET_ORDER))):
        outlet_records = [record for record in records if record.source == outlet]
        if not outlet_records:
            continue
        density[outlet] = {
            "full_text": sum(1 for record in outlet_records if record.access_status == "full_text"),
            "metadata_only": sum(1 for record in outlet_records if record.access_status == "metadata_only"),
            "blocked": sum(1 for record in outlet_records if record.access_status == "blocked"),
            "failed": sum(1 for record in outlet_records if record.access_status == "failed"),
            "total": len(outlet_records),
            "weighted_score": round(sum(record.content_weight for record in outlet_records), 2),
        }
    return density


def topic_counts(records: list[Any], limit: int = 20) -> list[dict[str, Any]]:
    counter: Counter[str] = Counter()
    for record in records:
        for topic in getattr(record, "topics", []):
            counter[topic] += getattr(record, "content_weight", 1.0)
    return [{"topic": topic, "weighted_count": round(count, 2)} for topic, count in counter.most_common(limit)]


def cluster_evidence_text(records: list[Any]) -> str:
    parts: list[str] = []
    for record in records:
        parts.extend(
            str(value)
            for value in (
                getattr(record, "title", ""),
                getattr(record, "description", ""),
                getattr(record, "text", "")[:1200],
                getattr(record, "article_category", ""),
                getattr(record, "primary_frame", ""),
                getattr(record, "narrative_domain", ""),
            )
            if value
        )
        parts.extend(str(topic) for topic in getattr(record, "topics", []) if topic)
        parts.extend(str(frame) for frame in getattr(record, "frames", []) if frame)
        for entity in getattr(record, "entities", []):
            text = str(entity.get("text", "")).strip()
            if text and text.lower() not in BROAD_ENTITY_TERMS:
                parts.append(text)
    return " ".join(parts)


def evidence_has(text: str, pattern: str) -> bool:
    return bool(re.search(pattern, text, re.IGNORECASE))


def naming_result(name: str, strategy: str, *terms: str) -> tuple[str, str, list[str]]:
    return name, strategy, sorted({term for term in terms if term})


def category_fallback_name(records: list[Any]) -> tuple[str, str, list[str]] | None:
    categories = Counter(
        getattr(record, "article_category", "")
        for record in records
        if getattr(record, "article_category", "") and getattr(record, "article_category", "") != "Low-confidence miscellaneous article"
    )
    if not categories:
        return None
    category = categories.most_common(1)[0][0]
    mapping = {
        "Military escalation": "Military Escalation and Regional Security Risk",
        "Energy market volatility": "Energy Market Volatility and Supply Risk",
        "Judicial/political conflict": "Legal and Domestic Governance Conflict",
        "Epidemic warning": "Public Health Outbreak Risk",
        "Diplomacy/sanctions signal": "Diplomacy and Sanctions Pressure",
        "Immigration enforcement pressure": "Immigration Enforcement and Civil-Rights Pressure",
        "Election / political transition": "Election and Political Transition",
        "Consumer spending / retail economy": "Retail Spending and Consumer Economy Outlook",
    }
    if category in mapping:
        return naming_result(mapping[category], "category_fallback", category)
    return None


def headline_fallback_name(records: list[Any]) -> tuple[str, str, list[str]]:
    top = max(records, key=lambda record: (getattr(record, "quality_score", 0.0), len(getattr(record, "title", ""))))
    title = re.sub(r"\s+", " ", getattr(top, "title", "")).strip()
    title = re.sub(r"\s*[-|]\s*(Reuters|AP News|CNN|Fox News|BBC News|CNBC|NBC News|The Guardian)$", "", title, flags=re.IGNORECASE)
    if len(title) > 95:
        title = title[:92].rstrip(" ,.;:-") + "..."
    return naming_result(title or "Validated Narrative Signal", "headline_fallback", "top headline")


# Narrative naming prefers specific evidence-backed titles over generic category labels.
def cluster_name_profile(records: list[Any]) -> tuple[str, str, list[str]]:
    text = cluster_evidence_text(records)

    has_iran = evidence_has(text, r"\b(iran|tehran|khamenei|irgc)\b")
    has_us = evidence_has(text, r"\b(united states|u\.s\.|us|washington|white house)\b")
    has_diplomacy = evidence_has(text, r"\b(talks?|negotiat(?:e|ion|ions)|deal|ceasefire|envoy|mediator|agreement|diplomacy|treaty|sanctions relief|nuclear inspectors?)\b")
    has_sanctions = evidence_has(text, r"\b(sanction|sanctions|asset freeze|export control|sanctions relief)\b")
    has_military = evidence_has(text, r"\b(missile|drone|strike|airstrike|troops?|military|war|attack|bombing|defense|hezbollah|houthi|irgc|idf|ceasefire)\b")
    has_energy = evidence_has(text, r"\b(oil|crude|opec|hormuz|tanker|refinery|fuel|energy|shipping lane|supply disruption|gas prices)\b")

    if has_iran and has_diplomacy and has_energy:
        return naming_result("Iran Diplomacy and Gulf Energy Risk", "entity_frame_rule", "Iran", "diplomacy", "energy")
    if has_iran and has_diplomacy and has_military and has_us:
        return naming_result("Iran-U.S. Diplomacy Strained by Regional Military Risk", "entity_frame_rule", "Iran", "United States", "diplomacy", "military")
    if has_iran and has_diplomacy and has_sanctions:
        return naming_result("Iran Nuclear Diplomacy and Sanctions Pressure", "entity_frame_rule", "Iran", "nuclear diplomacy", "sanctions")
    if has_iran and has_military:
        return naming_result("Iran-Linked Regional Military Escalation", "entity_frame_rule", "Iran", "military")

    if evidence_has(text, r"\b(gaza|rafah|palestinian|hamas)\b") and evidence_has(text, r"\b(aid|humanitarian|civilian|displacement|famine|hospital|casualt(?:y|ies)|operation|airstrike|incursion)\b"):
        return naming_result("Gaza Humanitarian Pressure and Israeli Military Operations", "entity_frame_rule", "Gaza", "humanitarian", "military")
    if evidence_has(text, r"\b(lebanon|beirut|hezbollah)\b") and evidence_has(text, r"\b(israel|israeli|idf|strike|bombing|airstrike|attack)\b"):
        return naming_result("Israel-Hezbollah Escalation in Lebanon", "entity_frame_rule", "Israel", "Hezbollah", "Lebanon")
    if has_energy:
        if evidence_has(text, r"\b(hormuz|strait|gulf|tanker|shipping lane)\b"):
            return naming_result("Hormuz and Oil Supply Risk", "entity_frame_rule", "Hormuz", "oil", "shipping")
        return naming_result("Energy Market Volatility and Supply Risk", "entity_frame_rule", "energy", "market")
    if evidence_has(text, r"\b(hungary|hungarian|orban|magyar)\b"):
        return naming_result("Hungarian Political Transition and Institutional Pressure", "entity_frame_rule", "Hungary", "political transition")
    if evidence_has(text, r"\b(colombia|colombian)\b") and evidence_has(text, r"\b(election|runoff|presidency|presidential|candidate|vote)\b"):
        return naming_result("Colombia Runoff Election and Political Transition", "entity_frame_rule", "Colombia", "runoff election")
    if evidence_has(text, r"\b(retail|consumer spending|consumer weakness|sales|profits|tax refunds|shopper|stores?|household spending)\b"):
        return naming_result("Retail Spending and Consumer Economy Outlook", "entity_frame_rule", "retail", "consumer economy")
    if evidence_has(text, r"\b(ice|detention|detainee|deport|asylum|migrant|immigration|border|refugee|anti-migrant)\b") and evidence_has(text, r"\b(court|lawsuit|civil rights|medical neglect|abuse|humanitarian|legal|policy|enforcement)\b"):
        return naming_result("Immigration Enforcement and Civil-Rights Pressure", "entity_frame_rule", "immigration", "civil rights")
    if evidence_has(text, r"\b(court|judge|lawsuit|doj|supreme court|indictment|ruling|investigation|legal challenge|prosecutor)\b"):
        if evidence_has(text, r"\b(immigration|ice|asylum|border|detention)\b"):
            return naming_result("Immigration Enforcement and Legal Conflict", "entity_frame_rule", "immigration", "legal")
        return naming_result("U.S. Legal and Domestic Governance Conflict", "entity_frame_rule", "legal", "governance")
    if evidence_has(text, r"\b(openai|anthropic|artificial intelligence|ai\b|chip|semiconductor|data center|cyber|algorithm|model)\b") and evidence_has(text, r"\b(regulation|regulator|lawsuit|policy|security|investment|market)\b"):
        return naming_result("AI Regulation and Technology Market Pressure", "entity_frame_rule", "AI", "regulation")
    if evidence_has(text, r"\b(ebola|outbreak|virus|who\b|infection|disease|public health|quarantine|cases|deaths|vaccine)\b"):
        return naming_result("Public Health Outbreak Risk", "entity_frame_rule", "public health", "outbreak")
    if evidence_has(text, r"\b(ukraine|russia|russian)\b") and has_military:
        return naming_result("Russia-Ukraine Military Escalation", "entity_frame_rule", "Russia", "Ukraine", "military")
    if evidence_has(text, r"\b(election|runoff|candidate|campaign|vote|presidency|parliament|primary)\b"):
        return naming_result("Election and Political Transition", "entity_frame_rule", "election", "political transition")
    if has_military:
        return naming_result("Military Escalation and Regional Security Risk", "entity_frame_rule", "military", "security")

    fallback = category_fallback_name(records)
    if fallback:
        return fallback

    domains = Counter(record.narrative_domain for record in records if record.narrative_domain != "General news")
    if domains:
        domain, count = domains.most_common(1)[0]
        if count >= max(1, math.ceil(len(records) * 0.45)):
            return naming_result(domain.title(), "domain_fallback", domain)
    topics = Counter(topic for record in records for topic in record.topics if topic != "General News")
    if topics:
        topic = topics.most_common(1)[0][0]
        return naming_result(topic, "topic_fallback", topic)
    return headline_fallback_name(records)


def cluster_name(records: list[Any]) -> str:
    name, _, _ = cluster_name_profile(records)
    return name


def summarize_clusters(clusters: list[list[Any]], top_n: int) -> list[Cluster]:
    summarized: list[Cluster] = []
    for items in clusters:
        if len(items) < 2 and not any(
            record.quality_score >= 6
            and getattr(record, "article_category", "Low-confidence miscellaneous article")
            in {
                "Military escalation",
                "Energy market volatility",
                "Judicial/political conflict",
                "Epidemic warning",
                "Diplomacy/sanctions signal",
                "Immigration enforcement pressure",
                "Election / political transition",
                "Consumer spending / retail economy",
            }
            for record in items
        ):
            continue
        density = coverage_density(items)
        source_count = len(density)
        weighted_total = sum(record.content_weight for record in items)
        avg_quality = sum(record.quality_score for record in items) / max(1, len(items))
        score = (source_count * 22.0) + (weighted_total * 10.0) + (avg_quality * 4.0) + (len(items) * 4.0)
        if any(record.source in {"Reuters", "AP News", "BBC News", "Al Jazeera"} for record in items):
            score += 8.0
        confidence = "High" if source_count >= 3 and len(items) >= 3 else "Moderate" if source_count >= 2 or len(items) >= 3 else "Low"
        momentum = "Rising" if len(items) >= 4 or source_count >= 3 else "Stable"
        source_titles = [
            {
                "index": record.index,
                "source": record.source,
                "access_status": record.access_status,
                "title": record.title,
                "url": record.url,
            }
            for record in sorted(items, key=lambda record: record.quality_score, reverse=True)[:10]
        ]
        name, name_strategy, name_evidence_terms = cluster_name_profile(items)
        summarized.append(
            Cluster(
                name=name,
                record_indices=[record.index for record in items],
                score=round(score, 1),
                confidence=confidence,
                momentum=momentum,
                coverage_density=density,
                entities=entity_counts(items)[:10],
                topics=topic_counts(items, 8),
                source_titles=source_titles,
                shared_facts=shared_facts(items),
                source_group_framing=source_group_framing(items),
                framing_intensity=framing_intensity(items),
                frame_counts=frame_counts(items),
                narrative_ownership=narrative_ownership(items),
                coverage_gaps=coverage_gaps(items),
                name_strategy=name_strategy,
                name_evidence_terms=name_evidence_terms,
            )
        )
    return sorted(summarized, key=lambda cluster: cluster.score, reverse=True)[:top_n]
