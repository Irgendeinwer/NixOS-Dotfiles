#!/usr/bin/env python3
"""Export Lyricsfile YAML sidecars from LRCGET's SQLite database."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import os
import sqlite3
import sys
import tempfile
import time
from contextlib import contextmanager, nullcontext
from pathlib import Path
from typing import Any, Iterator

import yaml

YAML_LOADER = getattr(yaml, "CSafeLoader", yaml.SafeLoader)
STATE_VERSION = 1
LOCK_TIMEOUT_SEC = 15.0
SQLITE_TIMEOUT_SEC = 15.0
CONTENT_COL_CANDIDATES = ("content", "lyricsfile", "yaml")


def _xdg_dir(env_var: str, fallback_rel: str) -> Path:
    raw = os.environ.get(env_var)
    if raw:
        candidate = Path(raw)
        if candidate.is_absolute():
            return candidate
    return Path.home() / fallback_rel


def default_db_path() -> Path:
    return _xdg_dir("XDG_DATA_HOME", ".local/share") / "net.lrclib.lrcget" / "db.sqlite3"


def default_state_path() -> Path:
    return _xdg_dir("XDG_STATE_HOME", ".local/state") / "lrcget-export-yaml" / "state.json"


def default_lock_path(state_path: Path) -> Path:
    raw_runtime = os.environ.get("XDG_RUNTIME_DIR")
    if raw_runtime:
        runtime_dir = Path(raw_runtime)
        if runtime_dir.is_absolute() and runtime_dir.is_dir():
            return runtime_dir / "lrcget-export-yaml.lock"
    return state_path.parent / ".lrcget-export-yaml.lock"


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    p = argparse.ArgumentParser(
        description="Export Lyricsfile YAML sidecars from LRCGET db.sqlite3"
    )
    p.add_argument(
        "--db",
        type=Path,
        default=default_db_path(),
        help="Path to LRCGET db.sqlite3 (default: $XDG_DATA_HOME/net.lrclib.lrcget/db.sqlite3)",
    )
    p.add_argument(
        "--all",
        action="store_true",
        help="Export sidecars even if track only has line-synced/plain lyrics",
    )
    mode = p.add_mutually_exclusive_group()
    mode.add_argument(
        "--overwrite",
        action="store_true",
        help="Overwrite existing sidecar files if content changed",
    )
    mode.add_argument(
        "--update-managed",
        action="store_true",
        help="Update existing sidecars only when they still match the last exported hash",
    )
    p.add_argument(
        "--state-file",
        type=Path,
        default=default_state_path(),
        help="State file tracking exported hashes for --update-managed",
    )
    p.add_argument(
        "--suffix",
        default=".yaml",
        help="Sidecar filename suffix (default: .yaml; e.g. .lyricsfile.yaml)",
    )
    p.add_argument(
        "--map-prefix",
        action="append",
        default=[],
        metavar="OLD=NEW",
        help="Remap stored file_path prefix before writing (repeatable; first match wins)",
    )
    p.add_argument(
        "--dry-run",
        action="store_true",
        help="Show actions without writing files or state",
    )
    verbosity = p.add_mutually_exclusive_group()
    verbosity.add_argument(
        "-v",
        "--verbose",
        action="store_true",
        help="Also print skipped no_words and unchanged files",
    )
    verbosity.add_argument(
        "-q",
        "--quiet",
        action="store_true",
        help="Suppress non-error skip lines and no-op summary output",
    )
    return p.parse_args(argv)


def validate_suffix(suffix: str) -> bool:
    if (
        not suffix.startswith(".")
        or len(suffix) < 2
        or "/" in suffix
        or "\\" in suffix
        or "\0" in suffix
    ):
        return False
    return all(part for part in suffix[1:].split("."))


def parse_map_prefixes(raw_items: list[str]) -> list[tuple[str, str]]:
    mappings: list[tuple[str, str]] = []
    for item in raw_items:
        if "=" not in item:
            raise ValueError(f"--map-prefix must be OLD=NEW (got {item!r})")
        old_prefix, new_prefix = item.split("=", 1)
        if not old_prefix:
            raise ValueError(f"--map-prefix OLD must not be empty (got {item!r})")
        mappings.append((old_prefix, new_prefix))
    return mappings


def remap_path(file_path: str, mappings: list[tuple[str, str]]) -> str:
    for old_prefix, new_prefix in mappings:
        old_norm = old_prefix.rstrip("/")
        if not old_norm:
            if file_path.startswith("/"):
                return new_prefix.rstrip("/") + file_path
        elif file_path == old_norm or file_path.startswith(old_norm + "/"):
            return (new_prefix.rstrip("/") + file_path[len(old_norm) :]) or "/"
    return file_path


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def atomic_write_bytes(target: Path, content: bytes, mode: int = 0o644) -> None:
    fd, tmp_name = tempfile.mkstemp(
        prefix=f".{target.name}.",
        suffix=".tmp",
        dir=target.parent,
    )
    tmp_path = Path(tmp_name)
    file_obj = None
    try:
        file_obj = os.fdopen(fd, "wb")
    except BaseException:
        os.close(fd)
        tmp_path.unlink(missing_ok=True)
        raise
    try:
        with file_obj as fh:
            os.fchmod(fh.fileno(), mode)
            fh.write(content)
            fh.flush()
            os.fsync(fh.fileno())
        os.replace(tmp_path, target)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


@contextmanager
def acquire_lock(
    lock_path: Path, timeout_sec: float = LOCK_TIMEOUT_SEC
) -> Iterator[None]:
    lock_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    flags = os.O_CREAT | os.O_RDWR | os.O_CLOEXEC | getattr(os, "O_NOFOLLOW", 0)
    fd = os.open(str(lock_path), flags, 0o600)
    try:
        deadline = time.monotonic() + timeout_sec
        while True:
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise RuntimeError(
                        f"Timed out waiting for export lock: {lock_path}"
                    ) from None
                time.sleep(0.05)
        try:
            yield
        finally:
            fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def load_state(state_path: Path) -> dict[str, str]:
    if state_path.is_symlink() or (state_path.exists() and not state_path.is_file()):
        raise RuntimeError(f"State file is not a regular file: {state_path}")
    if not state_path.exists():
        return {}
    try:
        raw = json.loads(state_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        print(
            f"warning: ignoring unreadable state file {state_path}: {exc}",
            file=sys.stderr,
        )
        return {}
    if (
        not isinstance(raw, dict)
        or raw.get("version") != STATE_VERSION
        or not isinstance(raw.get("files"), dict)
    ):
        print(
            f"warning: ignoring unrecognized state schema in {state_path}",
            file=sys.stderr,
        )
        return {}
    return {
        k: v
        for k, v in raw["files"].items()
        if isinstance(k, str) and isinstance(v, str)
    }


def save_state(state_path: Path, files: dict[str, str]) -> None:
    state_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    payload = {
        "version": STATE_VERSION,
        "files": dict(sorted(files.items())),
    }
    encoded = (json.dumps(payload, indent=2, ensure_ascii=False) + "\n").encode(
        "utf-8"
    )
    atomic_write_bytes(state_path, encoded, mode=0o600)


def quote_ident(name: str) -> str:
    return '"' + name.replace('"', '""') + '"'


def fetch_rows(conn: sqlite3.Connection) -> list[tuple[str, str]]:
    tables = {
        row[0]
        for row in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")
    }
    if "tracks" not in tables:
        raise RuntimeError(f"Missing 'tracks' table; tables={sorted(tables)}")
    track_cols = {row[1] for row in conn.execute("PRAGMA table_info(tracks)")}

    if "lyricsfiles" in tables:
        lf_cols = {row[1] for row in conn.execute("PRAGMA table_info(lyricsfiles)")}
        content_col = next(
            (c for c in CONTENT_COL_CANDIDATES if c in lf_cols),
            None,
        )
        if not {"id", "file_path"}.issubset(track_cols) or not (
            {"id", "track_id"}.issubset(lf_cols) and content_col
        ):
            raise RuntimeError(
                f"Unexpected schema: tracks={sorted(track_cols)}, "
                f"lyricsfiles={sorted(lf_cols)}"
            )
        col_sql = quote_ident(content_col)
        return conn.execute(
            f"SELECT t.file_path, l.{col_sql} "
            "FROM lyricsfiles l "
            "JOIN tracks t ON t.id = l.track_id "
            "WHERE l.id IN ("
            "  SELECT MAX(id) FROM lyricsfiles "
            "  WHERE track_id IS NOT NULL "
            f"    AND {col_sql} IS NOT NULL "
            f"    AND trim({col_sql}) != '' "
            "  GROUP BY track_id"
            ") "
            "  AND t.file_path IS NOT NULL "
            "  AND trim(t.file_path) != '' "
            "ORDER BY t.file_path"
        ).fetchall()

    if {"file_path", "lyricsfile"}.issubset(track_cols):
        return conn.execute(
            "SELECT file_path, lyricsfile FROM tracks "
            "WHERE file_path IS NOT NULL AND trim(file_path) != '' "
            "  AND lyricsfile IS NOT NULL AND trim(lyricsfile) != '' "
            "ORDER BY file_path"
        ).fetchall()

    raise RuntimeError(
        f"Could not locate lyrics column; tables={sorted(tables)}, "
        f"tracks={sorted(track_cols)}"
    )


def normalize_yaml_text(raw_yaml: str) -> str:
    return (
        raw_yaml.lstrip("\ufeff")
        .replace("\r\n", "\n")
        .replace("\r", "\n")
        .rstrip("\n")
    )


def has_word_timings(doc: dict[str, Any]) -> bool:
    lines = doc.get("lines")
    if not isinstance(lines, list):
        return False
    for line in lines:
        if not isinstance(line, dict):
            continue
        words = line.get("words")
        if not isinstance(words, list):
            continue
        if any(
            isinstance(word, dict)
            and isinstance(word.get("start_ms"), (int, float))
            and not isinstance(word.get("start_ms"), bool)
            for word in words
        ):
            return True
    return False


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if not validate_suffix(args.suffix):
        print(
            "--suffix must start with '.', contain no path separators, and have no empty segments",
            file=sys.stderr,
        )
        return 1

    try:
        mappings = parse_map_prefixes(args.map_prefix)
    except ValueError as exc:
        print(exc, file=sys.stderr)
        return 1

    db_path = args.db.expanduser().resolve()
    if not db_path.is_file():
        print(f"Database not found: {db_path}", file=sys.stderr)
        return 1

    update_mode = (
        "overwrite"
        if args.overwrite
        else ("managed" if args.update_managed else "skip")
    )
    use_state = update_mode in ("overwrite", "managed")
    state_path = args.state_file.expanduser()
    lock_ctx = (
        nullcontext()
        if args.dry_run
        else acquire_lock(default_lock_path(state_path))
    )

    written = 0
    skipped_no_words = 0
    skipped_unchanged = 0
    skipped_exists = 0
    skipped_modified = 0
    skipped_missing = 0
    skipped_collision = 0
    errors = 0

    try:
        with lock_ctx:
            initial_state = load_state(state_path) if use_state else {}
            state_files = dict(initial_state)

            db_uri = f"{db_path.as_uri()}?mode=ro"
            conn = sqlite3.connect(db_uri, uri=True, timeout=SQLITE_TIMEOUT_SEC)
            try:
                conn.execute("PRAGMA busy_timeout = 10000;")
                conn.execute("PRAGMA query_only = ON;")
                rows = fetch_rows(conn)
            finally:
                conn.close()

            seen_targets: dict[Path, str] = {}

            for orig_path, raw_yaml in rows:
                if not isinstance(orig_path, str) or not isinstance(raw_yaml, str):
                    errors += 1
                    continue

                normalized = normalize_yaml_text(raw_yaml)
                if not normalized.strip():
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    skipped_no_words += 1
                    continue

                if not args.all and "words" not in normalized:
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    skipped_no_words += 1
                    continue

                try:
                    doc: Any = yaml.load(normalized, Loader=YAML_LOADER)
                except yaml.YAMLError as exc:
                    print(f"YAML parse error for {orig_path}: {exc}", file=sys.stderr)
                    errors += 1
                    continue

                if not isinstance(doc, dict):
                    print(
                        f"Invalid Lyricsfile document (expected mapping): {orig_path}",
                        file=sys.stderr,
                    )
                    errors += 1
                    continue

                if not args.all and not has_word_timings(doc):
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    skipped_no_words += 1
                    continue

                mapped_path = remap_path(orig_path, mappings)
                audio_path = Path(mapped_path)
                if not audio_path.is_file():
                    if not args.quiet:
                        print(f"[SKIP missing] {audio_path}")
                    skipped_missing += 1
                    continue

                yaml_path = audio_path.with_suffix(args.suffix)
                if yaml_path.is_symlink() or (
                    yaml_path.exists() and not yaml_path.is_file()
                ):
                    print(f"[SKIP non-regular] {yaml_path}", file=sys.stderr)
                    errors += 1
                    continue

                canonical_target = yaml_path.parent.resolve() / yaml_path.name
                prior = seen_targets.get(canonical_target)
                if prior is not None:
                    print(
                        f"[SKIP collision] {yaml_path} (already targeted by {prior})",
                        file=sys.stderr,
                    )
                    skipped_collision += 1
                    continue
                seen_targets[canonical_target] = mapped_path

                content_bytes = (normalized + "\n").encode("utf-8")
                content_sha = sha256_bytes(content_bytes)
                state_key = str(canonical_target)

                if yaml_path.exists():
                    try:
                        existing_bytes = yaml_path.read_bytes()
                    except OSError as exc:
                        print(
                            f"Read error for {yaml_path}: {exc}",
                            file=sys.stderr,
                        )
                        errors += 1
                        continue

                    existing_sha = sha256_bytes(existing_bytes)
                    if existing_sha == content_sha:
                        if use_state:
                            state_files[state_key] = content_sha
                        if args.verbose:
                            print(f"[SKIP unchanged] {yaml_path}")
                        skipped_unchanged += 1
                        continue

                    if update_mode == "skip":
                        if not args.quiet:
                            print(f"[SKIP exists] {yaml_path}")
                        skipped_exists += 1
                        continue

                    if update_mode == "managed":
                        prev_sha = state_files.get(state_key)
                        if prev_sha is None or existing_sha != prev_sha:
                            if not args.quiet:
                                print(f"[SKIP modified] {yaml_path}")
                            skipped_modified += 1
                            continue

                action = "WOULD WRITE" if args.dry_run else "WRITE"
                print(f"[{action}] {yaml_path}")
                if not args.dry_run:
                    try:
                        atomic_write_bytes(yaml_path, content_bytes, mode=0o644)
                    except OSError as exc:
                        print(
                            f"Write error for {yaml_path}: {exc}",
                            file=sys.stderr,
                        )
                        errors += 1
                        continue
                    if use_state:
                        state_files[state_key] = content_sha
                written += 1

            if use_state and not args.dry_run and state_files != initial_state:
                save_state(state_path, state_files)
    except (RuntimeError, OSError, sqlite3.Error) as exc:
        print(exc, file=sys.stderr)
        return 1

    if not args.quiet or written or errors:
        print(
            f"Done: written={written}, skipped_no_words={skipped_no_words}, "
            f"skipped_unchanged={skipped_unchanged}, skipped_exists={skipped_exists}, "
            f"skipped_modified={skipped_modified}, skipped_missing={skipped_missing}, "
            f"skipped_collision={skipped_collision}, errors={errors}"
        )
    return 1 if errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
