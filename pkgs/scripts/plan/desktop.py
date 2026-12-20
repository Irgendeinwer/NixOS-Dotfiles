"""Hyprland desktop surfaces: Focus mode, DND, SwayOSD, pulse, and hyprlock."""

from __future__ import annotations

import datetime as dt
import html
import os
import shutil
import sqlite3
import subprocess
import sys
from pathlib import Path

from .config import GERMAN_MONTHS, GERMAN_WEEKDAYS, PlanConfig, atomic_write, from_iso, to_utc_iso
from .planner import TimelineBlock, compute_day_plan
from .store import PlanStore


def _run_quiet(cmd: list[str], timeout: float = 3.0) -> tuple[int, str]:
    exe = shutil.which(cmd[0])
    if not exe:
        return 127, ""
    try:
        proc = subprocess.run(
            [exe, *cmd[1:]],
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout.strip()
    except Exception:
        return 1, ""



def _spawn_detached(cmd: list[str]) -> bool:
    exe = shutil.which(cmd[0])
    if not exe:
        return False
    try:
        subprocess.Popen(
            [exe, *cmd[1:]],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            start_new_session=True,
        )
        return True
    except Exception:
        return False



def is_mako_dnd_active() -> bool:
    rc, out = _run_quiet(["makoctl", "mode"])
    return rc == 0 and "do-not-disturb" in out.splitlines()



def set_mako_dnd(enable: bool) -> None:
    flag = "-a" if enable else "-r"
    _run_quiet(["makoctl", "mode", flag, "do-not-disturb"])



def show_osd(message: str) -> None:
    _run_quiet(["swayosd-client", "--custom-message", message])



def format_minutes_human(minutes: int) -> str:
    minutes = max(0, int(minutes))
    if minutes < 60:
        return f"{minutes}m"
    h, m = divmod(minutes, 60)
    return f"{h}h {m}m" if m else f"{h}h"



def progress_bar(elapsed_min: float, total_min: float, width: int = 8) -> str:
    total = max(1.0, total_min)
    ratio = max(0.0, min(1.0, elapsed_min / total))
    filled = min(width, int(round(ratio * width)))
    empty = max(0, width - filled)
    return ("━" * filled) + "●" + ("─" * empty)



def focus_start(
    store: PlanStore, key: str, now: dt.datetime, override_minutes: int | None = None
) -> str:
    row = store.get_task(key)
    if row is None:
        raise KeyError(f"task not found: {key}")

    # End any existing focus first without flapping DND
    cur = store.get_focus()
    already_owned = bool(cur["active"] and cur["dnd_owned"])

    dur = override_minutes or int(row["estimate_min"] or store.cfg.default_estimate_minutes)
    dur = max(5, dur)
    parent_title = ""
    if row["parent_key"]:
        prow = store.get_task(row["parent_key"])
        if prow:
            parent_title = str(prow["title"])

    dnd_owned = already_owned
    if store.cfg.auto_dnd and not already_owned:
        if not is_mako_dnd_active():
            set_mako_dnd(True)
            dnd_owned = True

    ends = now + dt.timedelta(minutes=dur)
    store.conn.execute(
        """
        UPDATE focus
           SET active = 1,
               task_key = ?,
               title = ?,
               parent_title = ?,
               started_at = ?,
               ends_at = ?,
               duration_min = ?,
               dnd_owned = ?,
               completed_prompted = 0
         WHERE singleton = 1
        """,
        (
            row["local_key"],
            row["title"],
            parent_title,
            to_utc_iso(now),
            to_utc_iso(ends),
            dur,
            1 if dnd_owned else 0,
        ),
    )
    store.conn.commit()
    write_lock_status(store, now)
    dnd_tag = " · DND on" if (dnd_owned or is_mako_dnd_active()) else ""
    msg = f"Focus: {row['title']} ({dur}m){dnd_tag}"
    show_osd(msg)
    return msg



def focus_stop(
    store: PlanStore,
    now: dt.datetime,
    mark_done: bool = False,
    quiet_osd: bool = False,
) -> str:
    cur = store.get_focus()
    if not cur["active"]:
        return "No active focus session"
    task_key = cur["task_key"]
    title = cur["title"]
    dnd_owned = bool(cur["dnd_owned"])

    store.conn.execute(
        """
        UPDATE focus
           SET active = 0,
               task_key = NULL,
               title = '',
               parent_title = '',
               started_at = NULL,
               ends_at = NULL,
               dnd_owned = 0,
               completed_prompted = 0
         WHERE singleton = 1
        """
    )
    store.conn.commit()
    if dnd_owned:
        set_mako_dnd(False)

    next_step: sqlite3.Row | None = None
    if mark_done and task_key:
        completed = store.mark_task_done(task_key, now, done=True)
        if completed is not None:
            next_step = store.next_sibling_step(completed)

    write_lock_status(store, now)

    if mark_done:
        if next_step is not None:
            msg = f"Done: {title} · Next: {next_step['title']}"
        else:
            msg = f"Completed: {title}"
    else:
        msg = f"Stopped focus: {title}"
    if not quiet_osd:
        show_osd(msg)
    return msg



def focus_extend(store: PlanStore, minutes: int, now: dt.datetime) -> str:
    cur = store.get_focus()
    if not cur["active"]:
        return "No active focus session"
    base_end = from_iso(cur["ends_at"], store.cfg.tz) or now
    new_end = max(now, base_end) + dt.timedelta(minutes=minutes)
    new_dur = int(cur["duration_min"] or 25) + minutes
    dnd_owned = int(cur["dnd_owned"] or 0)
    if store.cfg.auto_dnd and not dnd_owned and not is_mako_dnd_active():
        set_mako_dnd(True)
        dnd_owned = 1
    store.conn.execute(
        "UPDATE focus SET ends_at = ?, duration_min = ?, dnd_owned = ?, completed_prompted = 0 WHERE singleton = 1",
        (to_utc_iso(new_end), new_dur, dnd_owned, ),
    )
    store.conn.commit()
    write_lock_status(store, now)
    msg = f"Focus +{minutes}m: {cur['title']}"
    show_osd(msg)
    return msg



def build_pulse_summary(store: PlanStore, now: dt.datetime) -> tuple[str, str]:
    local_now = now.astimezone(store.cfg.tz)
    wd = GERMAN_WEEKDAYS[local_now.weekday()]
    mo = GERMAN_MONTHS[local_now.month]
    header = f"{local_now:%H:%M} Uhr  •  {wd}, {local_now.day}. {mo}"

    plan = compute_day_plan(store, local_now)
    focus = store.get_focus()
    lines: list[str] = []

    if focus["active"]:
        s_at = from_iso(focus["started_at"], store.cfg.tz) or local_now
        e_at = from_iso(focus["ends_at"], store.cfg.tz) or local_now
        dur_m = max(1, int(focus["duration_min"] or 25))
        rem_m = max(0, int(round((e_at - local_now).total_seconds() / 60.0)))
        el_m = max(0.0, (local_now - s_at).total_seconds() / 60.0)
        header = f"{local_now:%H:%M} Uhr  •  Focus {rem_m}m left"
        lines.append(
            f"▶ <b>{html.escape(str(focus['title']))}</b>\n"
            f"  {progress_bar(el_m, dur_m)}  {int(el_m)}/{dur_m}m"
        )

    upcoming_ev = next((b for b in plan.appointments if b.end > local_now), None)
    if upcoming_ev is not None:
        if upcoming_ev.start <= local_now:
            left_m = int((upcoming_ev.end - local_now).total_seconds() // 60)
            lines.append(
                f"󰃭 <b>Now: {html.escape(upcoming_ev.title)}</b> ({format_minutes_human(left_m)} left)"
            )
        else:
            until_m = int((upcoming_ev.start - local_now).total_seconds() // 60)
            lines.append(
                f"󰃭 <b>{upcoming_ev.start:%H:%M}</b> {html.escape(upcoming_ev.title)} (in {format_minutes_human(until_m)})"
            )
    elif plan.free_windows:
        fw_s, fw_e = plan.free_windows[0]
        free_m = int((fw_e - max(local_now, fw_s)).total_seconds() // 60)
        lines.append(f"󰃭 Clear schedule ({format_minutes_human(free_m)} open today)")

    if not focus["active"] and plan.slotted:
        nxt = plan.slotted[0]
        badge = f"{nxt.step_badge} " if nxt.step_badge else ""
        lines.append(
            f"󰄬 Next: <b>{html.escape(badge + nxt.title)}</b> ({nxt.partial_note}) · {plan.open_count} open"
        )
    else:
        lines.append(f"󰄬 {plan.open_count} open task(s)")

    return header, "\n".join(lines)



def _truncate_label(text: str, max_chars: int) -> str:
    if len(text) <= max_chars:
        return text
    return text[: max(1, max_chars - 1)] + "…"



def _format_block_span(blk: TimelineBlock, day: dt.date, sep: str = "–") -> str:
    s_txt = "00:00" if blk.start.date() < day else f"{blk.start:%H:%M}"
    e_txt = "24:00" if blk.end.date() > day else f"{blk.end:%H:%M}"
    return f"{s_txt}{sep}{e_txt}"



def format_lock_line(store: PlanStore, now: dt.datetime) -> str:
    local_now = now.astimezone(store.cfg.tz)
    plan = compute_day_plan(store, local_now)
    focus = store.get_focus()
    upcoming_ev = next((b for b in plan.appointments if b.end > local_now), None)
    both_active = bool(focus["active"] and upcoming_ev is not None)
    parts: list[str] = []

    if focus["active"]:
        e_at = from_iso(focus["ends_at"], store.cfg.tz) or local_now
        rem_m = max(0, int(round((e_at - local_now).total_seconds() / 60.0)))
        ftitle = _truncate_label(str(focus["title"]), 14 if both_active else 22)
        parts.append(f"󰓾  {ftitle} ({rem_m}m)")

    if upcoming_ev is not None:
        etitle = _truncate_label(upcoming_ev.title, 12 if both_active else 20)
        if upcoming_ev.start <= local_now:
            parts.append(f"󰃭  Now: {etitle}")
        else:
            mins = int((upcoming_ev.start - local_now).total_seconds() // 60)
            parts.append(f"󰃭  {upcoming_ev.start:%H:%M} {etitle} ({format_minutes_human(mins)})")
    elif not parts and plan.slotted:
        stitle = _truncate_label(plan.slotted[0].title, 22)
        parts.append(f"󰄬  {stitle}")

    parts.append(f"󰝖  {plan.open_count} open")
    line = "  •  ".join(parts)
    if len(line) > 62 and len(parts) == 3 and upcoming_ev is not None:
        # Hard cap so 3-segment lines never overflow the 620px hyprlock top-center pill:
        # omit the relative "(1h 30m)" suffix first (clock is right below on hyprlock),
        # then trim titles if still above 62 chars.
        etitle_compact = _truncate_label(upcoming_ev.title, 12)
        if upcoming_ev.start <= local_now:
            parts[1] = f"󰃭  Now: {etitle_compact}"
        else:
            parts[1] = f"󰃭  {upcoming_ev.start:%H:%M} {etitle_compact}"
        line = "  •  ".join(parts)
        if len(line) > 62:
            over = len(line) - 62
            ftitle_compact = _truncate_label(str(focus["title"]), max(6, 14 - over))
            parts[0] = f"󰓾  {ftitle_compact} ({rem_m}m)"
            line = "  •  ".join(parts)
    return html.escape(line)



def write_lock_status(store: PlanStore, now: dt.datetime) -> str:
    line = format_lock_line(store, now)
    desired = line + "\n"
    target = store.cfg.lock_status_path
    try:
        if target.is_file() and target.read_text(encoding="utf-8") == desired:
            return line
        atomic_write(target, desired, mode=0o600)
    except OSError:
        pass
    return line



def opportunistic_background_sync(cfg: PlanConfig) -> None:
    if not (cfg.has_vikunja_creds or cfg.has_radicale_creds):
        return
    try:
        subprocess.Popen(
            [sys.executable, "-B", "-m", "plan", "sync", "--quiet"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            env={
                **os.environ,
                "PYTHONPATH": os.pathsep.join(
                    p for p in (str(Path(__file__).resolve().parent.parent), os.environ.get("PYTHONPATH", "")) if p
                ),
            },
            start_new_session=True,
        )
    except Exception:
        pass

