"""Interactive Gruvbox Rofi Day Hub and quick-capture dialogs."""

from __future__ import annotations

import datetime as dt
import html
import shutil
import subprocess

from .config import from_iso, now_local
from .desktop import _format_block_span, _run_quiet, _spawn_detached, focus_extend, focus_start, focus_stop, format_minutes_human, opportunistic_background_sync, show_osd, write_lock_status
from .parser import parse_quick_capture
from .planner import commit_day_plan, compute_day_plan
from .store import PlanStore
from .sync import sync_all


ROFI_MESSAGE_STYLE = (
    "message { color: @fg1; padding: 10px 20px; border: 0px 0px 1px 0px; "
    "border-color: @bg3; background-color: transparent; } "
    "textbox { text-color: @fg1; background-color: transparent; }"
)



ROFI_THEME_MAIN = (
    "window { width: 860px; height: 560px; } "
    "mainbox { children: [ inputbar, message, listview ]; } "
    "listview { columns: 1; lines: 11; fixed-height: false; spacing: 2px; padding: 8px; } "
    "element { orientation: horizontal; children: [ element-text ]; padding: 9px 12px; "
    "border: 0px; border-radius: 8px; } "
    "element.selected.normal { background-color: @bg3; text-color: @fg1; } "
    "element-text { horizontal-align: 0.0; margin: 0px; } "
    + ROFI_MESSAGE_STYLE
)



ROFI_THEME_SUB = (
    "window { width: 620px; height: 340px; } "
    "mainbox { children: [ inputbar, message, listview ]; } "
    "listview { columns: 1; lines: 7; fixed-height: false; spacing: 2px; padding: 8px; } "
    "element { orientation: horizontal; children: [ element-text ]; padding: 9px 12px; "
    "border: 0px; border-radius: 8px; } "
    "element.selected.normal { background-color: @bg3; text-color: @fg1; } "
    "element-text { horizontal-align: 0.0; margin: 0px; } "
    + ROFI_MESSAGE_STYLE
)



ROFI_THEME_INPUT = (
    "window { width: 820px; height: 0px; } "
    "mainbox { children: [ inputbar, message ]; } "
    "listview { enabled: false; } "
    "message { color: @fg1; padding: 10px 20px; border: 0px; "
    "background-color: transparent; } "
    "textbox { text-color: @fg1; background-color: transparent; }"
)



def _sanitize_rofi_row(label: str) -> str:
    return label.replace("\r", " ").replace("\n", " ")



def _rofi_prompt(
    prompt: str,
    rows: list[str],
    mesg: str = "",
    theme_str: str = ROFI_THEME_MAIN,
    enable_shortcuts: bool = False,
) -> tuple[int, int, str, str]:
    rofi_bin = shutil.which("rofi")
    if not rofi_bin:
        raise RuntimeError("rofi is not installed on PATH")
    cmd = [
        rofi_bin,
        "-dmenu",
        "-i",
        "-markup-rows",
        "-p",
        prompt,
        "-format",
        "i\tf\ts",
        "-theme-str",
        theme_str,
    ]
    if enable_shortcuts:
        cmd.extend(
            [
                "-kb-custom-1",
                "Alt+1",
                "-kb-custom-2",
                "Alt+2",
                "-kb-custom-3",
                "Alt+3",
                "-kb-custom-4",
                "Alt+4",
                "-kb-custom-5",
                "Alt+Return",
            ]
        )
    if mesg:
        cmd.extend(["-mesg", mesg])
    safe_rows = [_sanitize_rofi_row(r) for r in rows]
    proc = subprocess.run(
        cmd,
        input="\n".join(safe_rows),
        capture_output=True,
        text=True,
        check=False,
    )
    valid_codes = {0, 10, 11, 12, 13, 14} if enable_shortcuts else {0}
    if proc.returncode not in valid_codes:
        return proc.returncode, -1, "", ""
    out = proc.stdout.rstrip("\n")
    if not out:
        return proc.returncode, -1, "", ""
    parts = out.split("\t", 2)
    if len(parts) == 3:
        idx_str, filt_str, sel_str = parts
        try:
            return proc.returncode, int(idx_str), filt_str, sel_str
        except ValueError:
            return proc.returncode, -1, filt_str, sel_str
    if len(parts) == 2:
        idx_str, sel_str = parts
        try:
            return proc.returncode, int(idx_str), sel_str, sel_str
        except ValueError:
            return proc.returncode, -1, sel_str, sel_str
    return proc.returncode, -1, out, out



def run_rofi_capture_only(store: PlanStore) -> int:
    rc, _, filt_text, sel_text = _rofi_prompt(
        "Quick Add",
        [],
        mesg=(
            "<b>Tasks:</b> <tt>+ title tomorrow 16:00 ~45m !high #uni &gt;&gt; step 1 ~20m</tt>\n"
            "<span alpha='80%'><b>Events:</b> <tt>@ Dentist 24.11. 14:30-15:15 @Clinic weekly</tt></span>"
        ),
        theme_str=ROFI_THEME_INPUT,
    )
    typed = filt_text.strip() or sel_text.strip()
    if rc != 0 or not typed:
        return 0
    _handle_quick_input(store, typed)
    return 0



def _handle_quick_input(store: PlanStore, raw: str) -> None:
    now = now_local(store.cfg)
    cap = parse_quick_capture(
        raw,
        now,
        default_kind="task",
        default_project=store.cfg.default_project,
        default_estimate_minutes=store.cfg.default_estimate_minutes,
    )
    if cap.kind == "event":
        store.add_captured_event(cap, now)
        when = f"{cap.start_at:%d.%m. %H:%M}" if cap.start_at else "scheduled"
        show_osd(f"Event added: {cap.title} ({when})")
    else:
        store.add_captured_task(cap, now)
        step_note = f" ({len(cap.steps)} steps)" if cap.steps else ""
        show_osd(f"Added: {cap.title}{step_note}")
    write_lock_status(store, now)
    opportunistic_background_sync(store.cfg)



def run_rofi_hub(store: PlanStore) -> int:
    now = now_local(store.cfg)
    plan = compute_day_plan(store, now)
    focus = store.get_focus()
    sync_state = store.get_meta("last_sync_state", "local")

    # Build header banner
    if focus["active"]:
        e_at = from_iso(focus["ends_at"], store.cfg.tz) or now
        rem_m = max(0, int(round((e_at - now).total_seconds() / 60.0)))
        banner_top = (
            f"<b>󰓾  FOCUS:</b> {html.escape(str(focus['title']))} — <b>{rem_m}m remaining</b>  •  Sync: {html.escape(sync_state)}"
        )
    elif plan.free_windows:
        fw_s, fw_e = plan.free_windows[0]
        gap_m = int((fw_e - max(now, fw_s)).total_seconds() // 60)
        next_ev = next((b for b in plan.appointments if b.start > now), None)
        until_txt = f"until {next_ev.start:%H:%M} {html.escape(next_ev.title)}" if next_ev else "until end of day"
        banner_top = (
            f"<b>󰅐  {format_minutes_human(gap_m)} free</b> {until_txt}  •  "
            f"<b>{plan.open_count}</b> open  •  Sync: {html.escape(sync_state)}"
        )
    else:
        banner_top = f"<b>󰃭  {now:%A, %d.%m.}</b>  •  <b>{plan.open_count}</b> open  •  Sync: {html.escape(sync_state)}"

    mesg = (
        f"{banner_top}\n"
        "<span size='small' alpha='78%'>Type <tt>+ task ~30m !high &gt;&gt; step1 ~15m</tt> or <tt>@ Event 14:00-15:00</tt>  •  "
        "Enter: Done · Alt+1: Focus · Alt+2: +15m · Alt+3: Steps · Alt+4: Sync · Alt+Enter: Menu</span>"
    )

    entries: list[tuple[str, str, str]] = []  # (action_kind, target_key, label_markup)

    if focus["active"]:
        entries.append(
            ("focus_done", "", "<b>󰄬  Complete Focus Step &amp; Mark Done</b>")
        )
        entries.append(("focus_ext", "", "󰅐  Extend Focus Session (+10m)"))
        entries.append(("focus_stop", "", "✕  Stop Focus Session"))

    # Merge today's appointments and auto-slotted steps chronologically
    timeline = sorted(plan.appointments + plan.slotted, key=lambda b: (b.start, 0 if b.kind == "event" else 1))
    for ev in plan.all_day_events:
        entries.append(
            (
                "event",
                ev.uid,
                f"󰃭 <b>[All Day]</b>  {html.escape(ev.summary)}",
            )
        )
    for blk in timeline:
        span = _format_block_span(blk, plan.date, sep="–")
        if blk.kind == "event":
            loc = f" · <i>{html.escape(blk.subtitle)}</i>" if blk.subtitle else ""
            entries.append(
                ("event", blk.key, f"󰃭 <b>{span}</b>  {html.escape(blk.title)}{loc}")
            )
        elif blk.kind == "fixed_task":
            entries.append(
                ("task", blk.key, f"󰐃 <b>{span}</b>  {html.escape(blk.title)}  <span size='small'>[{html.escape(blk.subtitle)}]</span>")
            )
        else:
            p_mark = "!" * blk.priority if blk.priority > 0 else ""
            badge = f"<b>{html.escape(blk.step_badge)}</b> " if blk.step_badge else ""
            sub = f" · <span size='small'>{html.escape(blk.subtitle)}</span>" if blk.subtitle else ""
            p_str = f" <b>{p_mark}</b>" if p_mark else ""
            entries.append(
                (
                    "task",
                    blk.key,
                    f"󰄱 <tt>{span}</tt>  {badge}{html.escape(blk.title)} <span size='small'>({html.escape(blk.partial_note)})</span>{p_str}{sub}",
                )
            )

    for row in plan.unscheduled_tasks[:12]:
        est = int(row["estimate_min"] or store.cfg.default_estimate_minutes)
        entries.append(
            (
                "task",
                str(row["local_key"]),
                f"◦ <tt>Queue      </tt>  {html.escape(str(row['title']))} <span size='small'>(~{est}m · {html.escape(str(row['project_name']))})</span>",
            )
        )

    entries.append(("capture_dialog", "", "󰐕  Quick-add task, steps, or appointment…"))
    if plan.slotted:
        entries.append(("commit_day", "", "󰃭  Commit today's auto-slotted times to Vikunja"))
    entries.append(("sync", "", "󰑐  Sync now with junixsrv"))
    if shutil.which("dcal"):
        entries.append(("open_calendar", "", "󰃭  Open Dux Calendar (week / month grid)"))
    if store.cfg.vikunja_url:
        entries.append(("open_web", "", f"󰖟  Open {html.escape(store.cfg.vikunja_url)}"))

    rc, idx, filt_text, sel_text = _rofi_prompt(
        "Day Plan",
        [e[2] for e in entries],
        mesg=mesg,
        enable_shortcuts=True,
    )
    if rc not in (0, 10, 11, 12, 13, 14):
        return 0

    # Alt+4 syncs immediately regardless of selection
    if rc == 13:
        res = sync_all(store, now_local(store.cfg))
        show_osd("Sync offline — changes queued locally" if res["errors"] else "Synced with junixsrv")
        return 0

    # Direct typed quick-capture when user entered `+ ...` / `@ ...` or free unmatched text in Rofi!
    typed_filter = filt_text.strip()
    if rc == 0 and typed_filter.startswith(("+ ", "@ ")) and typed_filter not in ("+", "@"):
        _handle_quick_input(store, typed_filter)
        return 0
    if idx < 0 or idx >= len(entries):
        fallback_txt = typed_filter or sel_text.strip()
        if rc == 0 and fallback_txt:
            _handle_quick_input(store, fallback_txt)
        return 0

    kind, key, _ = entries[idx]
    if kind == "task" and rc in (10, 11, 12, 14):
        ts = now_local(store.cfg)
        t_row = store.get_task(key)
        if t_row is None:
            return 0
        if rc == 10:  # Alt+1 -> Focus
            focus_start(store, key, ts)
        elif rc == 11:  # Alt+2 -> Snooze +15m
            store.snooze_task(key, ts + dt.timedelta(minutes=15), ts)
            write_lock_status(store, ts)
            show_osd(f"Snoozed +15m: {t_row['title']}")
            opportunistic_background_sync(store.cfg)
        elif rc == 12:  # Alt+3 -> Decompose steps
            _prompt_decompose_steps(store, key, str(t_row["title"]))
        elif rc == 14:  # Alt+Return -> Action submenu
            _run_rofi_task_submenu(store, key)
        return 0
    if rc != 0:
        return 0

    if kind == "focus_done":
        focus_stop(store, now_local(store.cfg), mark_done=True)
        opportunistic_background_sync(store.cfg)
    elif kind == "focus_ext":
        focus_extend(store, 10, now_local(store.cfg))
    elif kind == "focus_stop":
        focus_stop(store, now_local(store.cfg), mark_done=False)
    elif kind == "capture_dialog":
        run_rofi_capture_only(store)
    elif kind == "commit_day":
        commit_day_plan(store, plan, now_local(store.cfg))
        show_osd(f"Committed {len({b.key for b in plan.slotted})} time blocks to Vikunja")
        opportunistic_background_sync(store.cfg)
    elif kind == "sync":
        res = sync_all(store, now_local(store.cfg))
        if res["errors"]:
            show_osd("Sync offline — changes queued locally")
        else:
            show_osd("Synced with junixsrv")
    elif kind == "open_calendar":
        _spawn_detached(["dcal", "show"])
    elif kind == "open_web":
        _run_quiet(["xdg-open", store.cfg.vikunja_url])
    elif kind == "task":
        ts = now_local(store.cfg)
        cur_focus = store.get_focus()
        if cur_focus["active"] and cur_focus["task_key"] == key:
            focus_stop(store, ts, mark_done=True)
            opportunistic_background_sync(store.cfg)
        else:
            t_row = store.get_task(key)
            if t_row is not None:
                new_done = not bool(t_row["done"])
                store.mark_task_done(key, ts, done=new_done)
                write_lock_status(store, ts)
                show_osd(f"{'Done' if new_done else 'Reopened'}: {t_row['title']}")
                opportunistic_background_sync(store.cfg)
    elif kind == "event":
        _run_rofi_event_submenu(store, key)
    return 0



def _prompt_decompose_steps(store: PlanStore, key: str, title: str) -> None:
    rc2, _, filt_steps, sel_steps = _rofi_prompt(
        "Steps (>> or ,)",
        [],
        mesg=(
            f"Break <b>{html.escape(title)}</b> into ordered timed steps:\n"
            "<span alpha='80%'><tt>Read notes ~20m &gt;&gt; Draft solution ~40m &gt;&gt; Review ~15m</tt></span>"
        ),
        theme_str=ROFI_THEME_INPUT,
    )
    raw_steps = filt_steps.strip() or sel_steps.strip()
    if rc2 == 0 and raw_steps:
        sep = ">>" if ">>" in raw_steps else ","
        parts = [p.strip() for p in raw_steps.split(sep) if p.strip()]
        created = store.decompose_task(key, parts, now_local(store.cfg))
        write_lock_status(store, now_local(store.cfg))
        show_osd(f"Added {len(created)} step(s) to {title}")
        opportunistic_background_sync(store.cfg)



def _run_rofi_task_submenu(store: PlanStore, key: str) -> None:
    row = store.get_task(key)
    if row is None:
        return
    est = int(row["estimate_min"] or store.cfg.default_estimate_minutes)
    actions = [
        ("focus", f"󰓾  Start Focus Session ({est}m · auto-DND)"),
        ("done", "󰄬  Mark Done"),
        ("steps", "󰉻  Decompose into timed steps…"),
        ("snooze_15", "󰅐  Snooze +15m"),
        ("snooze_tmr", "󰖛  Defer to Tomorrow 09:00"),
        ("delete", "󰧧  Delete Task"),
    ]
    rc, idx, _, _ = _rofi_prompt(
        str(row["title"])[:32],
        [a[1] for a in actions],
        mesg=f"<b>{html.escape(str(row['title']))}</b>  •  Project: {html.escape(str(row['project_name']))}",
        theme_str=ROFI_THEME_SUB,
    )
    if rc != 0 or idx < 0 or idx >= len(actions):
        return
    act = actions[idx][0]
    now = now_local(store.cfg)
    if act == "focus":
        focus_start(store, key, now)
    elif act == "done":
        store.mark_task_done(key, now, done=True)
        write_lock_status(store, now)
        show_osd(f"Done: {row['title']}")
        opportunistic_background_sync(store.cfg)
    elif act == "steps":
        _prompt_decompose_steps(store, key, str(row["title"]))
    elif act == "snooze_15":
        store.snooze_task(key, now + dt.timedelta(minutes=15), now)
        write_lock_status(store, now)
        show_osd(f"Snoozed +15m: {row['title']}")
        opportunistic_background_sync(store.cfg)
    elif act == "snooze_tmr":
        tmr = (now + dt.timedelta(days=1)).replace(hour=9, minute=0, second=0, microsecond=0)
        store.snooze_task(key, tmr, now)
        write_lock_status(store, now)
        show_osd(f"Deferred to tomorrow: {row['title']}")
        opportunistic_background_sync(store.cfg)
    elif act == "delete":
        store.delete_item(key, now)
        write_lock_status(store, now)
        show_osd(f"Deleted: {row['title']}")
        opportunistic_background_sync(store.cfg)



def _run_rofi_event_submenu(store: PlanStore, uid: str) -> None:
    actions = [("delete", "󰧧  Delete Calendar Event")]
    rc, idx, _, _ = _rofi_prompt("Event", [a[1] for a in actions], theme_str=ROFI_THEME_SUB)
    if rc == 0 and idx == 0:
        now = now_local(store.cfg)
        store.delete_item(uid, now)
        write_lock_status(store, now)
        show_osd("Deleted event")
        opportunistic_background_sync(store.cfg)

