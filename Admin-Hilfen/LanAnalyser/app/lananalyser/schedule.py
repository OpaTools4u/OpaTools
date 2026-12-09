"""Zeitplan: Regeln mit Wochentagen und Intervall bzw. festen Uhrzeiten; ein Hintergrund-Thread startet die Scans."""
from __future__ import annotations

import re
import threading
import time
from datetime import datetime, timedelta

from . import db, scanner

DAYS = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"]
INTERVALS = [5, 10, 15, 20, 30, 60, 120, 180, 240, 360, 480, 720]

STATE: dict = {"last_minute": None, "skipped": None}
_started = False


def _hm(s: str) -> int:
    m = re.fullmatch(r"\s*(\d{1,2}):(\d{2})\s*", s or "")
    if not m or int(m[1]) > 24 or int(m[2]) > 59 or (int(m[1]) == 24 and int(m[2]) > 0):
        raise ValueError(f"Ungültige Uhrzeit: {s!r}")
    return int(m[1]) * 60 + int(m[2])


def clean(rules: list[dict]) -> list[dict]:
    """Regeln aus der Oberfläche prüfen und vereinheitlichen."""
    out = []
    for i, r in enumerate(rules[:30]):
        days = sorted({int(d) for d in r.get("days") or [] if 0 <= int(d) <= 6})
        if not days:
            raise ValueError(f"Regel {i + 1}: mindestens einen Wochentag wählen")
        mode = "times" if r.get("mode") == "times" else "interval"
        rule = {"id": str(r.get("id") or f"r{int(time.time() * 1000)}{i}")[:40], "enabled": bool(r.get("enabled", True)),
                "name": str(r.get("name") or "").strip()[:60], "days": days, "mode": mode,
                "inventory": bool(r.get("inventory", True))}
        if mode == "interval":
            every = int(r.get("every") or 60)
            if every < 5:
                raise ValueError(f"Regel {i + 1}: kürzestes Intervall sind 5 Minuten")
            start, end = _hm(r.get("from") or "00:00"), _hm(r.get("to") or "24:00")
            if end <= start:
                raise ValueError(f"Regel {i + 1}: „bis“ muss nach „von“ liegen")
            rule.update(every=every, **{"from": f"{start // 60:02d}:{start % 60:02d}", "to": f"{end // 60:02d}:{end % 60:02d}"})
        else:
            times = sorted({_hm(t) % 1440 for t in re.split(r"[,;\s]+", ",".join(r.get("times") or []) if isinstance(r.get("times"), list) else str(r.get("times") or "")) if t})
            if not times:
                raise ValueError(f"Regel {i + 1}: mindestens eine Uhrzeit angeben")
            rule["times"] = [f"{t // 60:02d}:{t % 60:02d}" for t in times][:48]
        out.append(rule)
    return out


def due(rule: dict, dt: datetime) -> bool:
    if not rule.get("enabled") or dt.weekday() not in rule["days"]:
        return False
    m = dt.hour * 60 + dt.minute
    if rule["mode"] == "times":
        return f"{dt.hour:02d}:{dt.minute:02d}" in rule["times"]
    start, end = _hm(rule["from"]), _hm(rule["to"])
    # „bis“ ist inklusive (8–18 Uhr stündlich läuft auch um 18:00), außer bei 24:00
    return start <= m and (m <= end if end < 1440 else m < end) and (m - start) % rule["every"] == 0


def next_runs(rules: list[dict], count: int = 5, after: datetime | None = None) -> list[dict]:
    dt = (after or datetime.now()).replace(second=0, microsecond=0) + timedelta(minutes=1)
    out = []
    for _ in range(8 * 1440):
        hit = [r for r in rules if due(r, dt)]
        if hit:
            out.append({"at": dt.isoformat(), "rule": hit[0].get("name") or hit[0]["id"],
                        "inventory": any(r.get("inventory") for r in hit)})
            if len(out) >= count:
                break
        dt += timedelta(minutes=1)
    return out


def rules() -> list[dict]:
    return db.get_setting("schedules", []) or []


def _loop() -> None:
    while True:
        try:
            now = datetime.now()
            key = now.strftime("%Y-%m-%d %H:%M")
            if db.get_setting("schedule_enabled", True) and STATE["last_minute"] != key:
                hit = [r for r in rules() if due(r, now)]
                if hit:
                    STATE["last_minute"] = key  # höchstens ein Start pro Minute
                    inv = any(r.get("inventory") for r in hit)
                    label = hit[0].get("name") or "Zeitplan"
                    if not scanner.start(trigger=f"Zeitplan: {label}", inventory=inv):
                        STATE["skipped"] = {"at": now.isoformat(timespec="minutes"), "rule": label}
        except Exception as e:  # der Planer darf nie sterben
            print("Zeitplan-Fehler:", e)
        time.sleep(20 - datetime.now().second % 20 or 20)


def start_thread() -> None:
    global _started
    if _started:
        return
    _started = True
    threading.Thread(target=_loop, daemon=True, name="lananalyser-schedule").start()
