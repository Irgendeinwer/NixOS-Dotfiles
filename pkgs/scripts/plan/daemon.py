"""Background sync loop, Focus timer, and actionable Mako reminders."""

from __future__ import annotations

import datetime as dt
import html
import shutil
import signal
import sqlite3
import subprocess
import sys
import threading
import time
from typing import Any

from .config import PlanConfig, from_iso, load_config, now_local, to_utc_iso
from .desktop import focus_extend, focus_start, focus_stop, opportunistic_background_sync, set_mako_dnd, write_lock_status
from .planner import compute_day_plan
from .store import PlanStore
from .sync import sync_all


def _spawn_action_notification(
    cfg: PlanConfig,
    summary: str,
    body: str,
    urgency: str,
    actions: list[tuple[str, str]],
    on_action: Any,
    timeout_ms: int = 15000,
    invoke_on_dismiss: bool = False,
) -> None:
    notify_bin = shutil.which("notify-send")
    if not notify_bin:
        return

    def worker() -> None:
        cmd = [
            notify_bin,
            "-a",
            "junix-plan",
            "-u",
            urgency,
            "-t",
            str(timeout_ms),
            "--wait",
        ]
        for act_id, act_label in actions:
            cmd.append(f"--action={act_id}={act_label}")
        # Per FreeDesktop Notifications Spec, summary is plain text while body is Pango markup
        cmd.extend([summary, html.escape(body)])
        proc_timeout = None if timeout_ms == 0 else max(30, int(timeout_ms / 1000) + 30)
        try:
            proc = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                timeout=proc_timeout,
                check=False,
            )
            chosen = proc.stdout.strip()
            if chosen:
                on_action(chosen)
            elif invoke_on_dismiss:
                on_action("dismiss")
        except Exception:
            if invoke_on_dismiss:
                on_action("dismiss")

    threading.Thread(target=worker, daemon=True).start()



def daemon_tick(store: PlanStore, now: dt.datetime) -> list[tuple[str, str, str]]:
    """Evaluate due events, due tasks, and active focus timers; return fired alerts for testing."""
    local_now = now.astimezone(store.cfg.tz)
    prune_cutoff = to_utc_iso(local_now - dt.timedelta(days=14)) or ""
    if prune_cutoff:
        store.conn.execute(
            "DELETE FROM notified WHERE fired_at != '' AND fired_at < ?",
            (prune_cutoff,),
        )
        store.conn.commit()
    plan = compute_day_plan(store, local_now)
    fired: list[tuple[str, str, str]] = []

    def mark_fired(dedup_key: str) -> bool:
        row = store.conn.execute(
            "SELECT 1 FROM notified WHERE dedup_key = ?", (dedup_key,)
        ).fetchone()
        if row is not None:
            return False
        store.conn.execute(
            "INSERT INTO notified (dedup_key, fired_at) VALUES (?, ?)",
            (dedup_key, to_utc_iso(local_now) or ""),
        )
        store.conn.commit()
        return True

    # 1. Hard appointment alerts (urgency=critical pierces Mako DND!)
    for ev in plan.appointments:
        if ev.kind != "event":
            continue
        mins_until = (ev.start - local_now).total_seconds() / 60.0
        for lead, tag in ((15, "15m"), (0, "now")):
            if (lead - 1.5) <= mins_until <= (lead + 0.5):
                dkey = f"ev:{ev.key}:{ev.start.isoformat()}:{tag}"
                if mark_fired(dkey):
                    title = (
                        f"Appointment Now: {ev.title}"
                        if lead == 0
                        else f"In 15m: {ev.title} ({ev.start:%H:%M})"
                    )
                    body = ev.subtitle or f"{ev.start:%H:%M}–{ev.end:%H:%M}"
                    fired.append(("critical", title, body))
                    _spawn_action_notification(
                        store.cfg,
                        title,
                        body,
                        urgency="critical",
                        actions=[("ack", "Got it")],
                        on_action=lambda _c: None,
                        timeout_ms=0,
                    )

    # 2. Due task reminders (normal urgency respects DND, with clickable Done / Focus / +15m!)
    all_rows = store.active_tasks()
    active_by_key = {r["local_key"]: r for r in all_rows}
    undone_steps_by_parent: dict[str, list[sqlite3.Row]] = {}
    for r in all_rows:
        pk = r["parent_key"]
        if pk and pk in active_by_key and not r["done"]:
            undone_steps_by_parent.setdefault(pk, []).append(r)
    for kids in undone_steps_by_parent.values():
        kids.sort(key=lambda x: (x["step_index"] or 999, x["updated_at"]))

    for row in all_rows:
        if row["done"]:
            continue
        # Skip parent container tasks while child steps remain undone, and only alert
        # on the current actionable (first undone) step of any parent.
        if row["local_key"] in undone_steps_by_parent:
            continue
        if row["parent_key"] and row["parent_key"] in undone_steps_by_parent:
            first_open = undone_steps_by_parent[row["parent_key"]][0]
            if first_open["local_key"] != row["local_key"]:
                continue
        due_dt = from_iso(row["due_at"], store.cfg.tz)
        if due_dt is None:
            continue
        snoozed = from_iso(row["snoozed_until"], store.cfg.tz)
        effective_due = max(due_dt, snoozed) if snoozed else due_dt
        diff_min = (effective_due - local_now).total_seconds() / 60.0
        if -30.0 <= diff_min <= 0.5:
            tkey = str(row["local_key"])
            dkey = f"task:{tkey}:{effective_due.isoformat()}"
            if mark_fired(dkey):
                title = f"Due: {row['title']}"
                est = int(row["estimate_min"] or store.cfg.default_estimate_minutes)
                body = f"{row['project_name']}  •  ~{est}m"
                fired.append(("normal", title, body))

                def handle_task_action(choice: str, target_key: str = tkey) -> None:
                    sub_store = PlanStore(store.cfg)
                    try:
                        ts = now_local(store.cfg)
                        if choice == "done":
                            sub_store.mark_task_done(target_key, ts, done=True)
                            write_lock_status(sub_store, ts)
                            opportunistic_background_sync(store.cfg)
                        elif choice == "focus":
                            focus_start(sub_store, target_key, ts)
                        elif choice == "snooze":
                            sub_store.snooze_task(
                                target_key, ts + dt.timedelta(minutes=15), ts
                            )
                            write_lock_status(sub_store, ts)
                            opportunistic_background_sync(store.cfg)
                    finally:
                        sub_store.close()

                _spawn_action_notification(
                    store.cfg,
                    title,
                    body,
                    urgency="normal",
                    actions=[
                        ("done", "✓ Done"),
                        ("focus", "▶ Focus"),
                        ("snooze", "+15m"),
                    ],
                    on_action=handle_task_action,
                    timeout_ms=20000,
                )

    # 3. Focus session completion check (release owned DND so completion prompt is visible!)
    focus = store.get_focus()
    if focus["active"] and not focus["completed_prompted"]:
        ends_at = from_iso(focus["ends_at"], store.cfg.tz)
        if ends_at is not None and local_now >= ends_at:
            if focus["dnd_owned"]:
                set_mako_dnd(False)
            store.conn.execute(
                "UPDATE focus SET dnd_owned = 0, completed_prompted = 1 WHERE singleton = 1"
            )
            store.conn.commit()
            expected_task_key = focus["task_key"]
            expected_started_at = focus["started_at"]
            expected_ends_at = focus["ends_at"]
            ftitle = str(focus["title"])
            fired.append(("normal", f"Focus complete: {ftitle}", "Mark step done or extend?"))

            def handle_focus_end(choice: str) -> None:
                sub_store = PlanStore(store.cfg)
                try:
                    cur_foc = sub_store.get_focus()
                    if (
                        not cur_foc["active"]
                        or not cur_foc["completed_prompted"]
                        or cur_foc["task_key"] != expected_task_key
                        or cur_foc["started_at"] != expected_started_at
                        or cur_foc["ends_at"] != expected_ends_at
                    ):
                        return
                    ts = now_local(store.cfg)
                    if choice == "done":
                        t_key = cur_foc["task_key"]
                        t_row = sub_store.get_task(str(t_key)) if t_key else None
                        nxt = sub_store.next_sibling_step(t_row) if t_row is not None else None
                        focus_stop(
                            sub_store,
                            ts,
                            mark_done=True,
                            quiet_osd=(nxt is not None),
                        )
                        opportunistic_background_sync(store.cfg)
                        if nxt is not None:
                            focus_start(sub_store, str(nxt["local_key"]), ts)
                    elif choice == "extend":
                        focus_extend(sub_store, 10, ts)
                    else:
                        focus_stop(sub_store, ts, mark_done=False)
                finally:
                    sub_store.close()

            _spawn_action_notification(
                store.cfg,
                f"Focus complete: {ftitle}",
                "Step timer finished — complete & advance or extend?",
                urgency="normal",
                actions=[
                    ("done", "✓ Done & Next"),
                    ("extend", "+10m"),
                    ("stop", "Stop"),
                ],
                on_action=handle_focus_end,
                timeout_ms=0,
                invoke_on_dismiss=True,
            )

    write_lock_status(store, local_now)
    return fired



def run_daemon(cfg: PlanConfig) -> int:
    stop_event = threading.Event()

    def _sig_handler(_signum: int, _frame: Any) -> None:
        stop_event.set()

    signal.signal(signal.SIGINT, _sig_handler)
    signal.signal(signal.SIGTERM, _sig_handler)

    last_sync_mono: float | None = None
    prev_cred_sig: tuple[str, ...] | None = None
    while not stop_event.is_set():
        cfg = load_config()
        cred_sig = (
            (
                cfg.vikunja_url,
                cfg.vikunja_token,
                cfg.radicale_url,
                cfg.radicale_user,
                cfg.radicale_password,
            )
            if (cfg.has_vikunja_creds or cfg.has_radicale_creds)
            else None
        )
        if cred_sig is not None and cred_sig != prev_cred_sig:
            last_sync_mono = None
        prev_cred_sig = cred_sig

        now = now_local(cfg)
        mono = time.monotonic()
        store = PlanStore(cfg)
        try:
            if last_sync_mono is None or (mono - last_sync_mono) >= max(30, cfg.sync_interval_sec):
                sync_all(store, now)
                last_sync_mono = mono
            daemon_tick(store, now)
        except Exception as exc:
            print(f"junix-plan daemon warning: {exc}", file=sys.stderr, flush=True)
        finally:
            store.close()
        stop_event.wait(15.0)
    return 0

