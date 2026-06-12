"""Compatibility export for the behavior-engine methodology text.

Keeping the methodology entrypoint separate makes it easy for callers to write
or display the warning/methodology note without importing the full CLI.
"""

from __future__ import annotations

from .metrics import methodology_text

__all__ = ["methodology_text"]
