"""Local offline-first SQLite store."""

from __future__ import annotations

import datetime as dt
import os
import sqlite3
import uuid

from .config import PlanConfig, from_iso, to_utc_iso
from .ics import IcsEvent, build_ics_document, parse_ics_events
from .parser import ParsedCapture, parse_step_segment


SCHEMA_SQL = """
CREATE TABLE IF NOT EXISTS meta (
  key TEXT PRIMARY KEY,
  value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS projects (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS tasks (
  local_key TEXT PRIMARY KEY,
  remote_id INTEGER UNIQUE,
  parent_key TEXT,
  step_index INTEGER,
  project_id INTEGER,
  project_name TEXT NOT NULL DEFAULT 'Inbox',
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  priority INTEGER NOT NULL DEFAULT 0,
  estimate_min INTEGER,
  due_at TEXT,
  start_at TEXT,
  end_at TEXT,
  auto_slotted INTEGER NOT NULL DEFAULT 0,
  done INTEGER NOT NULL DEFAULT 0,
  snoozed_until TEXT,
  dirty_op TEXT,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS events (
  uid TEXT PRIMARY KEY,
  href TEXT,
  etag TEXT,
  summary TEXT NOT NULL,
  location TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL DEFAULT '',
  dtstart TEXT NOT NULL,
  dtend TEXT NOT NULL,
  all_day INTEGER NOT NULL DEFAULT 0,
  rrule TEXT NOT NULL DEFAULT '',
  exdates TEXT NOT NULL DEFAULT '',
  raw_ics TEXT NOT NULL DEFAULT '',
  dirty_op TEXT,
  updated_at TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS focus (
  singleton INTEGER PRIMARY KEY CHECK (singleton = 1),
  active INTEGER NOT NULL DEFAULT 0,
  task_key TEXT,
  title TEXT NOT NULL DEFAULT '',
  parent_title TEXT NOT NULL DEFAULT '',
  started_at TEXT,
  ends_at TEXT,
  duration_min INTEGER NOT NULL DEFAULT 25,
  dnd_owned INTEGER NOT NULL DEFAULT 0,
  completed_prompted INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE IF NOT EXISTS notified (
  dedup_key TEXT PRIMARY KEY,
  fired_at TEXT NOT NULL
);
"""



class PlanStore:
    SCHEMA_VERSION = 1

    def __init__(self, cfg: PlanConfig):
        self.cfg = cfg
        cfg.data_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        is_new = not cfg.db_path.exists()
        self.conn = sqlite3.connect(str(cfg.db_path), timeout=10.0)
        if is_new:
            os.chmod(cfg.db_path, 0o600)
        self.conn.row_factory = sqlite3.Row
        self.conn.execute("PRAGMA foreign_keys=ON;")
        user_ver = int(self.conn.execute("PRAGMA user_version").fetchone()[0])
        if user_ver < self.SCHEMA_VERSION:
            os.chmod(cfg.db_path, 0o600)
            self.conn.execute("PRAGMA journal_mode=WAL;")
            self.conn.executescript(SCHEMA_SQL)
            task_cols = {
                r["name"]
                for r in self.conn.execute("PRAGMA table_info(tasks)").fetchall()
            }
            if "auto_slotted" not in task_cols:
                self.conn.execute(
                    "ALTER TABLE tasks ADD COLUMN auto_slotted INTEGER NOT NULL DEFAULT 0"
                )
            self.conn.execute(
                "INSERT OR IGNORE INTO focus (singleton, active) VALUES (1, 0)"
            )
            self.conn.execute(f"PRAGMA user_version = {self.SCHEMA_VERSION}")
            self.conn.commit()

    def close(self) -> None:
        self.conn.close()

    def get_meta(self, key: str, default: str = "") -> str:
        row = self.conn.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        return str(row["value"]) if row else default

    def set_meta(self, key: str, value: str) -> None:
        self.conn.execute(
            "INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            (key, value),
        )
        self.conn.commit()

    def add_captured_task(self, cap: ParsedCapture, now: dt.datetime) -> str:
        stamp = to_utc_iso(now) or ""
        parent_key = f"t-{uuid.uuid4().hex[:12]}"
        self.conn.execute(
            """
            INSERT INTO tasks (
              local_key, parent_key, step_index, project_name, title, description,
              priority, estimate_min, due_at, start_at, end_at, done, dirty_op, updated_at
            ) VALUES (?, NULL, NULL, ?, ?, '', ?, ?, ?, ?, ?, 0, 'upsert', ?)
            """,
            (
                parent_key,
                cap.project,
                cap.title,
                cap.priority,
                cap.estimate_min,
                to_utc_iso(cap.due_at),
                to_utc_iso(cap.start_at),
                to_utc_iso(cap.end_at),
                stamp,
            ),
        )
        for idx, step in enumerate(cap.steps, start=1):
            step_key = f"t-{uuid.uuid4().hex[:12]}"
            self.conn.execute(
                """
                INSERT INTO tasks (
                  local_key, parent_key, step_index, project_name, title, description,
                  priority, estimate_min, due_at, done, dirty_op, updated_at
                ) VALUES (?, ?, ?, ?, ?, '', ?, ?, ?, 0, 'upsert', ?)
                """,
                (
                    step_key,
                    parent_key,
                    idx,
                    cap.project,
                    step.title,
                    cap.priority,
                    step.estimate_min or self.cfg.default_estimate_minutes,
                    to_utc_iso(cap.due_at),
                    stamp,
                ),
            )
        self.conn.commit()
        return parent_key

    def decompose_task(self, parent_key: str, raw_steps: list[str], now: dt.datetime) -> list[str]:
        parent = self.get_task(parent_key)
        if parent is None:
            raise KeyError(f"task not found: {parent_key}")
        existing = self.conn.execute(
            "SELECT COALESCE(MAX(step_index), 0) AS m FROM tasks WHERE parent_key = ? AND COALESCE(dirty_op, '') != 'delete'",
            (parent["local_key"],),
        ).fetchone()
        next_idx = int(existing["m"] if existing else 0) + 1
        stamp = to_utc_iso(now) or ""
        created_keys: list[str] = []
        for seg in raw_steps:
            ps = parse_step_segment(seg)
            if not ps.title:
                continue
            skey = f"t-{uuid.uuid4().hex[:12]}"
            self.conn.execute(
                """
                INSERT INTO tasks (
                  local_key, parent_key, step_index, project_id, project_name, title,
                  priority, estimate_min, due_at, done, dirty_op, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 'upsert', ?)
                """,
                (
                    skey,
                    parent["local_key"],
                    next_idx,
                    parent["project_id"],
                    parent["project_name"],
                    ps.title,
                    parent["priority"],
                    ps.estimate_min or self.cfg.default_estimate_minutes,
                    parent["due_at"],
                    stamp,
                ),
            )
            created_keys.append(skey)
            next_idx += 1
        self.conn.commit()
        return created_keys

    def add_captured_event(self, cap: ParsedCapture, now: dt.datetime) -> str:
        uid = f"junix-{uuid.uuid4()}"
        dtstart = cap.start_at or now
        dtend = cap.end_at or (dtstart + dt.timedelta(hours=1))
        raw_ics = build_ics_document(
            uid=uid,
            summary=cap.title,
            dtstart=dtstart,
            dtend=dtend,
            tz_name=self.cfg.timezone,
            all_day=cap.all_day,
            location=cap.location,
            rrule=cap.rrule,
        )
        stamp = to_utc_iso(now) or ""
        self.conn.execute(
            """
            INSERT INTO events (
              uid, summary, location, description, dtstart, dtend, all_day,
              rrule, exdates, raw_ics, dirty_op, updated_at
            ) VALUES (?, ?, ?, '', ?, ?, ?, ?, '', ?, 'upsert', ?)
            """,
            (
                uid,
                cap.title,
                cap.location,
                to_utc_iso(dtstart) or "",
                to_utc_iso(dtend) or "",
                1 if cap.all_day else 0,
                cap.rrule,
                raw_ics,
                stamp,
            ),
        )
        self.conn.commit()
        return uid

    def import_ics_text(self, raw_ics: str, now: dt.datetime) -> int:
        parsed = parse_ics_events(raw_ics, self.cfg.tz)
        stamp = to_utc_iso(now) or ""
        for ev in parsed:
            single_ics = build_ics_document(
                uid=ev.uid,
                summary=ev.summary,
                dtstart=ev.dtstart,
                dtend=ev.dtend,
                tz_name=self.cfg.timezone,
                all_day=ev.all_day,
                location=ev.location,
                description=ev.description,
                rrule=ev.rrule,
                exdates=ev.exdates,
            )
            ex_str = ",".join(sorted(d.isoformat() for d in ev.exdates))
            self.conn.execute(
                """
                INSERT INTO events (
                  uid, summary, location, description, dtstart, dtend, all_day,
                  rrule, exdates, raw_ics, dirty_op, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 'upsert', ?)
                ON CONFLICT(uid) DO UPDATE SET
                  summary = excluded.summary,
                  location = excluded.location,
                  description = excluded.description,
                  dtstart = excluded.dtstart,
                  dtend = excluded.dtend,
                  all_day = excluded.all_day,
                  rrule = excluded.rrule,
                  exdates = excluded.exdates,
                  raw_ics = excluded.raw_ics,
                  dirty_op = 'upsert',
                  updated_at = excluded.updated_at
                """,
                (
                    ev.uid,
                    ev.summary,
                    ev.location,
                    ev.description,
                    to_utc_iso(ev.dtstart) or "",
                    to_utc_iso(ev.dtend) or "",
                    1 if ev.all_day else 0,
                    ev.rrule,
                    ex_str,
                    single_ics,
                    stamp,
                ),
            )
        self.conn.commit()
        return len(parsed)

    def get_task(self, key: str) -> sqlite3.Row | None:
        key = key.strip()
        if not key:
            return None
        row = self.conn.execute(
            "SELECT * FROM tasks WHERE local_key = ? AND COALESCE(dirty_op, '') != 'delete'",
            (key,),
        ).fetchone()
        if row is not None:
            return row
        if key.isdigit():
            return self.conn.execute(
                "SELECT * FROM tasks WHERE remote_id = ? AND COALESCE(dirty_op, '') != 'delete'",
                (int(key),),
            ).fetchone()
        if len(key) < 3:
            return None
        escaped_prefix = (
            key.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"
        )
        matches = self.conn.execute(
            "SELECT * FROM tasks WHERE local_key LIKE ? ESCAPE '\\' AND COALESCE(dirty_op, '') != 'delete' LIMIT 2",
            (escaped_prefix,),
        ).fetchall()
        return matches[0] if len(matches) == 1 else None

    def mark_task_done(self, key: str, now: dt.datetime, done: bool = True) -> sqlite3.Row | None:
        row = self.get_task(key)
        if row is None:
            return None
        lkey = str(row["local_key"])
        stamp = to_utc_iso(now) or ""
        self.conn.execute(
            """
            UPDATE tasks
               SET done = ?,
                   dirty_op = 'upsert',
                   updated_at = ?
             WHERE local_key = ?
            """,
            (1 if done else 0, stamp, lkey),
        )
        self.conn.commit()
        if done:
            cur_foc = self.get_focus()
            if cur_foc["active"] and cur_foc["task_key"]:
                foc_task = self.get_task(str(cur_foc["task_key"]))
                if cur_foc["task_key"] == lkey or (foc_task and foc_task["parent_key"] == lkey):
                    from .desktop import focus_stop

                    focus_stop(self, now, mark_done=False, quiet_osd=True)
        return self.get_task(lkey)

    def snooze_task(self, key: str, until: dt.datetime, now: dt.datetime) -> sqlite3.Row | None:
        row = self.get_task(key)
        if row is None:
            return None
        stamp = to_utc_iso(now) or ""
        until_iso = to_utc_iso(until)
        due_dt = from_iso(row["due_at"], self.cfg.tz)
        new_due = until_iso if (due_dt is None or due_dt < until) else row["due_at"]
        self.conn.execute(
            """
            UPDATE tasks
               SET snoozed_until = ?,
                   due_at = ?,
                   dirty_op = 'upsert',
                   updated_at = ?
             WHERE local_key = ?
            """,
            (until_iso, new_due, stamp, row["local_key"]),
        )
        self.conn.commit()
        return self.get_task(row["local_key"])

    def delete_item(self, key: str, now: dt.datetime) -> bool:
        stamp = to_utc_iso(now) or ""
        t_row = self.get_task(key)
        if t_row is not None:
            lkey = t_row["local_key"]
            cur_foc = self.get_focus()
            if cur_foc["active"] and cur_foc["task_key"]:
                foc_task = self.get_task(str(cur_foc["task_key"]))
                if cur_foc["task_key"] == lkey or (foc_task and foc_task["parent_key"] == lkey):
                    from .desktop import focus_stop

                    focus_stop(self, now, mark_done=False)
            if t_row["remote_id"] is None:
                self.conn.execute("DELETE FROM tasks WHERE local_key = ? OR parent_key = ?", (lkey, lkey))
            else:
                self.conn.execute(
                    "UPDATE tasks SET dirty_op = 'delete', updated_at = ? WHERE local_key = ? OR parent_key = ?",
                    (stamp, lkey, lkey),
                )
            self.conn.commit()
            return True
        e_row = self.conn.execute(
            "SELECT * FROM events WHERE uid = ? AND COALESCE(dirty_op, '') != 'delete'",
            (key,),
        ).fetchone()
        if e_row is not None:
            shared_href = False
            if e_row["href"]:
                sibling = self.conn.execute(
                    "SELECT 1 FROM events WHERE href = ? AND uid != ? AND COALESCE(dirty_op, '') != 'delete' LIMIT 1",
                    (e_row["href"], key),
                ).fetchone()
                shared_href = sibling is not None
            if not e_row["href"] or shared_href:
                self.conn.execute("DELETE FROM events WHERE uid = ?", (key,))
            else:
                self.conn.execute(
                    "UPDATE events SET dirty_op = 'delete', updated_at = ? WHERE uid = ?",
                    (stamp, key),
                )
            self.conn.commit()
            return True
        return False

    def active_tasks(self) -> list[sqlite3.Row]:
        return list(
            self.conn.execute(
                "SELECT rowid AS _rowid, * FROM tasks WHERE COALESCE(dirty_op, '') != 'delete' ORDER BY done ASC, priority DESC, updated_at ASC, rowid ASC"
            ).fetchall()
        )

    def active_events(self) -> list[IcsEvent]:
        rows = self.conn.execute(
            "SELECT * FROM events WHERE COALESCE(dirty_op, '') != 'delete'"
        ).fetchall()
        out: list[IcsEvent] = []
        for r in rows:
            dtstart = from_iso(r["dtstart"], self.cfg.tz)
            dtend = from_iso(r["dtend"], self.cfg.tz)
            if dtstart is None or dtend is None:
                continue
            exdates: set[dt.date] = set()
            if r["exdates"]:
                for item in str(r["exdates"]).split(","):
                    if item:
                        try:
                            exdates.add(dt.date.fromisoformat(item))
                        except ValueError:
                            pass
            out.append(
                IcsEvent(
                    uid=r["uid"],
                    summary=r["summary"],
                    dtstart=dtstart,
                    dtend=dtend,
                    all_day=bool(r["all_day"]),
                    location=r["location"] or "",
                    description=r["description"] or "",
                    rrule=r["rrule"] or "",
                    exdates=exdates,
                    raw_ics=r["raw_ics"] or "",
                )
            )
        return out

    def get_focus(self) -> sqlite3.Row:
        return self.conn.execute("SELECT * FROM focus WHERE singleton = 1").fetchone()

    def next_sibling_step(self, task_row: sqlite3.Row) -> sqlite3.Row | None:
        parent_key = task_row["parent_key"]
        if not parent_key:
            return None
        return self.conn.execute(
            """
            SELECT * FROM tasks
             WHERE parent_key = ?
               AND local_key != ?
               AND done = 0
               AND COALESCE(dirty_op, '') != 'delete'
             ORDER BY COALESCE(step_index, 999) ASC, updated_at ASC
             LIMIT 1
            """,
            (parent_key, task_row["local_key"]),
        ).fetchone()

