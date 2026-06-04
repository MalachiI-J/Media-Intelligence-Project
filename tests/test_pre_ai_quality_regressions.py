from __future__ import annotations

import unittest
from argparse import Namespace
from pathlib import Path

from daily_media_intelligence.clustering import DEFAULT_MODEL
from daily_media_intelligence.pre_ai_analyzer import build_output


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

    def test_no_junk_titles_in_used_records(self) -> None:
        used_titles = " ".join(record["title"].lower() for record in self.output["used_records"])
        for bad_term in ("arsenal", "mccartney", "cheese influencer", "jennifer jett"):
            with self.subTest(term=bad_term):
                self.assertNotIn(bad_term, used_titles)


if __name__ == "__main__":
    unittest.main()
