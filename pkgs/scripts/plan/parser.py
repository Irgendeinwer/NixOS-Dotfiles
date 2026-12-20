"""Natural-language quick-capture parser."""

from __future__ import annotations

import datetime as dt
import re
from dataclasses import dataclass, field
from zoneinfo import ZoneInfo

from .config import PRIORITY_ALIASES, WEEKDAY_FULL_MAP, WEEKDAY_SHORT_MAP


@dataclass
class ParsedStep:
    title: str
    estimate_min: int | None = None



@dataclass
class ParsedCapture:
    kind: str  # "task" or "event"
    title: str
    project: str = "Inbox"
    priority: int = 0
    estimate_min: int | None = None
    due_at: dt.datetime | None = None
    start_at: dt.datetime | None = None
    end_at: dt.datetime | None = None
    all_day: bool = False
    location: str = ""
    rrule: str = ""
    steps: list[ParsedStep] = field(default_factory=list)



DURATION_TOKEN_RE = re.compile(
    r"^~?(?:(?P<h>\d+(?:\.\d+)?)h)?(?:(?P<m>\d+)m)?$", re.IGNORECASE
)



TIME_RANGE_RE = re.compile(
    r"^(?P<sh>\d{1,2}):(?P<sm>\d{2})-(?P<eh>\d{1,2}):(?P<em>\d{2})$"
)



TIME_SINGLE_RE = re.compile(r"^(?P<h>\d{1,2}):(?P<m>\d{2})$")



ISO_DATE_RE = re.compile(r"^(?P<y>\d{4})-(?P<m>\d{2})-(?P<d>\d{2})$")



DE_DATE_RE = re.compile(r"^(?P<d>\d{1,2})\.(?P<m>\d{1,2})\.(?P<y>\d{4})?$")



def parse_duration_token(token: str, require_tilde: bool = True) -> int | None:
    if require_tilde and not token.startswith("~"):
        return None
    body = token[1:] if token.startswith("~") else token
    if not body:
        return None
    m = DURATION_TOKEN_RE.match(body)
    if not m or (m.group("h") is None and m.group("m") is None):
        return None
    minutes = 0.0
    if m.group("h") is not None:
        minutes += float(m.group("h")) * 60.0
    if m.group("m") is not None:
        minutes += float(m.group("m"))
    res = int(round(minutes))
    return res if res > 0 else None



def _next_is_clock_token(tokens: list[str], idx: int) -> bool:
    if idx + 1 >= len(tokens):
        return False
    nxt = tokens[idx + 1]
    return bool(TIME_RANGE_RE.match(nxt) or TIME_SINGLE_RE.match(nxt))



def _is_meta_tail(tokens: list[str], start_idx: int, kind: str) -> bool:
    """Return True if all tokens from start_idx onward are scheduling/metadata modifiers (not prose)."""
    j = start_idx
    seen_clock = False
    while j < len(tokens):
        t = tokens[j]
        low = t.lower()
        if low == "in" and j + 1 < len(tokens) and parse_duration_token(tokens[j + 1], require_tilde=False) is not None:
            seen_clock = True
            j += 2
            continue
        if parse_duration_token(t, require_tilde=(kind == "task" or not seen_clock)) is not None:
            j += 1
            continue
        if t.startswith("!") and len(t) > 1:
            bangs = t.lstrip("!")
            if not bangs or (bangs.isdigit() and 1 <= int(bangs) <= 5) or bangs.lower() in PRIORITY_ALIASES:
                j += 1
                continue
        if t.startswith("#") and len(t) > 1:
            j += 1
            continue
        if kind == "event" and t.startswith("@") and len(t) > 1:
            j += 1
            continue
        if kind == "event" and low in ("daily", "weekly", "biweekly", "monthly", "yearly"):
            j += 1
            continue
        if TIME_RANGE_RE.match(t) or TIME_SINGLE_RE.match(t):
            seen_clock = True
            j += 1
            continue
        return False
    return True



def _resolve_weekday(base_date: dt.date, target_wd: int) -> dt.date:
    delta = (target_wd - base_date.weekday()) % 7
    if delta == 0:
        delta = 7
    return base_date + dt.timedelta(days=delta)



def parse_step_segment(raw: str) -> ParsedStep:
    words: list[str] = []
    est: int | None = None
    for tok in raw.strip().split():
        dur = parse_duration_token(tok, require_tilde=True)
        if dur is not None:
            est = dur
        else:
            words.append(tok)
    return ParsedStep(title=" ".join(words).strip(), estimate_min=est)



def parse_quick_capture(
    text: str,
    ref: dt.datetime,
    default_kind: str = "task",
    default_project: str = "Inbox",
    default_estimate_minutes: int = 25,
) -> ParsedCapture:
    raw = text.strip()
    kind = default_kind
    if raw.startswith("+"):
        kind = "task"
        raw = raw[1:].strip()
    elif raw.startswith("@"):
        kind = "event"
        raw = raw[1:].strip()

    step_parts = [seg.strip() for seg in raw.split(">>")] if ">>" in raw else [raw]
    head = step_parts[0]
    parsed_steps = [
        ps for ps in (parse_step_segment(seg) for seg in step_parts[1:]) if ps.title
    ]

    tokens = head.split()
    title_words: list[str] = []
    project = default_project or "Inbox"
    priority = 0
    estimate_min: int | None = None
    chosen_date: dt.date | None = None
    start_clock: tuple[int, int] | None = None
    end_clock: tuple[int, int] | None = None
    rel_delta: dt.timedelta | None = None
    location = ""
    rrule = ""

    i = 0
    while i < len(tokens):
        tok = tokens[i]
        low = tok.lower()

        # Relative "in 30m" / "in 2h"
        if low == "in" and i + 1 < len(tokens):
            rel_min = parse_duration_token(tokens[i + 1], require_tilde=False)
            if rel_min is not None:
                rel_delta = dt.timedelta(minutes=rel_min)
                i += 2
                continue

        # Duration estimate "~45m", "~1.5h" (or trailing bare "90m" after an event clock/relative time)
        dur = parse_duration_token(
            tok,
            require_tilde=(kind == "task" or (start_clock is None and rel_delta is None)),
        )
        if dur is not None:
            estimate_min = dur
            i += 1
            continue

        # Priority "!1".."!5", "!high", "!!!"
        if tok.startswith("!") and len(tok) > 1:
            bangs = tok.lstrip("!")
            if not bangs:
                priority = min(5, len(tok))
                i += 1
                continue
            if bangs.isdigit() and 1 <= int(bangs) <= 5:
                priority = int(bangs)
                i += 1
                continue
            if bangs.lower() in PRIORITY_ALIASES:
                priority = PRIORITY_ALIASES[bangs.lower()]
                i += 1
                continue

        # Project "#uni"
        if tok.startswith("#") and len(tok) > 1:
            project = tok[1:]
            i += 1
            continue

        # Event location "@Room-101"
        if kind == "event" and tok.startswith("@") and len(tok) > 1:
            location = tok[1:].replace("_", " ")
            i += 1
            continue

        # Event recurrence keywords (only after at least one title word so "@ Weekly Seminar ... weekly" keeps "Weekly Seminar")
        if (
            kind == "event"
            and title_words
            and low in ("daily", "weekly", "biweekly", "monthly", "yearly")
        ):
            if low == "biweekly":
                rrule = "FREQ=WEEKLY;INTERVAL=2"
            else:
                rrule = f"FREQ={low.upper()}"
            i += 1
            continue

        # Date keywords (only after at least one title word and when followed solely by metadata,
        # preventing prose words like "+ Do laundry", "+ We need to go", "+ Check Sat receiver ~20m",
        # or "+ Section 1.2. notes" from being eaten as dates!)
        in_date_zone = bool(title_words) and _is_meta_tail(tokens, i + 1, kind)
        has_date_prep = bool(title_words and title_words[-1].lower() in ("am", "on"))

        if in_date_zone and low in ("today", "heute"):
            if has_date_prep:
                title_words.pop()
            chosen_date = ref.date()
            i += 1
            continue
        if in_date_zone and low in ("tomorrow", "tmr", "morgen"):
            if has_date_prep:
                title_words.pop()
            chosen_date = ref.date() + dt.timedelta(days=1)
            i += 1
            continue
        if in_date_zone and low == "übermorgen":
            if has_date_prep:
                title_words.pop()
            chosen_date = ref.date() + dt.timedelta(days=2)
            i += 1
            continue
        if in_date_zone and low in WEEKDAY_FULL_MAP:
            if has_date_prep:
                title_words.pop()
            chosen_date = _resolve_weekday(ref.date(), WEEKDAY_FULL_MAP[low])
            i += 1
            continue
        if in_date_zone and low in WEEKDAY_SHORT_MAP:
            # 2-letter codes ("do", "we", "so", "sa", ...) collide with common words unless anchored
            # by a clock ("Do 14:00"), preposition ("am Do" / "on Fr"), or capitalized non-English code ("Fr", "Di", "Mi", "Mo", "Sa")
            if (
                _next_is_clock_token(tokens, i)
                or has_date_prep
                or (low not in ("do", "we", "so", "tu", "th", "su") and tok[0].isupper())
            ):
                if has_date_prep:
                    title_words.pop()
                chosen_date = _resolve_weekday(ref.date(), WEEKDAY_SHORT_MAP[low])
                i += 1
                continue

        m_iso = ISO_DATE_RE.match(tok)
        if m_iso:
            try:
                chosen_date = dt.date(
                    int(m_iso.group("y")), int(m_iso.group("m")), int(m_iso.group("d"))
                )
                if has_date_prep:
                    title_words.pop()
                i += 1
                continue
            except ValueError:
                pass

        m_de = DE_DATE_RE.match(tok)
        if m_de:
            yr_raw = m_de.group("y")
            has_two_digit_part = len(m_de.group("d")) == 2 or len(m_de.group("m")) == 2
            if yr_raw or (
                in_date_zone
                and (_next_is_clock_token(tokens, i) or has_two_digit_part or has_date_prep)
            ):
                try:
                    yr = ref.year if not yr_raw else int(yr_raw)
                    candidate = dt.date(yr, int(m_de.group("m")), int(m_de.group("d")))
                    if not yr_raw and candidate < ref.date():
                        candidate = dt.date(yr + 1, candidate.month, candidate.day)
                    if has_date_prep:
                        title_words.pop()
                    chosen_date = candidate
                    i += 1
                    continue
                except ValueError:
                    pass

        # Time range "14:00-15:30"
        m_rng = TIME_RANGE_RE.match(tok)
        if m_rng:
            sh, sm = int(m_rng.group("sh")), int(m_rng.group("sm"))
            eh, em = int(m_rng.group("eh")), int(m_rng.group("em"))
            if 0 <= sh <= 23 and 0 <= sm <= 59 and 0 <= eh <= 23 and 0 <= em <= 59:
                start_clock = (sh, sm)
                end_clock = (eh, em)
                i += 1
                continue

        # Single clock "14:30"
        m_clk = TIME_SINGLE_RE.match(tok)
        if m_clk:
            hh, mm = int(m_clk.group("h")), int(m_clk.group("m"))
            if 0 <= hh <= 23 and 0 <= mm <= 59:
                start_clock = (hh, mm)
                i += 1
                continue

        title_words.append(tok)
        i += 1

    title = " ".join(title_words).strip() or "Untitled"
    tz = ref.tzinfo or ZoneInfo("UTC")

    due_at: dt.datetime | None = None
    start_at: dt.datetime | None = None
    end_at: dt.datetime | None = None
    all_day = False

    if rel_delta is not None:
        target_dt = (ref + rel_delta).replace(second=0, microsecond=0)
        if kind == "event":
            start_at = target_dt
            end_at = target_dt + dt.timedelta(minutes=estimate_min or 60)
        else:
            due_at = target_dt
    elif chosen_date is not None or start_clock is not None:
        base_d = chosen_date or ref.date()
        if start_clock is not None and chosen_date is None:
            candidate_dt = dt.datetime(
                base_d.year, base_d.month, base_d.day, start_clock[0], start_clock[1], tzinfo=tz
            )
            if candidate_dt < ref - dt.timedelta(minutes=5):
                base_d = base_d + dt.timedelta(days=1)

        if kind == "event":
            if start_clock is not None:
                start_at = dt.datetime(
                    base_d.year, base_d.month, base_d.day, start_clock[0], start_clock[1], tzinfo=tz
                )
                if end_clock is not None:
                    end_at = dt.datetime(
                        base_d.year, base_d.month, base_d.day, end_clock[0], end_clock[1], tzinfo=tz
                    )
                    if end_at <= start_at:
                        end_at += dt.timedelta(days=1)
                else:
                    end_at = start_at + dt.timedelta(minutes=estimate_min or 60)
            else:
                all_day = True
                start_at = dt.datetime(base_d.year, base_d.month, base_d.day, 0, 0, tzinfo=tz)
                end_at = start_at + dt.timedelta(days=1)
        else:
            if end_clock is not None and start_clock is not None:
                start_at = dt.datetime(
                    base_d.year, base_d.month, base_d.day, start_clock[0], start_clock[1], tzinfo=tz
                )
                end_at = dt.datetime(
                    base_d.year, base_d.month, base_d.day, end_clock[0], end_clock[1], tzinfo=tz
                )
                if end_at <= start_at:
                    end_at += dt.timedelta(days=1)
                due_at = end_at
                if estimate_min is None:
                    estimate_min = int((end_at - start_at).total_seconds() // 60)
            elif start_clock is not None:
                due_at = dt.datetime(
                    base_d.year, base_d.month, base_d.day, start_clock[0], start_clock[1], tzinfo=tz
                )
            else:
                due_at = dt.datetime(base_d.year, base_d.month, base_d.day, 18, 0, tzinfo=tz)
    elif kind == "event":
        start_at = (ref + dt.timedelta(hours=1)).replace(minute=0, second=0, microsecond=0)
        end_at = start_at + dt.timedelta(minutes=estimate_min or 60)

    if parsed_steps and estimate_min is None:
        step_total = sum(
            s.estimate_min or default_estimate_minutes for s in parsed_steps
        )
        estimate_min = step_total

    return ParsedCapture(
        kind=kind,
        title=title,
        project=project,
        priority=priority,
        estimate_min=estimate_min,
        due_at=due_at,
        start_at=start_at,
        end_at=end_at,
        all_day=all_day,
        location=location,
        rrule=rrule,
        steps=parsed_steps,
    )

