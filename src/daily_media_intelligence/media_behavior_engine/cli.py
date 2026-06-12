"""Command line interface for historical media behavior analysis."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
from typing import Any

from .io import load_records
from .metrics import (
    baseline_export,
    comparison_markdown,
    compare_today_to_baseline,
    coverage_intensity,
    ensure_dir,
    entity_sentiment_profiles,
    historical_framing_baselines,
    methodology_text,
    omission_patterns,
    research_orientation,
    source_emphasis_profiles,
    source_similarity_matrix,
    story_selection_patterns,
    summary_markdown,
    write_csv,
    write_json,
)


# CLI helpers normalize PowerShell-friendly true/false strings and small output files.
def parse_bool(value: str | bool | None) -> bool:
    if isinstance(value, bool):
        return value
    if value is None:
        return False
    return str(value).strip().lower() in {"1", "true", "yes", "y", "on"}


def read_json(path: str | Path) -> Any:
    with Path(path).open("r", encoding="utf-8-sig") as handle:
        return json.load(handle)


def write_text(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8")


# Optional dashboard gives a quick visual summary of historical source behavior profiles.
def render_dashboard(profiles: dict[str, Any], output_path: Path) -> None:
    rows = []
    for source, profile in sorted(profiles.items()):
        dominant = ", ".join(profile.get("dominant_frames", [])[:3]) or "Unclassified"
        rows.append(
            "<tr>"
            f"<td>{source}</td>"
            f"<td>{profile.get('source_group', 'other')}</td>"
            f"<td>{dominant}</td>"
            f"<td>{profile.get('article_count', 0)}</td>"
            f"<td>{profile.get('weighted_article_count', 0)}</td>"
            "</tr>"
        )
    html = """<!doctype html>
<html>
<head>
  <meta charset="utf-8">
  <title>Media Behavior Dashboard</title>
  <style>
    body { font-family: Arial, sans-serif; margin: 32px; color: #202124; }
    table { border-collapse: collapse; width: 100%; }
    th, td { border-bottom: 1px solid #ddd; padding: 8px; text-align: left; }
    th { background: #f4f6f8; }
  </style>
</head>
<body>
  <h1>Media Behavior Dashboard</h1>
  <p>Observed source behavior in the available archive. These metrics do not prove motive or ideology.</p>
  <table>
    <thead><tr><th>Source</th><th>Group</th><th>Dominant Frames</th><th>Records</th><th>Weighted Records</th></tr></thead>
    <tbody>
      {rows}
    </tbody>
  </table>
</body>
</html>
""".format(rows="\n      ".join(rows))
    write_text(output_path, html)


# CLI arguments support archive analysis, explicit files, optional research output, and daily comparison mode.
def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        prog="media-behavior-engine",
        description="Analyze historical source behavior patterns from Daily Media Intelligence archives.",
    )
    parser.add_argument("--input-dir", default="NewsArchive", help="Directory containing archived CSV/JSON records")
    parser.add_argument("--input-files", nargs="*", default=[], help="Specific CSV/JSON files to include")
    parser.add_argument("--lookback-days", type=int, default=90, help="Historical lookback window")
    parser.add_argument("--output-dir", default="behavior_output", help="Directory for behavior outputs")
    parser.add_argument("--min-entity-mentions", type=int, default=10, help="Minimum mentions for entity sentiment output")
    parser.add_argument(
        "--min-story-source-groups",
        type=int,
        default=3,
        help="Minimum source groups before underrepresentation analysis is emitted",
    )
    parser.add_argument(
        "--include-research-orientation",
        nargs="?",
        const="true",
        default="false",
        help="Write experimental orientation-index output",
    )
    parser.add_argument("--today-json", default="", help="Structured daily JSON to compare against a baseline")
    parser.add_argument("--baseline-json", default="", help="Existing daily_report_baseline_export.json")
    parser.add_argument(
        "--compare-today",
        nargs="?",
        const="true",
        default="false",
        help="Compare today's structured JSON against the generated or supplied baseline",
    )
    parser.add_argument(
        "--write-dashboard",
        nargs="?",
        const="true",
        default="false",
        help="Write optional media_behavior_dashboard.html",
    )
    args = parser.parse_args(argv)
    args.include_research_orientation = parse_bool(args.include_research_orientation)
    args.compare_today = parse_bool(args.compare_today)
    args.write_dashboard = parse_bool(args.write_dashboard)
    return args


# Output builder computes all historical behavior artifacts from the loaded archive records.
def build_outputs(args: argparse.Namespace) -> dict[str, Path]:
    output_dir = Path(args.output_dir)
    ensure_dir(output_dir)

    records = load_records(args.input_dir, args.input_files, args.lookback_days)
    if not records and not args.compare_today:
        raise SystemExit(
            "No historical records were loaded. Provide --input-dir or --input-files, "
            "or use --compare-today with --today-json and --baseline-json."
        )

    written: dict[str, Path] = {}
    baseline_data: dict[str, Any] | None = None

    if records:
        profiles, profile_rows = source_emphasis_profiles(records)
        story_patterns = story_selection_patterns(records)
        coverage_rows = coverage_intensity(records)
        omission_rows = omission_patterns(records, args.min_story_source_groups)
        entity_sentiment = entity_sentiment_profiles(records, args.min_entity_mentions)
        similarity_rows = source_similarity_matrix(records)
        baselines = historical_framing_baselines(records, args.lookback_days)
        baseline_data = baseline_export(baselines, similarity_rows, entity_sentiment, args.lookback_days)

        write_json(output_dir / "source_emphasis_profiles.json", profiles)
        written["source_emphasis_profiles_json"] = output_dir / "source_emphasis_profiles.json"
        write_csv(
            output_dir / "source_emphasis_profiles.csv",
            profile_rows,
            ["source", "frame", "percentage", "article_count", "weighted_score"],
        )
        written["source_emphasis_profiles_csv"] = output_dir / "source_emphasis_profiles.csv"
        write_json(output_dir / "story_selection_patterns.json", story_patterns)
        written["story_selection_patterns"] = output_dir / "story_selection_patterns.json"
        write_csv(
            output_dir / "coverage_intensity.csv",
            coverage_rows,
            ["source", "topic", "article_count", "weighted_count", "avg_relevance", "total_words", "coverage_share"],
        )
        written["coverage_intensity"] = output_dir / "coverage_intensity.csv"
        write_json(output_dir / "omission_patterns.json", omission_rows)
        written["omission_patterns"] = output_dir / "omission_patterns.json"
        write_json(output_dir / "entity_sentiment_profiles.json", entity_sentiment)
        written["entity_sentiment_profiles"] = output_dir / "entity_sentiment_profiles.json"
        write_csv(
            output_dir / "source_similarity_matrix.csv",
            similarity_rows,
            [
                "source_a",
                "source_b",
                "similarity_score",
                "articles_a",
                "articles_b",
                "shared_topics",
                "shared_entities",
                "archive_days",
                "similarity_confidence",
                "sample_size_note",
            ],
        )
        written["source_similarity_matrix"] = output_dir / "source_similarity_matrix.csv"
        write_json(output_dir / "historical_framing_baselines.json", baselines)
        written["historical_framing_baselines"] = output_dir / "historical_framing_baselines.json"
        write_json(output_dir / "daily_report_baseline_export.json", baseline_data)
        written["daily_report_baseline_export"] = output_dir / "daily_report_baseline_export.json"
        write_text(output_dir / "media_behavior_summary.md", summary_markdown(records, profiles, omission_rows, args.lookback_days))
        written["media_behavior_summary"] = output_dir / "media_behavior_summary.md"

        if args.include_research_orientation:
            write_json(output_dir / "political_orientation_research.json", research_orientation(records))
            written["political_orientation_research"] = output_dir / "political_orientation_research.json"

        if args.write_dashboard:
            render_dashboard(profiles, output_dir / "media_behavior_dashboard.html")
            written["media_behavior_dashboard"] = output_dir / "media_behavior_dashboard.html"

    write_text(output_dir / "methodology.md", methodology_text())
    written["methodology"] = output_dir / "methodology.md"

    if args.compare_today:
        if not args.today_json:
            raise SystemExit("--compare-today requires --today-json")
        if args.baseline_json:
            baseline_data = read_json(args.baseline_json)
        if baseline_data is None:
            raise SystemExit("--compare-today requires --baseline-json when no historical baseline was generated")
        today_data = read_json(args.today_json)
        comparison = compare_today_to_baseline(today_data, baseline_data)
        write_json(output_dir / "daily_behavior_comparison.json", comparison)
        written["daily_behavior_comparison"] = output_dir / "daily_behavior_comparison.json"
        write_text(output_dir / "historical_source_behavior_comparison.md", comparison_markdown(comparison))
        written["historical_source_behavior_comparison"] = output_dir / "historical_source_behavior_comparison.md"

    return written


# Entry point used by the pyproject script: uv run media-behavior-engine.
def main(argv: list[str] | None = None) -> None:
    args = parse_args(argv)
    written = build_outputs(args)
    print("Media behavior engine complete.")
    print(f"Output directory: {Path(args.output_dir).resolve()}")
    print(f"Files written: {len(written)}")


if __name__ == "__main__":
    main()
