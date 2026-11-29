#!/usr/bin/env python3
"""Check the theme assets supplied with the public Swift package."""
from pathlib import Path

resources = Path(__file__).resolve().parents[1] / "FlightDayCore/Sources/FlightDayUI/Resources"
for name in ("on-this-day.json", "quindar.caf", "quindar.m4a", "Quindar-LICENSE.md"):
    if not (resources / name).is_file():
        raise SystemExit(f"Missing bundled theme asset: {name}")
