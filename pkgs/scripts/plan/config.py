"""Configuration, constants, ISO helpers, and task metadata encoding."""

from __future__ import annotations

import datetime as dt
import json
import os
import re
import sys
import tempfile
import urllib.parse
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any
from zoneinfo import ZoneInfo


ZERO_GO_PREFIXES = ("0001-", "0000-", "1970-01-01T00:00:00")



META_TAG_RE = re.compile(r"<!--\s*junix-plan:(\{.*?\})\s*-->", re.DOTALL)



EMPTY_HTML_P_RE = re.compile(r"<p>\s*</p>", re.IGNORECASE)



WEEKDAY_FULL_MAP = {
    "mon": 0,
    "monday": 0,
    "montag": 0,
    "tue": 1,
    "tues": 1,
    "tuesday": 1,
    "dienstag": 1,
    "wed": 2,
    "wednesday": 2,
    "mittwoch": 2,
    "thu": 3,
    "thur": 3,
    "thurs": 3,
    "thursday": 3,
    "donnerstag": 3,
    "fri": 4,
    "friday": 4,
    "freitag": 4,
    "sat": 5,
    "saturday": 5,
    "samstag": 5,
    "sun": 6,
    "sunday": 6,
    "sonntag": 6,
}



WEEKDAY_SHORT_MAP = {
    "mo": 0,
    "tu": 1,
    "di": 1,
    "we": 2,
    "mi": 2,
    "th": 3,
    "do": 3,
    "fr": 4,
    "sa": 5,
    "su": 6,
    "so": 6,
}



WEEKDAY_MAP = {**WEEKDAY_FULL_MAP, **WEEKDAY_SHORT_MAP}



RRULE_DAY_MAP = {"MO": 0, "TU": 1, "WE": 2, "TH": 3, "FR": 4, "SA": 5, "SU": 6}



PRIORITY_ALIASES = {
    "low": 1,
    "l": 1,
    "med": 2,
    "medium": 2,
    "m": 2,
    "high": 3,
    "h": 3,
    "urgent": 4,
    "u": 4,
    "crit": 5,
    "critical": 5,
}



GERMAN_WEEKDAYS = ("Mo", "Di", "Mi", "Do", "Fr", "Sa", "So")



GERMAN_MONTHS = (
    "",
    "Jan",
    "Feb",
    "Mär",
    "Apr",
    "Mai",
    "Jun",
    "Jul",
    "Aug",
    "Sep",
    "Okt",
    "Nov",
    "Dez",
)



def _default_runtime_dir() -> Path:
    env_dir = os.environ.get("JUNIX_PLAN_RUNTIME_DIR") or os.environ.get("XDG_RUNTIME_DIR")
    if env_dir:
        return Path(env_dir)
    run_user = Path(f"/run/user/{os.getuid()}")
    return run_user if run_user.is_dir() else Path(f"/tmp/junix-plan-{os.getuid()}")



@dataclass
class PlanConfig:
    vikunja_url: str = "https://tasks.junixsrv.internal"
    radicale_url: str = "https://cal.junixsrv.internal"
    calendar_path: str = ""
    ca_cert: str = ""
    default_project: str = "Inbox"
    timezone: str = "Europe/Berlin"
    day_start_hour: int = 8
    day_end_hour: int = 22
    buffer_minutes: int = 5
    default_estimate_minutes: int = 25
    sync_interval_sec: int = 180
    auto_dnd: bool = True
    credentials_file: str = ""
    vikunja_token: str = ""
    radicale_user: str = ""
    radicale_password: str = ""
    config_dir: Path = field(default_factory=lambda: Path.home() / ".config/junix-plan")
    data_dir: Path = field(
        default_factory=lambda: Path.home() / ".local/share/junix-plan"
    )
    runtime_dir: Path = field(default_factory=_default_runtime_dir)

    @property
    def tz(self) -> ZoneInfo:
        try:
            return ZoneInfo(self.timezone)
        except Exception:
            return ZoneInfo("UTC")

    @property
    def db_path(self) -> Path:
        return self.data_dir / "state.db"

    @property
    def lock_status_path(self) -> Path:
        return self.runtime_dir / "junix-plan-lock.txt"

    @property
    def has_vikunja_creds(self) -> bool:
        return bool(self.vikunja_url and self.vikunja_token)

    @property
    def has_radicale_creds(self) -> bool:
        return bool(self.radicale_url and self.radicale_user and self.radicale_password)



def load_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        val = val.strip()
        if len(val) >= 2 and val[0] == val[-1] and val[0] in ("'", '"'):
            val = val[1:-1]
        values[key.strip()] = val
    return values



def load_config() -> PlanConfig:
    xdg_cfg = Path(os.environ.get("XDG_CONFIG_HOME") or (Path.home() / ".config"))
    xdg_data = Path(os.environ.get("XDG_DATA_HOME") or (Path.home() / ".local/share"))
    cfg_dir = Path(os.environ.get("JUNIX_PLAN_CONFIG_DIR") or (xdg_cfg / "junix-plan"))
    data_dir = Path(os.environ.get("JUNIX_PLAN_DATA_DIR") or (xdg_data / "junix-plan"))
    runtime_dir = _default_runtime_dir()

    cfg = PlanConfig(config_dir=cfg_dir, data_dir=data_dir, runtime_dir=runtime_dir)
    cfg_json = cfg_dir / "config.json"
    if cfg_json.is_file():
        try:
            raw = json.loads(cfg_json.read_text(encoding="utf-8"))
            for k in (
                "vikunja_url",
                "radicale_url",
                "calendar_path",
                "ca_cert",
                "default_project",
                "timezone",
                "day_start_hour",
                "day_end_hour",
                "buffer_minutes",
                "default_estimate_minutes",
                "sync_interval_sec",
                "auto_dnd",
                "credentials_file",
                "radicale_user",
            ):
                if k in raw and raw[k] is not None:
                    setattr(cfg, k, raw[k])
        except Exception as exc:
            print(f"warning: failed reading {cfg_json}: {exc}", file=sys.stderr)

    json_rad_user = cfg.radicale_user
    cred_candidates = [cfg_dir / "credentials.env"]
    if cfg.credentials_file:
        cred_candidates.append(Path(cfg.credentials_file))
    for cred_path in cred_candidates:
        env_vals = load_env_file(cred_path)
        if env_vals:
            cfg.vikunja_token = env_vals.get("VIKUNJA_TOKEN", cfg.vikunja_token)
            cfg.radicale_user = env_vals.get("RADICALE_USER", cfg.radicale_user)
            cfg.radicale_password = env_vals.get(
                "RADICALE_PASSWORD", cfg.radicale_password
            )
            if "VIKUNJA_URL" in env_vals:
                cfg.vikunja_url = env_vals["VIKUNJA_URL"]
            if "RADICALE_URL" in env_vals:
                cfg.radicale_url = env_vals["RADICALE_URL"]
            if "RADICALE_CALENDAR_PATH" in env_vals:
                cfg.calendar_path = env_vals["RADICALE_CALENDAR_PATH"]

    # Explicit environment overrides take highest precedence.
    cfg.vikunja_url = os.environ.get("VIKUNJA_URL", cfg.vikunja_url).rstrip("/")
    cfg.radicale_url = os.environ.get("RADICALE_URL", cfg.radicale_url).rstrip("/")
    cfg.vikunja_token = os.environ.get("VIKUNJA_TOKEN", cfg.vikunja_token)
    cfg.radicale_user = os.environ.get("RADICALE_USER", cfg.radicale_user)
    cfg.radicale_password = os.environ.get("RADICALE_PASSWORD", cfg.radicale_password)
    cfg.ca_cert = os.environ.get("JUNIX_PLAN_CA_CERT", cfg.ca_cert)
    if "RADICALE_CALENDAR_PATH" in os.environ:
        cfg.calendar_path = os.environ["RADICALE_CALENDAR_PATH"]
    elif (
        json_rad_user
        and cfg.radicale_user
        and cfg.radicale_user != json_rad_user
        and cfg.calendar_path.startswith(f"/{json_rad_user}/")
    ):
        tail_slug = cfg.calendar_path[len(f"/{json_rad_user}/") :]
        cfg.calendar_path = f"/{urllib.parse.quote(cfg.radicale_user)}/{tail_slug}"
    return cfg



def now_local(cfg: PlanConfig) -> dt.datetime:
    return dt.datetime.now(cfg.tz)



def to_utc_iso(value: dt.datetime | None) -> str | None:
    if value is None:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=dt.timezone.utc)
    return value.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")



def from_iso(value: str | None, tz: ZoneInfo) -> dt.datetime | None:
    if not value:
        return None
    for prefix in ZERO_GO_PREFIXES:
        if value.startswith(prefix):
            return None
    cleaned = value.strip()
    if cleaned.endswith("Z"):
        cleaned = cleaned[:-1] + "+00:00"
    try:
        parsed = dt.datetime.fromisoformat(cleaned)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        parsed = parsed.replace(tzinfo=tz)
    return parsed.astimezone(tz)



def atomic_write(path: Path, content: str, mode: int = 0o600) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w",
            encoding="utf-8",
            dir=path.parent,
            prefix=f".{path.name}.",
            delete=False,
        ) as handle:
            tmp_path = Path(handle.name)
            handle.write(content)
            handle.flush()
            os.fchmod(handle.fileno(), mode)
        os.replace(tmp_path, path)
    finally:
        if tmp_path is not None:
            tmp_path.unlink(missing_ok=True)



def encode_task_description(
    clean_desc: str,
    estimate_min: int | None,
    step_index: int | None,
    auto_slotted: bool = False,
    auto_start: str | None = None,
    auto_end: str | None = None,
) -> str:
    meta: dict[str, Any] = {}
    if estimate_min and estimate_min > 0:
        meta["est"] = int(estimate_min)
    if step_index is not None and step_index > 0:
        meta["step"] = int(step_index)
    if auto_slotted:
        meta["auto"] = 1
        if auto_start:
            meta["auto_s"] = auto_start
        if auto_end:
            meta["auto_e"] = auto_end
    base = (clean_desc or "").strip()
    if not meta:
        return base
    tag = f"<!-- junix-plan:{json.dumps(meta, separators=(',', ':'))} -->"
    return f"{base}\n\n{tag}" if base else tag



def _decode_task_meta_window(
    raw_desc: str | None,
) -> tuple[str | None, str | None]:
    if not raw_desc:
        return None, None
    match = META_TAG_RE.search(raw_desc)
    if not match:
        return None, None
    try:
        meta = json.loads(match.group(1))
        s_val = str(meta["auto_s"]) if meta.get("auto_s") else None
        e_val = str(meta["auto_e"]) if meta.get("auto_e") else None
        return s_val, e_val
    except Exception:
        return None, None



def decode_task_description(
    raw_desc: str | None,
) -> tuple[str, int | None, int | None, bool]:
    if not raw_desc:
        return "", None, None, False
    match = META_TAG_RE.search(raw_desc)
    if not match:
        return raw_desc.strip(), None, None, False
    stripped = (raw_desc[: match.start()] + raw_desc[match.end() :]).strip()
    clean = EMPTY_HTML_P_RE.sub("", stripped).strip()
    try:
        meta = json.loads(match.group(1))
        est = int(meta["est"]) if "est" in meta else None
        step = int(meta["step"]) if "step" in meta else None
        auto = bool(meta.get("auto"))
        return clean, est, step, auto
    except Exception:
        return raw_desc.strip(), None, None, False

