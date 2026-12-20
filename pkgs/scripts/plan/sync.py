"""Vikunja REST v1 and Radicale CalDAV sync engine."""

from __future__ import annotations

import base64
import datetime as dt
import fcntl
import hashlib
import json
import os
import re
import ssl
import time
import urllib.error
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import Any

from .config import PlanConfig, _decode_task_meta_window, decode_task_description, encode_task_description, from_iso, to_utc_iso
from .ics import build_ics_document, parse_ics_events
from .store import PlanStore


def build_ssl_context(cfg: PlanConfig) -> ssl.SSLContext:
    ctx = ssl.create_default_context()
    ca_candidates = [cfg.ca_cert] if cfg.ca_cert else []
    ca_candidates.append("/etc/ssl/certs/ca-certificates.crt")
    for candidate in ca_candidates:
        if candidate and Path(candidate).is_file():
            ctx.load_verify_locations(cafile=candidate)
            break
    return ctx



class VikunjaClient:
    def __init__(self, cfg: PlanConfig):
        self.cfg = cfg
        self.base = cfg.vikunja_url.rstrip("/")
        self.ssl_ctx = build_ssl_context(cfg)

    def _request_raw(
        self, method: str, path: str, payload: dict[str, Any] | None = None
    ) -> tuple[Any, dict[str, str]]:
        url = f"{self.base}{path}"
        body = json.dumps(payload).encode("utf-8") if payload is not None else None
        headers = {
            "Authorization": f"Bearer {self.cfg.vikunja_token}",
            "Accept": "application/json",
        }
        if body is not None:
            headers["Content-Type"] = "application/json"
        req = urllib.request.Request(url, data=body, headers=headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=8, context=self.ssl_ctx) as resp:
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                raw = resp.read().decode("utf-8")
                data = json.loads(raw) if raw.strip() else None
                return data, resp_headers
        except urllib.error.HTTPError as exc:
            exc.close()
            raise

    def _request(
        self, method: str, path: str, payload: dict[str, Any] | None = None
    ) -> Any:
        return self._request_raw(method, path, payload)[0]

    def _fetch_paginated(
        self, base_path: str, per_page: int = 200, max_pages: int = 200
    ) -> tuple[list[dict[str, Any]], bool]:
        all_items: list[dict[str, Any]] = []
        page = 1
        hit_cap = False
        sep = "&" if "?" in base_path else "?"
        while page <= max_pages:
            batch, hdrs = self._request_raw(
                "GET", f"{base_path}{sep}per_page={per_page}&page={page}"
            )
            if not isinstance(batch, list) or not batch:
                break
            all_items.extend(batch)
            total_pages_raw = hdrs.get("x-pagination-total-pages")
            if total_pages_raw and total_pages_raw.isdigit():
                total_pages = int(total_pages_raw)
                if page >= total_pages:
                    break
                if page == max_pages:
                    hit_cap = True
                    break
            else:
                # Without pagination headers, Vikunja defaults maxitemsperpage to 50.
                if len(batch) < 50:
                    break
                if page == max_pages:
                    hit_cap = True
                    break
            page += 1
        return all_items, hit_cap

    def verify_user(self) -> dict[str, Any]:
        return self._request("GET", "/api/v1/user")

    def list_projects(self) -> list[dict[str, Any]]:
        return self._fetch_paginated("/api/v1/projects")[0]

    def create_project(self, title: str) -> dict[str, Any]:
        return self._request("PUT", "/api/v1/projects", {"title": title})

    def list_all_tasks(self) -> tuple[list[dict[str, Any]], bool]:
        return self._fetch_paginated("/api/v1/tasks")

    def get_task(self, task_id: int) -> dict[str, Any] | None:
        res = self._request("GET", f"/api/v1/tasks/{task_id}")
        return res if isinstance(res, dict) else None

    def create_task(self, project_id: int, payload: dict[str, Any]) -> dict[str, Any]:
        return self._request("PUT", f"/api/v1/projects/{project_id}/tasks", payload)

    def update_task(self, task_id: int, payload: dict[str, Any]) -> dict[str, Any]:
        existing = self.get_task(task_id)
        merged = {**existing, **payload} if existing else payload
        return self._request("POST", f"/api/v1/tasks/{task_id}", merged)

    def delete_task(self, task_id: int) -> None:
        self._request("DELETE", f"/api/v1/tasks/{task_id}")

    def ensure_subtask_relation(self, parent_id: int, child_id: int) -> None:
        try:
            self._request(
                "PUT",
                f"/api/v1/tasks/{parent_id}/relations",
                {"other_task_id": child_id, "relation_kind": "subtask"},
            )
        except urllib.error.HTTPError as exc:
            # 400/409 if relation already exists, 404 if parent/child was deleted concurrently
            if exc.code not in (400, 404, 409):
                raise



class RadicaleClient:
    def __init__(self, cfg: PlanConfig):
        self.cfg = cfg
        self.base = cfg.radicale_url.rstrip("/")
        self.ssl_ctx = build_ssl_context(cfg)
        raw_creds = f"{cfg.radicale_user}:{cfg.radicale_password}".encode("utf-8")
        self.auth_header = "Basic " + base64.b64encode(raw_creds).decode("ascii")

    @property
    def collection_path(self) -> str:
        if self.cfg.calendar_path:
            p = self.cfg.calendar_path.strip("/")
            return f"/{p}/"
        return f"/{urllib.parse.quote(self.cfg.radicale_user)}/personal/"

    def _request(
        self,
        method: str,
        path: str,
        body: bytes | None = None,
        headers: dict[str, str] | None = None,
    ) -> tuple[int, dict[str, str], bytes]:
        url = path if path.startswith("http") else f"{self.base}{path}"
        req_headers = {"Authorization": self.auth_header}
        if headers:
            req_headers.update(headers)
        req = urllib.request.Request(url, data=body, headers=req_headers, method=method)
        try:
            with urllib.request.urlopen(req, timeout=8, context=self.ssl_ctx) as resp:
                resp_headers = {k.lower(): v for k, v in resp.headers.items()}
                return resp.status, resp_headers, resp.read()
        except urllib.error.HTTPError as exc:
            exc.close()
            raise

    def ensure_calendar_collection(self) -> str:
        col = self.collection_path
        propfind_xml = (
            '<?xml version="1.0" encoding="UTF-8" ?>'
            '<D:propfind xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
            "<D:prop><C:supported-calendar-component-set/></D:prop>"
            "</D:propfind>"
        ).encode("utf-8")
        vevent_only_prop = (
            "<C:supported-calendar-component-set>"
            '<C:comp name="VEVENT"/>'
            "</C:supported-calendar-component-set>"
        )
        try:
            _, _, prop_body = self._request(
                "PROPFIND",
                col,
                body=propfind_xml,
                headers={"Depth": "0", "Content-Type": "application/xml; charset=utf-8"},
            )
            # Restrict existing Radicale calendar collections to VEVENT so DAVx5
            # does not also expose Junix Calendar as a VTODO list in Tasks.org.
            if b"VTODO" in prop_body:
                patch_xml = (
                    '<?xml version="1.0" encoding="UTF-8" ?>'
                    '<D:propertyupdate xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                    f"<D:set><D:prop>{vevent_only_prop}</D:prop></D:set>"
                    "</D:propertyupdate>"
                ).encode("utf-8")
                try:
                    self._request(
                        "PROPPATCH",
                        col,
                        body=patch_xml,
                        headers={"Content-Type": "application/xml; charset=utf-8"},
                    )
                except urllib.error.HTTPError:
                    pass
            return col
        except urllib.error.HTTPError as exc:
            if exc.code != 404:
                raise
        mkcol_xml = (
            '<?xml version="1.0" encoding="UTF-8" ?>'
            '<C:mkcalendar xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
            "<D:set><D:prop>"
            "<D:displayname>Calendar</D:displayname>"
            f"{vevent_only_prop}"
            "</D:prop></D:set></C:mkcalendar>"
        ).encode("utf-8")
        try:
            self._request(
                "MKCALENDAR",
                col,
                body=mkcol_xml,
                headers={"Content-Type": "application/xml; charset=utf-8"},
            )
        except urllib.error.HTTPError:
            mkcol_dav = (
                '<?xml version="1.0" encoding="UTF-8" ?>'
                '<D:mkcol xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
                "<D:set><D:prop>"
                "<D:resourcetype><D:collection/><C:calendar/></D:resourcetype>"
                "<D:displayname>Calendar</D:displayname>"
                f"{vevent_only_prop}"
                "</D:prop></D:set></D:mkcol>"
            ).encode("utf-8")
            self._request(
                "MKCOL",
                col,
                body=mkcol_dav,
                headers={"Content-Type": "application/xml; charset=utf-8"},
            )
        return col

    def put_event(self, uid: str, raw_ics: str, href: str | None = None) -> tuple[str, str]:
        col = self.ensure_calendar_collection()
        safe_name = re.sub(r"[^A-Za-z0-9._@-]", "_", uid)
        if safe_name != uid:
            suffix = hashlib.sha256(uid.encode("utf-8")).hexdigest()[:12]
            safe_name = f"{safe_name[:120]}-{suffix}"
        target = href or f"{col}{safe_name}.ics"
        _, hdrs, _ = self._request(
            "PUT",
            target,
            body=raw_ics.encode("utf-8"),
            headers={"Content-Type": "text/calendar; charset=utf-8"},
        )
        return target, hdrs.get("etag", "")

    def delete_event(self, href: str) -> None:
        try:
            self._request("DELETE", href)
        except urllib.error.HTTPError as exc:
            if exc.code != 404:
                raise

    def fetch_all_vevents(self) -> list[tuple[str, str, str]]:
        col = self.ensure_calendar_collection()
        report_xml = (
            '<?xml version="1.0" encoding="utf-8" ?>'
            '<C:calendar-query xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav">'
            "<D:prop><D:getetag/><C:calendar-data/></D:prop>"
            '<C:filter><C:comp-filter name="VCALENDAR">'
            '<C:comp-filter name="VEVENT"/>'
            "</C:comp-filter></C:filter>"
            "</C:calendar-query>"
        ).encode("utf-8")
        _, _, raw = self._request(
            "REPORT",
            col,
            body=report_xml,
            headers={
                "Depth": "1",
                "Content-Type": "application/xml; charset=utf-8",
            },
        )
        root = ET.fromstring(raw.decode("utf-8"))
        ns = {"D": "DAV:", "C": "urn:ietf:params:xml:ns:caldav"}
        results: list[tuple[str, str, str]] = []
        for resp in root.findall("D:response", ns):
            href_el = resp.find("D:href", ns)
            etag_el = resp.find(".//D:getetag", ns)
            cdata_el = resp.find(".//C:calendar-data", ns)
            if href_el is not None and cdata_el is not None and cdata_el.text:
                results.append(
                    (
                        href_el.text.strip(),
                        (etag_el.text or "").strip() if etag_el is not None else "",
                        cdata_el.text,
                    )
                )
        return results



def _acquire_sync_lock(cfg: PlanConfig, timeout_sec: float = 25.0) -> int | None:
    cfg.runtime_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
    lock_path = cfg.runtime_dir / "junix-plan-sync.lock"
    fd = os.open(str(lock_path), os.O_CREAT | os.O_RDWR, 0o600)
    deadline = time.monotonic() + timeout_sec
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fd
        except BlockingIOError:
            if time.monotonic() >= deadline:
                os.close(fd)
                return None
            time.sleep(0.05)



def sync_all(store: PlanStore, now: dt.datetime) -> dict[str, Any]:
    cfg = store.cfg
    lock_fd = _acquire_sync_lock(cfg)
    if lock_fd is None:
        return {
            "vikunja": "locked",
            "radicale": "locked",
            "errors": ["sync lock busy"],
        }

    report: dict[str, Any] = {"vikunja": "skipped", "radicale": "skipped", "errors": []}
    try:
        if cfg.has_vikunja_creds:
            try:
                _sync_vikunja(store, VikunjaClient(cfg), now)
                report["vikunja"] = "ok"
            except Exception as exc:
                report["vikunja"] = "error"
                report["errors"].append(f"vikunja: {exc}")

        if cfg.has_radicale_creds:
            try:
                _sync_radicale(store, RadicaleClient(cfg), now)
                report["radicale"] = "ok"
            except Exception as exc:
                report["radicale"] = "error"
                report["errors"].append(f"radicale: {exc}")

        status_tag = "online" if not report["errors"] and (
            report["vikunja"] == "ok" or report["radicale"] == "ok"
        ) else ("offline" if report["errors"] else "local")
        store.set_meta("last_sync_state", status_tag)
        store.set_meta("last_sync_at", to_utc_iso(now) or "")
        from .desktop import write_lock_status

        write_lock_status(store, now)
        return report
    finally:
        try:
            fcntl.flock(lock_fd, fcntl.LOCK_UN)
        finally:
            os.close(lock_fd)



def _sync_vikunja(store: PlanStore, client: VikunjaClient, now: dt.datetime) -> None:
    cfg_default_proj = (store.cfg.default_project or "Inbox").strip() or "Inbox"
    projects = client.list_projects()
    if not projects:
        created_proj = client.create_project(cfg_default_proj)
        projects = [created_proj]
    proj_by_name = {str(p["title"]).lower(): int(p["id"]) for p in projects}
    proj_by_id = {int(p["id"]): str(p["title"]) for p in projects}
    default_proj_id = (
        proj_by_name.get(cfg_default_proj.lower())
        or proj_by_name.get("inbox")
        or int(projects[0]["id"])
    )

    for pid, ptitle in proj_by_id.items():
        store.conn.execute(
            "INSERT INTO projects (id, title) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET title = excluded.title",
            (pid, ptitle),
        )
    store.conn.commit()

    # 1. Push deletions first (never hold a SQLite write transaction across HTTP I/O!)
    del_rows = store.conn.execute(
        "SELECT * FROM tasks WHERE dirty_op = 'delete'"
    ).fetchall()
    for row in del_rows:
        if row["remote_id"] is not None:
            try:
                client.delete_task(int(row["remote_id"]))
            except urllib.error.HTTPError as exc:
                if exc.code != 404:
                    raise
        store.conn.execute("DELETE FROM tasks WHERE local_key = ?", (row["local_key"],))
        store.conn.commit()

    # 2. Push upserts (parents before child steps!)
    up_rows = store.conn.execute(
        """
        SELECT * FROM tasks
         WHERE dirty_op = 'upsert'
         ORDER BY CASE WHEN parent_key IS NULL THEN 0 ELSE 1 END ASC,
                  COALESCE(step_index, 0) ASC
        """
    ).fetchall()

    for row in up_rows:
        pname = (row["project_name"] or cfg_default_proj).strip()
        existing_pid = int(row["project_id"]) if row["project_id"] is not None else None
        pid = existing_pid if (existing_pid in proj_by_id) else proj_by_name.get(pname.lower())
        if pid is None:
            new_p = client.create_project(pname)
            pid = int(new_p["id"])
            proj_by_name[pname.lower()] = pid
            proj_by_id[pid] = pname
            store.conn.execute(
                "INSERT INTO projects (id, title) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET title = excluded.title",
                (pid, pname),
            )
            store.conn.commit()

        payload = {
            "title": row["title"],
            "description": encode_task_description(
                row["description"],
                row["estimate_min"],
                row["step_index"],
                auto_slotted=bool(row["auto_slotted"]),
                auto_start=row["start_at"],
                auto_end=row["end_at"],
            ),
            "done": bool(row["done"]),
            "priority": int(row["priority"] or 0),
            "due_date": row["due_at"] or "0001-01-01T00:00:00Z",
            "start_date": row["start_at"] or "0001-01-01T00:00:00Z",
            "end_date": row["end_at"] or "0001-01-01T00:00:00Z",
            "project_id": int(pid),
        }
        if row["remote_id"] is None:
            created = client.create_task(int(pid), payload)
            rid = int(created["id"])
            store.conn.execute(
                "UPDATE tasks SET remote_id = ?, project_id = ?, dirty_op = NULL WHERE local_key = ?",
                (rid, int(pid), row["local_key"]),
            )
            store.conn.commit()
        else:
            rid = int(row["remote_id"])
            try:
                client.update_task(rid, payload)
            except urllib.error.HTTPError as exc:
                if exc.code == 404:
                    # Task was deleted on Vikunja; drop orphaned local row instead of wedging sync
                    store.conn.execute(
                        "DELETE FROM tasks WHERE local_key = ?", (row["local_key"],)
                    )
                    store.conn.commit()
                    continue
                raise
            store.conn.execute(
                "UPDATE tasks SET project_id = ?, dirty_op = NULL WHERE local_key = ?",
                (int(pid), row["local_key"]),
            )
            store.conn.commit()

        if row["parent_key"]:
            parent_row = store.conn.execute(
                "SELECT remote_id FROM tasks WHERE local_key = ?",
                (row["parent_key"],),
            ).fetchone()
            if parent_row and parent_row["remote_id"] is not None:
                client.ensure_subtask_relation(int(parent_row["remote_id"]), rid)

    # 3. Pull remote tasks & reconcile parent/subtask relations
    remote_tasks, hit_page_cap = client.list_all_tasks()
    dirty_keys = {
        r["remote_id"]
        for r in store.conn.execute(
            "SELECT remote_id FROM tasks WHERE dirty_op IS NOT NULL AND remote_id IS NOT NULL"
        ).fetchall()
    }
    seen_remote_ids: set[int] = set()
    parent_remote_for_child: dict[int, int] = {}

    for rt in remote_tasks:
        rid = int(rt["id"])
        seen_remote_ids.add(rid)
        rel_map = rt.get("related_tasks") or {}
        if isinstance(rel_map, dict):
            for p_obj in rel_map.get("parenttask") or []:
                if isinstance(p_obj, dict) and "id" in p_obj:
                    parent_remote_for_child[rid] = int(p_obj["id"])
            for c_obj in rel_map.get("subtask") or []:
                if isinstance(c_obj, dict) and "id" in c_obj:
                    parent_remote_for_child[int(c_obj["id"])] = rid

        if rid in dirty_keys:
            continue

        clean_desc, est_min, step_idx, desc_auto = decode_task_description(
            rt.get("description")
        )
        meta_auto_s, meta_auto_e = _decode_task_meta_window(rt.get("description"))
        pid = int(rt.get("project_id") or default_proj_id)
        pname = proj_by_id.get(pid, cfg_default_proj)
        due_iso = to_utc_iso(from_iso(rt.get("due_date"), store.cfg.tz))
        start_iso = to_utc_iso(from_iso(rt.get("start_date"), store.cfg.tz))
        end_iso = to_utc_iso(from_iso(rt.get("end_date"), store.cfg.tz))
        updated_iso = to_utc_iso(from_iso(rt.get("updated"), store.cfg.tz)) or (
            to_utc_iso(now) or ""
        )
        meta_matches_window = bool(
            meta_auto_s and start_iso == meta_auto_s and end_iso == meta_auto_e
        )

        existing = store.conn.execute(
            "SELECT local_key, estimate_min, step_index, start_at, end_at, auto_slotted FROM tasks WHERE remote_id = ?",
            (rid,),
        ).fetchone()
        if existing:
            window_unchanged = (existing["start_at"] == start_iso and existing["end_at"] == end_iso)
            web_ui_pinned = False
            if start_iso is None:
                auto_flag = 0
            elif meta_auto_s is not None:
                auto_flag = 1 if (desc_auto and meta_matches_window) else 0
                if desc_auto and not meta_matches_window:
                    web_ui_pinned = True
            elif existing["auto_slotted"] and not window_unchanged:
                auto_flag = 0
                web_ui_pinned = True
            elif not existing["auto_slotted"] and window_unchanged:
                auto_flag = 0
            else:
                auto_flag = 1 if desc_auto else 0
            store.conn.execute(
                """
                UPDATE tasks
                   SET project_id = ?,
                       project_name = ?,
                       title = ?,
                       description = ?,
                       priority = ?,
                       estimate_min = COALESCE(?, estimate_min),
                       step_index = COALESCE(?, step_index),
                       due_at = ?,
                       start_at = ?,
                       end_at = ?,
                       auto_slotted = ?,
                       done = ?,
                       dirty_op = CASE WHEN ? THEN 'upsert' ELSE dirty_op END,
                       updated_at = ?
                 WHERE remote_id = ?
                """,
                (
                    pid,
                    pname,
                    rt.get("title") or "Untitled",
                    clean_desc,
                    int(rt.get("priority") or 0),
                    est_min,
                    step_idx,
                    due_iso,
                    start_iso,
                    end_iso,
                    auto_flag,
                    1 if rt.get("done") else 0,
                    1 if web_ui_pinned else 0,
                    updated_iso,
                    rid,
                ),
            )
        else:
            init_auto = 0
            if desc_auto and start_iso is not None:
                init_auto = 1 if (meta_auto_s is None or meta_matches_window) else 0
            store.conn.execute(
                """
                INSERT INTO tasks (
                  local_key, remote_id, project_id, project_name, title, description,
                  priority, estimate_min, step_index, due_at, start_at, end_at,
                  auto_slotted, done, dirty_op, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                """,
                (
                    f"vk-{rid}",
                    rid,
                    pid,
                    pname,
                    rt.get("title") or "Untitled",
                    clean_desc,
                    int(rt.get("priority") or 0),
                    est_min,
                    step_idx,
                    due_iso,
                    start_iso,
                    end_iso,
                    init_auto,
                    1 if rt.get("done") else 0,
                    updated_iso,
                ),
            )

    # Wire parent_key links from Vikunja relations (and clear stale links removed remotely)
    remote_to_local = {
        int(r["remote_id"]): str(r["local_key"])
        for r in store.conn.execute(
            "SELECT local_key, remote_id FROM tasks WHERE remote_id IS NOT NULL"
        ).fetchall()
    }
    linked_child_keys: set[str] = set()
    for child_rid, parent_rid in parent_remote_for_child.items():
        cl = remote_to_local.get(child_rid)
        pl = remote_to_local.get(parent_rid)
        if cl and pl:
            linked_child_keys.add(cl)
            store.conn.execute(
                "UPDATE tasks SET parent_key = ? WHERE local_key = ? AND dirty_op IS NULL",
                (pl, cl),
            )
    for rid, lkey in remote_to_local.items():
        if rid in seen_remote_ids and lkey not in linked_child_keys and rid not in dirty_keys:
            store.conn.execute(
                """
                UPDATE tasks
                   SET parent_key = NULL
                 WHERE local_key = ?
                   AND dirty_op IS NULL
                   AND parent_key IN (SELECT local_key FROM tasks WHERE remote_id IS NOT NULL)
                """,
                (lkey,),
            )

    # Prune synced tasks deleted on another device (only when full task list was fetched)
    if not hit_page_cap:
        for rid, lkey in list(remote_to_local.items()):
            if rid not in seen_remote_ids and rid not in dirty_keys:
                store.conn.execute(
                    "DELETE FROM tasks WHERE local_key = ? AND dirty_op IS NULL", (lkey,)
                )
    store.conn.commit()

    # Release active Focus / owned DND if the focused task was completed or deleted remotely
    cur_foc = store.get_focus()
    if cur_foc["active"] and cur_foc["task_key"]:
        foc_row = store.get_task(str(cur_foc["task_key"]))
        if foc_row is None or bool(foc_row["done"]):
            from .desktop import focus_stop

            focus_stop(store, now, mark_done=False, quiet_osd=True)



def _sync_radicale(store: PlanStore, client: RadicaleClient, now: dt.datetime) -> None:
    del_rows = store.conn.execute(
        "SELECT * FROM events WHERE dirty_op = 'delete'"
    ).fetchall()
    for row in del_rows:
        if row["href"]:
            client.delete_event(str(row["href"]))
        store.conn.execute("DELETE FROM events WHERE uid = ?", (row["uid"],))
        store.conn.commit()

    up_rows = store.conn.execute(
        "SELECT * FROM events WHERE dirty_op = 'upsert'"
    ).fetchall()
    for row in up_rows:
        raw_ics = row["raw_ics"]
        if not raw_ics:
            dtstart = from_iso(row["dtstart"], store.cfg.tz) or now
            dtend = from_iso(row["dtend"], store.cfg.tz) or (dtstart + dt.timedelta(hours=1))
            ex_dates = [
                dt.date.fromisoformat(s)
                for s in (row["exdates"] or "").split(",")
                if s.strip()
            ]
            raw_ics = build_ics_document(
                uid=row["uid"],
                summary=row["summary"],
                dtstart=dtstart,
                dtend=dtend,
                tz_name=store.cfg.timezone,
                all_day=bool(row["all_day"]),
                location=row["location"] or "",
                description=row["description"] or "",
                rrule=row["rrule"] or "",
                exdates=ex_dates,
            )
        href, etag = client.put_event(row["uid"], raw_ics, row["href"] or None)
        store.conn.execute(
            "UPDATE events SET href = ?, etag = ?, raw_ics = ?, dirty_op = NULL WHERE uid = ?",
            (href, etag, raw_ics, row["uid"]),
        )
        store.conn.commit()

    dirty_uids = {
        r["uid"]
        for r in store.conn.execute(
            "SELECT uid FROM events WHERE dirty_op IS NOT NULL"
        ).fetchall()
    }
    seen_uids: set[str] = set()
    stamp = to_utc_iso(now) or ""

    for href, etag, cdata in client.fetch_all_vevents():
        for ev in parse_ics_events(cdata, store.cfg.tz):
            seen_uids.add(ev.uid)
            if ev.uid in dirty_uids:
                continue
            ex_str = ",".join(sorted(d.isoformat() for d in ev.exdates))
            store.conn.execute(
                """
                INSERT INTO events (
                  uid, href, etag, summary, location, description,
                  dtstart, dtend, all_day, rrule, exdates, raw_ics, dirty_op, updated_at
                ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?)
                ON CONFLICT(uid) DO UPDATE SET
                  href = excluded.href,
                  etag = excluded.etag,
                  summary = excluded.summary,
                  location = excluded.location,
                  description = excluded.description,
                  dtstart = excluded.dtstart,
                  dtend = excluded.dtend,
                  all_day = excluded.all_day,
                  rrule = excluded.rrule,
                  exdates = excluded.exdates,
                  raw_ics = excluded.raw_ics,
                  updated_at = excluded.updated_at
                """,
                (
                    ev.uid,
                    href,
                    etag,
                    ev.summary,
                    ev.location,
                    ev.description,
                    to_utc_iso(ev.dtstart) or "",
                    to_utc_iso(ev.dtend) or "",
                    1 if ev.all_day else 0,
                    ev.rrule,
                    ex_str,
                    cdata,
                    stamp,
                ),
            )

    existing_synced = store.conn.execute(
        "SELECT uid FROM events WHERE dirty_op IS NULL AND href IS NOT NULL"
    ).fetchall()
    for row in existing_synced:
        if row["uid"] not in seen_uids:
            store.conn.execute("DELETE FROM events WHERE uid = ?", (row["uid"],))
    store.conn.commit()

