"""Compatibility exports for daily-to-baseline comparison helpers.

The actual implementation lives in metrics.py; this module keeps a small import
surface for callers that only need comparison output.
"""

from __future__ import annotations

from .metrics import compare_today_to_baseline, comparison_markdown

__all__ = ["compare_today_to_baseline", "comparison_markdown"]
