"""CLI parser, subcommand handlers, Dux Calendar provisioning, and entrypoint."""

from __future__ import annotations

import argparse
import datetime as dt
import getpass
import json
import os
import re
import shutil
import ssl
import subprocess
import sys
import urllib.error
from pathlib import Path

from .config import PlanConfig, atomic_write, from_iso, load_config, load_env_file, now_local
from .daemon import run_daemon
from .desktop import _format_block_span, _run_quiet, build_pulse_summary, focus_extend, focus_start, focus_stop, opportunistic_background_sync, write_lock_status
from .parser import parse_duration_token, parse_quick_capture
from .planner import commit_day_plan, compute_day_plan
from .rofi import run_rofi_capture_only, run_rofi_hub
from .store import PlanStore
from .sync import RadicaleClient, VikunjaClient, sync_all


def cmd_agenda(store: PlanStore, as_json: bool = False) -> int:
    now = now_local(store.cfg)
    plan = compute_day_plan(store, now)
    focus = store.get_focus()

    if as_json:
        payload = {
            "date": plan.date.isoformat(),
            "open_count": plan.open_count,
            "focus": dict(focus) if focus["active"] else None,
            "appointments": [
                {
                    "key": b.key,
                    "title": b.title,
                    "start": b.start.isoformat(),
                    "end": b.end.isoformat(),
                    "location": b.subtitle,
                }
                for b in plan.appointments
            ],
            "slotted": [
                {
                    "key": b.key,
                    "title": b.title,
                    "step": b.step_badge,
                    "start": b.start.isoformat(),
                    "end": b.end.isoformat(),
                    "note": b.partial_note,
                    "context": b.subtitle,
                }
                for b in plan.slotted
            ],
        }
        print(json.dumps(payload, indent=2))
        return 0

    print(f"=== Day Plan · {plan.date:%A, %d.%m.%Y} ({plan.open_count} open) ===")
    if focus["active"]:
        end_dt = from_iso(focus["ends_at"], store.cfg.tz)
        until_s = f"{end_dt:%H:%M}" if end_dt is not None else "?"
        print(f"  [FOCUS] {focus['title']} (until {until_s})")
    for ev in plan.all_day_events:
        print(f"  [ALL DAY] {ev.summary}")
    merged = sorted(
        plan.appointments + plan.slotted,
        key=lambda b: (b.start, 0 if b.kind == "event" else 1),
    )
    if not merged:
        print("  Schedule clear — no appointments or open tasks.")
    for b in merged:
        span = _format_block_span(b, plan.date, sep="-")
        if b.kind == "event":
            loc = f" @ {b.subtitle}" if b.subtitle else ""
            print(f"  {span}  [EVENT] {b.title}{loc}  ({b.key})")
        elif b.kind == "fixed_task":
            print(f"  {span}  [PINNED] {b.title} [{b.subtitle}]  ({b.key})")
        else:
            badge = f"{b.step_badge} " if b.step_badge else ""
            print(f"  {span}  [STEP]  {badge}{b.title} ({b.partial_note}) · {b.subtitle}  ({b.key})")
    if plan.unscheduled_tasks:
        print("\n  Backlog (beyond today's free windows):")
        for r in plan.unscheduled_tasks:
            print(f"    - {r['title']} [{r['project_name']}] ({r['local_key']})")
    return 0



def _add_dcal_caldav_account(
    dcal_exe: str,
    url: str,
    username: str,
    password: str,
    display_name: str,
    ca_cert: str = "",
) -> tuple[bool, str]:
    env = dict(os.environ)
    if ca_cert and "SSL_CERT_FILE" not in env and not Path("/etc/ssl/certs/ca-certificates.crt").is_file():
        env["SSL_CERT_FILE"] = ca_cert
    try:
        proc = subprocess.run(
            [
                dcal_exe,
                "account",
                "add",
                "caldav",
                "--url",
                url,
                "--username",
                username,
                "--name",
                display_name,
            ],
            input=f"{password}\n",
            capture_output=True,
            text=True,
            env=env,
            timeout=15.0,
            check=False,
        )
        if proc.returncode == 0:
            return True, ""
        detail = (proc.stderr or proc.stdout or "").strip()
        # Strip any echoed prompt prefix from readPassword when stdin is a pipe
        detail = re.sub(r"^Password:\s*", "", detail).strip()
        return False, detail or f"exit {proc.returncode}"
    except Exception as exc:
        return False, str(exc)



def _provision_dcal_accounts(cfg: PlanConfig) -> int:
    dcal_exe = shutil.which("dcal")
    if not dcal_exe:
        return 0
    rc = 0
    if cfg.has_radicale_creds:
        ok, err_msg = _add_dcal_caldav_account(
            dcal_exe,
            cfg.radicale_url,
            cfg.radicale_user,
            cfg.radicale_password,
            "Junix Calendar",
            ca_cert=cfg.ca_cert,
        )
        if ok:
            print(f"Dux Calendar OK: synced Radicale ({cfg.radicale_url})")
        else:
            print(f"warning: Dux Calendar Radicale setup failed ({err_msg})", file=sys.stderr)
            rc = 1
    if cfg.has_vikunja_creds:
        vk_dav_url = f"{cfg.vikunja_url.rstrip('/')}/dav/projects/"
        vk_user = cfg.radicale_user or getpass.getuser()
        ok, err_msg = _add_dcal_caldav_account(
            dcal_exe,
            vk_dav_url,
            vk_user,
            cfg.vikunja_token,
            "Junix Tasks",
            ca_cert=cfg.ca_cert,
        )
        if ok:
            print(f"Dux Calendar OK: synced Vikunja tasks ({vk_dav_url})")
        else:
            print(
                f"note: Dux Calendar Vikunja CalDAV skipped ({err_msg}); "
                "grant `caldav` scope on your Vikunja API token or create a CalDAV token "
                "under Settings -> CalDAV if you also want VTODO tasks inside Dux Calendar.",
                file=sys.stderr,
            )
    return rc



def cmd_auth(cfg: PlanConfig, args: argparse.Namespace) -> int:
    cred_path = cfg.config_dir / "credentials.env"
    if getattr(args, "dcal_only", False):
        reloaded = load_config()
        if not reloaded.has_radicale_creds and not reloaded.has_vikunja_creds:
            print(
                f"error: no saved credentials found in {cred_path}; run `plan auth` first.",
                file=sys.stderr,
            )
            return 1
        if not shutil.which("dcal"):
            print("error: `dcal` (Dux Calendar) is not installed on PATH.", file=sys.stderr)
            return 1
        return _provision_dcal_accounts(reloaded)

    existing_creds = load_env_file(cred_path)

    vk_token = (
        args.vikunja_token.strip()
        if args.vikunja_token is not None
        else getpass.getpass("Vikunja API Token (leave blank to skip): ").strip()
    )
    default_user = cfg.radicale_user or existing_creds.get("RADICALE_USER") or getpass.getuser()
    rad_user = (
        (args.radicale_user.strip() or default_user)
        if args.radicale_user is not None
        else (input(f"Radicale Username [{default_user}]: ").strip() or default_user)
    )
    rad_pass = (
        args.radicale_password.strip()
        if args.radicale_password is not None
        else getpass.getpass("Radicale Password (leave blank to skip): ").strip()
    )

    final_vk = vk_token or existing_creds.get("VIKUNJA_TOKEN", "")
    final_user = rad_user or existing_creds.get("RADICALE_USER", "")
    final_pass = rad_pass or existing_creds.get("RADICALE_PASSWORD", "")

    if cfg.credentials_file and Path(cfg.credentials_file).resolve() != cred_path.resolve():
        print(
            f"note: declarative credentialsFile ({cfg.credentials_file}) is configured; "
            f"writing interactive credentials to {cred_path} (overlaid by credentialsFile keys).",
            file=sys.stderr,
        )
    lines: list[str] = []
    if final_vk:
        lines.append(f"VIKUNJA_TOKEN={final_vk}")
    if final_user:
        lines.append(f"RADICALE_USER={final_user}")
    if final_pass:
        lines.append(f"RADICALE_PASSWORD={final_pass}")
    atomic_write(cred_path, ("\n".join(lines) + "\n") if lines else "", mode=0o600)
    print(f"Saved credentials to {cred_path} (0600).")

    reloaded = load_config()
    rc = 0
    if reloaded.has_vikunja_creds:
        try:
            projects = VikunjaClient(reloaded).list_projects()
            print(f"Vikunja OK: {len(projects)} project(s) accessible")
        except urllib.error.HTTPError as exc:
            print(
                f"error: Vikunja verification failed (HTTP {exc.code}): check token permissions "
                "(projects, tasks, task relations).",
                file=sys.stderr,
            )
            rc = 1
        except (urllib.error.URLError, OSError, ssl.SSLError) as exc:
            reason = getattr(exc, "reason", None) or exc
            print(
                f"error: Vikunja unreachable ({reason}); credentials remain saved at {cred_path}.",
                file=sys.stderr,
            )
            rc = 1
    if reloaded.has_radicale_creds:
        try:
            col = RadicaleClient(reloaded).ensure_calendar_collection()
            print(f"Radicale OK: calendar collection ready at {col}")
        except urllib.error.HTTPError as exc:
            print(
                f"error: Radicale verification failed (HTTP {exc.code}): check username/password.",
                file=sys.stderr,
            )
            rc = 1
        except (urllib.error.URLError, OSError, ssl.SSLError) as exc:
            reason = getattr(exc, "reason", None) or exc
            print(
                f"error: Radicale unreachable ({reason}); credentials remain saved at {cred_path}.",
                file=sys.stderr,
            )
            rc = 1
    if rc == 0:
        _provision_dcal_accounts(reloaded)
    return rc



def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="plan",
        description="Junix Day Engine: offline-first tasks, CalDAV events, step auto-slotter, and Hyprland HUD",
    )
    sub = p.add_subparsers(dest="cmd")

    p_add = sub.add_parser("add", help="Quick-add a task (supports >> steps, ~30m, !high, #project)")
    p_add.add_argument("text", nargs="+", help="Task specification")

    p_ev = sub.add_parser("event", help="Add a CalDAV appointment (@Location, HH:MM-HH:MM, weekly)")
    p_ev.add_argument("text", nargs="+", help="Appointment specification")

    p_dec = sub.add_parser("decompose", help="Split an existing task into ordered timed steps")
    p_dec.add_argument("key", help="Parent task key")
    p_dec.add_argument("steps", nargs="+", help="Ordered steps (e.g. 'Outline ~20m' 'Draft ~45m')")

    p_imp = sub.add_parser("import-ics", help="Import VEVENT appointments from an .ics file")
    p_imp.add_argument("path", help="Path to .ics file")

    p_ag = sub.add_parser("agenda", help="Show today's time-aware schedule & auto-slotted steps")
    p_ag.add_argument("--json", action="store_true", help="Emit JSON output")
    p_ag.add_argument("--commit", action="store_true", help="Write slotted times back to Vikunja")

    p_done = sub.add_parser("done", help="Mark a task or step complete")
    p_done.add_argument("key", help="Task local_key or remote_id")

    p_snz = sub.add_parser("snooze", help="Snooze a task (+15m, +1h, tomorrow)")
    p_snz.add_argument("key", help="Task key")
    p_snz.add_argument("when", nargs="?", default="15m", help="Duration like 15m, 1h, or 'tomorrow'")

    p_del = sub.add_parser("delete", help="Delete a task or event")
    p_del.add_argument("key", help="Task key or event UID")

    p_foc = sub.add_parser("focus", help="Control Focus sessions (with automatic Mako DND)")
    fsub = p_foc.add_subparsers(dest="focus_cmd")
    f_start = fsub.add_parser("start", help="Start focusing on a task/step")
    f_start.add_argument("key", help="Task/step key")
    f_start.add_argument("--minutes", type=int, default=None, help="Override focus minutes")
    fsub.add_parser("complete", help="Mark focused step done and restore DND")
    fsub.add_parser("stop", help="Stop focus without marking done")
    f_ext = fsub.add_parser("extend", help="Extend active focus session")
    f_ext.add_argument("minutes", nargs="?", type=int, default=10)
    fsub.add_parser("status", help="Show current focus status")

    sub.add_parser("pulse", help="Show barless Hyprland notification HUD (bound to SUPER+T)")
    sub.add_parser("lock-status", help="Print cached single-line status for hyprlock")

    p_rofi = sub.add_parser("rofi", help="Open interactive Gruvbox Rofi Day Hub")
    p_rofi.add_argument("--capture", action="store_true", help="Open direct quick-capture input")

    p_sync = sub.add_parser("sync", help="Synchronize offline queue with Vikunja & Radicale")
    p_sync.add_argument("--quiet", action="store_true")

    p_auth = sub.add_parser("auth", help="Configure Vikunja token & Radicale credentials")
    p_auth.add_argument("--vikunja-token", default=None)
    p_auth.add_argument("--radicale-user", default=None)
    p_auth.add_argument("--radicale-password", default=None)
    p_auth.add_argument(
        "--dcal-only",
        action="store_true",
        help="Provision Dux Calendar CalDAV accounts from saved credentials without prompting",
    )

    sub.add_parser("daemon", help="Run background sync, reminder, and Focus DND daemon")
    return p



def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    cfg = load_config()
    cmd = args.cmd or "agenda"

    if cmd == "auth":
        return cmd_auth(cfg, args)
    if cmd == "daemon":
        return run_daemon(cfg)
    if cmd == "lock-status":
        if cfg.lock_status_path.is_file():
            txt = cfg.lock_status_path.read_text(encoding="utf-8").strip()
            if txt:
                print(txt)
                return 0
        store = PlanStore(cfg)
        try:
            print(write_lock_status(store, now_local(cfg)))
            return 0
        finally:
            store.close()

    store = PlanStore(cfg)
    try:
        now = now_local(cfg)
        if cmd == "add":
            cap = parse_quick_capture(
                " ".join(args.text),
                now,
                default_kind="task",
                default_project=cfg.default_project,
                default_estimate_minutes=cfg.default_estimate_minutes,
            )
            if cap.kind == "event":
                uid = store.add_captured_event(cap, now)
                write_lock_status(store, now)
                opportunistic_background_sync(cfg)
                print(f"Added event {uid}: {cap.title} ({cap.start_at:%Y-%m-%d %H:%M})")
                return 0
            key = store.add_captured_task(cap, now)
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            steps_info = f" with {len(cap.steps)} step(s)" if cap.steps else ""
            print(f"Added task {key}: {cap.title}{steps_info}")
            return 0
        if cmd == "event":
            cap = parse_quick_capture(
                " ".join(args.text),
                now,
                default_kind="event",
                default_project=cfg.default_project,
                default_estimate_minutes=cfg.default_estimate_minutes,
            )
            uid = store.add_captured_event(cap, now)
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            print(f"Added event {uid}: {cap.title} ({cap.start_at:%Y-%m-%d %H:%M})")
            return 0
        if cmd == "decompose":
            try:
                keys = store.decompose_task(args.key, args.steps, now)
            except KeyError:
                print(f"Task not found: {args.key}", file=sys.stderr)
                return 1
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            print(f"Created {len(keys)} step(s): {', '.join(keys)}")
            return 0
        if cmd == "import-ics":
            raw = Path(args.path).read_text(encoding="utf-8")
            n = store.import_ics_text(raw, now)
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            print(f"Imported {n} event(s).")
            return 0
        if cmd == "agenda":
            if args.commit:
                plan = compute_day_plan(store, now)
                n = commit_day_plan(store, plan, now)
                opportunistic_background_sync(cfg)
                print(f"Committed {n} auto-slotted block(s) to Vikunja.")
            return cmd_agenda(store, as_json=args.json)
        if cmd == "done":
            updated = store.mark_task_done(args.key, now, done=True)
            if updated is None:
                print(f"Task not found: {args.key}", file=sys.stderr)
                return 1
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            print(f"Completed: {updated['title']}")
            return 0
        if cmd == "snooze":
            if args.when.lower() in ("tomorrow", "morgen"):
                until = (now + dt.timedelta(days=1)).replace(
                    hour=9, minute=0, second=0, microsecond=0
                )
            else:
                mins = parse_duration_token(args.when.lstrip("+"), require_tilde=False) or 15
                until = now + dt.timedelta(minutes=mins)
            updated = store.snooze_task(args.key, until, now)
            if updated is None:
                print(f"Task not found: {args.key}", file=sys.stderr)
                return 1
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            print(f"Snoozed {updated['title']} until {until:%Y-%m-%d %H:%M}")
            return 0
        if cmd == "delete":
            if not store.delete_item(args.key, now):
                print(f"Item not found: {args.key}", file=sys.stderr)
                return 1
            write_lock_status(store, now)
            opportunistic_background_sync(cfg)
            print(f"Deleted {args.key}")
            return 0
        if cmd == "focus":
            fcmd = args.focus_cmd or "status"
            if fcmd == "start":
                try:
                    print(focus_start(store, args.key, now, override_minutes=args.minutes))
                except KeyError:
                    print(f"Task not found: {args.key}", file=sys.stderr)
                    return 1
                return 0
            if fcmd == "complete":
                print(focus_stop(store, now, mark_done=True))
                opportunistic_background_sync(cfg)
                return 0
            if fcmd == "stop":
                print(focus_stop(store, now, mark_done=False))
                return 0
            if fcmd == "extend":
                print(focus_extend(store, args.minutes, now))
                return 0
            cur = store.get_focus()
            if not cur["active"]:
                print("Idle (no active focus session)")
            else:
                e_at = from_iso(cur["ends_at"], cfg.tz) or now
                rem = max(0, int(round((e_at - now).total_seconds() / 60.0)))
                print(f"Focusing: {cur['title']} ({rem}m remaining)")
            return 0
        if cmd == "pulse":
            header, body = build_pulse_summary(store, now)
            rc, _ = _run_quiet(["notify-send", "-a", "notify-send", "-t", "4500", header, body])
            if rc != 0:
                print(f"{header}\n{body}")
            return 0
        if cmd == "rofi":
            if args.capture:
                return run_rofi_capture_only(store)
            return run_rofi_hub(store)
        if cmd == "sync":
            res = sync_all(store, now)
            if not args.quiet:
                print(json.dumps(res, indent=2))
            return 1 if res["errors"] else 0
    finally:
        store.close()
    return 0

