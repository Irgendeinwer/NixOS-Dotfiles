"""Time-aware step planner, auto-slotter, and day-plan commit."""

from __future__ import annotations

import datetime as dt
import sqlite3
from dataclasses import dataclass
from typing import Any

from .config import from_iso, to_utc_iso
from .ics import IcsEvent, expand_event_on_date
from .store import PlanStore


@dataclass
class TimelineBlock:
    kind: str  # "event", "fixed_task", "slotted_step", "free_gap"
    start: dt.datetime
    end: dt.datetime
    title: str
    key: str = ""
    subtitle: str = ""
    priority: int = 0
    step_badge: str = ""
    partial_note: str = ""
    all_day: bool = False



@dataclass
class DayPlan:
    date: dt.date
    all_day_events: list[IcsEvent]
    appointments: list[TimelineBlock]
    slotted: list[TimelineBlock]
    free_windows: list[tuple[dt.datetime, dt.datetime]]
    unscheduled_tasks: list[sqlite3.Row]
    open_count: int



def _round_up_5m(ts: dt.datetime) -> dt.datetime:
    ts = ts.replace(second=0, microsecond=0)
    rem = ts.minute % 5
    return ts if rem == 0 else ts + dt.timedelta(minutes=(5 - rem))



def subtract_busy_intervals(
    horizon_start: dt.datetime,
    horizon_end: dt.datetime,
    busy: list[tuple[dt.datetime, dt.datetime]],
) -> list[tuple[dt.datetime, dt.datetime]]:
    if horizon_end <= horizon_start:
        return []
    clipped = sorted(
        (max(horizon_start, b0), min(horizon_end, b1))
        for b0, b1 in busy
        if b1 > horizon_start and b0 < horizon_end
    )
    merged: list[tuple[dt.datetime, dt.datetime]] = []
    for s, e in clipped:
        if not merged or s > merged[-1][1]:
            merged.append((s, e))
        else:
            merged[-1] = (merged[-1][0], max(merged[-1][1], e))

    free: list[tuple[dt.datetime, dt.datetime]] = []
    cursor = horizon_start
    for s, e in merged:
        if s > cursor:
            free.append((cursor, s))
        cursor = max(cursor, e)
    if cursor < horizon_end:
        free.append((cursor, horizon_end))
    return [w for w in free if (w[1] - w[0]) >= dt.timedelta(minutes=10)]



def compute_day_plan(store: PlanStore, now: dt.datetime) -> DayPlan:
    tz = store.cfg.tz
    today = now.astimezone(tz).date()
    day_start = dt.datetime(
        today.year, today.month, today.day, store.cfg.day_start_hour, 0, tzinfo=tz
    )
    day_end = dt.datetime(
        today.year, today.month, today.day, store.cfg.day_end_hour, 0, tzinfo=tz
    )
    plan_cursor = _round_up_5m(max(now.astimezone(tz), day_start))
    buf = dt.timedelta(minutes=store.cfg.buffer_minutes)

    all_day_events: list[IcsEvent] = []
    appointments: list[TimelineBlock] = []
    busy: list[tuple[dt.datetime, dt.datetime]] = []

    for ev in store.active_events():
        for occ_s, occ_e in expand_event_on_date(ev, today, tz):
            if ev.all_day:
                all_day_events.append(ev)
            else:
                appointments.append(
                    TimelineBlock(
                        kind="event",
                        start=occ_s,
                        end=occ_e,
                        title=ev.summary,
                        key=ev.uid,
                        subtitle=ev.location,
                    )
                )
                busy.append((occ_s - buf, occ_e + buf))

    rows = store.active_tasks()
    by_key = {r["local_key"]: r for r in rows}
    children_by_parent: dict[str, list[sqlite3.Row]] = {}
    for r in rows:
        pk = r["parent_key"]
        if pk and pk in by_key:
            children_by_parent.setdefault(pk, []).append(r)
    for kids in children_by_parent.values():
        kids.sort(key=lambda x: (x["step_index"] or 999, x["updated_at"]))

    def _task_urgency(row_item: sqlite3.Row) -> tuple[int, int, float]:
        d_dt = from_iso(row_item["due_at"], tz)
        if d_dt is not None and d_dt.date() <= today:
            d_bucket = 0
            d_ts = d_dt.timestamp()
        elif d_dt is not None:
            d_bucket = 1
            d_ts = d_dt.timestamp()
        else:
            d_bucket = 2
            d_ts = float("inf")
        return (d_bucket, -int(row_item["priority"] or 0), d_ts)

    # Precompute parent-group urgency across parent + all undone steps so step [1/N] -> [2/N]
    # ordering never inverts when a later step carries higher priority or an earlier due date.
    parent_group_urgency: dict[str, tuple[int, int, float]] = {}
    blocked_by_snoozed_step: set[str] = set()
    for pk, kids in children_by_parent.items():
        open_steps = [k for k in kids if not k["done"]]
        if not open_steps:
            continue
        urg_candidates = [_task_urgency(by_key[pk]), *(_task_urgency(k) for k in open_steps)]
        parent_group_urgency[pk] = (
            min(u[0] for u in urg_candidates),
            min(u[1] for u in urg_candidates),
            min(u[2] for u in urg_candidates),
        )
        prior_snoozed = False
        for k in open_steps:
            snz_dt = from_iso(k["snoozed_until"], tz)
            if prior_snoozed:
                blocked_by_snoozed_step.add(str(k["local_key"]))
            elif snz_dt is not None and snz_dt > now:
                prior_snoozed = True

    open_leaf_candidates: list[tuple[tuple[int, int, float, int], sqlite3.Row, str, str]] = []
    open_count = 0

    for r in rows:
        if r["done"]:
            continue
        # Skip parent container tasks that still have open steps (schedule their ordered steps instead!)
        kids = children_by_parent.get(r["local_key"], [])
        open_kids = [k for k in kids if not k["done"]]
        if open_kids:
            continue
        open_count += 1

        snoozed = from_iso(r["snoozed_until"], tz)
        if (snoozed is not None and snoozed > now) or (str(r["local_key"]) in blocked_by_snoozed_step):
            continue

        # Explicitly pinned tasks whose window has not yet elapsed act as fixed blocks;
        # auto-slotted commits and expired undone blocks dynamically re-slot into remaining gaps.
        s_dt = from_iso(r["start_at"], tz)
        e_dt = from_iso(r["end_at"], tz)
        if (
            not r["auto_slotted"]
            and s_dt is not None
            and e_dt is not None
            and s_dt.date() == today
            and e_dt > s_dt
            and e_dt > now
        ):
            appointments.append(
                TimelineBlock(
                    kind="fixed_task",
                    start=s_dt,
                    end=e_dt,
                    title=r["title"],
                    key=r["local_key"],
                    subtitle=r["project_name"],
                    priority=int(r["priority"] or 0),
                )
            )
            busy.append((s_dt, e_dt))
            continue

        parent_title = ""
        step_badge = ""
        step_order_gate = 0
        if r["parent_key"] and r["parent_key"] in by_key:
            parent_row = by_key[r["parent_key"]]
            parent_title = parent_row["title"]
            group_order = int(parent_row["_rowid"])
            all_steps = children_by_parent[r["parent_key"]]
            pos = next(
                (idx + 1 for idx, item in enumerate(all_steps) if item["local_key"] == r["local_key"]),
                r["step_index"] or 1,
            )
            step_badge = f"[{pos}/{len(all_steps)}]"
            step_order_gate = pos
            due_bucket, neg_prio, due_ts = parent_group_urgency.get(
                r["parent_key"], _task_urgency(r)
            )
        else:
            group_order = int(r["_rowid"])
            due_bucket, neg_prio, due_ts = _task_urgency(r)

        sort_key = (
            due_bucket,
            neg_prio,
            due_ts,
            group_order,
            step_order_gate,
            int(r["_rowid"]),
        )
        open_leaf_candidates.append((sort_key, r, parent_title, step_badge))

    appointments.sort(key=lambda b: (b.start, b.end, b.title))
    open_leaf_candidates.sort(key=lambda item: item[0])

    free_windows = subtract_busy_intervals(plan_cursor, day_end, busy)
    slotted: list[TimelineBlock] = []

    # Queue of mutable items: [row, parent_title, step_badge, remaining_min, total_min]
    work_queue: list[list[Any]] = [
        [
            item[1],
            item[2],
            item[3],
            int(item[1]["estimate_min"] or store.cfg.default_estimate_minutes),
            int(item[1]["estimate_min"] or store.cfg.default_estimate_minutes),
        ]
        for item in open_leaf_candidates
    ]

    # Enforce strict step sequencing within each parent task while fitting free gaps
    for win_start, win_end in free_windows:
        cursor = win_start
        while (win_end - cursor) >= dt.timedelta(minutes=10) and work_queue:
            avail_min = int((win_end - cursor).total_seconds() // 60)
            chosen_idx: int | None = None
            seen_parents: set[str] = set()

            for idx, entry in enumerate(work_queue):
                row = entry[0]
                pk = row["parent_key"]
                if pk and pk in seen_parents:
                    # Never schedule Step 2 before Step 1 of the same parent!
                    continue
                if pk:
                    seen_parents.add(pk)
                if entry[3] <= avail_min:
                    chosen_idx = idx
                    break

            if chosen_idx is not None:
                row, ptitle, sbadge, rem_min, tot_min = work_queue.pop(chosen_idx)
                slot_end = cursor + dt.timedelta(minutes=rem_min)
                note = f"{rem_min}m/{tot_min}m" if rem_min < tot_min else f"{tot_min}m"
                slotted.append(
                    TimelineBlock(
                        kind="slotted_step",
                        start=cursor,
                        end=slot_end,
                        title=row["title"],
                        key=row["local_key"],
                        subtitle=ptitle or row["project_name"],
                        priority=int(row["priority"] or 0),
                        step_badge=sbadge,
                        partial_note=note,
                    )
                )
                cursor = slot_end + dt.timedelta(minutes=5)
            elif avail_min >= 15:
                # Split the top-priority item across this gap and the next gap
                entry = work_queue[0]
                row, ptitle, sbadge, rem_min, tot_min = entry
                chunk = avail_min
                entry[3] = rem_min - chunk
                slot_end = cursor + dt.timedelta(minutes=chunk)
                slotted.append(
                    TimelineBlock(
                        kind="slotted_step",
                        start=cursor,
                        end=slot_end,
                        title=row["title"],
                        key=row["local_key"],
                        subtitle=ptitle or row["project_name"],
                        priority=int(row["priority"] or 0),
                        step_badge=sbadge,
                        partial_note=f"part {chunk}m/{tot_min}m",
                    )
                )
                cursor = slot_end
                break
            else:
                break

    unscheduled = [entry[0] for entry in work_queue]
    return DayPlan(
        date=today,
        all_day_events=all_day_events,
        appointments=appointments,
        slotted=slotted,
        free_windows=free_windows,
        unscheduled_tasks=unscheduled,
        open_count=open_count,
    )



def commit_day_plan(store: PlanStore, plan: DayPlan, now: dt.datetime) -> int:
    stamp = to_utc_iso(now) or ""
    bounds: dict[str, tuple[dt.datetime, dt.datetime]] = {}
    for blk in plan.slotted:
        if blk.key not in bounds:
            bounds[blk.key] = (blk.start, blk.end)
        else:
            first_s, last_e = bounds[blk.key]
            bounds[blk.key] = (min(first_s, blk.start), max(last_e, blk.end))
    for key, (first_s, last_e) in bounds.items():
        store.conn.execute(
            """
            UPDATE tasks
               SET start_at = ?,
                   end_at = ?,
                   auto_slotted = 1,
                   dirty_op = 'upsert',
                   updated_at = ?
             WHERE local_key = ?
            """,
            (to_utc_iso(first_s), to_utc_iso(last_e), stamp, key),
        )

    # Clear stale windows on undone auto-slotted tasks from today that were bumped out
    prev_auto_rows = store.conn.execute(
        """
        SELECT local_key, start_at
          FROM tasks
         WHERE done = 0
           AND auto_slotted = 1
           AND start_at IS NOT NULL
           AND COALESCE(dirty_op, '') != 'delete'
        """
    ).fetchall()
    for row in prev_auto_rows:
        lkey = str(row["local_key"])
        if lkey in bounds:
            continue
        s_dt = from_iso(row["start_at"], store.cfg.tz)
        if s_dt is not None and s_dt.date() == plan.date:
            store.conn.execute(
                """
                UPDATE tasks
                   SET start_at = NULL,
                       end_at = NULL,
                       auto_slotted = 0,
                       dirty_op = 'upsert',
                       updated_at = ?
                 WHERE local_key = ?
                """,
                (stamp, lkey),
            )

    store.conn.commit()
    return len(bounds)

