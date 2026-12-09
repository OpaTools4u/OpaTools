"""F-Droid-Katalog: Index laden, durchsuchen, APKs mit Pruefsumme herunterladen."""
from __future__ import annotations

import hashlib
import json
import threading
import time
import urllib.request
from pathlib import Path

REPO = "https://f-droid.org/repo"
BASE = Path(__file__).resolve().parent
CACHE = BASE / "cache"
DOWNLOADS = BASE / "downloads"
SLIM = CACHE / "fdroid_slim.json"
MAX_AGE_H = 24
UA = {"User-Agent": "TV-Tool/1.0"}

_lock = threading.Lock()
_index: dict | None = None
status = {"state": "idle", "msg": "", "updated": None}


def _get(url: str, timeout: int = 60):
    return urllib.request.urlopen(urllib.request.Request(url, headers=UA), timeout=timeout)


def _loc(d, default=""):
    if not isinstance(d, dict):
        return d or default
    for k in ("de-DE", "de", "en-US", "en"):
        if d.get(k):
            return d[k]
    return next(iter(d.values()), default)


def _build_slim(raw: dict) -> dict:
    out = {}
    for pkg, p in raw["packages"].items():
        m = p.get("metadata", {})
        versions = []
        for v in p.get("versions", {}).values():
            man = v.get("manifest", {})
            versions.append({
                "vc": man.get("versionCode"), "vn": man.get("versionName"),
                "minSdk": man.get("usesSdk", {}).get("minSdkVersion", 1),
                "abis": man.get("nativecode", []),
                "file": v["file"]["name"], "sha256": v["file"]["sha256"], "size": v["file"].get("size", 0),
                "beta": bool(v.get("releaseChannels")),
                "anti": sorted((v.get("antiFeatures") or {}).keys()),
            })
        versions.sort(key=lambda x: x["vc"] or 0, reverse=True)
        icon = _loc(m.get("icon"), {})
        out[pkg] = {
            "name": _loc(m.get("name"), pkg), "summary": _loc(m.get("summary")),
            "icon": REPO + icon["name"] if isinstance(icon, dict) and icon.get("name") else "",
            "categories": m.get("categories", []), "updated": m.get("lastUpdated"),
            "web": m.get("webSite", ""), "versions": versions[:6],
        }
    return out


def refresh(force: bool = False) -> None:
    """Index laden (falls aelter als 24 h), Pruefsumme kontrollieren, schlanke Suchversion speichern."""
    global _index
    with _lock:
        if status["state"] == "loading":
            return
        status.update(state="loading", msg="Lade F-Droid-Katalog ...")
    try:
        CACHE.mkdir(exist_ok=True)
        fresh = SLIM.exists() and time.time() - SLIM.stat().st_mtime < MAX_AGE_H * 3600
        if force or not fresh:
            entry = json.load(_get(f"{REPO}/entry.json"))
            meta = entry["index"]
            h = hashlib.sha256()
            buf = bytearray()
            with _get(REPO + meta["name"], timeout=300) as r:
                while chunk := r.read(1 << 20):
                    h.update(chunk)
                    buf += chunk
                    status["msg"] = f"Lade F-Droid-Katalog ... {len(buf) / meta['size']:.0%}"
            if h.hexdigest() != meta["sha256"]:
                raise RuntimeError("Pruefsumme des F-Droid-Katalogs stimmt nicht")
            status["msg"] = "Bereite Katalog auf ..."
            slim = _build_slim(json.loads(buf))
            SLIM.write_text(json.dumps(slim, ensure_ascii=False), encoding="utf-8")
        _index = json.loads(SLIM.read_text(encoding="utf-8"))
        status.update(state="ready", msg=f"{len(_index)} Apps im Katalog", updated=SLIM.stat().st_mtime)
    except Exception as err:  # noqa: BLE001
        status.update(state="error", msg=f"F-Droid nicht erreichbar: {err}")
        if SLIM.exists() and _index is None:
            _index = json.loads(SLIM.read_text(encoding="utf-8"))


def ensure_loaded() -> None:
    if _index is None or (status["updated"] and time.time() - status["updated"] > MAX_AGE_H * 3600):
        threading.Thread(target=refresh, daemon=True).start()


def compatible(v: dict, sdk: int, abis: list[str]) -> bool:
    return v["minSdk"] <= sdk and (not v["abis"] or any(a in abis for a in v["abis"]))


def best_version(app: dict, sdk: int, abis: list[str]) -> dict | None:
    ok = [v for v in app["versions"] if compatible(v, sdk, abis)]
    stable = [v for v in ok if not v["beta"]]
    return (stable or ok or [None])[0]


def search(q: str, sdk: int = 99, abis: list[str] | None = None, limit: int = 40) -> list[dict]:
    if _index is None:
        return []
    abis = abis or []
    words = [w for w in q.lower().split() if w]
    hits = []
    for pkg, a in _index.items():
        name, summ = a["name"].lower(), (a["summary"] or "").lower()
        if not all(w in name or w in pkg.lower() or w in summ for w in words):
            continue
        score = sum(3 if w in name else 2 if w in pkg.lower() else 1 for w in words)
        if name == q.lower():
            score += 10
        v = best_version(a, sdk, abis) if abis else (a["versions"] or [None])[0]
        hits.append((score, a.get("updated") or 0, pkg, a, v))
    hits.sort(key=lambda h: (-h[0], -h[1]))
    return [{"package": pkg, "name": a["name"], "summary": a["summary"], "icon": a["icon"],
             "categories": a["categories"], "web": a["web"], "compatible": v is not None,
             "version": v, "latest": (a["versions"] or [None])[0]} for _, _, pkg, a, v in hits[:limit]]


def lookup(pkg: str) -> dict | None:
    return _index.get(pkg) if _index else None


def download(v: dict, progress=None) -> Path:
    """APK herunterladen und SHA-256 pruefen. Bereits vorhandene, korrekte Dateien werden wiederverwendet."""
    DOWNLOADS.mkdir(exist_ok=True)
    dest = DOWNLOADS / Path(v["file"]).name
    if dest.exists() and hashlib.sha256(dest.read_bytes()).hexdigest() == v["sha256"]:
        return dest
    tmp = dest.with_suffix(".part")
    h, done = hashlib.sha256(), 0
    with _get(REPO + v["file"], timeout=600) as r, tmp.open("wb") as f:
        while chunk := r.read(1 << 20):
            f.write(chunk)
            h.update(chunk)
            done += len(chunk)
            if progress and v.get("size"):
                progress(done / v["size"])
    if h.hexdigest() != v["sha256"]:
        tmp.unlink(missing_ok=True)
        raise RuntimeError("Pruefsumme der heruntergeladenen APK stimmt nicht, Datei verworfen.")
    tmp.replace(dest)
    return dest
