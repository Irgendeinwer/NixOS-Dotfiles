"""Module entrypoint for `python3 -B -m plan`."""

from __future__ import annotations

from .cli import main

if __name__ == "__main__":
    raise SystemExit(main())
