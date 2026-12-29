#!/usr/bin/env python3
"""Export Lyricsfile YAML sidecars from LRCGET's SQLite database."""

from __future__ import annotations

import argparse
import fcntl
import hashlib
import json
import math
import os
import sqlite3
import stat
import sys
import tempfile
import time
from contextlib import contextmanager, nullcontext
from pathlib import Path
from typing import Any, Iterator

import yaml

YAML_LOADER = getattr(yaml, "CSafeLoader", yaml.SafeLoader)
STATE_VERSION = 2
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
        help="State file tracking exported hashes and incremental cache metadata",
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
        "--recheck-sec",
        type=float,
        default=0.0,
        help="If the DB changes during a pass, wait this many seconds and run one catch-up pass",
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


def file_sig(path: Path) -> tuple[int, int, int] | None:
    try:
        st = path.stat()
    except OSError:
        return None
    return (st.st_size, st.st_mtime_ns, st.st_ctime_ns)


def db_snapshot(
    db_path: Path,
) -> tuple[tuple[int, int, int] | None, tuple[int, int, int] | None]:
    return (file_sig(db_path), file_sig(Path(f"{db_path}-wal")))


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


def _valid_parsed_entry(val: Any) -> bool:
    if not isinstance(val, list) or len(val) not in (2, 3):
        return False
    if not isinstance(val[0], str) or val[1] not in (0, 1) or isinstance(val[1], bool):
        return False
    if val[1] == 1 and len(val) != 3:
        return False
    if len(val) == 3 and not isinstance(val[2], str):
        return False
    return True


def _valid_stat_entry(val: Any) -> bool:
    return (
        isinstance(val, list)
        and len(val) == 4
        and all(isinstance(v, int) and not isinstance(v, bool) for v in val[:3])
        and isinstance(val[3], str)
    )


def load_state(
    state_path: Path,
) -> tuple[dict[str, str], dict[str, list[Any]], dict[str, list[Any]], bool]:
    """Load state.json (migrating v1 to v2 in memory)."""
    if state_path.is_symlink() or (state_path.exists() and not state_path.is_file()):
        raise RuntimeError(f"State file is not a regular file: {state_path}")
    if not state_path.exists():
        return {}, {}, {}, False
    try:
        raw = json.loads(state_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        print(
            f"warning: ignoring unreadable state file {state_path}: {exc}",
            file=sys.stderr,
        )
        return {}, {}, {}, False
    if (
        not isinstance(raw, dict)
        or raw.get("version") not in (1, STATE_VERSION)
        or not isinstance(raw.get("files"), dict)
    ):
        print(
            f"warning: ignoring unrecognized state schema in {state_path}",
            file=sys.stderr,
        )
        return {}, {}, {}, False

    files = {
        k: v
        for k, v in raw["files"].items()
        if isinstance(k, str) and isinstance(v, str)
    }
    if raw.get("version") == 1:
        return files, {}, {}, True

    raw_parsed = raw.get("parsed", {})
    raw_stats = raw.get("stats", {})
    parsed = (
        {
            k: v
            for k, v in raw_parsed.items()
            if isinstance(k, str) and _valid_parsed_entry(v)
        }
        if isinstance(raw_parsed, dict)
        else {}
    )
    stats = (
        {
            k: v
            for k, v in raw_stats.items()
            if isinstance(k, str) and _valid_stat_entry(v)
        }
        if isinstance(raw_stats, dict)
        else {}
    )
    return files, parsed, stats, False


def save_state(
    state_path: Path,
    files: dict[str, str],
    parsed: dict[str, list[Any]],
    stats: dict[str, list[Any]],
) -> None:
    state_path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    payload = {
        "version": STATE_VERSION,
        "files": dict(sorted(files.items())),
        "parsed": dict(sorted(parsed.items())),
        "stats": dict(sorted(stats.items())),
    }
    encoded = (
        json.dumps(payload, ensure_ascii=False, separators=(",", ":")) + "\n"
    ).encode("utf-8")
    atomic_write_bytes(state_path, encoded, mode=0o600)


def quote_ident(name: str) -> str:
    return '"' + name.replace('"', '""') + '"'


def iter_rows(conn: sqlite3.Connection) -> Iterator[tuple[Any, Any]]:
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
        cursor = conn.execute(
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
        )
        yield from cursor
        return

    if {"file_path", "lyricsfile"}.issubset(track_cols):
        cursor = conn.execute(
            "SELECT file_path, lyricsfile FROM tracks "
            "WHERE file_path IS NOT NULL AND trim(file_path) != '' "
            "  AND lyricsfile IS NOT NULL AND trim(lyricsfile) != '' "
            "ORDER BY file_path"
        )
        yield from cursor
        return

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


def _run_pass(
    *,
    db_path: Path,
    args: argparse.Namespace,
    mappings: list[tuple[str, str]],
    update_mode: str,
    use_state: bool,
    state_files: dict[str, str],
    parsed_cache: dict[str, list[Any]],
    stats_cache: dict[str, list[Any]],
) -> tuple[dict[str, int], dict[str, list[Any]], dict[str, list[Any]]]:
    counts = {
        "written": 0,
        "skipped_no_words": 0,
        "skipped_unchanged": 0,
        "skipped_exists": 0,
        "skipped_modified": 0,
        "skipped_missing": 0,
        "skipped_collision": 0,
        "errors": 0,
    }
    new_parsed: dict[str, list[Any]] = {}
    new_stats: dict[str, list[Any]] = {}
    seen_targets: dict[Path, str] = {}
    resolved_parents: dict[Path, Path] = {}

    db_uri = f"{db_path.as_uri()}?mode=ro"
    conn = sqlite3.connect(db_uri, uri=True, timeout=SQLITE_TIMEOUT_SEC)
    try:
        conn.execute("PRAGMA busy_timeout = 10000;")
        conn.execute("PRAGMA query_only = ON;")

        for orig_path, raw_yaml in iter_rows(conn):
            if not isinstance(orig_path, str) or not isinstance(raw_yaml, str):
                counts["errors"] += 1
                continue

            raw_sha = sha256_bytes(raw_yaml.encode("utf-8"))
            cached = parsed_cache.get(orig_path)
            content_bytes: bytes | None = None
            content_sha: str | None = None
            cache_hit = False

            if cached is not None and cached[0] == raw_sha:
                if not args.all and cached[1] == 0:
                    new_parsed[orig_path] = cached
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    counts["skipped_no_words"] += 1
                    continue
                if len(cached) == 3:
                    content_sha = cached[2]
                    new_parsed[orig_path] = cached
                    cache_hit = True

            if not cache_hit:
                normalized = normalize_yaml_text(raw_yaml)
                if not normalized.strip():
                    new_parsed[orig_path] = [raw_sha, 0]
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    counts["skipped_no_words"] += 1
                    continue

                if not args.all and "words" not in normalized:
                    new_parsed[orig_path] = [raw_sha, 0]
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    counts["skipped_no_words"] += 1
                    continue

                try:
                    doc: Any = yaml.load(normalized, Loader=YAML_LOADER)
                except yaml.YAMLError as exc:
                    print(f"YAML parse error for {orig_path}: {exc}", file=sys.stderr)
                    counts["errors"] += 1
                    continue

                if not isinstance(doc, dict):
                    print(
                        f"Invalid Lyricsfile document (expected mapping): {orig_path}",
                        file=sys.stderr,
                    )
                    counts["errors"] += 1
                    continue

                words_ok = has_word_timings(doc)
                if not args.all and not words_ok:
                    new_parsed[orig_path] = [raw_sha, 0]
                    if args.verbose:
                        print(f"[SKIP no_words] {orig_path}")
                    counts["skipped_no_words"] += 1
                    continue

                content_bytes = (normalized + "\n").encode("utf-8")
                content_sha = sha256_bytes(content_bytes)
                new_parsed[orig_path] = [raw_sha, 1 if words_ok else 0, content_sha]

            assert content_sha is not None
            mapped_path = remap_path(orig_path, mappings)
            audio_path = Path(mapped_path)
            if not audio_path.is_file():
                if not args.quiet:
                    print(f"[SKIP missing] {audio_path}")
                counts["skipped_missing"] += 1
                continue

            yaml_path = audio_path.with_suffix(args.suffix)
            parent = yaml_path.parent
            canon_parent = resolved_parents.get(parent)
            if canon_parent is None:
                canon_parent = parent.resolve()
                resolved_parents[parent] = canon_parent
            canonical_target = canon_parent / yaml_path.name
            prior = seen_targets.get(canonical_target)
            if prior is not None:
                print(
                    f"[SKIP collision] {yaml_path} (already targeted by {prior})",
                    file=sys.stderr,
                )
                counts["skipped_collision"] += 1
                continue

            try:
                existing_st: os.stat_result | None = yaml_path.lstat()
            except FileNotFoundError:
                existing_st = None
            except OSError as exc:
                print(f"Stat error for {yaml_path}: {exc}", file=sys.stderr)
                counts["errors"] += 1
                continue

            if existing_st is not None and not stat.S_ISREG(existing_st.st_mode):
                print(f"[SKIP non-regular] {yaml_path}", file=sys.stderr)
                counts["errors"] += 1
                continue

            seen_targets[canonical_target] = mapped_path
            state_key = str(canonical_target)

            if existing_st is not None:
                stat_entry = stats_cache.get(state_key)
                stat_matches = (
                    stat_entry is not None
                    and stat_entry[0] == existing_st.st_size
                    and stat_entry[1] == existing_st.st_mtime_ns
                    and stat_entry[2] == existing_st.st_ctime_ns
                )

                if stat_matches and stat_entry is not None:
                    cached_disk_sha = stat_entry[3]
                    new_stats[state_key] = stat_entry
                    if cached_disk_sha == content_sha:
                        if use_state:
                            state_files[state_key] = content_sha
                        if args.verbose:
                            print(f"[SKIP unchanged] {yaml_path}")
                        counts["skipped_unchanged"] += 1
                        continue
                    if update_mode == "skip":
                        if not args.quiet:
                            print(f"[SKIP exists] {yaml_path}")
                        counts["skipped_exists"] += 1
                        continue
                    if update_mode == "managed":
                        prev_sha = state_files.get(state_key)
                        if prev_sha is None or cached_disk_sha != prev_sha:
                            if not args.quiet:
                                print(f"[SKIP modified] {yaml_path}")
                            counts["skipped_modified"] += 1
                            continue

                try:
                    existing_bytes = yaml_path.read_bytes()
                except OSError as exc:
                    print(f"Read error for {yaml_path}: {exc}", file=sys.stderr)
                    counts["errors"] += 1
                    continue

                existing_sha = sha256_bytes(existing_bytes)
                new_stats[state_key] = [
                    existing_st.st_size,
                    existing_st.st_mtime_ns,
                    existing_st.st_ctime_ns,
                    existing_sha,
                ]
                if existing_sha == content_sha:
                    if use_state:
                        state_files[state_key] = content_sha
                    if args.verbose:
                        print(f"[SKIP unchanged] {yaml_path}")
                    counts["skipped_unchanged"] += 1
                    continue

                if update_mode == "skip":
                    if not args.quiet:
                        print(f"[SKIP exists] {yaml_path}")
                    counts["skipped_exists"] += 1
                    continue

                if update_mode == "managed":
                    prev_sha = state_files.get(state_key)
                    if prev_sha is None or existing_sha != prev_sha:
                        if not args.quiet:
                            print(f"[SKIP modified] {yaml_path}")
                        counts["skipped_modified"] += 1
                        continue

            if content_bytes is None:
                content_bytes = (normalize_yaml_text(raw_yaml) + "\n").encode("utf-8")

            action = "WOULD WRITE" if args.dry_run else "WRITE"
            print(f"[{action}] {yaml_path}")
            if not args.dry_run:
                try:
                    atomic_write_bytes(yaml_path, content_bytes, mode=0o644)
                    written_st = yaml_path.lstat()
                except OSError as exc:
                    print(f"Write error for {yaml_path}: {exc}", file=sys.stderr)
                    counts["errors"] += 1
                    continue
                if use_state:
                    state_files[state_key] = content_sha
                    new_stats[state_key] = [
                        written_st.st_size,
                        written_st.st_mtime_ns,
                        written_st.st_ctime_ns,
                        content_sha,
                    ]
            counts["written"] += 1
    finally:
        conn.close()

    return counts, new_parsed, new_stats


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    if not validate_suffix(args.suffix):
        print(
            "--suffix must start with '.', contain no path separators, and have no empty segments",
            file=sys.stderr,
        )
        return 1
    if not math.isfinite(args.recheck_sec) or args.recheck_sec < 0:
        print("--recheck-sec must be a non-negative finite number", file=sys.stderr)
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

    total_written = 0
    total_errors = 0
    last_counts: dict[str, int] = {}

    try:
        with lock_ctx:
            initial_files, initial_parsed, initial_stats, migrated = load_state(
                state_path
            )
            state_files = dict(initial_files)
            parsed_cache = dict(initial_parsed)
            stats_cache = dict(initial_stats)
            state_dirty = migrated

            max_passes = 2 if (not args.dry_run and args.recheck_sec > 0) else 1
            for pass_idx in range(max_passes):
                before_snap = db_snapshot(db_path)
                counts, new_parsed, new_stats = _run_pass(
                    db_path=db_path,
                    args=args,
                    mappings=mappings,
                    update_mode=update_mode,
                    use_state=use_state,
                    state_files=state_files,
                    parsed_cache=parsed_cache,
                    stats_cache=stats_cache,
                )
                total_written += counts["written"]
                total_errors += counts["errors"]
                last_counts = counts
                if (
                    new_parsed != parsed_cache
                    or new_stats != stats_cache
                    or state_files != initial_files
                ):
                    state_dirty = True
                parsed_cache = new_parsed
                stats_cache = new_stats

                if (
                    pass_idx + 1 < max_passes
                    and db_snapshot(db_path) != before_snap
                ):
                    time.sleep(args.recheck_sec)
                    continue
                break

            if use_state and not args.dry_run and state_dirty:
                save_state(state_path, state_files, parsed_cache, stats_cache)
    except (RuntimeError, OSError, sqlite3.Error) as exc:
        print(exc, file=sys.stderr)
        return 1

    if not args.quiet or total_written or total_errors:
        print(
            f"Done: written={total_written}, "
            f"skipped_no_words={last_counts['skipped_no_words']}, "
            f"skipped_unchanged={last_counts['skipped_unchanged']}, "
            f"skipped_exists={last_counts['skipped_exists']}, "
            f"skipped_modified={last_counts['skipped_modified']}, "
            f"skipped_missing={last_counts['skipped_missing']}, "
            f"skipped_collision={last_counts['skipped_collision']}, "
            f"errors={total_errors}"
        )
    return 1 if total_errors else 0


if __name__ == "__main__":
    raise SystemExit(main())
