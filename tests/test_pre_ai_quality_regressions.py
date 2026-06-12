"""Regression tests for the Python pre-AI quality layer.

These tests focus on the defects most likely to degrade reports: weak story
filtering, bad category labels, source-mix imbalance, narrative assembly leaks,
and generic narrative names.
"""
from __future__ import annotations

import csv
import unittest
from argparse import Namespace
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory

from daily_media_intelligence.clustering import DEFAULT_MODEL
from daily_media_intelligence.pre_ai_analyzer import build_output, main as pre_ai_main
from daily_media_intelligence.relevance import validate_category


# Fixtures are intentionally small but cover the failure modes that used to leak into reports.
FIXTURE = Path(__file__).parent / "fixtures" / "pre_ai_quality_fixture.csv"


def _build_fixture_output() -> tuple[dict, list]:
    args = Namespace(
        input_csv=str(FIXTURE),
        output_json="",
        debug_csv="",
        max_quality_records=10,
        min_score=6.0,
        cluster_threshold=0.50,
        allow_model_download=False,
        model=DEFAULT_MODEL,
        top_n=10,
        max_records=0,
    )
    return build_output(args)


def _write_source_mix_fixture(path: Path) -> None:
    rows: list[dict[str, str]] = []

    def add(title: str, outlet: str, description: str, text: str, url_slug: str, role: str = "supporting_source") -> None:
        rows.append(
            {
                "title": title,
                "outlet": outlet,
                "source": outlet,
                "canonical_outlet": outlet,
                "description": description,
                "article_text": text,
                "url": f"https://example.com/{url_slug}",
                "published_at": "2026-06-04T10:00:00Z",
                "access_status": "full_text",
                "source_role": role,
                "content_weight": "1.0" if role == "primary_grounding" else "0.85",
            }
        )

    fox_items = (
        ("Fox: Iran missile alert puts Gulf air bases on higher defense footing", "iran-missile-gulf-air-bases"),
        ("Fox: Hezbollah rocket fire raises Lebanon border military risk", "hezbollah-lebanon-border-risk"),
        ("Fox: Houthi drone threat prompts Red Sea defense review", "houthi-drone-red-sea-defense"),
        ("Fox: Pentagon weighs regional troop posture after Iranian warning", "pentagon-troop-posture-iran"),
        ("Fox: Israeli airstrike near Beirut escalates Hezbollah confrontation", "israeli-airstrike-beirut"),
        ("Fox: NATO commanders monitor Russian drone incursions near Poland", "nato-russian-drone-poland"),
        ("Fox: Gulf missile defense plans accelerate after IRGC threat", "gulf-missile-defense-irgc"),
        ("Fox: U.S. defense officials review warship posture in Strait of Hormuz", "warship-posture-hormuz"),
        ("Fox: Military planners track Iran-backed proxy attack risks", "proxy-attack-risk"),
        ("Fox: Security officials warn missile attacks could widen regional conflict", "missile-attacks-regional-conflict"),
        ("Fox: Defense leaders assess Israel-Iran escalation scenarios", "israel-iran-defense-scenarios"),
        ("Fox: Air base commanders prepare for drone and missile threats", "air-base-drone-missile-threats"),
    )
    for title, slug in fox_items:
        add(
            title,
            "Fox News",
            "Iran, Israel, Hezbollah, missiles, drones, military defense, and regional attack risks remain central to the story.",
            "Iran missile strike military attack defense IRGC Israel Hezbollah warship troops drone regional security conflict. "
            "Officials described military readiness and threat posture while warning that attacks could widen the confrontation.",
            slug,
        )

    grounding_items = (
        ("Reuters: Iran nuclear talks resume as sanctions and ceasefire pressure mount", "Reuters", "reuters-iran-talks", "primary_grounding"),
        ("AP: Officials describe Israel-Iran ceasefire timeline after missile exchanges", "AP News", "ap-iran-ceasefire", "primary_grounding"),
        ("Reuters: Gulf diplomats seek agreement after regional missile attacks", "Reuters", "reuters-gulf-diplomats", "primary_grounding"),
        ("AP: NATO tracks Russian drone attack risks near allied border", "AP News", "ap-nato-drone-border", "primary_grounding"),
    )
    for title, outlet, slug, role in grounding_items:
        add(
            title,
            outlet,
            "Official statements, negotiations, ceasefire pressure, military attacks, missile risk, and diplomatic timelines shaped the reporting.",
            "Officials said negotiations and ceasefire talks continued after missile attacks and military warnings. "
            "The report focused on verified statements, sanctions, diplomacy, NATO, defense, and regional security risk.",
            slug,
            role,
        )

    other_items = (
        ("CNN: White House weighs security consequences of Iran ceasefire talks", "CNN", "cnn-iran-security"),
        ("NBC News: U.S. officials assess diplomatic consequences after missile exchange", "NBC News", "nbc-diplomatic-consequences"),
        ("BBC News: International monitors warn Lebanon strikes could widen regional conflict", "BBC News", "bbc-lebanon-strikes"),
        ("France24: European officials track military escalation near NATO territory", "France24", "france24-nato-escalation"),
        ("Al Jazeera: Regional officials warn civilian impact could grow after Gaza strikes", "Al Jazeera", "aj-gaza-civilian-impact"),
        ("CNBC: Oil traders price Hormuz shipping risk after Iran warning", "CNBC", "cnbc-hormuz-oil"),
        ("Bloomberg: Crude markets watch tanker and sanctions pressure in the Gulf", "Bloomberg", "bloomberg-crude-tanker"),
    )
    for title, outlet, slug in other_items:
        add(
            title,
            outlet,
            "Military conflict, diplomacy, sanctions, oil, markets, and regional stability are validated themes in this article.",
            "Iran Israel Gaza missile strike military defense ceasefire sanctions oil gas Hormuz tanker market risk regional stability. "
            "Officials and market participants described security, diplomatic, humanitarian, and economic consequences.",
            slug,
        )

    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)


def _write_narrative_assembly_fixture(path: Path) -> None:
    rows: list[dict[str, str]] = []

    def add(title: str, outlet: str, description: str, text: str, slug: str) -> None:
        rows.append(
            {
                "title": title,
                "outlet": outlet,
                "source": outlet,
                "canonical_outlet": outlet,
                "description": description,
                "article_text": text,
                "url": f"https://example.com/{slug}",
                "published_at": "2026-06-04T11:00:00Z",
                "access_status": "full_text",
                "source_role": "primary_grounding" if outlet in {"Reuters", "AP News"} else "supporting_source",
                "content_weight": "1.0" if outlet in {"Reuters", "AP News"} else "0.85",
            }
        )

    diplomacy_context = (
        "Ukraine Russia NATO government officials European pressure statecraft channels "
        "officials described institutional pressure and regional security concerns over the crisis."
    )
    security_context = (
        "Ukraine Russia NATO ceasefire negotiations drone strike military pressure diplomacy talks "
        "officials described battlefield risk and negotiations over the war."
    )
    add(
        "Ukraine and Russia officials meet under NATO pressure",
        "Reuters",
        "Ukraine, Russia, NATO, government officials, European pressure, and statecraft channels shaped the story.",
        diplomacy_context,
        "reuters-ukraine-russia-talks",
    )
    add(
        "AP: NATO monitors Ukraine-Russia drone escalation as talks continue",
        "AP News",
        "Ukraine and Russia remained tied to NATO monitoring, drone attacks, military escalation, and ceasefire talks.",
        security_context,
        "ap-ukraine-russia-drone",
    )
    add(
        "CNN: White House watches Ukraine-Russia negotiations after drone strikes",
        "CNN",
        "U.S. officials watched Ukraine-Russia diplomacy, NATO security pressure, drone attacks, and ceasefire negotiations.",
        security_context,
        "cnn-ukraine-russia-white-house",
    )
    add(
        "Paul McCartney reflects on studio memories in celebrity interview",
        "The Guardian",
        "The music interview focused on celebrity, albums, nostalgia, and entertainment.",
        "Music album film television celebrity entertainment nostalgia culture interview.",
        "guardian-mccartney-interview",
    )

    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)


def _write_narrative_identity_fixture(path: Path) -> None:
    rows: list[dict[str, str]] = []

    def add(title: str, outlet: str, description: str, text: str, slug: str) -> None:
        rows.append(
            {
                "title": title,
                "outlet": outlet,
                "source": outlet,
                "canonical_outlet": outlet,
                "description": description,
                "article_text": text,
                "url": f"https://example.com/{slug}",
                "published_at": "2026-06-05T10:00:00Z",
                "access_status": "full_text",
                "source_role": "primary_grounding" if outlet in {"Reuters", "AP News"} else "supporting_source",
                "content_weight": "1.0" if outlet in {"Reuters", "AP News"} else "0.85",
            }
        )

    add(
        "U.S. payrolls rose as Fed rate-hike expectations shifted",
        "Reuters",
        "Jobs, payrolls, unemployment, wages, inflation, and Federal Reserve rate expectations drove market reaction.",
        "The labor market report described jobs, payrolls, unemployment, wages, inflation, the Fed, and rate hikes. "
        "Markets assessed whether Federal Reserve officials would keep interest rates elevated.",
        "reuters-payrolls-fed-rates",
    )
    add(
        "CNBC: Market sell-off accelerates after jobs report raises Fed rate odds",
        "CNBC",
        "Stocks fell as traders weighed jobs, payrolls, unemployment, inflation, Fed policy, and consumer spending.",
        "The article focused on markets, jobs, payrolls, unemployment, consumer spending, inflation, and Federal Reserve rate expectations.",
        "cnbc-jobs-fed-market",
    )
    add(
        "Arizona court weighs fake-elector appeal after grand jury dispute",
        "AP News",
        "Court filings, grand jurors, prosecutors, fake electors, charges, and an appeal shaped the legal dispute.",
        "The Arizona legal case centered on a court appeal, grand jury proceedings, fake electors, prosecutors, charges, and a ruling.",
        "ap-arizona-fake-electors",
    )
    add(
        "CNN: Arizona fake-elector defendants return to court",
        "CNN",
        "The report described court hearings, fake electors, prosecutors, charges, and legal proceedings in Arizona.",
        "Arizona fake elector defendants returned to court as prosecutors discussed charges, trial timing, an appeal, and a judge's ruling.",
        "cnn-arizona-fake-electors",
    )

    with path.open("w", encoding="utf-8-sig", newline="") as handle:
        writer = csv.DictWriter(handle, fieldnames=list(rows[0].keys()))
        writer.writeheader()
        writer.writerows(rows)


# Regression tests protect filtering, source mix balancing, narrative assembly, and identity naming.
class PreAiQualityRegressionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.output, cls.records = _build_fixture_output()
        cls.by_title = {record.title: record for record in cls.records}

    def test_low_value_stories_do_not_reach_analysis(self) -> None:
        rejected_titles = [
            "Arsenal fan debate show erupts after transfer rumor",
            "Paul McCartney reflects on new album in celebrity interview",
            "French cheese influencer turns local market into viral destination",
        ]
        for title in rejected_titles:
            with self.subTest(title=title):
                record = self.by_title[title]
                self.assertFalse(record.used_for_analysis)
                self.assertEqual(record.kept_or_rejected, "rejected")
                self.assertTrue(record.reject_reason)

    def test_author_bio_boilerplate_is_rejected(self) -> None:
        record = self.by_title["Jennifer Jett is the Asia Digital Editor for NBC News"]
        self.assertFalse(record.used_for_analysis)
        self.assertEqual(record.kept_or_rejected, "rejected")
        self.assertRegex(record.reject_reason.lower(), r"boilerplate|low-confidence|relevance")

    def test_high_signal_records_are_kept(self) -> None:
        kept_titles = {record["title"] for record in self.output["used_records"]}
        self.assertIn("Iran and U.S. negotiators resume nuclear talks after ceasefire warnings", kept_titles)
        self.assertIn("AP sources describe Iran diplomacy timeline as Gulf tensions rise", kept_titles)
        self.assertIn("Oil traders watch Hormuz risk as crude prices move higher", kept_titles)
        self.assertIn("Federal court blocks immigration detention policy after legal challenge", kept_titles)

    def test_output_contains_clusters_and_density(self) -> None:
        self.assertGreaterEqual(self.output["metadata"]["records_used_for_analysis"], 3)
        self.assertGreater(len(self.output["semantic_narrative_clusters"]), 0)
        self.assertTrue(self.output["source_density"])

    def test_narrative_names_are_specific_and_evidence_based(self) -> None:
        cluster_names = {cluster["name"] for cluster in self.output["semantic_narrative_clusters"]}
        self.assertIn("Iran Nuclear Diplomacy and Sanctions Pressure", cluster_names)
        self.assertIn("Hormuz and Oil Supply Risk", cluster_names)
        self.assertIn("Immigration Enforcement and Civil-Rights Pressure", cluster_names)

        generic_terms = ("general news", "miscellaneous", "narrative cluster", "economic pressure")
        for name in cluster_names:
            with self.subTest(name=name):
                self.assertFalse(any(term in name.lower() for term in generic_terms))

        for cluster in self.output["semantic_narrative_clusters"]:
            with self.subTest(cluster=cluster["name"]):
                self.assertEqual(cluster["name_strategy"], "entity_frame_rule")
                self.assertTrue(cluster["name_evidence_terms"])

    def test_no_junk_titles_in_used_records(self) -> None:
        used_titles = " ".join(record["title"].lower() for record in self.output["used_records"])
        for bad_term in ("arsenal", "mccartney", "cheese influencer", "jennifer jett"):
            with self.subTest(term=bad_term):
                self.assertNotIn(bad_term, used_titles)

    def test_source_mix_balancer_limits_dominant_source_group(self) -> None:
        with TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "source_mix_fixture.csv"
            _write_source_mix_fixture(fixture)
            args = Namespace(
                input_csv=str(fixture),
                output_json="",
                debug_csv="",
                max_quality_records=10,
                min_score=6.0,
                cluster_threshold=0.50,
                allow_model_download=False,
                model=DEFAULT_MODEL,
                top_n=10,
                max_records=0,
            )
            output, records = build_output(args)

        used_records = output["used_records"]
        groups = Counter(record["source_group"] for record in used_records)
        self.assertEqual(output["metadata"]["records_used_for_analysis"], 10)
        self.assertTrue(output["source_mix_balance"]["applied"])
        self.assertLessEqual(groups["Fox"], 3)
        self.assertGreaterEqual(groups["AP/Reuters"], 2)
        self.assertGreater(output["source_mix_balance"]["excluded_by_balance"], 0)
        self.assertIn("source_mix_status", used_records[0])

        rejected_for_balance = [
            record
            for record in records
            if record.source == "Fox News" and record.kept_or_rejected == "rejected" and "source mix" in record.reject_reason.lower()
        ]
        self.assertTrue(rejected_for_balance)

    def test_narrative_assembly_rescues_entity_rich_low_confidence_records(self) -> None:
        with TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "assembly_fixture.csv"
            _write_narrative_assembly_fixture(fixture)
            args = Namespace(
                input_csv=str(fixture),
                output_json="",
                debug_csv="",
                max_quality_records=10,
                min_score=6.0,
                cluster_threshold=0.50,
                allow_model_download=False,
                model=DEFAULT_MODEL,
                top_n=10,
                max_records=0,
            )
            output, _ = build_output(args)

        assembly = output["narrative_assembly"]
        self.assertGreaterEqual(assembly["assembly_pool_count"], 3)
        self.assertGreaterEqual(assembly["candidate_narrative_count"], 1)

        ukraine_candidates = [
            candidate
            for candidate in assembly["candidate_narratives"]
            if "ukraine" in candidate["display_title"].lower()
            or any(str(item.get("text", "")).lower() in {"ukraine", "russia"} for item in candidate["shared_countries"])
        ]
        self.assertTrue(ukraine_candidates)
        self.assertIn(ukraine_candidates[0]["evidence_strength"], {"Moderate", "Strong", "Very Strong"})
        self.assertIn(
            ukraine_candidates[0]["promotion_status"],
            {"Top Story Candidate", "Other Notable Development", "Near-Miss"},
        )

        low_confidence_assembled = [
            record
            for record in output["records"]
            if "Ukraine" in record["title"]
            and record["assembly_pool_eligible"]
            and record["article_category_confidence"] < 70
        ]
        self.assertTrue(low_confidence_assembled)

        junk = next(record for record in output["records"] if "Paul McCartney" in record["title"])
        self.assertFalse(junk["assembly_pool_eligible"])
        self.assertEqual(junk["kept_or_rejected"], "rejected")

    def test_narrative_assembly_debug_files_are_written(self) -> None:
        with TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "assembly_fixture.csv"
            output_json = Path(temp_dir) / "daily_news_pre_ai_2026-06-04.json"
            debug_csv = Path(temp_dir) / "quality_debug_2026-06-04.csv"
            _write_narrative_assembly_fixture(fixture)

            pre_ai_main(
                [
                    "--input",
                    str(fixture),
                    "--output-json",
                    str(output_json),
                    "--debug-csv",
                    str(debug_csv),
                    "--max-quality-records",
                    "10",
                    "--min-score",
                    "6",
                    "--cluster-threshold",
                    "0.50",
                    "--allow-model-download",
                    "false",
                ]
            )

            self.assertTrue(debug_csv.exists())
            self.assertTrue((Path(temp_dir) / "cluster_assignment_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "narrative_assembly_pool_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "candidate_narratives_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "narrative_identity_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "category_regression_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "identity_rescue_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "rescued_articles_debug_2026-06-04.csv").exists())
            self.assertTrue((Path(temp_dir) / "rejected_after_assembly_debug_2026-06-04.csv").exists())

    def test_narrative_identity_renames_from_evidence_not_stale_categories(self) -> None:
        with TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "identity_fixture.csv"
            _write_narrative_identity_fixture(fixture)
            args = Namespace(
                input_csv=str(fixture),
                output_json="",
                debug_csv="",
                max_quality_records=10,
                min_score=6.0,
                cluster_threshold=0.50,
                allow_model_download=False,
                model=DEFAULT_MODEL,
                top_n=10,
                max_records=0,
            )
            output, _ = build_output(args)

        identities = output["narrative_identity"]["identities"]
        titles = {identity["display_title"] for identity in identities}
        joined_titles = " ".join(titles).lower()
        self.assertNotIn("iran", joined_titles)
        self.assertNotIn("colombia", joined_titles)
        self.assertNotIn("public health", joined_titles)
        self.assertTrue(any(identity["identity_category"] == "Consumer Economy / Monetary Policy" for identity in identities))
        self.assertTrue(any(identity["identity_category"] == "Legal / Judicial Conflict" for identity in identities))
        for identity in identities:
            self.assertTrue(identity["title_validation_passed"], identity)

    def test_ukraine_russia_identity_rescues_low_confidence_diplomacy_records(self) -> None:
        with TemporaryDirectory() as temp_dir:
            fixture = Path(temp_dir) / "assembly_fixture.csv"
            _write_narrative_assembly_fixture(fixture)
            args = Namespace(
                input_csv=str(fixture),
                output_json="",
                debug_csv="",
                max_quality_records=10,
                min_score=6.0,
                cluster_threshold=0.50,
                allow_model_download=False,
                model=DEFAULT_MODEL,
                top_n=10,
                max_records=0,
            )
            output, _ = build_output(args)

        ukraine_candidates = [
            identity
            for identity in output["narrative_identity"]["identities"]
            if "ukraine" in identity["display_title"].lower() and "russia" in identity["display_title"].lower()
        ]
        self.assertTrue(ukraine_candidates)
        self.assertIn(ukraine_candidates[0]["identity_confidence"], {"High", "Moderate"})
        rescues = output["narrative_identity"]["identity_rescues"]
        self.assertTrue(any("Ukraine" in rescue["article_title"] for rescue in rescues))



    def test_openai_ipo_validates_as_technology(self) -> None:
        result = validate_category(
            "OpenAI plans an IPO as investors assess artificial intelligence model infrastructure, market demand, and technology regulation.",
            entities=[{"text": "OpenAI", "type": "COMPANY"}],
        )
        self.assertEqual(result.label, "Technology / AI Regulation")
        self.assertGreaterEqual(result.confidence, 70.0)
        self.assertTrue(result.validated)


if __name__ == "__main__":
    unittest.main()
