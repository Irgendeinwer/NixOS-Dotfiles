"""RFC 5545 iCalendar parser, RRULE expander, and serializer."""

from __future__ import annotations

import datetime as dt
import re
import uuid
from dataclasses import dataclass, field
from zoneinfo import ZoneInfo

from .config import RRULE_DAY_MAP


def unfold_ics(raw: str) -> list[str]:
    lines: list[str] = []
    for line in raw.replace("\r\n", "\n").replace("\r", "\n").split("\n"):
        if line.startswith((" ", "\t")) and lines:
            lines[-1] += line[1:]
        else:
            lines.append(line)
    return lines



ICS_UNESCAPE_RE = re.compile(r"\\([nN,;\\])")



def _unescape_ics_text(val: str) -> str:
    return ICS_UNESCAPE_RE.sub(
        lambda m: "\n" if m.group(1) in ("n", "N") else m.group(1),
        val,
    )



def _escape_ics_text(val: str) -> str:
    return (
        val.replace("\\", "\\\\")
        .replace(";", "\\;")
        .replace(",", "\\,")
        .replace("\n", "\\n")
    )



def parse_ics_datetime(val: str, params: dict[str, str], default_tz: ZoneInfo) -> tuple[dt.datetime, bool]:
    val = val.strip()
    if params.get("VALUE", "").upper() == "DATE" or len(val) == 8:
        d = dt.date(int(val[0:4]), int(val[4:6]), int(val[6:8]))
        return dt.datetime(d.year, d.month, d.day, 0, 0, tzinfo=default_tz), True
    tz = default_tz
    if "TZID" in params:
        try:
            tz = ZoneInfo(params["TZID"])
        except Exception:
            tz = default_tz
    if val.endswith("Z"):
        d_utc = dt.datetime.strptime(val, "%Y%m%dT%H%M%SZ").replace(tzinfo=dt.timezone.utc)
        return d_utc.astimezone(default_tz), False
    d_loc = dt.datetime.strptime(val[:15], "%Y%m%dT%H%M%S").replace(tzinfo=tz)
    return d_loc.astimezone(default_tz), False



def parse_ics_duration(val: str) -> dt.timedelta:
    m = re.match(
        r"^(?P<sign>-)?P(?:(?P<w>\d+)W)?(?:(?P<d>\d+)D)?(?:T(?:(?P<h>\d+)H)?(?:(?P<m>\d+)M)?(?:(?P<s>\d+)S)?)?$",
        val.strip().upper(),
    )
    if not m:
        return dt.timedelta(hours=1)
    delta = dt.timedelta(
        weeks=int(m.group("w") or 0),
        days=int(m.group("d") or 0),
        hours=int(m.group("h") or 0),
        minutes=int(m.group("m") or 0),
        seconds=int(m.group("s") or 0),
    )
    return -delta if m.group("sign") else delta



@dataclass
class IcsEvent:
    uid: str
    summary: str
    dtstart: dt.datetime
    dtend: dt.datetime
    all_day: bool = False
    location: str = ""
    description: str = ""
    rrule: str = ""
    exdates: set[dt.date] = field(default_factory=set)
    raw_ics: str = ""



def _split_ics_property(line: str) -> tuple[str, dict[str, str], str] | None:
    """Split an RFC 5545 content line on ':' and ';' outside double-quoted parameter values."""
    in_quotes = False
    colon_idx = -1
    for idx, ch in enumerate(line):
        if ch == '"':
            in_quotes = not in_quotes
        elif ch == ":" and not in_quotes:
            colon_idx = idx
            break
    if colon_idx < 0:
        return None
    left, value = line[:colon_idx], line[colon_idx + 1 :]
    parts: list[str] = []
    buf: list[str] = []
    in_quotes = False
    for ch in left:
        if ch == '"':
            in_quotes = not in_quotes
            buf.append(ch)
        elif ch == ";" and not in_quotes:
            parts.append("".join(buf))
            buf = []
        else:
            buf.append(ch)
    parts.append("".join(buf))
    name = parts[0].strip().upper()
    if not name:
        return None
    params: dict[str, str] = {}
    for p in parts[1:]:
        if "=" in p:
            pk, pv = p.split("=", 1)
            pv_clean = pv.strip()
            if len(pv_clean) >= 2 and pv_clean[0] == '"' and pv_clean[-1] == '"':
                pv_clean = pv_clean[1:-1]
            params[pk.strip().upper()] = pv_clean
    return name, params, value



def parse_ics_events(raw_ics: str, default_tz: ZoneInfo) -> list[IcsEvent]:
    events: list[IcsEvent] = []
    override_exdates: dict[str, set[dt.date]] = {}
    in_vevent = False
    subcomponent_depth = 0
    props: list[tuple[str, dict[str, str], str]] = []

    for line in unfold_ics(raw_ics):
        stripped = line.strip()
        upper = stripped.upper()
        if not in_vevent:
            if upper == "BEGIN:VEVENT":
                in_vevent = True
                subcomponent_depth = 0
                props = []
            continue
        if upper.startswith("BEGIN:"):
            subcomponent_depth += 1
            continue
        if upper == "END:VEVENT" and subcomponent_depth == 0:
            in_vevent = False
            ev, base_uid, rec_date = _build_ics_event(props, default_tz, raw_ics)
            if base_uid and rec_date is not None:
                override_exdates.setdefault(base_uid, set()).add(rec_date)
            if ev is not None:
                events.append(ev)
            continue
        if upper.startswith("END:") and subcomponent_depth > 0:
            subcomponent_depth -= 1
            continue
        if subcomponent_depth == 0:
            parsed_prop = _split_ics_property(line)
            if parsed_prop is not None:
                props.append(parsed_prop)

    for ev in events:
        if ev.uid in override_exdates:
            ev.exdates |= override_exdates[ev.uid]
    return events



def _build_ics_event(
    props: list[tuple[str, dict[str, str], str]], default_tz: ZoneInfo, raw_ics: str
) -> tuple[IcsEvent | None, str, dt.date | None]:
    uid = ""
    summary = "Untitled Event"
    location = ""
    description = ""
    rrule = ""
    status = ""
    dtstart: dt.datetime | None = None
    dtend: dt.datetime | None = None
    duration: dt.timedelta | None = None
    all_day = False
    recurrence_dt: dt.datetime | None = None
    has_recurrence_id = False
    exdates: set[dt.date] = set()

    for name, params, val in props:
        if name == "UID":
            uid = val.strip()
        elif name == "STATUS":
            status = val.strip().upper()
        elif name == "RECURRENCE-ID":
            has_recurrence_id = True
            try:
                recurrence_dt, _ = parse_ics_datetime(val, params, default_tz)
            except Exception:
                recurrence_dt = None
        elif name == "SUMMARY":
            summary = _unescape_ics_text(val.strip()) or "Untitled Event"
        elif name == "LOCATION":
            location = _unescape_ics_text(val.strip())
        elif name == "DESCRIPTION":
            description = _unescape_ics_text(val.strip())
        elif name == "RRULE":
            rrule = val.strip()
        elif name == "DTSTART":
            try:
                dtstart, all_day = parse_ics_datetime(val, params, default_tz)
            except Exception:
                return None, uid, None
        elif name == "DTEND":
            try:
                dtend, _ = parse_ics_datetime(val, params, default_tz)
            except Exception:
                dtend = None
        elif name == "DURATION":
            duration = parse_ics_duration(val)
        elif name == "EXDATE":
            for chunk in val.split(","):
                chunk = chunk.strip()
                if chunk:
                    try:
                        ex_dt, _ = parse_ics_datetime(chunk, params, default_tz)
                        exdates.add(ex_dt.date())
                    except Exception:
                        pass

    rec_date = (
        recurrence_dt.date()
        if recurrence_dt is not None
        else (dtstart.date() if (has_recurrence_id and dtstart is not None) else None)
    )
    if status == "CANCELLED":
        return None, uid, rec_date
    if dtstart is None:
        return None, uid, rec_date
    base_uid = uid
    if has_recurrence_id and uid:
        tag = recurrence_dt.strftime("%Y%m%dT%H%M") if recurrence_dt else dtstart.strftime("%Y%m%dT%H%M")
        uid = f"{uid}#override-{tag}"
    if not uid:
        uid = str(uuid.uuid4())
    if dtend is None:
        if duration is not None:
            dtend = dtstart + duration
        elif all_day:
            dtend = dtstart + dt.timedelta(days=1)
        else:
            dtend = dtstart + dt.timedelta(hours=1)
    return (
        IcsEvent(
            uid=uid,
            summary=summary,
            dtstart=dtstart,
            dtend=dtend,
            all_day=all_day,
            location=location,
            description=description,
            rrule=rrule,
            exdates=exdates,
            raw_ics=raw_ics,
        ),
        base_uid,
        rec_date,
    )



def build_ics_document(
    uid: str,
    summary: str,
    dtstart: dt.datetime,
    dtend: dt.datetime,
    tz_name: str,
    all_day: bool = False,
    location: str = "",
    description: str = "",
    rrule: str = "",
    exdates: set[dt.date] | list[dt.date] | None = None,
) -> str:
    stamp = dt.datetime.now(dt.timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    lines = [
        "BEGIN:VCALENDAR",
        "VERSION:2.0",
        "PRODID:-//Junix//Day Engine//EN",
        "BEGIN:VEVENT",
        f"UID:{uid}",
        f"DTSTAMP:{stamp}",
    ]
    local_tz = ZoneInfo(tz_name)
    s_loc = dtstart.astimezone(local_tz)
    e_loc = dtend.astimezone(local_tz)
    if all_day:
        lines.append(f"DTSTART;VALUE=DATE:{dtstart.strftime('%Y%m%d')}")
        lines.append(f"DTEND;VALUE=DATE:{dtend.strftime('%Y%m%d')}")
    else:
        lines.append(f"DTSTART;TZID={tz_name}:{s_loc.strftime('%Y%m%dT%H%M%S')}")
        lines.append(f"DTEND;TZID={tz_name}:{e_loc.strftime('%Y%m%dT%H%M%S')}")
    lines.append(f"SUMMARY:{_escape_ics_text(summary)}")
    if location:
        lines.append(f"LOCATION:{_escape_ics_text(location)}")
    if description:
        lines.append(f"DESCRIPTION:{_escape_ics_text(description)}")
    if rrule:
        lines.append(f"RRULE:{rrule}")
    if exdates:
        sorted_ex = sorted(set(exdates))
        if all_day:
            ex_vals = ",".join(d.strftime("%Y%m%d") for d in sorted_ex)
            lines.append(f"EXDATE;VALUE=DATE:{ex_vals}")
        else:
            clock_sfx = s_loc.strftime("%H%M%S")
            ex_vals = ",".join(f"{d.strftime('%Y%m%d')}T{clock_sfx}" for d in sorted_ex)
            lines.append(f"EXDATE;TZID={tz_name}:{ex_vals}")
    lines.extend(["END:VEVENT", "END:VCALENDAR", ""])
    return "\r\n".join(lines)



def _rrule_occurrence_on_start_date(
    ev: IcsEvent,
    start_local: dt.datetime,
    candidate_date: dt.date,
    parts: dict[str, str],
    until_dt: dt.datetime | None,
    until_is_date: bool,
    tz: ZoneInfo,
) -> dt.datetime | None:
    if candidate_date < start_local.date() or candidate_date in ev.exdates:
        return None
    if until_dt is not None and candidate_date > until_dt.date():
        return None

    freq = parts.get("FREQ", "")
    interval = max(1, int(parts.get("INTERVAL", "1") or "1"))
    count_limit = int(parts["COUNT"]) if "COUNT" in parts and parts["COUNT"].isdigit() else None
    byday_tokens = [
        tok[-2:] for tok in parts.get("BYDAY", "").split(",") if len(tok) >= 2 and tok[-2:] in RRULE_DAY_MAP
    ]

    matched = False
    if freq == "DAILY":
        days_diff = (candidate_date - start_local.date()).days
        if days_diff % interval == 0:
            if not byday_tokens or candidate_date.weekday() in [RRULE_DAY_MAP[d] for d in byday_tokens]:
                if count_limit is None or (days_diff // interval) < count_limit:
                    matched = True
    elif freq == "WEEKLY":
        allowed_wds = (
            [RRULE_DAY_MAP[d] for d in byday_tokens]
            if byday_tokens
            else [start_local.weekday()]
        )
        start_week_monday = start_local.date() - dt.timedelta(days=start_local.weekday())
        target_week_monday = candidate_date - dt.timedelta(days=candidate_date.weekday())
        weeks_diff = (target_week_monday - start_week_monday).days // 7
        if weeks_diff >= 0 and weeks_diff % interval == 0 and candidate_date.weekday() in allowed_wds:
            if count_limit is not None:
                occ = 0
                cur = start_local.date()
                while cur <= candidate_date and occ <= count_limit:
                    w = ((cur - dt.timedelta(days=cur.weekday())) - start_week_monday).days // 7
                    if w % interval == 0 and cur.weekday() in allowed_wds:
                        occ += 1
                    cur += dt.timedelta(days=1)
                matched = occ <= count_limit
            else:
                matched = True
    elif freq == "MONTHLY":
        months_diff = (candidate_date.year - start_local.year) * 12 + (
            candidate_date.month - start_local.month
        )
        if months_diff >= 0 and months_diff % interval == 0 and candidate_date.day == start_local.day:
            if count_limit is None or (months_diff // interval) < count_limit:
                matched = True
    elif freq == "YEARLY":
        years_diff = candidate_date.year - start_local.year
        if (
            years_diff >= 0
            and years_diff % interval == 0
            and (candidate_date.month, candidate_date.day) == (start_local.month, start_local.day)
        ):
            if count_limit is None or (years_diff // interval) < count_limit:
                matched = True

    if not matched:
        return None

    occ_start = dt.datetime(
        candidate_date.year,
        candidate_date.month,
        candidate_date.day,
        start_local.hour,
        start_local.minute,
        start_local.second,
        tzinfo=tz,
    )
    if until_dt is not None and not until_is_date and occ_start > until_dt:
        return None
    return occ_start



def expand_event_on_date(
    ev: IcsEvent, target_date: dt.date, tz: ZoneInfo
) -> list[tuple[dt.datetime, dt.datetime]]:
    start_local = ev.dtstart.astimezone(tz)
    end_local = ev.dtend.astimezone(tz)
    duration = max(dt.timedelta(minutes=5), end_local - start_local)
    day_begin = dt.datetime(target_date.year, target_date.month, target_date.day, 0, 0, tzinfo=tz)
    day_end = day_begin + dt.timedelta(days=1)

    if not ev.rrule:
        if start_local < day_end and end_local > day_begin:
            return [(start_local, end_local)]
        return []

    parts: dict[str, str] = {}
    for kv in ev.rrule.split(";"):
        if "=" in kv:
            k, v = kv.split("=", 1)
            parts[k.upper()] = v.upper()

    until_dt: dt.datetime | None = None
    until_is_date = False
    if "UNTIL" in parts:
        try:
            until_dt, until_is_date = parse_ics_datetime(parts["UNTIL"], {}, tz)
        except Exception:
            until_dt = None

    # Check prior start dates as well when a timed recurring event spans across midnight
    max_lookback_days = 0
    if not ev.all_day:
        end_offset_sec = (
            start_local.hour * 3600
            + start_local.minute * 60
            + start_local.second
            + duration.total_seconds()
        )
        if end_offset_sec > 86400:
            max_lookback_days = min(7, int((end_offset_sec - 1) // 86400))

    matches: list[tuple[dt.datetime, dt.datetime]] = []
    for back in range(max_lookback_days, -1, -1):
        cand_date = target_date - dt.timedelta(days=back)
        occ_start = _rrule_occurrence_on_start_date(
            ev, start_local, cand_date, parts, until_dt, until_is_date, tz
        )
        if occ_start is not None:
            occ_end = occ_start + duration
            if occ_start < day_end and occ_end > day_begin:
                matches.append((occ_start, occ_end))
    return matches

