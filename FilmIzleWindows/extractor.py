"""
hdfilmkedisi.com -> Local HLS proxy & extractor + diziXX.life auto domain discovery.
Pure Python 3 standard library (zero pip dependencies).
Works on Windows (mpv/VLC), macOS (IINA/mpv), and Linux (mpv).
"""

from __future__ import annotations

import base64
import concurrent.futures
import functools
import hashlib
import html as html_lib
import http.client
import http.cookiejar
import http.server
import json
import os
import re
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import threading
import time
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
import uuid
from pathlib import Path
from typing import Dict, List, Optional, Tuple

BASE_URL = "https://hdfilmkedisi.com"
CONFIG_PATH = Path.home() / ".filmizle_config.json"
DEFAULT_UA = (
    "Mozilla/5.0 (Windows NT 10.0; Win64; x64) "
    "AppleWebKit/537.36 (KHTML, like Gecko) "
    "Chrome/126.0.0.0 Safari/537.36"
)


class ExtractionError(RuntimeError):
    """Raised when a page cannot be resolved to a playable HLS stream."""


_TR_MAP = str.maketrans({
    "ı": "i", "İ": "I", "ş": "s", "Ş": "S",
    "ğ": "g", "Ğ": "G", "ü": "u", "Ü": "U",
    "ö": "o", "Ö": "O", "ç": "c", "Ç": "C",
})


def _slugify(text: str, fallback: str = "item") -> str:
    norm = unicodedata.normalize("NFKD", text.translate(_TR_MAP)).encode("ascii", "ignore").decode("ascii")
    cleaned = re.sub(r"[^A-Za-z0-9_-]+", "_", norm).strip("_")
    return cleaned[:48] or fallback


def _b64u_encode(text: str) -> str:
    return base64.urlsafe_b64encode(text.encode("utf-8")).decode("ascii").rstrip("=")


def _b64u_decode(encoded: str) -> str:
    pad = "=" * ((4 - len(encoded) % 4) % 4)
    return base64.urlsafe_b64decode(encoded + pad).decode("utf-8")


# ---------------------------------------------------------------------------
# diziXX.life automatic domain rotation discovery
# ---------------------------------------------------------------------------

def _load_config() -> dict:
    try:
        if CONFIG_PATH.is_file():
            return json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
    except Exception:
        pass
    return {}


def _save_config(cfg: dict) -> None:
    try:
        CONFIG_PATH.write_text(json.dumps(cfg, indent=2), encoding="utf-8")
    except Exception:
        pass


# ---------------------------------------------------------------------------
# Persistent watch history (position, duration, completed/in_progress)
# ---------------------------------------------------------------------------

_HISTORY_LOCK = threading.Lock()


def make_watch_key(url_or_urls, title: str = "", season: Optional[int] = None, episode: Optional[int] = None) -> str:
    """Build a stable, cross-site watch key so Dizi.life and DDiziBOX share progress."""
    urls = [url_or_urls] if isinstance(url_or_urls, str) else list(url_or_urls or [])
    first_url = urls[0] if urls else ""
    parsed = urllib.parse.urlparse(first_url)
    path = parsed.path.lower()

    # Check series episode pattern in URL: /dizi/<slug>/sezon[-/]<S>/bolum[-/]<E>, /bolum/<slug>-<S>-sezon-<E>-bolum, /bolumler/<slug>-s<S>b<E>
    m_ep = (
        re.search(r"/dizi/([^/]+)/sezon[-/](\d+)/bolum[-/](\d+)", path)
        or re.search(r"/bolum/([^/]+?)-(\d+)-sezon-(\d+)-bolum", path)
        or re.search(r"/bolumler/([^/]+?)-s(\d+)b(\d+)", path)
    )
    if m_ep:
        slug_norm = _normalize_catalog_key(m_ep.group(1))
        return f"ep:{slug_norm}:s{int(m_ep.group(2))}e{int(m_ep.group(3))}"

    if season is not None and episode is not None and title:
        return f"ep:{_normalize_catalog_key(title)}:s{int(season)}e{int(episode)}"

    # Movie or standalone page
    m_film = re.search(r"/film/([^/]+)", path)
    if m_film:
        return f"film:{_normalize_catalog_key(m_film.group(1))}"

    norm = _normalize_catalog_key(title or path or first_url)
    return f"item:{norm or 'unknown'}"


def get_watch_history() -> dict:
    with _HISTORY_LOCK:
        cfg = _load_config()
        hist = cfg.get("watch_history")
        return dict(hist) if isinstance(hist, dict) else {}


def save_watch_progress(watch_key: str, position: int, duration: int, meta: Optional[dict] = None) -> None:
    if not watch_key or position < 5:
        return
    with _HISTORY_LOCK:
        cfg = _load_config()
        hist = cfg.get("watch_history")
        if not isinstance(hist, dict):
            hist = {}
        prev = hist.get(watch_key) or {}
        if prev.get("status") == "completed" and position < max(60, int(duration * 0.5)):
            return
        is_completed = False
        if duration > 60 and (position / duration >= 0.90 or (duration - position) <= 60):
            is_completed = True
        entry = dict(prev)
        entry.update({
            "position": int(position),
            "duration": int(duration),
            "status": "completed" if is_completed else "in_progress",
            "updated_at": int(time.time()),
        })
        if isinstance(meta, dict):
            for k in ("title", "url", "urls", "kind", "poster"):
                if meta.get(k):
                    entry[k] = meta[k]
        hist[watch_key] = entry
        cfg["watch_history"] = hist
        _save_config(cfg)
    sync_push_async(force=is_completed)


def dismiss_watch_progress(watch_key: str) -> dict:
    if not watch_key:
        return get_watch_history()
    with _HISTORY_LOCK:
        cfg = _load_config()
        hist = cfg.get("watch_history")
        if not isinstance(hist, dict):
            hist = {}
        entry = dict(hist.get(watch_key) or {})
        entry.update({
            "position": 0,
            "status": "dismissed",
            "updated_at": int(time.time()),
        })
        hist[watch_key] = entry
        cfg["watch_history"] = hist
        _save_config(cfg)
    sync_push_async(force=True)
    return dict(hist)


def get_favorites() -> List[dict]:
    with _HISTORY_LOCK:
        cfg = _load_config()
        favs = cfg.get("favorites")
        return list(favs) if isinstance(favs, list) else []


def toggle_favorite(item: dict) -> List[dict]:
    url = str(item.get("url") or "")
    if not url:
        return get_favorites()
    with _HISTORY_LOCK:
        cfg = _load_config()
        favs = cfg.get("favorites")
        if not isinstance(favs, list):
            favs = []
        key = _normalize_catalog_key(str(item.get("title") or url))
        idx = next((i for i, f in enumerate(favs) if _normalize_catalog_key(str(f.get("title") or f.get("url") or "")) == key), -1)
        if idx >= 0:
            favs.pop(idx)
        else:
            favs.insert(0, {
                "title": item.get("title", ""),
                "url": url,
                "urls": item.get("urls") or [url],
                "kind": item.get("kind", "dizi"),
                "poster": item.get("poster", ""),
                "meta": "Favori",
                "watch_key": item.get("watch_key", ""),
            })
        cfg["favorites"] = favs
        _save_config(cfg)
    sync_push_async(force=True)
    return list(favs)


def get_resume_seconds(watch_key: str) -> int:
    if not watch_key:
        return 0
    hist = get_watch_history()
    entry = hist.get(watch_key)
    if not isinstance(entry, dict) or entry.get("status") != "in_progress":
        return 0
    pos = int(entry.get("position") or 0)
    return max(0, pos - 3) if pos >= 10 else 0


_SYNC_LOCK = threading.Lock()
_LAST_SYNC_PUSH = 0.0


def get_sync_key() -> str:
    with _HISTORY_LOCK:
        return str(_load_config().get("sync_key") or "").strip()


def set_sync_key(key: str) -> str:
    clean = str(key or "").strip()
    with _HISTORY_LOCK:
        cfg = _load_config()
        cfg["sync_key"] = clean
        _save_config(cfg)
    return clean


def _sync_topic(sync_key: str) -> str:
    digest = hashlib.sha256(sync_key.encode("utf-8")).hexdigest()[:24]
    return f"fz_sync_{digest}"


def _merge_history_dicts(local_hist: dict, remote_hist: dict) -> dict:
    merged = dict(local_hist)
    for k, r_val in (remote_hist or {}).items():
        if not isinstance(r_val, dict):
            continue
        l_val = merged.get(k)
        if not isinstance(l_val, dict):
            merged[k] = dict(r_val)
            continue
        l_status = str(l_val.get("status") or "")
        r_status = str(r_val.get("status") or "")
        l_pos = int(l_val.get("position") or 0)
        r_pos = int(r_val.get("position") or 0)
        l_upd = int(l_val.get("updated_at") or 0)
        r_upd = int(r_val.get("updated_at") or 0)

        take_remote = False
        if r_status == "dismissed" or l_status == "dismissed":
            take_remote = (r_upd > l_upd) if r_upd != l_upd else (r_status == "dismissed")
        elif r_status == "completed" and l_status != "completed":
            take_remote = True
        elif l_status == "completed" and r_status != "completed":
            take_remote = False
        elif r_pos > l_pos or (r_pos == l_pos and r_upd > l_upd):
            take_remote = True

        if take_remote:
            combined = dict(l_val)
            combined.update(r_val)
            for mk in ("title", "url", "urls", "kind", "poster"):
                if not combined.get(mk) and l_val.get(mk):
                    combined[mk] = l_val[mk]
            merged[k] = combined
    return merged


def _merge_favorites_lists(local_favs: list, remote_favs: list) -> list:
    out = list(local_favs or [])
    seen = {_normalize_catalog_key(str(f.get("title") or f.get("url") or "")) for f in out if isinstance(f, dict)}
    for f in (remote_favs or []):
        if not isinstance(f, dict):
            continue
        k = _normalize_catalog_key(str(f.get("title") or f.get("url") or ""))
        if k and k not in seen:
            seen.add(k)
            out.append(f)
    return out


def _build_compact_sync_payload(hist: dict, favs: list) -> bytes:
    sorted_items = sorted(
        [(k, v) for k, v in hist.items() if isinstance(v, dict)],
        key=lambda kv: int(kv[1].get("updated_at") or 0),
        reverse=True,
    )
    compact_favs = []
    for f in (favs or [])[:15]:
        if isinstance(f, dict):
            compact_favs.append({
                "title": f.get("title", ""),
                "url": f.get("url", ""),
                "kind": f.get("kind", "dizi"),
                "poster": f.get("poster", ""),
                "watch_key": f.get("watch_key", ""),
            })
    for limit in (25, 15, 8, 4):
        sub_hist = {}
        for k, v in sorted_items[:limit]:
            sub_hist[k] = {
                "position": int(v.get("position") or 0),
                "duration": int(v.get("duration") or 0),
                "status": v.get("status", "in_progress"),
                "updated_at": int(v.get("updated_at") or 0),
                "title": v.get("title", ""),
                "url": v.get("url", ""),
                "kind": v.get("kind", "dizi"),
                "poster": v.get("poster", ""),
            }
        raw = json.dumps({"h": sub_hist, "f": compact_favs}, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if len(raw) <= 3800:
            return raw
    return json.dumps({"h": {}, "f": []}, separators=(",", ":")).encode("utf-8")


def sync_pull_and_merge() -> dict:
    key = get_sync_key()
    if not key:
        return {"ok": False, "synced": False, "message": "Sync kodu ayarli degil."}
    topic = _sync_topic(key)
    url = f"https://ntfy.sh/{topic}/json?since=12h&poll=1"
    try:
        req = urllib.request.Request(url, headers={"User-Agent": DEFAULT_UA})
        with urllib.request.urlopen(req, timeout=8) as resp:
            raw_lines = resp.read().decode("utf-8", "ignore").splitlines()
    except Exception as exc:
        return {"ok": False, "synced": False, "message": f"Sync baglanti hatasi: {exc}"}

    remote_hist: dict = {}
    remote_favs: list = []
    for ln in raw_lines:
        ln = ln.strip()
        if not ln:
            continue
        try:
            ev = json.loads(ln)
            if ev.get("event") != "message":
                continue
            msg = json.loads(ev.get("message") or "{}")
            if isinstance(msg.get("h"), dict):
                remote_hist = _merge_history_dicts(remote_hist, msg["h"])
            if isinstance(msg.get("f"), list):
                remote_favs = _merge_favorites_lists(remote_favs, msg["f"])
        except Exception:
            continue

    with _HISTORY_LOCK:
        cfg = _load_config()
        local_hist = cfg.get("watch_history") if isinstance(cfg.get("watch_history"), dict) else {}
        local_favs = cfg.get("favorites") if isinstance(cfg.get("favorites"), list) else []
        merged_hist = _merge_history_dicts(local_hist, remote_hist)
        merged_favs = _merge_favorites_lists(local_favs, remote_favs)
        changed = (merged_hist != local_hist) or (merged_favs != local_favs)
        if changed:
            cfg["watch_history"] = merged_hist
            cfg["favorites"] = merged_favs
            _save_config(cfg)
    return {"ok": True, "synced": True, "changed": changed, "history": merged_hist, "favorites": merged_favs}


def sync_push_async(force: bool = False) -> None:
    global _LAST_SYNC_PUSH
    key = get_sync_key()
    if not key:
        return
    now = time.time()
    with _SYNC_LOCK:
        if not force and (now - _LAST_SYNC_PUSH) < 15.0:
            return
        _LAST_SYNC_PUSH = now

    def _worker() -> None:
        try:
            with _HISTORY_LOCK:
                cfg = _load_config()
                hist = cfg.get("watch_history") if isinstance(cfg.get("watch_history"), dict) else {}
                favs = cfg.get("favorites") if isinstance(cfg.get("favorites"), list) else []
            payload = _build_compact_sync_payload(hist, favs)
            topic = _sync_topic(key)
            req = urllib.request.Request(
                f"https://ntfy.sh/{topic}",
                data=payload,
                headers={"User-Agent": DEFAULT_UA, "X-Cache": "yes"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=8):
                pass
        except Exception:
            pass

    threading.Thread(target=_worker, daemon=True).start()


_DOH_CACHE: Dict[str, str] = {}
_DOH_FAILED_DIRECT: set = set()
_DOH_LOCK = threading.Lock()


def _doh_resolve(hostname: str) -> Optional[str]:
    host_l = hostname.lower().strip()
    if not host_l or host_l in ("127.0.0.1", "localhost", "dns.google", "1.1.1.1"):
        return None
    with _DOH_LOCK:
        if host_l in _DOH_CACHE:
            return _DOH_CACHE[host_l]
    endpoints = (
        f"https://1.1.1.1/dns-query?name={urllib.parse.quote(host_l)}&type=A",
        f"https://dns.google/resolve?name={urllib.parse.quote(host_l)}&type=A",
    )
    for url in endpoints:
        try:
            req = urllib.request.Request(url, headers={"Accept": "application/dns-json", "User-Agent": DEFAULT_UA})
            with urllib.request.urlopen(req, timeout=5) as resp:
                data = json.loads(resp.read().decode("utf-8", "ignore"))
            for ans in data.get("Answer") or []:
                if ans.get("type") == 1 and ans.get("data"):
                    ip = str(ans["data"]).strip()
                    with _DOH_LOCK:
                        _DOH_CACHE[host_l] = ip
                    return ip
        except Exception:
            continue
    return None


class _DoHHTTPSConnection(http.client.HTTPSConnection):
    def _connect_via_doh(self, target_host: str) -> bool:
        doh_ip = _doh_resolve(target_host)
        if not doh_ip:
            return False
        raw_sock = socket.create_connection((doh_ip, self.port), self.timeout, self.source_address)
        self.sock = self._context.wrap_socket(raw_sock, server_hostname=target_host)
        with _DOH_LOCK:
            _DOH_FAILED_DIRECT.add(target_host.lower().strip())
        return True

    def connect(self) -> None:
        target_host = self.host
        host_l = target_host.lower().strip()
        use_doh = False
        with _DOH_LOCK:
            if host_l in _DOH_FAILED_DIRECT:
                use_doh = True
        if not use_doh:
            try:
                sys_ip = socket.gethostbyname(target_host)
                if sys_ip.startswith("146.112.61."):
                    use_doh = True
            except Exception:
                use_doh = True
        if use_doh and self._connect_via_doh(target_host):
            return
        try:
            super().connect()
        except Exception:
            if self._connect_via_doh(target_host):
                return
            raise


class _DoHHTTPSHandler(urllib.request.HTTPSHandler):
    def https_open(self, req: urllib.request.Request) -> http.client.HTTPResponse:
        return self.do_open(_DoHHTTPSConnection, req)


_REMOTE_SITES_URL = "https://raw.githubusercontent.com/Reckol17/FilmIzle/main/FilmIzleIOS/sites.json"
_DEFAULT_SITES: Dict[str, str] = {
    "hdfilmkedisi": "https://hdfilmkedisi.com",
    "ddizibox": "https://ddizibox.live",
    "dizibox": "https://www.dizibox.live",
    "dizilife": "https://dizi91.life",
    "dizipal": "https://dizipal2169.com",
    "dizipalorj": "https://dizipalorjinal35.com",
}
_REMOTE_SITES_CACHE: Optional[Tuple[Dict[str, str], float]] = None
_DOMAIN_MEM_CACHE: Dict[str, Tuple[str, float]] = {}
_DOMAIN_CACHE_LOCK = threading.Lock()


def _pick_higher_numbered_domain(candidate: str, fallback: str, pattern: str) -> str:
    m_cand = re.search(pattern, candidate or "", flags=re.IGNORECASE)
    m_fb = re.search(pattern, fallback or "", flags=re.IGNORECASE)
    cand_num = int(m_cand.group(1)) if m_cand else 0
    fb_num = int(m_fb.group(1)) if m_fb else 0
    return candidate if cand_num >= fb_num and candidate else fallback


def get_remote_sites(force_refresh: bool = False) -> Dict[str, str]:
    """Fetch remote sites.json safely without allowing stale remote config to downgrade newer domains."""
    global _REMOTE_SITES_CACHE
    now = time.time()
    with _DOMAIN_CACHE_LOCK:
        if not force_refresh and _REMOTE_SITES_CACHE and (now - _REMOTE_SITES_CACHE[1] < 600):
            return dict(_REMOTE_SITES_CACHE[0])

    safe = dict(_DEFAULT_SITES)
    try:
        req = urllib.request.Request(
            _REMOTE_SITES_URL,
            headers={"User-Agent": DEFAULT_UA, "Accept": "application/json", "Cache-Control": "no-cache"},
        )
        with urllib.request.urlopen(req, timeout=5) as resp:
            payload = json.loads(resp.read().decode("utf-8", "ignore"))
        raw_sites = payload.get("sites") if isinstance(payload, dict) else None
        if isinstance(raw_sites, dict):
            for key in ("hdfilmkedisi", "ddizibox", "dizibox"):
                val = str(raw_sites.get(key) or "").strip().rstrip("/")
                if val.startswith("http"):
                    if key == "ddizibox" and val.endswith("ddizibox.icu"):
                        continue
                    safe[key] = val
            safe["dizilife"] = _pick_higher_numbered_domain(
                str(raw_sites.get("dizilife") or "").strip().rstrip("/"),
                _DEFAULT_SITES["dizilife"],
                r"dizi(\d+)\.life",
            )
            safe["dizipal"] = _pick_higher_numbered_domain(
                str(raw_sites.get("dizipal") or "").strip().rstrip("/"),
                _DEFAULT_SITES["dizipal"],
                r"dizipal(\d+)\.com",
            )
            safe["dizipalorj"] = _pick_higher_numbered_domain(
                str(raw_sites.get("dizipalorj") or "").strip().rstrip("/"),
                _DEFAULT_SITES["dizipalorj"],
                r"dizipalorjinal(\d+)\.com",
            )
    except Exception:
        pass

    with _DOMAIN_CACHE_LOCK:
        _REMOTE_SITES_CACHE = (dict(safe), now)
    return safe


def _probe_dizi_domain(num: int, timeout: float = 4.5) -> Optional[Tuple[int, str]]:
    url = f"https://dizi{num}.life/"
    opener, _ = _build_opener()
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": DEFAULT_UA,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Sec-Fetch-Dest": "document",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "none",
        },
    )
    try:
        with opener.open(req, timeout=timeout) as resp:
            if resp.status != 200:
                return None
            final_url = resp.geturl()
            body = resp.read(25000).decode("utf-8", "ignore").lower()
            if "dizi.life" in body or "diziler ve filmler" in body:
                parsed = urllib.parse.urlparse(final_url)
                real_num_m = re.search(r"dizi(\d+)\.life", parsed.netloc.lower())
                real_num = int(real_num_m.group(1)) if real_num_m else num
                return real_num, f"{parsed.scheme}://{parsed.netloc}/"
    except Exception:
        return None
    return None


def find_dizi_domain(start_num: Optional[int] = None) -> str:
    """Probe active dizi<N>.life domain starting from max(saved, remote) number."""
    now = time.time()
    if start_num is None:
        with _DOMAIN_CACHE_LOCK:
            cached = _DOMAIN_MEM_CACHE.get("dizilife")
            if cached and (now - cached[1] < 600):
                return cached[0]

    cfg = _load_config()
    remote_str = get_remote_sites().get("dizilife", _DEFAULT_SITES["dizilife"])
    m_rem = re.search(r"dizi(\d+)\.life", remote_str, flags=re.IGNORECASE)
    remote_num = int(m_rem.group(1)) if m_rem else 91
    saved_num = int(cfg.get("dizi_last_num", 0) or 0)
    base = int(start_num) if start_num is not None else max(saved_num, remote_num)
    candidates = [base] + [base + i for i in range(1, 11)] + [base - i for i in range(1, 4) if base - i > 0]

    res = _probe_dizi_domain(base)
    if res:
        cfg["dizi_last_num"] = res[0]
        cfg["dizi_last_url"] = res[1]
        _save_config(cfg)
        with _DOMAIN_CACHE_LOCK:
            _DOMAIN_MEM_CACHE["dizilife"] = (res[1], now)
        return res[1]

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        futures = [pool.submit(_probe_dizi_domain, n) for n in candidates[1:]]
        for fut in concurrent.futures.as_completed(futures):
            hit = fut.result()
            if hit:
                cfg["dizi_last_num"] = hit[0]
                cfg["dizi_last_url"] = hit[1]
                _save_config(cfg)
                with _DOMAIN_CACHE_LOCK:
                    _DOMAIN_MEM_CACHE["dizilife"] = (hit[1], now)
                return hit[1]

    return str(cfg.get("dizi_last_url") or f"https://dizi{base}.life/")


def find_ddizibox_domain() -> str:
    """Probe active DDiziBOX domain (ddizibox.live -> ddizibox.icu fallback) with DoH support."""
    now = time.time()
    with _DOMAIN_CACHE_LOCK:
        cached = _DOMAIN_MEM_CACHE.get("ddizibox")
        if cached and (now - cached[1] < 600):
            return cached[0]

    configured = get_remote_sites().get("ddizibox", _DEFAULT_SITES["ddizibox"]).rstrip("/")
    candidates: List[str] = []
    for c in (configured, "https://ddizibox.live", "https://ddizibox.icu"):
        c_clean = c.rstrip("/")
        if c_clean and c_clean not in candidates:
            candidates.append(c_clean)

    opener, _ = _build_opener()
    for cand in candidates:
        url = cand + "/"
        req = urllib.request.Request(
            url,
            headers={
                "User-Agent": DEFAULT_UA,
                "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
                "Sec-Fetch-Dest": "document",
                "Sec-Fetch-Mode": "navigate",
                "Sec-Fetch-Site": "none",
            },
        )
        try:
            with opener.open(req, timeout=5.0) as resp:
                if 200 <= resp.status < 400:
                    body = resp.read(25000).decode("utf-8", "ignore").lower()
                    if "ddizibox" in body or "dizibox" in body or "/dizi/" in body:
                        p = urllib.parse.urlparse(resp.geturl() or url)
                        resolved = f"{p.scheme}://{p.netloc}/"
                        with _DOMAIN_CACHE_LOCK:
                            _DOMAIN_MEM_CACHE["ddizibox"] = (resolved, now)
                        return resolved
        except Exception:
            continue

    fallback = (configured or "https://ddizibox.live") + "/"
    return fallback


def _probe_dizipal_domain(num: int, timeout: float = 5.0) -> Optional[Tuple[int, str]]:
    url = f"https://dizipal{num}.com/"
    opener, _ = _build_opener(cookie_domain=f"dizipal{num}.com")
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": DEFAULT_UA,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Sec-Fetch-Dest": "document",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "none",
        },
    )
    try:
        with opener.open(req, timeout=timeout) as resp:
            if resp.status != 200:
                return None
            final_url = resp.geturl()
            body = resp.read(25000).decode("utf-8", "ignore").lower()
            if "dizipal" in body:
                parsed = urllib.parse.urlparse(final_url)
                real_num_m = re.search(r"dizipal(\d+)\.com", parsed.netloc.lower())
                real_num = int(real_num_m.group(1)) if real_num_m else num
                body_nums = [int(x) for x in re.findall(r"https?://dizipal(\d+)\.com", body) if int(x) >= 2100]
                if body_nums and max(body_nums) > real_num:
                    real_num = max(body_nums)
                return real_num, f"https://dizipal{real_num}.com/"
    except Exception:
        return None
    return None


def find_dizipal_domain(start_num: Optional[int] = None) -> str:
    """Probe active dizipal<N>.com domain starting from max(saved, remote) number."""
    now = time.time()
    if start_num is None:
        with _DOMAIN_CACHE_LOCK:
            cached = _DOMAIN_MEM_CACHE.get("dizipal")
            if cached and (now - cached[1] < 600):
                return cached[0]

    cfg = _load_config()
    remote_str = get_remote_sites().get("dizipal", _DEFAULT_SITES["dizipal"])
    m_rem = re.search(r"dizipal(\d+)\.com", remote_str, flags=re.IGNORECASE)
    remote_num = int(m_rem.group(1)) if m_rem else 2169
    raw_saved = int(cfg.get("dizipal_last_num", 0) or 0)
    base = int(start_num) if start_num is not None else max(raw_saved if raw_saved >= 2100 else 2169, remote_num)
    candidates = [base] + [base + i for i in range(1, 11)] + [base - i for i in range(1, 4) if base - i >= 2100]

    res = _probe_dizipal_domain(base)
    if res:
        cfg["dizipal_last_num"] = res[0]
        cfg["dizipal_last_url"] = res[1]
        _save_config(cfg)
        with _DOMAIN_CACHE_LOCK:
            _DOMAIN_MEM_CACHE["dizipal"] = (res[1], now)
        return res[1]

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        futures = [pool.submit(_probe_dizipal_domain, n) for n in candidates[1:]]
        for fut in concurrent.futures.as_completed(futures):
            hit = fut.result()
            if hit:
                cfg["dizipal_last_num"] = hit[0]
                cfg["dizipal_last_url"] = hit[1]
                _save_config(cfg)
                with _DOMAIN_CACHE_LOCK:
                    _DOMAIN_MEM_CACHE["dizipal"] = (hit[1], now)
                return hit[1]

    return str(cfg.get("dizipal_last_url") or f"https://dizipal{base}.com/")


def _probe_dizipalorjinal_domain(num: int, timeout: float = 5.0) -> Optional[Tuple[int, str]]:
    url = f"https://dizipalorjinal{num}.com/"
    opener, _ = _build_opener(cookie_domain=f"dizipalorjinal{num}.com")
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": DEFAULT_UA,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Sec-Fetch-Dest": "document",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "none",
            "Referer": url,
        },
    )
    try:
        with opener.open(req, timeout=timeout) as resp:
            body = resp.read(32000).decode("utf-8", "ignore").lower()
            if "dizipal" in body or "diziler" in body:
                final_u = resp.geturl() or url
                p = urllib.parse.urlparse(final_u)
                m_host = re.search(r"dizipalorjinal(\d+)\.com", p.netloc.lower())
                best_num = int(m_host.group(1)) if m_host else num
                body_nums = [int(x) for x in re.findall(r"https?://dizipalorjinal(\d+)\.com", body)]
                if body_nums and max(body_nums) > best_num:
                    best_num = max(body_nums)
                return best_num, f"https://dizipalorjinal{best_num}.com/"
    except Exception:
        return None
    return None


def find_dizipalorjinal_domain(start_num: Optional[int] = None) -> str:
    """Probe active dizipalorjinal<N>.com domain starting from max(saved, remote) number."""
    now = time.time()
    if start_num is None:
        with _DOMAIN_CACHE_LOCK:
            cached = _DOMAIN_MEM_CACHE.get("dizipalorj")
            if cached and (now - cached[1] < 600):
                return cached[0]

    cfg = _load_config()
    remote_str = get_remote_sites().get("dizipalorj", _DEFAULT_SITES["dizipalorj"])
    m_rem = re.search(r"dizipalorjinal(\d+)\.com", remote_str, flags=re.IGNORECASE)
    remote_num = int(m_rem.group(1)) if m_rem else 35
    saved_num = int(cfg.get("dizipalorjinal_last_num", 0) or 0)
    base = int(start_num) if start_num is not None else max(saved_num if saved_num >= 34 else 35, remote_num)
    candidates = [base] + [base + i for i in range(1, 11)] + [base - i for i in range(1, 4) if base - i > 0]

    res = _probe_dizipalorjinal_domain(base)
    if res:
        cfg["dizipalorjinal_last_num"] = res[0]
        cfg["dizipalorjinal_last_url"] = res[1]
        _save_config(cfg)
        with _DOMAIN_CACHE_LOCK:
            _DOMAIN_MEM_CACHE["dizipalorj"] = (res[1], now)
        return res[1]

    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        futures = [pool.submit(_probe_dizipalorjinal_domain, n) for n in candidates[1:]]
        for fut in concurrent.futures.as_completed(futures):
            hit = fut.result()
            if hit:
                cfg["dizipalorjinal_last_num"] = hit[0]
                cfg["dizipalorjinal_last_url"] = hit[1]
                _save_config(cfg)
                with _DOMAIN_CACHE_LOCK:
                    _DOMAIN_MEM_CACHE["dizipalorj"] = (hit[1], now)
                return hit[1]

    return str(cfg.get("dizipalorjinal_last_url") or f"https://dizipalorjinal{base}.com/")


# ---------------------------------------------------------------------------
# HTTP helpers
# ---------------------------------------------------------------------------

def _build_opener(
    cookies: Optional[Dict[str, str]] = None,
    cookie_domain: str = "hdfilmkedisi.com",
) -> Tuple[urllib.request.OpenerDirector, http.cookiejar.CookieJar]:
    cj = http.cookiejar.CookieJar()
    if cookies:
        for name, value in cookies.items():
            cookie = http.cookiejar.Cookie(
                version=0,
                name=name,
                value=value,
                port=None,
                port_specified=False,
                domain=cookie_domain,
                domain_specified=True,
                domain_initial_dot=False,
                path="/",
                path_specified=True,
                secure=True,
                expires=None,
                discard=True,
                comment=None,
                comment_url=None,
                rest={},
            )
            cj.set_cookie(cookie)
    opener = urllib.request.build_opener(
        urllib.request.HTTPCookieProcessor(cj),
        _DoHHTTPSHandler(),
    )
    opener.addheaders = [
        ("User-Agent", DEFAULT_UA),
        ("Accept", "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8"),
        ("Accept-Language", "tr-TR,tr;q=0.9,en-US;q=0.8,en;q=0.7"),
    ]
    return opener, cj


def _cookie_header(cj: http.cookiejar.CookieJar, domain_substr: str = "hdfilmkedisi") -> str:
    pairs = []
    for c in cj:
        if domain_substr in c.domain:
            pairs.append(f"{c.name}={c.value}")
    return "; ".join(pairs)


def _http_get(
    opener: urllib.request.OpenerDirector,
    url: str,
    referer: str,
    timeout: int = 15,
    retries: int = 1,
) -> Tuple[bytes, str]:
    last_err: Optional[Exception] = None
    url_host = (urllib.parse.urlparse(url).hostname or "").lower()
    ref_host = (urllib.parse.urlparse(referer).hostname or "").lower()
    sec_site = "same-origin" if (url_host and url_host == ref_host) else "cross-site"
    for attempt in range(retries + 1):
        req = urllib.request.Request(
            url,
            headers={
                "Referer": referer,
                "Accept": "*/*",
                "Sec-Fetch-Dest": "empty",
                "Sec-Fetch-Mode": "cors",
                "Sec-Fetch-Site": sec_site,
            },
        )
        try:
            with opener.open(req, timeout=timeout) as resp:
                ct = resp.headers.get("Content-Type", "")
                return resp.read(), ct
        except urllib.error.HTTPError as exc:
            last_err = ExtractionError(f"HTTP {exc.code} hatasi ({url.split('?')[0][:80]})")
            if exc.code >= 500 and attempt < retries:
                time.sleep(0.5)
                continue
            raise last_err from exc
        except (urllib.error.URLError, TimeoutError) as exc:
            last_err = ExtractionError(f"Baglanti hatasi: {exc}")
            if attempt < retries:
                time.sleep(0.5)
                continue
            raise last_err from exc
    raise last_err or ExtractionError("Bilinmeyen baglanti hatasi.")


def _http_post_json(
    opener: urllib.request.OpenerDirector,
    url: str,
    payload: dict,
    referer: str,
    timeout: int = 15,
) -> dict:
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        url,
        data=body,
        headers={
            "Content-Type": "application/json",
            "Referer": referer,
            "Origin": BASE_URL,
        },
        method="POST",
    )
    try:
        with opener.open(req, timeout=timeout) as resp:
            return json.loads(resp.read().decode("utf-8", "ignore"))
    except urllib.error.HTTPError as exc:
        raise ExtractionError(f"Oynatma API hatasi (HTTP {exc.code}).") from exc
    except (urllib.error.URLError, json.JSONDecodeError) as exc:
        raise ExtractionError(f"Oynatma API yaniti okunamadi: {exc}") from exc


def _unescape_rsc(text: str) -> str:
    return text.replace('\\"', '"').replace("\\\\", "\\")


def _abs_url(uri: str, base_url: str = BASE_URL) -> str:
    if uri.startswith(("http://", "https://")):
        return uri
    return urllib.parse.urljoin(base_url, uri)


def _clean_vtt_bytes(data: bytes) -> bytes:
    text = data.decode("utf-8", "ignore").replace("\r\n", "\n").replace("\r", "\n")
    text = text.lstrip("\ufeff")
    text = re.sub(r"</?font\b[^>]*>", "", text, flags=re.IGNORECASE)
    lines = text.split("\n")
    if lines and lines[0].upper().startswith("WEBVTT"):
        rest = "\n".join(lines[1:])
        if "X-TIMESTAMP-MAP" not in rest:
            text = lines[0] + "\nX-TIMESTAMP-MAP=MPEGTS:0,LOCAL:00:00:00.000\n" + rest
    return text.encode("utf-8")


# ---------------------------------------------------------------------------
# Metadata & Playlist parsing
# ---------------------------------------------------------------------------

def _parse_movie_metadata(page_html: str, slug: str) -> Tuple[str, str, List[dict]]:
    title = slug.replace("-", " ").title()
    m_title = re.search(r"<title[^>]*>(.*?)</title>", page_html, re.IGNORECASE | re.DOTALL)
    if m_title:
        raw_title = html_lib.unescape(m_title.group(1)).strip()
        raw_title = re.split(r"\s*\|\s*HD Film Kedisi", raw_title, flags=re.IGNORECASE)[0].strip()
        raw_title = re.sub(r"\s*Türkçe İzle\s*$", "", raw_title, flags=re.IGNORECASE).strip()
        if raw_title:
            title = raw_title

    normalized = _unescape_rsc(page_html)

    movie_id = None
    id_patterns = [
        rf'"id"\s*:\s*(\d+)\s*,\s*"slug"\s*:\s*"{re.escape(slug)}"',
        r'"movieId"\s*:\s*(\d+)',
        r"/api/movies/(\d+)/progress",
        r'"id"\s*:\s*(\d+)\s*,\s*"tmdbId"\s*:',
    ]
    for pat in id_patterns:
        m = re.search(pat, normalized)
        if m:
            movie_id = m.group(1)
            break

    sources: List[dict] = []
    m_src = re.search(r'"sources"\s*:\s*(\[(?:\{.*?\}(?:,\s*\{.*?\})*)?\])', normalized)
    if m_src:
        try:
            parsed = json.loads(m_src.group(1))
            if isinstance(parsed, list):
                sources = [s for s in parsed if isinstance(s, dict) and s.get("id")]
        except json.JSONDecodeError:
            pass

    if not movie_id:
        raise ExtractionError("Bu sayfada film ID bulunamadi. Bir film sayfasina girip tekrar dene.")
    if not sources:
        raise ExtractionError("Bu icerikte oynatilabilir video kaynagi yok (sources bos).")

    # Prefer main H.264 'Kedi Player' over 'Kedi Yedek' (often HEVC fMP4)
    def _source_rank(s: dict) -> int:
        lbl = f"{s.get('label', '')} {s.get('provider', '')}".lower()
        if "yedek" in lbl:
            return 1
        return 0

    sources.sort(key=_source_rank)
    return movie_id, title, sources


def _parse_embed_payload(embed_html: str) -> Tuple[Optional[str], List[dict]]:
    normalized = _unescape_rsc(embed_html)

    master_url = None
    m_master = re.search(r'"masterUrl"\s*:\s*"(/api/stream/[A-Za-z0-9_-]+)"', normalized)
    if m_master:
        master_url = m_master.group(1)

    text_tracks: List[dict] = []
    seen_files = set()

    m_tracks = re.search(r'"textTracks"\s*:\s*(\[.*?\])', normalized)
    if m_tracks:
        try:
            parsed = json.loads(m_tracks.group(1))
            if isinstance(parsed, list):
                for tr in parsed:
                    f = str(tr.get("file") or tr.get("src") or "")
                    if (f.startswith("/api/stream/") or f.startswith("/api/subtitle")) and f not in seen_files:
                        seen_files.add(f)
                        text_tracks.append({
                            "url": f,
                            "label": str(tr.get("label") or "Altyazi"),
                            "lang": str(tr.get("language") or tr.get("srclang") or ""),
                            "default": bool(tr.get("default")),
                        })
        except json.JSONDecodeError:
            pass

    for tag in re.findall(r"<track\b[^>]*>", embed_html, flags=re.IGNORECASE):
        src_m = re.search(r'src="(/api/(?:stream/|subtitle)[^"]*)"', tag)
        if not src_m:
            continue
        f = html_lib.unescape(src_m.group(1))
        if f in seen_files:
            continue
        seen_files.add(f)
        lbl_m = re.search(r'label="([^"]*)"', tag)
        lang_m = re.search(r'srcLang="([^"]*)"', tag, flags=re.IGNORECASE)
        text_tracks.append({
            "url": f,
            "label": html_lib.unescape(lbl_m.group(1)) if lbl_m else "Altyazi",
            "lang": lang_m.group(1) if lang_m else "",
            "default": "default" in tag.lower(),
        })

    return master_url, text_tracks


# ---------------------------------------------------------------------------
# Pure-Python AES-256-CBC (CryptoJS OpenSSL Salted__ format) & Dizi.life player
# ---------------------------------------------------------------------------

_AES_SBOX = (
    0x63,0x7c,0x77,0x7b,0xf2,0x6b,0x6f,0xc5,0x30,0x01,0x67,0x2b,0xfe,0xd7,0xab,0x76,
    0xca,0x82,0xc9,0x7d,0xfa,0x59,0x47,0xf0,0xad,0xd4,0xa2,0xaf,0x9c,0xa4,0x72,0xc0,
    0xb7,0xfd,0x93,0x26,0x36,0x3f,0xf7,0xcc,0x34,0xa5,0xe5,0xf1,0x71,0xd8,0x31,0x15,
    0x04,0xc7,0x23,0xc3,0x18,0x96,0x05,0x9a,0x07,0x12,0x80,0xe2,0xeb,0x27,0xb2,0x75,
    0x09,0x83,0x2c,0x1a,0x1b,0x6e,0x5a,0xa0,0x52,0x3b,0xd6,0xb3,0x29,0xe3,0x2f,0x84,
    0x53,0xd1,0x00,0xed,0x20,0xfc,0xb1,0x5b,0x6a,0xcb,0xbe,0x39,0x4a,0x4c,0x58,0xcf,
    0xd0,0xef,0xaa,0xfb,0x43,0x4d,0x33,0x85,0x45,0xf9,0x02,0x7f,0x50,0x3c,0x9f,0xa8,
    0x51,0xa3,0x40,0x8f,0x92,0x9d,0x38,0xf5,0xbc,0xb6,0xda,0x21,0x10,0xff,0xf3,0xd2,
    0xcd,0x0c,0x13,0xec,0x5f,0x97,0x44,0x17,0xc4,0xa7,0x7e,0x3d,0x64,0x5d,0x19,0x73,
    0x60,0x81,0x4f,0xdc,0x22,0x2a,0x90,0x88,0x46,0xee,0xb8,0x14,0xde,0x5e,0x0b,0xdb,
    0xe0,0x32,0x3a,0x0a,0x49,0x06,0x24,0x5c,0xc2,0xd3,0xac,0x62,0x91,0x95,0xe4,0x79,
    0xe7,0xc8,0x37,0x6d,0x8d,0xd5,0x4e,0xa9,0x6c,0x56,0xf4,0xea,0x65,0x7a,0xae,0x08,
    0xba,0x78,0x25,0x2e,0x1c,0xa6,0xb4,0xc6,0xe8,0xdd,0x74,0x1f,0x4b,0xbd,0x8b,0x8a,
    0x70,0x3e,0xb5,0x66,0x48,0x03,0xf6,0x0e,0x61,0x35,0x57,0xb9,0x86,0xc1,0x1d,0x9e,
    0xe1,0xf8,0x98,0x11,0x69,0xd9,0x8e,0x94,0x9b,0x1e,0x87,0xe9,0xce,0x55,0x28,0xdf,
    0x8c,0xa1,0x89,0x0d,0xbf,0xe6,0x42,0x68,0x41,0x99,0x2d,0x0f,0xb0,0x54,0xbb,0x16,
)
_AES_INV_SBOX = [0] * 256
for _idx, _val in enumerate(_AES_SBOX):
    _AES_INV_SBOX[_val] = _idx
_AES_RCON = (0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80, 0x1b, 0x36)


def _gf_mul(a: int, b: int) -> int:
    res = 0
    for _ in range(8):
        if b & 1:
            res ^= a
        a = ((a << 1) ^ 0x1B) & 0xFF if (a & 0x80) else (a << 1)
        b >>= 1
    return res


def _aes_key_expansion(key: bytes) -> Tuple[List[List[int]], int]:
    nk = len(key) // 4
    nr = nk + 6
    w = [list(key[4 * i : 4 * i + 4]) for i in range(nk)]
    for i in range(nk, 4 * (nr + 1)):
        temp = list(w[i - 1])
        if i % nk == 0:
            temp = [_AES_SBOX[temp[1]], _AES_SBOX[temp[2]], _AES_SBOX[temp[3]], _AES_SBOX[temp[0]]]
            temp[0] ^= _AES_RCON[i // nk - 1]
        elif nk > 6 and i % nk == 4:
            temp = [_AES_SBOX[b] for b in temp]
        w.append([w[i - nk][j] ^ temp[j] for j in range(4)])
    return w, nr


def _aes_decrypt_block(block: bytes, w: List[List[int]], nr: int) -> bytes:
    state = [[block[r + 4 * c] for c in range(4)] for r in range(4)]

    def _add_rk(rnd: int) -> None:
        for c in range(4):
            rk = w[4 * rnd + c]
            for r in range(4):
                state[r][c] ^= rk[r]

    _add_rk(nr)
    for rnd in range(nr - 1, 0, -1):
        state[1] = state[1][3:] + state[1][:3]
        state[2] = state[2][2:] + state[2][:2]
        state[3] = state[3][1:] + state[3][:1]
        for r in range(4):
            for c in range(4):
                state[r][c] = _AES_INV_SBOX[state[r][c]]
        _add_rk(rnd)
        for c in range(4):
            a0, a1, a2, a3 = state[0][c], state[1][c], state[2][c], state[3][c]
            state[0][c] = _gf_mul(a0, 0x0E) ^ _gf_mul(a1, 0x0B) ^ _gf_mul(a2, 0x0D) ^ _gf_mul(a3, 0x09)
            state[1][c] = _gf_mul(a0, 0x09) ^ _gf_mul(a1, 0x0E) ^ _gf_mul(a2, 0x0B) ^ _gf_mul(a3, 0x0D)
            state[2][c] = _gf_mul(a0, 0x0D) ^ _gf_mul(a1, 0x09) ^ _gf_mul(a2, 0x0E) ^ _gf_mul(a3, 0x0B)
            state[3][c] = _gf_mul(a0, 0x0B) ^ _gf_mul(a1, 0x0D) ^ _gf_mul(a2, 0x09) ^ _gf_mul(a3, 0x0E)

    state[1] = state[1][3:] + state[1][:3]
    state[2] = state[2][2:] + state[2][:2]
    state[3] = state[3][1:] + state[3][:1]
    for r in range(4):
        for c in range(4):
            state[r][c] = _AES_INV_SBOX[state[r][c]]
    _add_rk(0)
    return bytes(state[r][c] for c in range(4) for r in range(4))


def _cryptojs_aes_decrypt(b64_cipher: str, passphrase: str) -> str:
    raw = base64.b64decode(b64_cipher)
    if raw[:8] != b"Salted__":
        raise ExtractionError("Dizi.life oynatici sifresi beklenen formatta degil.")
    salt = raw[8:16]
    ct = raw[16:]
    derived = b""
    prev = b""
    pw = passphrase.encode("utf-8")
    while len(derived) < 48:
        prev = hashlib.md5(prev + pw + salt).digest()
        derived += prev
    key, iv = derived[:32], derived[32:48]
    w, nr = _aes_key_expansion(key)
    out = bytearray()
    prev_blk = iv
    for i in range(0, len(ct), 16):
        blk = ct[i : i + 16]
        dec = _aes_decrypt_block(blk, w, nr)
        out.extend(bytes(dec[j] ^ prev_blk[j] for j in range(16)))
        prev_blk = blk
    pad = out[-1] if out else 0
    if 1 <= pad <= 16:
        out = out[:-pad]
    return bytes(out).decode("utf-8", "ignore")


def _decrypt_dizi_player_html(embed_html: str) -> str:
    fn_m = re.search(
        r"var\s+([A-Za-z0-9_$]+)\s*=\s*function\s*\(\w+\)\s*\{\s*return\s+atob\(\w+\.split\(['\"]{2}\)\.reverse\(\)\.join\(['\"]{2}\)\)",
        embed_html,
    )
    if not fn_m:
        return embed_html
    fn_name = fn_m.group(1)
    encoded_args = re.findall(rf"{re.escape(fn_name)}\(\s*[\"']([^\"']*)[\"']\s*\)", embed_html)
    decoded: List[str] = []
    for arg in encoded_args:
        try:
            decoded.append(base64.b64decode(arg[::-1]).decode("utf-8", "ignore"))
        except Exception:
            decoded.append("")

    if len(decoded) < 2 or not decoded[0].startswith("U2FsdGVkX1"):
        raise ExtractionError("Dizi.life oynatici verisi cozulemedi.")

    plain = _cryptojs_aes_decrypt(decoded[0], decoded[1])

    # Apply obfuscated token replacement (e.g. stripping fake query suffix)
    arr_m = re.search(r"=\s*\[((?:\s*[\"'][^\"']*[\"']\s*,?)+)\]\.join\(['\"]{2}\)", embed_html)
    if arr_m:
        parts = re.findall(r"[\"']([^\"']*)[\"']", arr_m.group(1))
        token = "".join(parts)
        repl = decoded[2] if len(decoded) > 2 else ""
        if token:
            plain = plain.replace(token, repl)
    return plain


def _rewrite_variant_playlist(
    text: str,
    server: Optional["LocalHLSServer"],
    base_url: str = BASE_URL,
    force_proxy: bool = False,
    session_id: Optional[str] = None,
) -> Tuple[str, bool]:
    """
    Rewrite segment lines & EXT-X-MAP URIs.
    Returns (rewritten_playlist, uses_fmp4).
    - Relative paths or force_proxy=True are routed through LocalHLSServer
      so Cookie / Referer headers and proper video/mp2t MIME type are applied.
    """
    uses_fmp4 = "#EXT-X-MAP:" in text
    ext_route = "seg.mp4" if uses_fmp4 else "seg.ts"
    out: List[str] = []
    for raw in text.splitlines():
        line = raw.strip()
        if not line:
            continue
        if line.startswith("#EXT-X-KEY:"):
            m_uri = re.search(r'URI="([^"]+)"', line)
            if m_uri:
                abs_key = _abs_url(m_uri.group(1), base_url)
                if server:
                    proxied_key = server.proxy_url(abs_key, route="seg.key", session_id=session_id)
                    line = re.sub(r'URI="[^"]+"', f'URI="{proxied_key}"', line)
                else:
                    line = re.sub(r'URI="[^"]+"', f'URI="{abs_key}"', line)
            out.append(line)
        elif line.startswith("#EXT-X-MAP:"):
            m_uri = re.search(r'URI="([^"]+)"', line)
            if m_uri:
                abs_init = _abs_url(m_uri.group(1), base_url)
                if server and (force_proxy or "hdfilmkedisi" in abs_init or m_uri.group(1).startswith("/")):
                    proxied = server.proxy_url(abs_init, route="seg.mp4", session_id=session_id)
                    line = re.sub(r'URI="[^"]+"', f'URI="{proxied}"', line)
                else:
                    line = re.sub(r'URI="[^"]+"', f'URI="{abs_init}"', line)
            out.append(line)
        elif not line.startswith("#"):
            is_rel = not line.startswith(("http://", "https://"))
            abs_seg = _abs_url(line, base_url)
            if server and (force_proxy or is_rel):
                out.append(server.proxy_url(abs_seg, route=ext_route, session_id=session_id))
            else:
                out.append(abs_seg)
        else:
            out.append(line)
    return "\n".join(out) + "\n", uses_fmp4


# ---------------------------------------------------------------------------
# Local HTTP Playlist & Auth Segment Proxy Server
# ---------------------------------------------------------------------------

class _ProxyHandler(http.server.BaseHTTPRequestHandler):
    server_ref: "LocalHLSServer"

    def log_message(self, format: str, *args) -> None:  # noqa: A002
        return

    def do_HEAD(self) -> None:
        self._dispatch(is_head=True)

    def do_GET(self) -> None:
        self._dispatch(is_head=False)

    def _send_bytes(self, status: int, content_type: str, body: bytes, is_head: bool, extra_headers: Optional[dict] = None) -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Accept-Ranges", "bytes")
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        if "Content-Length" not in (extra_headers or {}):
            self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        if not is_head and body:
            try:
                self.wfile.write(body)
            except (BrokenPipeError, ConnectionResetError):
                pass

    def _dispatch(self, is_head: bool) -> None:
        parsed = urllib.parse.urlparse(self.path)
        if parsed.path in ("/seg.ts", "/seg.mp4", "/seg.key"):
            self._handle_seg_proxy(parsed.query, parsed.path, is_head)
        else:
            self._handle_local_file(parsed.path, is_head)

    def _handle_local_file(self, req_path: str, is_head: bool) -> None:
        rel = req_path.lstrip("/")
        if not rel or ".." in rel:
            self._send_bytes(404, "text/plain", b"Not Found", is_head)
            return
        root = self.server_ref.root_dir.resolve()
        target = (root / rel).resolve()
        if not str(target).startswith(str(root) + os.sep) or not target.is_file():
            self._send_bytes(404, "text/plain", b"Not Found", is_head)
            return
        data = target.read_bytes()
        ext = target.suffix.lower()
        ct = (
            "text/html; charset=utf-8" if ext == ".html"
            else "application/vnd.apple.mpegurl" if ext == ".m3u8"
            else "text/vtt; charset=utf-8" if ext == ".vtt"
            else "application/octet-stream"
        )
        self._send_bytes(200, ct, data, is_head, {"Cache-Control": "no-store"})

    def _handle_seg_proxy(self, query: str, route: str, is_head: bool) -> None:
        params = urllib.parse.parse_qs(query)
        enc = (params.get("u") or [""])[0]
        session_id = (params.get("s") or [""])[0] or None
        if not enc:
            self._send_bytes(400, "text/plain", b"Missing URL", is_head)
            return
        try:
            remote_url = _b64u_decode(enc)
        except Exception:
            self._send_bytes(400, "text/plain", b"Invalid URL", is_head)
            return
        p = urllib.parse.urlparse(remote_url)
        if p.scheme not in ("http", "https") or p.hostname in ("127.0.0.1", "localhost"):
            self._send_bytes(400, "text/plain", b"Disallowed URL", is_head)
            return

        cookie_hdr, ref = self.server_ref.get_upstream_auth(session_id)
        headers = {"User-Agent": DEFAULT_UA, "Accept": "*/*"}
        if "hdfilmkedisi" in (p.hostname or "") and cookie_hdr:
            headers["Cookie"] = cookie_hdr
        if ref:
            headers["Referer"] = ref
        rng = self.headers.get("Range")
        if rng:
            headers["Range"] = rng

        proxy_opener, _ = _build_opener()
        for attempt in range(5):
            req = urllib.request.Request(remote_url, headers=headers, method="HEAD" if is_head else "GET")
            try:
                with proxy_opener.open(req, timeout=15) as resp:
                    up_ct = resp.headers.get("Content-Type", "").lower()
                    if route == "/seg.key":
                        ct = "application/octet-stream"
                    elif route == "/seg.mp4" or "mp4" in up_ct:
                        ct = "video/mp4"
                    elif route == "/seg.ts" or "image/" in up_ct or "text/" in up_ct or remote_url.lower().endswith(".jpg"):
                        ct = "video/mp2t"
                    else:
                        ct = up_ct or "video/mp2t"
                    extra = {"Cache-Control": "public, max-age=3600"}
                    cr = resp.headers.get("Content-Range")
                    if cr:
                        extra["Content-Range"] = cr
                    if is_head:
                        cl = resp.headers.get("Content-Length")
                        if cl:
                            extra["Content-Length"] = cl
                        body = b""
                    else:
                        body = resp.read()
                    self._send_bytes(resp.status, ct, body, is_head, extra)
                    return
            except urllib.error.HTTPError as exc:
                if exc.code >= 500 and attempt < 4:
                    time.sleep(0.15)
                    continue
                self._send_bytes(exc.code, "text/plain", b"Upstream Error", is_head)
                return
            except Exception:
                if attempt < 4:
                    time.sleep(0.15)
                    continue
                self._send_bytes(502, "text/plain", b"Bad Gateway", is_head)
                return


class LocalHLSServer:
    """Serves tiny .m3u8/.vtt playlists and proxies authenticated /api/stream segments (Kedi Yedek)."""

    def __init__(self, root_dir: Optional[Path] = None) -> None:
        self.root_dir = Path(root_dir) if root_dir else Path(tempfile.gettempdir()) / "FilmIzle"
        self.root_dir.mkdir(parents=True, exist_ok=True)
        self._auth_lock = threading.Lock()
        self.cookie_header = ""
        self.embed_referer = ""
        self._session_auth: Dict[str, Tuple[str, str]] = {}

        server_self = self

        class _BoundHandler(_ProxyHandler):
            server_ref = server_self

        self._server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), _BoundHandler)
        self.port = self._server.server_address[1]
        self._thread = threading.Thread(target=self._server.serve_forever, daemon=True)
        self._thread.start()

    def set_upstream_auth(
        self,
        cookie_header: str,
        embed_referer: str,
        session_id: Optional[str] = None,
    ) -> None:
        with self._auth_lock:
            if session_id:
                self._session_auth[session_id] = (cookie_header, embed_referer)
            else:
                self.cookie_header = cookie_header
                self.embed_referer = embed_referer

    def get_upstream_auth(self, session_id: Optional[str] = None) -> Tuple[str, str]:
        with self._auth_lock:
            if session_id and session_id in self._session_auth:
                return self._session_auth[session_id]
            return self.cookie_header, self.embed_referer

    def url_for(self, session_id: str, filename: str = "master.m3u8") -> str:
        return f"http://127.0.0.1:{self.port}/{session_id}/{urllib.parse.quote(filename)}"

    def proxy_url(self, remote_url: str, route: str = "seg.ts", session_id: Optional[str] = None) -> str:
        if session_id:
            return f"http://127.0.0.1:{self.port}/{route}?s={urllib.parse.quote(session_id, safe='')}&u={_b64u_encode(remote_url)}"
        return f"http://127.0.0.1:{self.port}/{route}?u={_b64u_encode(remote_url)}"

    def shutdown(self) -> None:
        self._server.shutdown()
        self._server.server_close()

    def cleanup_old(self, keep_session_id: Optional[str] = None) -> None:
        with self._auth_lock:
            if keep_session_id:
                self._session_auth = {k: v for k, v in self._session_auth.items() if k == keep_session_id}
            else:
                self._session_auth.clear()
        for child in self.root_dir.iterdir():
            if not child.is_dir():
                continue
            if keep_session_id and child.name == keep_session_id:
                continue
            try:
                shutil.rmtree(child, ignore_errors=True)
            except OSError:
                pass


# ---------------------------------------------------------------------------
# Main extractor
# ---------------------------------------------------------------------------

def _download_subtitle(
    opener,
    tr: dict,
    s_idx: int,
    embed_url: str,
    bundle_dir: Path,
    base_url: str = BASE_URL,
) -> Optional[dict]:
    sub_url = _abs_url(tr["url"], base_url)
    try:
        sub_bytes, sub_ct = _http_get(opener, sub_url, referer=embed_url, timeout=15, retries=1)
    except ExtractionError:
        return None

    # If HLS subtitle playlist (.m3u8), resolve the underlying .vtt URI inside it
    text_head = sub_bytes.lstrip()
    if text_head.startswith(b"#EXTM3U") or sub_url.split("?")[0].lower().endswith(".m3u8"):
        vtt_rel = None
        for ln in sub_bytes.decode("utf-8", "ignore").splitlines():
            ln = ln.strip()
            if ln and not ln.startswith("#"):
                vtt_rel = ln
                break
        if not vtt_rel:
            return None
        try:
            sub_bytes, sub_ct = _http_get(opener, _abs_url(vtt_rel, sub_url), referer=embed_url, timeout=15, retries=1)
        except ExtractionError:
            return None

    if "vtt" not in sub_ct.lower() and not sub_bytes.lstrip().startswith(b"WEBVTT"):
        return None
    label_slug = _slugify(tr.get("label", f"altyazi_{s_idx}"), fallback=f"altyazi_{s_idx}")
    filename = f"sub_{s_idx}_{label_slug}.vtt"
    (bundle_dir / filename).write_bytes(_clean_vtt_bytes(sub_bytes))
    return {
        "filename": filename,
        "path": str(bundle_dir / filename),
        "label": tr.get("label", filename),
        "lang": tr.get("lang", ""),
        "default": bool(tr.get("default")),
    }


def _build_hls_bundle(
    *,
    opener: urllib.request.OpenerDirector,
    master_text: str,
    master_base_url: str,
    embed_url: str,
    slug: str,
    title: str,
    movie_id: str,
    source_label: str,
    text_tracks: List[dict],
    max_height: int,
    max_width: int,
    lock_single_variant: bool,
    output_root: Optional[Path],
    server: Optional[LocalHLSServer],
    force_proxy: bool = False,
    cookie_header: str = "",
) -> dict:
    root = Path(output_root) if output_root else (server.root_dir if server else Path(tempfile.gettempdir()) / "FilmIzle")
    root.mkdir(parents=True, exist_ok=True)
    session_id = f"{_slugify(slug)}_{int(time.time())}_{uuid.uuid4().hex[:6]}"
    if server:
        server.set_upstream_auth(cookie_header, embed_url, session_id=session_id)
    bundle_dir = root / session_id
    bundle_dir.mkdir(parents=True, exist_ok=True)

    lines = [ln.strip() for ln in master_text.splitlines()]
    audio_entries: List[str] = []
    audio_info: List[dict] = []
    all_variants: List[Tuple[str, str, int, int]] = []
    seen_sub_urls = {t["url"] for t in text_tracks}
    uses_fmp4 = False

    idx = 0
    while idx < len(lines):
        line = lines[idx]
        if line.startswith("#EXT-X-MEDIA:TYPE=AUDIO"):
            m_uri = re.search(r'URI="([^"]+)"', line)
            if m_uri:
                audio_url = _abs_url(m_uri.group(1), master_base_url)
                audio_bytes, _ = _http_get(opener, audio_url, referer=embed_url, timeout=15, retries=1)
                rewritten_audio, a_fmp4 = _rewrite_variant_playlist(
                    audio_bytes.decode("utf-8", "ignore"),
                    server,
                    base_url=audio_url,
                    force_proxy=force_proxy,
                    session_id=session_id,
                )
                uses_fmp4 = uses_fmp4 or a_fmp4
                local_name = f"audio_{len(audio_entries)}.m3u8"
                (bundle_dir / local_name).write_text(rewritten_audio, encoding="utf-8")
                rewritten_line = re.sub(r'URI="[^"]+"', f'URI="{local_name}"', line)
                audio_entries.append(rewritten_line)
                name_m = re.search(r'NAME="([^"]+)"', line)
                lang_m = re.search(r'LANGUAGE="([^"]+)"', line)
                audio_info.append({
                    "name": name_m.group(1) if name_m else f"Audio {len(audio_entries)}",
                    "lang": lang_m.group(1) if lang_m else "",
                })
        elif line.startswith("#EXT-X-MEDIA:TYPE=SUBTITLES"):
            m_uri = re.search(r'URI="([^"]+)"', line)
            if m_uri:
                sub_abs = _abs_url(m_uri.group(1), master_base_url)
                if sub_abs not in seen_sub_urls:
                    seen_sub_urls.add(sub_abs)
                    name_m = re.search(r'NAME="([^"]+)"', line)
                    lang_m = re.search(r'LANGUAGE="([^"]+)"', line)
                    text_tracks.append({
                        "url": sub_abs,
                        "label": name_m.group(1) if name_m else f"Altyazi {len(text_tracks) + 1}",
                        "lang": lang_m.group(1) if lang_m else "",
                        "default": "DEFAULT=YES" in line.upper(),
                    })
        elif line.startswith("#EXT-X-STREAM-INF:") and idx + 1 < len(lines):
            next_uri = lines[idx + 1]
            if next_uri and not next_uri.startswith("#"):
                res_m = re.search(r"RESOLUTION=(\d+)x(\d+)", line)
                w = int(res_m.group(1)) if res_m else 0
                h = int(res_m.group(2)) if res_m else 0
                all_variants.append((line, next_uri, w, h))
                idx += 1
        idx += 1

    if not all_variants:
        if "#EXTINF:" in master_text:
            # Direct media playlist (no master variant wrapper)
            rewritten_video, v_fmp4 = _rewrite_variant_playlist(
                master_text,
                server,
                base_url=master_base_url,
                force_proxy=force_proxy,
                session_id=session_id,
            )
            uses_fmp4 = uses_fmp4 or v_fmp4
            (bundle_dir / "video_0.m3u8").write_text(rewritten_video, encoding="utf-8")
            hls_version = "#EXT-X-VERSION:7" if uses_fmp4 else "#EXT-X-VERSION:3"
            master_out = [
                "#EXTM3U",
                hls_version,
                *audio_entries,
                "#EXT-X-STREAM-INF:BANDWIDTH=6000000",
                "video_0.m3u8",
            ]
            (bundle_dir / "master.m3u8").write_text("\n".join(master_out) + "\n", encoding="utf-8")
            subtitles: List[dict] = []
            if text_tracks:
                with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(text_tracks))) as pool:
                    futs = [
                        pool.submit(_download_subtitle, opener, tr, i, embed_url, bundle_dir, master_base_url)
                        for i, tr in enumerate(text_tracks)
                    ]
                    for fut in futs:
                        sub = fut.result()
                        if sub:
                            subtitles.append(sub)
            return {
                "ok": True,
                "session_id": session_id,
                "bundle_dir": str(bundle_dir),
                "title": title,
                "movie_id": movie_id,
                "source_label": source_label,
                "qualities": ["auto"],
                "audio_tracks": audio_info,
                "subtitles": subtitles,
                "uses_fmp4": uses_fmp4,
                "max_height": max_height,
                "embed_referer": embed_url,
                "cookie_header": cookie_header,
            }
        raise ExtractionError("Master listede video kalitesi bulunamadi.")

    filtered = [
        v for v in all_variants
        if (v[2] == 0 and v[3] == 0)
        or ((not max_width or v[2] <= max_width) and (not max_height or v[3] <= max_height))
    ]
    chosen_variants = filtered if filtered else all_variants
    chosen_variants.sort(key=lambda item: (item[2] * item[3], item[3]), reverse=True)
    if lock_single_variant:
        chosen_variants = [chosen_variants[0]]

    hls_version = "#EXT-X-VERSION:7" if uses_fmp4 else "#EXT-X-VERSION:3"
    master_out: List[str] = ["#EXTM3U", hls_version, *audio_entries]
    qualities: List[str] = []
    for v_idx, (inf_line, v_uri, w, h) in enumerate(chosen_variants):
        variant_url = _abs_url(v_uri, master_base_url)
        v_bytes, _ = _http_get(opener, variant_url, referer=embed_url, timeout=15, retries=1)
        rewritten_video, v_fmp4 = _rewrite_variant_playlist(
            v_bytes.decode("utf-8", "ignore"),
            server,
            base_url=variant_url,
            force_proxy=force_proxy,
            session_id=session_id,
        )
        uses_fmp4 = uses_fmp4 or v_fmp4
        local_name = f"video_{v_idx}.m3u8"
        (bundle_dir / local_name).write_text(rewritten_video, encoding="utf-8")
        clean_inf = re.sub(r"BANDWIDTH=\d+", "BANDWIDTH=6000000", inf_line)
        clean_inf = re.sub(r',?SUBTITLES="[^"]*"', "", clean_inf)
        master_out.append(clean_inf)
        master_out.append(local_name)
        qualities.append(f"{w}x{h}" if w and h else f"variant-{v_idx}")

    if uses_fmp4:
        master_out[1] = "#EXT-X-VERSION:7"
    (bundle_dir / "master.m3u8").write_text("\n".join(master_out) + "\n", encoding="utf-8")

    # Download subtitles in parallel with retry so slow tracks never block or vanish
    subtitles: List[dict] = []
    if text_tracks:
        with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(text_tracks))) as pool:
            futs = [
                pool.submit(_download_subtitle, opener, tr, i, embed_url, bundle_dir, master_base_url)
                for i, tr in enumerate(text_tracks)
            ]
            for fut in futs:
                sub = fut.result()
                if sub:
                    subtitles.append(sub)

    return {
        "ok": True,
        "session_id": session_id,
        "bundle_dir": str(bundle_dir),
        "title": title,
        "movie_id": movie_id,
        "source_label": source_label,
        "qualities": qualities,
        "audio_tracks": audio_info,
        "subtitles": subtitles,
        "uses_fmp4": uses_fmp4,
        "max_height": max_height,
        "embed_referer": embed_url,
        "cookie_header": cookie_header,
    }


def _extract_dizi_life(
    page_url: str,
    max_height: int,
    max_width: int,
    lock_single_variant: bool,
    output_root: Optional[Path],
    server: Optional[LocalHLSServer],
) -> dict:
    opener, _ = _build_opener()
    page_bytes, _ = _http_get(opener, page_url, referer=page_url, timeout=15, retries=1)
    page_html = page_bytes.decode("utf-8", "ignore")

    iframes = re.findall(r'<iframe[^>]+src=["\']([^"\']+)["\']', page_html, flags=re.IGNORECASE)
    player_url = next((u for u in iframes if "/player/" in u), iframes[0] if iframes else None)
    if not player_url:
        raise ExtractionError("Lutfen once bir dizi bolumu veya film sayfasina tikla.")
    player_url = _abs_url(html_lib.unescape(player_url), page_url)

    embed_bytes, _ = _http_get(opener, player_url, referer=page_url, timeout=15, retries=1)
    embed_html = embed_bytes.decode("utf-8", "ignore")
    plain_html = _decrypt_dizi_player_html(embed_html)

    m_file = re.search(r'file\s*:\s*["\']([^"\']+\.m3u8[^"\']*)["\']', plain_html)
    if not m_file:
        m_file = re.search(r'https?://[^\s"\'<>]+\.m3u8[^\s"\'<>]*', plain_html)
    if not m_file:
        raise ExtractionError("Dizi.life akis (.m3u8) adresi bulunamadi.")
    master_url = html_lib.unescape(m_file.group(1) if m_file.lastindex else m_file.group(0))

    title = "Dizi.life"
    m_title = re.search(r"<title[^>]*>(.*?)</title>", page_html, flags=re.IGNORECASE | re.DOTALL)
    if m_title:
        raw_t = html_lib.unescape(m_title.group(1)).strip()
        raw_t = re.sub(r"\s*İzle\s*$", "", raw_t, flags=re.IGNORECASE).strip()
        if raw_t:
            title = raw_t
    m_dl = re.search(r'download\s*:\s*(\{[^}]+\})', plain_html)
    player_id = "dizilife"
    if m_dl:
        try:
            dl = json.loads(m_dl.group(1))
            player_id = str(dl.get("id") or player_id)
        except json.JSONDecodeError:
            pass

    master_bytes, _ = _http_get(opener, master_url, referer=player_url, timeout=15, retries=1)
    master_text = master_bytes.decode("utf-8", "ignore")
    if not master_text.lstrip().startswith("#EXTM3U"):
        raise ExtractionError("Dizi.life HLS (.m3u8) master listesi okunamadi.")

    slug = urllib.parse.urlparse(page_url).path.strip("/").split("/")[-1] or "dizilife"
    return _build_hls_bundle(
        opener=opener,
        master_text=master_text,
        master_base_url=master_url,
        embed_url=player_url,
        slug=slug,
        title=title,
        movie_id=player_id,
        source_label="Dizi.life",
        text_tracks=[],
        max_height=max_height,
        max_width=max_width,
        lock_single_variant=lock_single_variant,
        output_root=output_root,
        server=server,
        force_proxy=True,
        cookie_header="",
    )


# ---------------------------------------------------------------------------
# Dizi.life standalone catalog, search & series episode discovery
# ---------------------------------------------------------------------------

def _parse_dizi_cards(html_text: str, domain_url: str, search_only: bool = False) -> List[dict]:
    items: List[dict] = []
    seen: set = set()
    pattern = re.compile(
        r'<a\b[^>]*href=["\']((?:https?://[^"\']+)?/(dizi|film)/([^/"\'\?#]+))["\'][^>]*>(.*?)</a>',
        re.IGNORECASE | re.DOTALL,
    )
    for m in pattern.finditer(html_text):
        raw_href, kind, slug, inner = m.group(1), m.group(2).lower(), m.group(3), m.group(4)
        if search_only and "chevron_right" not in inner:
            continue
        full_url = _abs_url(raw_href, domain_url)
        if full_url in seen:
            continue
        seen.add(full_url)

        img_m = re.search(r'<img[^>]+(?:data-src|src)=["\']([^"\']+)["\']', inner, re.IGNORECASE)
        poster = _abs_url(html_lib.unescape(img_m.group(1)), domain_url) if img_m else ""
        alt_m = re.search(r'<img[^>]+alt=["\']([^"\']+)["\']', inner, re.IGNORECASE)
        alt_title = html_lib.unescape(alt_m.group(1)).strip() if alt_m else ""

        # Strip Material icon names & tags to get clean title + metadata
        cleaned = re.sub(r"<span[^>]*material[^>]*>.*?</span>", " ", inner, flags=re.IGNORECASE | re.DOTALL)
        cleaned = re.sub(r"<[^>]+>", " ", cleaned)
        cleaned = html_lib.unescape(re.sub(r"\s+", " ", cleaned)).strip()
        cleaned = re.sub(r"\b(?:chevron_right|star)\b", " ", cleaned)
        cleaned = re.sub(r"^(?:DİZİ|FİLM)\s+", "", cleaned).strip()
        cleaned = re.sub(r"\s+", " ", cleaned).strip()

        cleaned_norm = cleaned.translate(_TR_MAP).lower().strip()
        if cleaned_norm in {"izle", "hemen izle", "devam et", "detay", "tumunu gor"}:
            if not poster and not alt_title:
                continue
            cleaned = alt_title or slug.replace("-", " ").title()

        meta = ""
        if alt_title and (not search_only or re.fullmatch(r"[\d.\s]*", cleaned)):
            title = alt_title
            if re.fullmatch(r"\d+(?:\.\d+)?", cleaned):
                meta = f"IMDb {cleaned}"
        else:
            title = cleaned or slug.replace("-", " ").title()
            meta_m = re.search(r"\b((?:Dizi|Film)\s+\d{4}(?:\s*·\s*[\d.]+)?|\d+\.\d+\s+\d{4}|\d{4})$", title)
            if meta_m:
                meta = meta_m.group(1).strip()
                title = title[: meta_m.start()].strip() or title

        items.append({
            "title": title,
            "url": full_url,
            "kind": kind,
            "poster": poster,
            "meta": meta,
        })
    return items


def _normalize_catalog_key(title: str) -> str:
    t = unicodedata.normalize("NFKD", title.translate(_TR_MAP)).encode("ascii", "ignore").decode("ascii").lower()
    t = re.sub(r"\b(dizi|film|izle|hd|turkce|dublaj|altyazili)\b", " ", t)
    return re.sub(r"[^a-z0-9]+", "", t)


def _merge_catalog_items(items: List[dict]) -> List[dict]:
    merged: Dict[Tuple[str, str], dict] = {}
    order: List[Tuple[str, str]] = []
    for it in items:
        key = (_normalize_catalog_key(it.get("title", "")), it.get("kind", "dizi"))
        if not key[0]:
            key = (it["url"], it.get("kind", "dizi"))
        src_name = (
            "HDFilmKedisi" if "hdfilmkedisi" in it["url"]
            else ("DiziPAL Orj" if "dizipalorjinal" in it["url"]
            else ("DiziPAL" if "dizipal" in it["url"]
            else ("DDiziBOX" if "ddizibox." in it["url"]
            else ("DiziBOX" if "dizibox." in it["url"] else "Dizi.life"))))
        )
        if key not in merged:
            entry = dict(it)
            entry["urls"] = [it["url"]]
            entry["sources"] = [src_name]
            # Prefer clean title without trailing "Dizi izle"
            entry["title"] = re.sub(r"\s+(?:Dizi|Film)\s+izle\s*$", "", entry["title"], flags=re.IGNORECASE).strip() or entry["title"]
            merged[key] = entry
            order.append(key)
        else:
            existing = merged[key]
            if it["url"] not in existing["urls"]:
                existing["urls"].append(it["url"])
            if src_name not in existing["sources"]:
                existing["sources"].append(src_name)
            if not existing.get("poster") and it.get("poster"):
                existing["poster"] = it["poster"]
            # Prefer Dizi.life clean title if available
            if src_name == "Dizi.life":
                clean_t = re.sub(r"\s+(?:Dizi|Film)\s+izle\s*$", "", it["title"], flags=re.IGNORECASE).strip()
                if clean_t:
                    existing["title"] = clean_t
    out: List[dict] = []
    for k in order:
        e = merged[k]
        if len(e["sources"]) > 1:
            yr_m = re.search(r"\b(19\d{2}|20\d{2})\b", e.get("meta", ""))
            yr_prefix = f"{yr_m.group(1)} · " if yr_m else ""
            e["meta"] = f"{yr_prefix}{len(e['sources'])} Kaynak (Oto En Yuksek)"
        if e.get("kind") == "film":
            e["watch_key"] = make_watch_key(e["urls"], e["title"])
        out.append(e)
    return out


def _parse_hfk_cards(html_text: str) -> List[dict]:
    items: List[dict] = []
    seen: set = set()
    pat = re.compile(r'<a\b[^>]*href=["\'](/film/([^/"\'\?#]+))["\'][^>]*>(.*?)</a>', re.IGNORECASE | re.DOTALL)
    for m in pat.finditer(html_text):
        rel, slug, inner = m.group(1), m.group(2), m.group(3)
        full_url = BASE_URL + rel
        if full_url in seen:
            continue
        seen.add(full_url)
        alt_m = re.search(r'<img[^>]+alt=["\']([^"\']+)["\']', inner, re.IGNORECASE)
        title = html_lib.unescape(alt_m.group(1)).strip() if alt_m else slug.replace("-", " ").title()
        img_m = re.search(r'<img[^>]+(?:data-src|src)=["\']([^"\']+)["\']', inner, re.IGNORECASE)
        poster = _abs_url(html_lib.unescape(img_m.group(1)), BASE_URL + "/") if img_m else ""
        if not poster and not alt_m:
            continue
        cleaned_txt = html_lib.unescape(re.sub(r"\s+", " ", re.sub(r"<[^>]+>", " ", inner))).strip()
        yr_m = re.search(r"\b(19\d{2}|20\d{2})\b", cleaned_txt)
        meta = f"{yr_m.group(1)} · HDFilmKedisi" if yr_m else "HDFilmKedisi"
        items.append({
            "title": title,
            "url": full_url,
            "kind": "film",
            "poster": poster,
            "meta": meta,
        })
    return items


def search_catalog(query: str, cookies: Optional[Dict[str, str]] = None) -> List[dict]:
    """Search hdfilmkedisi.com, ddizibox.icu, and diziXX.life in parallel and merge matching titles."""
    q = query.strip()
    if not q:
        return get_dizi_home(cookies=cookies)

    def _search_hfk() -> List[dict]:
        try:
            opener, _ = _build_opener()
            url = f"{BASE_URL}/aranan?q={urllib.parse.quote(q)}"
            data, _ = _http_get(opener, url, referer=BASE_URL + "/", timeout=12, retries=0)
            return _parse_hfk_cards(data.decode("utf-8", "ignore"))[:20]
        except Exception:
            return []

    def _search_ddizibox() -> List[dict]:
        try:
            opener, _ = _build_opener()
            base = find_ddizibox_domain().rstrip("/")
            url = f"{base}/ara?q={urllib.parse.quote(q)}"
            data, _ = _http_get(opener, url, referer=base + "/", timeout=12, retries=0)
            items = _parse_dizi_cards(data.decode("utf-8", "ignore"), base + "/", search_only=False)
            for it in items:
                it["meta"] = (it.get("meta") + " · DDiziBOX").strip(" ·")
            return items[:25]
        except Exception:
            return []

    def _search_dizilife() -> List[dict]:
        try:
            domain_url = find_dizi_domain()
            opener, _ = _build_opener()
            url = f"{domain_url.rstrip('/')}/ara?q={urllib.parse.quote(q)}"
            data, _ = _http_get(opener, url, referer=domain_url, timeout=12, retries=1)
            html_text = data.decode("utf-8", "ignore")
            results = _parse_dizi_cards(html_text, domain_url, search_only=True)
            if not results:
                results = _parse_dizi_cards(html_text, domain_url, search_only=False)
            for it in results:
                it["meta"] = (it.get("meta") + " · Dizi.life").strip(" ·")
            return results[:25]
        except Exception:
            return []

    def _search_dizipal() -> List[dict]:
        try:
            domain_url = find_dizipal_domain()
            dp_host = urllib.parse.urlparse(domain_url).netloc
            opener, _ = _build_opener(cookies, cookie_domain=dp_host)
            url = f"{domain_url.rstrip('/')}/arama?q={urllib.parse.quote(q)}"
            data, _ = _http_get(opener, url, referer=domain_url, timeout=12, retries=1)
            html_text = data.decode("utf-8", "ignore")
            results = _parse_dizi_cards(html_text, domain_url, search_only=False)
            for it in results:
                it["meta"] = (it.get("meta") + " · DiziPAL").strip(" ·")
            return results[:25]
        except Exception:
            return []

    def _search_dizipalorjinal() -> List[dict]:
        try:
            domain_url = find_dizipalorjinal_domain().rstrip("/")
            dp_host = urllib.parse.urlparse(domain_url).netloc
            opener, _ = _build_opener(cookies, cookie_domain=dp_host)
            api_url = f"{domain_url}/api/v1/search?q={urllib.parse.quote(q)}&per_page=15"
            req = urllib.request.Request(
                api_url,
                headers={"Accept": "application/json", "Referer": f"{domain_url}/"},
            )
            with opener.open(req, timeout=12) as resp:
                payload = json.loads(resp.read().decode("utf-8", "ignore"))
            out: List[dict] = []
            for row in (payload.get("data") or []):
                slug = str(row.get("slug") or "").strip()
                title = str(row.get("title") or "").strip()
                if not slug or not title:
                    continue
                kind = "film" if str(row.get("type") or "").lower() == "movie" else "dizi"
                path_prefix = "filmler" if kind == "film" else "diziler"
                poster = str(row.get("poster_url") or "")
                if poster and not poster.startswith("http"):
                    poster = _abs_url(poster, domain_url)
                year = str(row.get("year") or "").strip()
                meta_parts = [p for p in (year, "DiziPAL Orj") if p]
                out.append({
                    "title": title,
                    "url": f"{domain_url}/{path_prefix}/{slug}",
                    "poster": poster,
                    "kind": kind,
                    "meta": " · ".join(meta_parts),
                })
            return out[:25]
        except Exception:
            return []

    with concurrent.futures.ThreadPoolExecutor(max_workers=5) as pool:
        f_hfk = pool.submit(_search_hfk)
        f_db = pool.submit(_search_ddizibox)
        f_dl = pool.submit(_search_dizilife)
        f_dp = pool.submit(_search_dizipal)
        f_dpo = pool.submit(_search_dizipalorjinal)
        hfk_items = f_hfk.result()
        db_items = f_db.result()
        dl_items = f_dl.result()
        dp_items = f_dp.result()
        dpo_items = f_dpo.result()

    return _merge_catalog_items(_interleave_catalog_lists([hfk_items, dl_items, db_items, dp_items, dpo_items]))[:40]


def _interleave_catalog_lists(lists: List[List[dict]]) -> List[dict]:
    out: List[dict] = []
    max_len = max((len(lst) for lst in lists), default=0)
    for idx in range(max_len):
        for lst in lists:
            if idx < len(lst):
                out.append(lst[idx])
    return out


def get_dizi_home(cookies: Optional[Dict[str, str]] = None) -> List[dict]:
    """Fetch featured series & movies from hdfilmkedisi + ddizibox.icu + diziXX.life + dizipal."""
    hfk_items: List[dict] = []
    db_items: List[dict] = []
    dl_items: List[dict] = []
    dp_items: List[dict] = []
    dpo_items: List[dict] = []
    opener, _ = _build_opener()
    try:
        data, _ = _http_get(opener, BASE_URL + "/", referer=BASE_URL + "/", timeout=10, retries=0)
        hfk_items = _parse_hfk_cards(data.decode("utf-8", "ignore"))[:12]
    except Exception:
        pass
    try:
        dd_url = find_ddizibox_domain()
        data, _ = _http_get(opener, dd_url, referer=dd_url, timeout=12, retries=0)
        db_items = _parse_dizi_cards(data.decode("utf-8", "ignore"), dd_url, search_only=False)[:18]
        for it in db_items:
            it["meta"] = (it.get("meta") + " · DDiziBOX").strip(" ·")
    except Exception:
        pass
    try:
        domain_url = find_dizi_domain()
        data, _ = _http_get(opener, domain_url, referer=domain_url, timeout=12, retries=1)
        dl_items = _parse_dizi_cards(data.decode("utf-8", "ignore"), domain_url, search_only=False)[:16]
        for it in dl_items:
            it["meta"] = (it.get("meta") + " · Dizi.life").strip(" ·")
    except Exception:
        pass
    try:
        dp_url = find_dizipal_domain()
        dp_host = urllib.parse.urlparse(dp_url).netloc
        dp_opener, _ = _build_opener(cookies, cookie_domain=dp_host)
        data, _ = _http_get(dp_opener, dp_url, referer=dp_url, timeout=12, retries=1)
        dp_items = _parse_dizi_cards(data.decode("utf-8", "ignore"), dp_url, search_only=False)[:14]
        for it in dp_items:
            it["meta"] = (it.get("meta") + " · DiziPAL").strip(" ·")
    except Exception:
        pass
    try:
        dpo_url = find_dizipalorjinal_domain()
        dpo_host = urllib.parse.urlparse(dpo_url).netloc
        dpo_opener, _ = _build_opener(cookies, cookie_domain=dpo_host)
        data, _ = _http_get(dpo_opener, f"{dpo_url.rstrip('/')}/diziler", referer=dpo_url, timeout=12, retries=1)
        dpo_html = data.decode("utf-8", "ignore")
        seen_dpo = set()
        for m in re.finditer(r'<a[^>]+href=["\'](/(?:diziler|filmler)/[^"\'?#]+)["\'][^>]*>(.*?)</a>', dpo_html, flags=re.IGNORECASE | re.DOTALL):
            href, inner = m.group(1), m.group(2)
            full_u = _abs_url(href, dpo_url)
            if full_u in seen_dpo:
                continue
            m_alt = re.search(r'<img[^>]+alt=["\']([^"\']+)["\']', inner, flags=re.IGNORECASE)
            m_src = re.search(r'<img[^>]+(?:src|data-src)=["\']([^"\']+)["\']', inner, flags=re.IGNORECASE)
            title = html_lib.unescape(m_alt.group(1)).strip() if m_alt else ""
            if not title:
                continue
            seen_dpo.add(full_u)
            poster = _abs_url(html_lib.unescape(m_src.group(1)), dpo_url) if m_src else ""
            kind = "film" if href.startswith("/filmler/") else "dizi"
            dpo_items.append({
                "title": title,
                "url": full_u,
                "poster": poster,
                "kind": kind,
                "meta": "DiziPAL Orj",
            })
            if len(dpo_items) >= 14:
                break
    except Exception:
        pass
    return _merge_catalog_items(_interleave_catalog_lists([hfk_items, dl_items, db_items, dp_items, dpo_items]))[:40]


def _extract_ddizibox_episode_names(html_text: str, slug: str) -> Dict[Tuple[int, int], Tuple[str, str]]:
    names: Dict[Tuple[int, int], Tuple[str, str]] = {}
    pat = re.compile(
        rf'<a\b[^>]*href=["\'][^"\']*/dizi/{re.escape(slug)}/sezon-(\d+)/bolum-(\d+)["\'][^>]*>(.*?)</a>',
        re.IGNORECASE | re.DOTALL,
    )
    for m in pat.finditer(html_text):
        s_num, e_num = int(m.group(1)), int(m.group(2))
        raw = re.sub(r"<[^>]+>", " ", m.group(3))
        txt = html_lib.unescape(re.sub(r"\s+", " ", raw)).strip()
        if not txt or "ilk bölüm" in txt.lower():
            continue
        ep_date = ""
        dm = re.search(r"\b(\d{1,2}\s+(?:Oca|Şub|Mar|Nis|May|Haz|Tem|Ağu|Eyl|Eki|Kas|Ara)\s+\d{4})\s*$", txt, flags=re.IGNORECASE)
        if dm:
            ep_date = dm.group(1).strip()
            txt = txt[: dm.start()].strip()
        # Strip trailing "6. Sezon 7. Bölüm"
        txt = re.sub(rf"\b{s_num}\.\s*Sezon\s*{e_num}\.\s*Bölüm\b.*$", "", txt, flags=re.IGNORECASE).strip()
        if (txt or ep_date) and (s_num, e_num) not in names:
            names[(s_num, e_num)] = (txt, ep_date)
    return names


def _get_single_series_episodes(series_url: str, cookies: Optional[Dict[str, str]] = None) -> dict:
    """Fetch seasons and episodes for a single ddizibox.icu or diziXX.life series page."""
    parsed = urllib.parse.urlparse(series_url)
    if "ddizibox." in parsed.netloc.lower():
        base = f"{parsed.scheme}://{parsed.netloc}"
        opener, _ = _build_opener()
        data, _ = _http_get(opener, series_url, referer=base + "/", timeout=15, retries=1)
        html_text = data.decode("utf-8", "ignore")

        title = "Dizi"
        h1_m = re.search(r"<h1[^>]*>(.*?)</h1>", html_text, re.IGNORECASE | re.DOTALL)
        if h1_m:
            t = html_lib.unescape(re.sub(r"<[^>]+>", "", h1_m.group(1))).strip()
            if t:
                title = t

        poster = ""
        og_m = re.search(r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']', html_text, re.IGNORECASE)
        if og_m:
            poster = _abs_url(html_lib.unescape(og_m.group(1)), base + "/")

        slug = parsed.path.strip("/").split("/")[-1]
        season_nums = sorted(set(int(s) for s in re.findall(r"sezon[-=](\d+)", html_text, re.IGNORECASE)))
        ep_pairs = set(re.findall(rf"/dizi/{re.escape(slug)}/sezon-(\d+)/bolum-(\d+)", html_text))
        ep_names = _extract_ddizibox_episode_names(html_text, slug)

        # Fetch other seasons in parallel (?sezon=N)
        present_seasons = {int(s) for s, _ in ep_pairs}
        missing_seasons = [n for n in season_nums if n not in present_seasons]
        if missing_seasons:
            def _fetch_s(s_num: int) -> Tuple[List[Tuple[str, str]], Dict[Tuple[int, int], str]]:
                try:
                    s_url = f"{base}/dizi/{slug}?sezon={s_num}"
                    sb, _ = _http_get(opener, s_url, referer=series_url, timeout=12, retries=0)
                    s_html = sb.decode("utf-8", "ignore")
                    pairs = re.findall(rf"/dizi/{re.escape(slug)}/sezon-(\d+)/bolum-(\d+)", s_html)
                    return pairs, _extract_ddizibox_episode_names(s_html, slug)
                except Exception:
                    return [], {}

            with concurrent.futures.ThreadPoolExecutor(max_workers=min(6, len(missing_seasons))) as pool:
                for res_pairs, res_names in pool.map(_fetch_s, missing_seasons):
                    ep_pairs.update(res_pairs)
                    ep_names.update(res_names)

        seasons: Dict[str, List[dict]] = {}
        for s_str, e_str in sorted(ep_pairs, key=lambda x: (int(x[0]), int(x[1]))):
            s_num, e_num = int(s_str), int(e_str)
            ep_url = f"{base}/dizi/{slug}/sezon-{s_num}/bolum-{e_num}"
            ep_name, ep_date = ep_names.get((s_num, e_num), ("", ""))
            ep_title = f"{e_num}. Bölüm — {ep_name}" if ep_name else f"{e_num}. Bölüm"
            seasons.setdefault(str(s_num), []).append({
                "season": s_num,
                "episode": e_num,
                "name": ep_name,
                "date": ep_date,
                "title": ep_title,
                "url": ep_url,
                "watch_key": make_watch_key(ep_url, title, s_num, e_num),
            })

        return {"ok": True, "title": title, "poster": poster, "url": series_url, "seasons": seasons}

    if "dizipalorjinal" in parsed.netloc.lower():
        base = f"{parsed.scheme}://{parsed.netloc}/"
        opener, _ = _build_opener(cookies, cookie_domain=parsed.netloc)
        data, _ = _http_get(opener, series_url, referer=base, timeout=15, retries=1)
        html_text = data.decode("utf-8", "ignore")

        title = "Dizi"
        h1_m = re.search(r"<h1[^>]*>(.*?)</h1>", html_text, re.IGNORECASE | re.DOTALL)
        if h1_m:
            t = html_lib.unescape(re.sub(r"<[^>]+>", "", h1_m.group(1))).strip()
            if t:
                title = t

        poster = ""
        og_m = re.search(r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']', html_text, re.IGNORECASE)
        if og_m:
            poster = _abs_url(html_lib.unescape(og_m.group(1)), base)

        ep_pairs: Dict[Tuple[int, int], str] = {}
        for m in re.finditer(r'href=["\']([^"\']*?/bolumler/([^"\']*?)-s(\d+)b(\d+)[^"\']*)["\']', html_text, flags=re.IGNORECASE):
            ep_url = _abs_url(html_lib.unescape(m.group(1)), base)
            s_num, e_num = int(m.group(3)), int(m.group(4))
            ep_pairs.setdefault((s_num, e_num), ep_url)

        seasons: Dict[str, List[dict]] = {}
        for (s_num, e_num), ep_url in sorted(ep_pairs.items()):
            seasons.setdefault(str(s_num), []).append({
                "season": s_num,
                "episode": e_num,
                "title": f"{e_num}. Bölüm",
                "url": ep_url,
                "watch_key": make_watch_key(ep_url, title, s_num, e_num),
            })

        return {"ok": True, "title": title, "poster": poster, "url": series_url, "seasons": seasons}

    if "dizipal" in parsed.netloc.lower():
        base = f"{parsed.scheme}://{parsed.netloc}/"
        opener, _ = _build_opener(cookies, cookie_domain=parsed.netloc)
        data, _ = _http_get(opener, series_url, referer=base, timeout=15, retries=1)
        html_text = data.decode("utf-8", "ignore")

        title = "Dizi"
        h1_m = re.search(r"<h1[^>]*>(.*?)</h1>", html_text, re.IGNORECASE | re.DOTALL)
        if h1_m:
            t = html_lib.unescape(re.sub(r"<[^>]+>", "", h1_m.group(1))).strip()
            if t:
                title = t

        poster = ""
        og_m = re.search(r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']', html_text, re.IGNORECASE)
        if og_m:
            poster = _abs_url(html_lib.unescape(og_m.group(1)), base)

        slug = parsed.path.strip("/").split("/")[-1]
        ep_pairs = set(re.findall(rf"/bolum/{re.escape(slug)}-(\d+)-sezon-(\d+)-bolum", html_text))
        if not ep_pairs:
            ep_pairs = set(re.findall(r"/bolum/[^/\"']+-(\d+)-sezon-(\d+)-bolum", html_text))

        seasons: Dict[str, List[dict]] = {}
        for s_str, e_str in sorted(ep_pairs, key=lambda x: (int(x[0]), int(x[1]))):
            s_num, e_num = int(s_str), int(e_str)
            ep_url = f"{base.rstrip('/')}/bolum/{slug}-{s_num}-sezon-{e_num}-bolum"
            seasons.setdefault(str(s_num), []).append({
                "season": s_num,
                "episode": e_num,
                "title": f"{e_num}. Bölüm",
                "url": ep_url,
                "watch_key": make_watch_key(ep_url, title, s_num, e_num),
            })

        return {"ok": True, "title": title, "poster": poster, "url": series_url, "seasons": seasons}

    domain_url = find_dizi_domain()
    opener, _ = _build_opener()
    data, _ = _http_get(opener, series_url, referer=domain_url, timeout=15, retries=1)
    html_text = data.decode("utf-8", "ignore")

    title = "Dizi"
    h1_m = re.search(r"<h1[^>]*>(.*?)</h1>", html_text, re.IGNORECASE | re.DOTALL)
    if h1_m:
        t = html_lib.unescape(re.sub(r"<[^>]+>", "", h1_m.group(1))).strip()
        if t:
            title = t

    poster = ""
    og_m = re.search(r'<meta[^>]+property=["\']og:image["\'][^>]+content=["\']([^"\']+)["\']', html_text, re.IGNORECASE)
    if og_m:
        poster = _abs_url(html_lib.unescape(og_m.group(1)), domain_url)

    parsed = urllib.parse.urlparse(series_url)
    slug = parsed.path.strip("/").split("/")[-1]
    ep_pairs = set(re.findall(rf"/dizi/{re.escape(slug)}/sezon/(\d+)/bolum/(\d+)", html_text))
    if not ep_pairs:
        ep_pairs = set(re.findall(r"/dizi/[^/\"']+/sezon/(\d+)/bolum/(\d+)", html_text))

    seasons: Dict[str, List[dict]] = {}
    for s_str, e_str in sorted(ep_pairs, key=lambda x: (int(x[0]), int(x[1]))):
        s_num, e_num = int(s_str), int(e_str)
        ep_url = f"{domain_url.rstrip('/')}/dizi/{slug}/sezon/{s_num}/bolum/{e_num}"
        seasons.setdefault(str(s_num), []).append({
            "season": s_num,
            "episode": e_num,
            "title": f"{e_num}. Bölüm",
            "url": ep_url,
        })

    return {
        "ok": True,
        "title": title,
        "poster": poster,
        "url": series_url,
        "seasons": seasons,
    }


def get_series_episodes(series_urls, cookies: Optional[Dict[str, str]] = None) -> dict:
    """Fetch and merge seasons/episodes across one or more series URLs."""
    urls = [series_urls] if isinstance(series_urls, str) else list(series_urls or [])
    if not urls:
        return {"ok": False, "message": "Gecersiz dizi adresi."}
    if len(urls) == 1:
        data = _get_single_series_episodes(urls[0], cookies=cookies)
        for eps in data.get("seasons", {}).values():
            for ep in eps:
                ep["urls"] = [ep["url"]]
        return data

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(3, len(urls))) as pool:
        results = list(pool.map(lambda u: _safe_series_fetch(u, cookies=cookies), urls))
    valid = [r for r in results if r and r.get("ok")]
    if not valid:
        return {"ok": False, "message": "Dizi bolumleri alinamadi."}

    merged_seasons: Dict[str, Dict[int, dict]] = {}
    title = valid[0]["title"]
    poster = next((r["poster"] for r in valid if r.get("poster")), "")
    for r in valid:
        for s_key, eps in r.get("seasons", {}).items():
            s_map = merged_seasons.setdefault(s_key, {})
            for ep in eps:
                e_num = ep["episode"]
                if e_num not in s_map:
                    s_map[e_num] = {
                        "season": ep["season"],
                        "episode": e_num,
                        "name": ep.get("name", ""),
                        "date": ep.get("date", ""),
                        "title": ep["title"],
                        "url": ep["url"],
                        "urls": [ep["url"]],
                        "watch_key": ep.get("watch_key") or make_watch_key(ep["url"], title, ep["season"], e_num),
                    }
                else:
                    if ep["url"] not in s_map[e_num]["urls"]:
                        s_map[e_num]["urls"].append(ep["url"])
                    if ep.get("name") and not s_map[e_num].get("name"):
                        s_map[e_num]["name"] = ep["name"]
                        s_map[e_num]["title"] = ep["title"]
                    if ep.get("date") and not s_map[e_num].get("date"):
                        s_map[e_num]["date"] = ep["date"]

    final_seasons = {
        s_key: [s_map[e] for e in sorted(s_map)]
        for s_key, s_map in sorted(merged_seasons.items(), key=lambda kv: int(kv[0]))
    }
    return {"ok": True, "title": title, "poster": poster, "url": urls[0], "seasons": final_seasons}


def _safe_series_fetch(url: str, cookies: Optional[Dict[str, str]] = None) -> Optional[dict]:
    try:
        return _get_single_series_episodes(url, cookies=cookies)
    except Exception:
        return None


def _extract_dizibox(
    page_url: str,
    max_height: int,
    max_width: int,
    lock_single_variant: bool,
    output_root: Optional[Path],
    server: Optional[LocalHLSServer],
) -> dict:
    opener, _ = _build_opener()
    page_bytes, _ = _http_get(opener, page_url, referer=page_url, timeout=15, retries=1)
    page_html = page_bytes.decode("utf-8", "ignore")

    iframes = re.findall(r'<iframe[^>]+src=["\']([^"\']+)["\']', page_html, flags=re.IGNORECASE)
    king_url = next((u for u in iframes if "king.php" in u or "molystream" in u or "/player/" in u), None)
    if not king_url:
        raise ExtractionError("Lutfen once bir DiziBOX bolum sayfasina tikla.")
    king_url = _abs_url(html_lib.unescape(king_url), page_url)

    embed_url = king_url
    if "molystream" not in king_url:
        k_bytes, _ = _http_get(opener, king_url, referer=page_url, timeout=15, retries=1)
        k_html = k_bytes.decode("utf-8", "ignore")
        k_iframes = re.findall(r'<iframe[^>]+src=["\']([^"\']+)["\']', k_html, flags=re.IGNORECASE)
        moly = next((u for u in k_iframes if "molystream" in u or "embed" in u), k_iframes[0] if k_iframes else None)
        if not moly:
            raise ExtractionError("DiziBOX oynatici kaynagi bulunamadi.")
        embed_url = _abs_url(html_lib.unescape(moly), king_url)

    e_bytes, _ = _http_get(opener, embed_url, referer=king_url, timeout=15, retries=1)
    e_html = e_bytes.decode("utf-8", "ignore")

    m_aes = re.search(r'CryptoJS\.AES\.decrypt\(\s*"([^"]+)"\s*,\s*"([^"]+)"\s*\)', e_html)
    plain_html = _cryptojs_aes_decrypt(m_aes.group(1), m_aes.group(2)) if m_aes else e_html

    m_file = re.search(r"file\s*:\s*['\"]([^'\"]+(?:\.m3u8|/embed/sheila/[^'\"]+))['\"]", plain_html)
    if not m_file:
        raise ExtractionError("DiziBOX akis adresi bulunamadi.")
    master_url = _abs_url(html_lib.unescape(m_file.group(1)), embed_url)

    text_tracks: List[dict] = []
    m_tr = re.search(r'"tracks"\s*:\s*(\[[^\]]*\])', plain_html, flags=re.DOTALL)
    if m_tr:
        try:
            raw_tr = json.loads(m_tr.group(1))
            for tr in raw_tr:
                if isinstance(tr, dict) and tr.get("file"):
                    text_tracks.append({
                        "url": _abs_url(str(tr["file"]), embed_url),
                        "label": str(tr.get("label") or "Altyazi"),
                        "lang": str(tr.get("language") or ""),
                        "default": bool(tr.get("default")),
                    })
        except json.JSONDecodeError:
            pass

    title = "DiziBOX"
    m_title = re.search(r"<title[^>]*>(.*?)</title>", page_html, flags=re.IGNORECASE | re.DOTALL)
    if m_title:
        t = html_lib.unescape(m_title.group(1)).strip()
        t = re.split(r"\s*[|\-–]\s*DiziBOX", t, flags=re.IGNORECASE)[0].strip()
        t = re.sub(r"\s*izle\s*$", "", t, flags=re.IGNORECASE).strip()
        if t:
            title = t

    master_bytes, _ = _http_get(opener, master_url, referer=embed_url, timeout=15, retries=1)
    master_text = master_bytes.decode("utf-8", "ignore")
    if not master_text.lstrip().startswith("#EXTM3U"):
        raise ExtractionError("DiziBOX HLS (.m3u8) master listesi okunamadi.")

    slug = urllib.parse.urlparse(page_url).path.strip("/").split("/")[-1] or "dizibox"
    return _build_hls_bundle(
        opener=opener,
        master_text=master_text,
        master_base_url=master_url,
        embed_url=embed_url,
        slug=slug,
        title=title,
        movie_id=slug,
        source_label="DiziBOX",
        text_tracks=text_tracks,
        max_height=max_height,
        max_width=max_width,
        lock_single_variant=lock_single_variant,
        output_root=output_root,
        server=server,
        force_proxy=True,
        cookie_header="",
    )


def _extract_ddizibox_icu(
    page_url: str,
    max_height: int,
    max_width: int,
    lock_single_variant: bool,
    output_root: Optional[Path],
    server: Optional[LocalHLSServer],
) -> dict:
    parsed = urllib.parse.urlparse(page_url)
    site_origin = f"{parsed.scheme}://{parsed.netloc}/"
    opener, _ = _build_opener()
    page_bytes, _ = _http_get(opener, page_url, referer=site_origin, timeout=15, retries=1)
    page_html = page_bytes.decode("utf-8", "ignore")

    pv_m = re.search(r'data-pv=["\']([^"\']+)["\']', page_html)
    if not pv_m:
        raise ExtractionError("Lutfen once bir DDiziBOX bolum sayfasina tikla.")
    pv_slug = pv_m.group(1)

    core_m = re.search(r'<script[^>]+src=["\'](https?://[^"\']+?)/(?:assets/js/core|e/c)\.js[^"\']*["\']', page_html, flags=re.IGNORECASE)
    player_base = core_m.group(1) if core_m else "https://pilavyerplay.top"
    player_url = f"{player_base}/assets/js/s.php?s={urllib.parse.quote(pv_slug)}"

    p_bytes, _ = _http_get(opener, player_url, referer=site_origin, timeout=15, retries=1)
    p_html = p_bytes.decode("utf-8", "ignore")

    s_m = re.search(r'"stream"\s*:\s*"([^"]+)"', p_html)
    if not s_m:
        raise ExtractionError("DDiziBOX akis adresi bulunamadi.")
    stream_url = json.loads('"' + s_m.group(1) + '"')

    text_tracks: List[dict] = []
    subs_m = re.search(r'"subs"\s*:\s*(\[[^\]]*\])', p_html, flags=re.DOTALL)
    if subs_m:
        try:
            for tr in json.loads(subs_m.group(1)):
                if isinstance(tr, dict) and tr.get("src"):
                    text_tracks.append({
                        "url": str(tr["src"]),
                        "label": str(tr.get("label") or "Altyazi"),
                        "lang": str(tr.get("lang") or ""),
                        "default": bool(tr.get("default")),
                    })
        except json.JSONDecodeError:
            pass

    title = "DDiziBOX"
    m_title = re.search(r"<title[^>]*>(.*?)</title>", page_html, flags=re.IGNORECASE | re.DOTALL)
    if m_title:
        t = html_lib.unescape(m_title.group(1)).strip()
        t = re.split(r"\s*[|\-–]\s*DiziBox", t, flags=re.IGNORECASE)[0].strip()
        t = re.sub(r"\s*izle\s*$", "", t, flags=re.IGNORECASE).strip()
        if t:
            title = t

    master_bytes, _ = _http_get(opener, stream_url, referer=player_url, timeout=15, retries=1)
    master_text = master_bytes.decode("utf-8", "ignore")
    if not master_text.lstrip().startswith("#EXTM3U"):
        raise ExtractionError("DDiziBOX HLS (.m3u8) master listesi okunamadi.")

    slug = parsed.path.strip("/").replace("/", "_") or "ddizibox"
    return _build_hls_bundle(
        opener=opener,
        master_text=master_text,
        master_base_url=stream_url,
        embed_url=player_url,
        slug=slug,
        title=title,
        movie_id=pv_slug,
        source_label="DDiziBOX",
        text_tracks=text_tracks,
        max_height=max_height,
        max_width=max_width,
        lock_single_variant=lock_single_variant,
        output_root=output_root,
        server=server,
        force_proxy=True,
        cookie_header="",
    )


def _parse_max_resolution_from_m3u8(
    master_text: str,
    max_width: int = 2560,
    max_height: int = 1600,
) -> Tuple[int, int]:
    dims = [(int(w), int(h)) for w, h in re.findall(r"RESOLUTION=(\d+)x(\d+)", master_text)]
    if not dims:
        return (0, 0)
    filtered = [
        (w, h) for w, h in dims
        if (not max_width or w <= max_width) and (not max_height or h <= max_height)
    ]
    pool = filtered if filtered else dims
    pool.sort(key=lambda d: (d[0] * d[1], d[1]), reverse=True)
    return pool[0]


def _unpack_dean_edwards(html: str) -> str:
    """Unpack Dean Edwards p,a,c,k,e,r JS payload if present."""
    m = re.search(
        r"eval\(function\(p,a,c,k,e,[dr]\)\{.*?\}\('(.*?)',(\d+),(\d+),'(.*?)'\.split\('\|'\)",
        html,
        flags=re.DOTALL,
    )
    if not m:
        return html
    p, a, c, k = m.group(1), int(m.group(2)), int(m.group(3)), m.group(4).split("|")
    chars = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

    def _base_n(num: int) -> str:
        if num == 0:
            return "0"
        out = ""
        n = num
        while n:
            out = chars[n % a] + out
            n //= a
        return out

    lookup = {_base_n(i): (k[i] if i < len(k) and k[i] else _base_n(i)) for i in range(c)}
    return re.sub(r"\b\w+\b", lambda mo: lookup.get(mo.group(0), mo.group(0)), p)


def _opener_cookies_dict(opener: urllib.request.OpenerDirector) -> Dict[str, str]:
    out: Dict[str, str] = {}
    for h in getattr(opener, "handlers", []):
        cj = getattr(h, "cookiejar", None)
        if cj is not None:
            for c in cj:
                out[c.name] = c.value
    return out


def _fetch_dizipal_html(opener: urllib.request.OpenerDirector, url: str, referer: str, timeout: int = 15) -> str:
    req = urllib.request.Request(
        url,
        headers={
            "Referer": referer,
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8",
            "Sec-Fetch-Dest": "document",
            "Sec-Fetch-Mode": "navigate",
            "Sec-Fetch-Site": "same-origin",
        },
    )
    with opener.open(req, timeout=timeout) as resp:
        return resp.read().decode("utf-8", "ignore")


def _resolve_dizipal_stream(
    opener: urllib.request.OpenerDirector,
    page_url: str,
    page_html: str,
) -> Tuple[Optional[str], str]:
    parsed = urllib.parse.urlparse(page_url)
    base = f"{parsed.scheme}://{parsed.netloc}/"
    embed_candidates: List[str] = []

    m_cfg = re.search(r'data-cfg=["\']([^"\']+)["\']', page_html)
    if m_cfg:
        try:
            post_req = urllib.request.Request(
                f"{base}ajax-player-config",
                data=urllib.parse.urlencode({"cfg": html_lib.unescape(m_cfg.group(1))}).encode("utf-8"),
                headers={
                    "Accept": "application/json, text/javascript, */*; q=0.01",
                    "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                    "X-Requested-With": "XMLHttpRequest",
                    "Origin": base.rstrip("/"),
                    "Referer": page_url,
                    "Sec-Fetch-Dest": "empty",
                    "Sec-Fetch-Mode": "cors",
                    "Sec-Fetch-Site": "same-origin",
                },
                method="POST",
            )
            with opener.open(post_req, timeout=15) as resp:
                cfg_json = json.loads(resp.read().decode("utf-8", "ignore"))
            cfg_obj = cfg_json.get("config") if isinstance(cfg_json, dict) else None
            if isinstance(cfg_obj, dict):
                v_val = str(cfg_obj.get("v") or "").strip()
                t_val = str(cfg_obj.get("t") or "").lower()
                if v_val:
                    if t_val in ("m3u8", "mp4") or ".m3u8" in v_val.lower():
                        return v_val, page_url
                    m_if = re.search(r'<iframe[^>]+src=["\']([^"\']+)["\']', v_val, flags=re.IGNORECASE)
                    embed_candidates.append(_abs_url(m_if.group(1) if m_if else v_val, page_url))
        except Exception:
            pass

    for cand in re.findall(r'<iframe[^>]+(?:data-src|src)=["\']([^"\']+)["\']', page_html, flags=re.IGNORECASE):
        if any(skip in cand.lower() for skip in ("googletagmanager", "google", "facebook", "ads")):
            continue
        u = _abs_url(html_lib.unescape(cand), page_url)
        if u not in embed_candidates:
            embed_candidates.append(u)

    for player_url in embed_candidates:
        try:
            embed_html = _fetch_dizipal_html(opener, player_url, referer=base, timeout=15)
            unpacked = _unpack_dean_edwards(embed_html)
            for src_text in (unpacked, embed_html):
                m_fp = re.search(r'FirePlayer\(\s*["\']([a-f0-9]+)["\']', src_text, flags=re.IGNORECASE)
                if m_fp:
                    vid_hash = m_fp.group(1)
                    ep = urllib.parse.urlparse(player_url)
                    ep_origin = f"{ep.scheme}://{ep.netloc}"
                    fp_req = urllib.request.Request(
                        f"{ep_origin}/player/index.php?data={vid_hash}&do=getVideo",
                        data=urllib.parse.urlencode({"hash": vid_hash, "r": base}).encode("utf-8"),
                        headers={
                            "Accept": "application/json, text/javascript, */*; q=0.01",
                            "Content-Type": "application/x-www-form-urlencoded; charset=UTF-8",
                            "X-Requested-With": "XMLHttpRequest",
                            "Origin": ep_origin,
                            "Referer": player_url,
                        },
                        method="POST",
                    )
                    with opener.open(fp_req, timeout=15) as fp_resp:
                        fp_json = json.loads(fp_resp.read().decode("utf-8", "ignore"))
                    if isinstance(fp_json, dict):
                        link = str(fp_json.get("securedLink") or fp_json.get("videoSource") or "").strip()
                        if link:
                            return link, player_url
                m_file = re.search(r'(?:file|src)\s*:\s*["\']([^"\']+\.m3u8[^"\']*)["\']', src_text)
                if not m_file:
                    m_file = re.search(r'https?://[^\s"\'<>]+\.m3u8[^\s"\'<>]*', src_text)
                if m_file:
                    return html_lib.unescape(m_file.group(1) if m_file.lastindex else m_file.group(0)), player_url
        except Exception:
            continue

    m_direct = re.search(r'(?:file|src)\s*:\s*["\']([^"\']+\.m3u8[^"\']*)["\']', page_html)
    if not m_direct:
        m_direct = re.search(r'https?://[^\s"\'<>]+\.m3u8[^\s"\'<>]*', page_html)
    if m_direct:
        return html_lib.unescape(m_direct.group(1) if m_direct.lastindex else m_direct.group(0)), page_url
    return None, page_url


def _resolve_dizipalorjinal_stream(
    opener: urllib.request.OpenerDirector,
    page_url: str,
    page_html: str,
) -> Tuple[Optional[str], str, List[dict]]:
    parsed = urllib.parse.urlparse(page_url)
    base = f"{parsed.scheme}://{parsed.netloc}/"
    canon_nums = [int(x) for x in re.findall(r"https?://dizipalorjinal(\d+)\.com", page_html, flags=re.IGNORECASE)]
    if canon_nums:
        cur_m = re.search(r"dizipalorjinal(\d+)\.com", parsed.netloc.lower())
        cur_n = int(cur_m.group(1)) if cur_m else 0
        if max(canon_nums) > cur_n:
            base = f"https://dizipalorjinal{max(canon_nums)}.com/"
    embed_url: Optional[str] = None
    m_if = re.search(r'<iframe[^>]+src=["\']([^"\']+)["\']', page_html, flags=re.IGNORECASE)
    if m_if:
        embed_url = _abs_url(html_lib.unescape(m_if.group(1)), page_url)
    if not embed_url:
        unesc = page_html.replace('\\"', '"').replace('\\/', '/')
        m_eu = re.search(r'"embed_?url"\s*:\s*"(https?://[^"]+)"', unesc, flags=re.IGNORECASE)
        if m_eu:
            embed_url = m_eu.group(1)
    if not embed_url:
        return None, page_url, []

    ep = urllib.parse.urlparse(embed_url)
    qs = urllib.parse.parse_qs(ep.query)
    vid = (qs.get("video") or [""])[0].strip()
    if vid:
        origin = f"{ep.scheme}://{ep.netloc}"
        api_opener, _ = _build_opener(cookie_domain=ep.netloc)
        subs: List[dict] = []
        try:
            meta_b, _ = _http_get(api_opener, f"{origin}/api/videos/{vid}", referer=embed_url, timeout=12, retries=1)
            meta_j = json.loads(meta_b.decode("utf-8", "ignore"))
            for st in (meta_j.get("subtitles") or []):
                if isinstance(st, dict) and st.get("url"):
                    subs.append({"label": str(st.get("lang") or "Altyazı"), "url": str(st["url"])})
        except Exception:
            pass
        tok_url = f"{origin}/api/videos/{vid}/token?embed_referrer={urllib.parse.quote(base, safe='')}"
        tok_b, _ = _http_get(api_opener, tok_url, referer=embed_url, timeout=12, retries=1)
        tok_j = json.loads(tok_b.decode("utf-8", "ignore"))
        pl_url = str(tok_j.get("playlist_url") or "").strip()
        if pl_url:
            return pl_url, embed_url, subs

    try:
        eb, _ = _http_get(opener, embed_url, referer=base, timeout=12, retries=1)
        eh = eb.decode("utf-8", "ignore").replace("\\/", "/").replace("\\u0026", "&")
        mf = re.search(r'(?:file|src)\s*:\s*["\']([^"\']+\.m3u8[^"\']*)["\']', eh) or re.search(r'https?://[^\s"\'<>]+\.m3u8[^\s"\'<>]*', eh)
        if mf:
            raw_m3u8 = html_lib.unescape(mf.group(1) if mf.lastindex else mf.group(0))
            return _abs_url(raw_m3u8, embed_url), embed_url, []
    except Exception:
        pass
    return None, embed_url, []


def _extract_dizipalorjinal(
    page_url: str,
    max_height: int,
    max_width: int,
    lock_single_variant: bool,
    output_root: Optional[Path],
    cookies: Optional[Dict[str, str]],
    server: Optional[LocalHLSServer],
) -> dict:
    parsed = urllib.parse.urlparse(page_url)
    base = f"{parsed.scheme}://{parsed.netloc}/"
    opener, _ = _build_opener(cookies, cookie_domain=parsed.netloc)
    page_bytes, _ = _http_get(opener, page_url, referer=base, timeout=15, retries=1)
    page_html = page_bytes.decode("utf-8", "ignore")

    master_url, player_url, subs = _resolve_dizipalorjinal_stream(opener, page_url, page_html)
    if not master_url:
        raise ExtractionError("DiziPAL Orj akis (.m3u8) adresi bulunamadi.")

    title = "DiziPAL Orj"
    m_title = re.search(r"<title[^>]*>(.*?)</title>", page_html, flags=re.IGNORECASE | re.DOTALL)
    if m_title:
        raw_t = html_lib.unescape(m_title.group(1)).strip()
        raw_t = re.sub(r"\s*\|\s*Dizipal.*$", "", raw_t, flags=re.IGNORECASE).strip()
        if raw_t:
            title = raw_t

    master_bytes, _ = _http_get(opener, master_url, referer=player_url, timeout=15, retries=1)
    master_text = master_bytes.decode("utf-8", "ignore")
    if not master_text.lstrip().startswith("#EXTM3U"):
        raise ExtractionError("DiziPAL Orj HLS (.m3u8) master listesi okunamadi.")

    slug = parsed.path.strip("/").split("/")[-1] or "dizipalorj"
    return _build_hls_bundle(
        opener=opener,
        master_text=master_text,
        master_base_url=master_url,
        embed_url=player_url,
        slug=slug,
        title=title,
        movie_id=slug,
        source_label="DiziPAL Orj",
        text_tracks=subs,
        max_height=max_height,
        max_width=max_width,
        lock_single_variant=lock_single_variant,
        output_root=output_root,
        server=server,
        force_proxy=True,
        cookie_header="",
    )


def _extract_dizipal(
    page_url: str,
    max_height: int,
    max_width: int,
    lock_single_variant: bool,
    output_root: Optional[Path],
    cookies: Optional[Dict[str, str]],
    server: Optional[LocalHLSServer],
) -> dict:
    parsed = urllib.parse.urlparse(page_url)
    base = f"{parsed.scheme}://{parsed.netloc}/"
    opener, _ = _build_opener(cookies, cookie_domain=parsed.netloc)
    page_html = _fetch_dizipal_html(opener, page_url, referer=base, timeout=15)

    if "Doğrulama · DiziPAL" in page_html or "/_bcs?t=" in page_html or "İnsan olduğunuzu doğruluyoruz" in page_html:
        raise ExtractionError(
            "DiziPAL insan dogrulamasi gerekiyor: Ust bardan 'DiziPAL' butonuna tiklayip herhangi bir bolum acarak dogrulamayi gectikten sonra tekrar '▶ Izle'ye bas."
        )

    master_url, player_url = _resolve_dizipal_stream(opener, page_url, page_html)

    if not master_url:
        raise ExtractionError("DiziPAL akis (.m3u8) adresi bulunamadi.")

    title = "DiziPAL"
    m_title = re.search(r"<title[^>]*>(.*?)</title>", page_html, flags=re.IGNORECASE | re.DOTALL)
    if m_title:
        raw_t = html_lib.unescape(m_title.group(1)).strip()
        raw_t = re.sub(r"\s*\|\s*DiziPAL.*$", "", raw_t, flags=re.IGNORECASE).strip()
        if raw_t:
            title = raw_t

    master_bytes, _ = _http_get(opener, master_url, referer=player_url, timeout=15, retries=1)
    master_text = master_bytes.decode("utf-8", "ignore")
    if not master_text.lstrip().startswith("#EXTM3U"):
        raise ExtractionError("DiziPAL HLS (.m3u8) master listesi okunamadi.")

    slug = parsed.path.strip("/").split("/")[-1] or "dizipal"
    return _build_hls_bundle(
        opener=opener,
        master_text=master_text,
        master_base_url=master_url,
        embed_url=player_url,
        slug=slug,
        title=title,
        movie_id=slug,
        source_label="DiziPAL",
        text_tracks=[],
        max_height=max_height,
        max_width=max_width,
        lock_single_variant=lock_single_variant,
        output_root=output_root,
        server=server,
        force_proxy=True,
        cookie_header="",
    )


def _probe_real_resolution(
    page_url: str,
    max_width: int = 2560,
    max_height: int = 1600,
    cookies: Optional[Dict[str, str]] = None,
) -> Tuple[str, int, int]:
    """Quickly fetch only the master playlist for a URL and return (url, width, height)."""
    try:
        parsed = urllib.parse.urlparse(page_url.strip())
        host_l = parsed.netloc.lower()
        opener, _ = _build_opener()
        if "hdfilmkedisi" in host_l:
            parts = [p for p in parsed.path.split("/") if p]
            if len(parts) < 2 or parts[0] != "film":
                return (page_url, 0, 0)
            slug = parts[1]
            clean_url = f"{BASE_URL}/film/{slug}"
            pb, _ = _http_get(opener, clean_url, referer=BASE_URL + "/", timeout=10, retries=0)
            movie_id, _, sources = _parse_movie_metadata(pb.decode("utf-8", "ignore"), slug)
            play_resp = _http_post_json(opener, f"{BASE_URL}/api/movies/{movie_id}/play", {"sourceId": sources[0]["id"]}, referer=clean_url, timeout=10)
            if not play_resp.get("ok") or not play_resp.get("src"):
                return (page_url, 0, 0)
            e_url = _abs_url(str(play_resp["src"]))
            eb, _ = _http_get(opener, e_url, referer=clean_url, timeout=10, retries=0)
            master_rel, _ = _parse_embed_payload(eb.decode("utf-8", "ignore"))
            if not master_rel:
                return (page_url, 0, 0)
            mb, _ = _http_get(opener, _abs_url(master_rel), referer=e_url, timeout=10, retries=0)
            w, h = _parse_max_resolution_from_m3u8(mb.decode("utf-8", "ignore"), max_width, max_height)
            return (page_url, w, h)

        if re.search(r"(?:^|\.)dizi\d*\.life$", host_l):
            pb, _ = _http_get(opener, page_url, referer=page_url, timeout=10, retries=0)
            iframes = re.findall(r'<iframe[^>]+src=["\']([^"\']+)["\']', pb.decode("utf-8", "ignore"), flags=re.IGNORECASE)
            p_url = next((u for u in iframes if "/player/" in u), iframes[0] if iframes else None)
            if not p_url:
                return (page_url, 0, 0)
            p_url = _abs_url(html_lib.unescape(p_url), page_url)
            eb, _ = _http_get(opener, p_url, referer=page_url, timeout=10, retries=0)
            plain = _decrypt_dizi_player_html(eb.decode("utf-8", "ignore"))
            mf = re.search(r'file\s*:\s*["\']([^"\']+\.m3u8[^"\']*)["\']', plain)
            if not mf:
                return (page_url, 0, 0)
            mb, _ = _http_get(opener, html_lib.unescape(mf.group(1)), referer=p_url, timeout=10, retries=0)
            w, h = _parse_max_resolution_from_m3u8(mb.decode("utf-8", "ignore"), max_width, max_height)
            return (page_url, w, h)

        if "ddizibox." in host_l:
            origin = f"{parsed.scheme}://{parsed.netloc}/"
            pb, _ = _http_get(opener, page_url, referer=origin, timeout=10, retries=0)
            p_html = pb.decode("utf-8", "ignore")
            pv = re.search(r'data-pv=["\']([^"\']+)["\']', p_html)
            if not pv:
                return (page_url, 0, 0)
            cm = re.search(r'<script[^>]+src=["\'](https?://[^"\']+?)/(?:assets/js/core|e/c)\.js[^"\']*["\']', p_html, flags=re.IGNORECASE)
            p_base = cm.group(1) if cm else "https://pilavyerplay.top"
            p_url = f"{p_base}/assets/js/s.php?s={urllib.parse.quote(pv.group(1))}"
            eb, _ = _http_get(opener, p_url, referer=origin, timeout=10, retries=0)
            sm = re.search(r'"stream"\s*:\s*"([^"]+)"', eb.decode("utf-8", "ignore"))
            if not sm:
                return (page_url, 0, 0)
            s_url = json.loads('"' + sm.group(1) + '"')
            mb, _ = _http_get(opener, s_url, referer=p_url, timeout=10, retries=0)
            w, h = _parse_max_resolution_from_m3u8(mb.decode("utf-8", "ignore"), max_width, max_height)
            return (page_url, w, h)

        if "dizipalorjinal" in host_l:
            origin = f"{parsed.scheme}://{parsed.netloc}/"
            dpo_opener, _ = _build_opener(cookies, cookie_domain=parsed.netloc)
            pb, _ = _http_get(dpo_opener, page_url, referer=origin, timeout=10, retries=0)
            p_html = pb.decode("utf-8", "ignore")
            m_url, p_url, _ = _resolve_dizipalorjinal_stream(dpo_opener, page_url, p_html)
            if m_url:
                mb, _ = _http_get(dpo_opener, m_url, referer=p_url, timeout=10, retries=0)
                w, h = _parse_max_resolution_from_m3u8(mb.decode("utf-8", "ignore"), max_width, max_height)
                return (page_url, w, h)

        if "dizipal" in host_l:
            origin = f"{parsed.scheme}://{parsed.netloc}/"
            dp_opener, _ = _build_opener(cookies, cookie_domain=parsed.netloc)
            p_html = _fetch_dizipal_html(dp_opener, page_url, referer=origin, timeout=10)
            if "Doğrulama · DiziPAL" in p_html or "/_bcs?t=" in p_html or "İnsan olduğunuzu doğruluyoruz" in p_html:
                return (page_url, 0, 0)
            m_url, p_url = _resolve_dizipal_stream(dp_opener, page_url, p_html)
            if m_url:
                mb, _ = _http_get(dp_opener, m_url, referer=p_url, timeout=10, retries=0)
                w, h = _parse_max_resolution_from_m3u8(mb.decode("utf-8", "ignore"), max_width, max_height)
                return (page_url, w, h)
    except Exception:
        pass
    return (page_url, 0, 0)


def _measure_bundle_bitrate_kbps(bundle_dir: Path, referer: str = "") -> int:
    v_path = bundle_dir / "video_0.m3u8"
    if not v_path.is_file():
        return 0
    lines = [ln.strip() for ln in v_path.read_text("utf-8", "ignore").splitlines() if ln.strip()]
    segs: List[Tuple[float, str]] = []
    for idx, ln in enumerate(lines):
        if ln.startswith("#EXTINF:") and idx + 1 < len(lines) and not lines[idx + 1].startswith("#"):
            m = re.search(r"#EXTINF:([\d.]+)", ln)
            d = float(m.group(1)) if m else 0.0
            if d > 0:
                segs.append((d, lines[idx + 1]))
    if not segs:
        return 0
    # Sample a mid-stream segment so dark/static intros don't skew bitrate.
    dur, sample_seg = segs[min(10, len(segs) // 4)]
    headers = {"User-Agent": DEFAULT_UA}
    if referer:
        headers["Referer"] = referer
    try:
        opener, _ = _build_opener()
        req = urllib.request.Request(sample_seg, headers=headers, method="HEAD")
        with opener.open(req, timeout=6) as resp:
            cl = int(resp.headers.get("Content-Length") or 0)
            if cl > 0:
                return int((cl * 8) / dur / 1000)
        # Some CDNs (e.g. Dizi.life) omit Content-Length on HEAD; fetch 1 segment to measure.
        req_get = urllib.request.Request(sample_seg, headers=headers)
        with opener.open(req_get, timeout=8) as resp:
            data = resp.read()
            if data:
                return int((len(data) * 8) / dur / 1000)
    except Exception:
        pass
    return 0


def list_stream_sources(
    urls: List[str],
    max_width: int = 2560,
    max_height: int = 1600,
    cookies: Optional[Dict[str, str]] = None,
) -> List[dict]:
    """Probe all candidate URLs in parallel and rank by health, real resolution, and real bitrate."""
    clean = [u.strip() for u in urls if u and u.strip()]
    if not clean:
        return []

    def _source_name(u: str) -> str:
        ul = u.lower()
        if "hdfilmkedisi" in ul:
            return "HDFilmKedisi"
        if "dizipalorjinal" in ul:
            return "DiziPAL Orj"
        if "dizipal" in ul:
            return "DiziPAL"
        if "ddizibox." in ul:
            return "DDiziBOX"
        if "dizibox." in ul:
            return "DiziBOX"
        return "Dizi.life"

    def _probe_one(u: str) -> dict:
        src_name = _source_name(u)
        tmp_dir = Path(tempfile.mkdtemp(prefix="fi_probe_"))
        try:
            res = extract_movie(
                page_url=u,
                max_height=max_height,
                max_width=max_width,
                lock_single_variant=True,
                output_root=tmp_dir,
                cookies=cookies,
                server=None,
            )
            bdir = Path(res["bundle_dir"])
            ref = res.get("embed_referer", "")
            ck = res.get("cookie_header", "")
            healthy = _verify_first_segment(bdir, None, referer=ref, cookie_header=ck)
            q_str = (res.get("qualities") or ["0x0"])[0]
            qm = re.match(r"(\d+)x(\d+)", q_str)
            w, h = (int(qm.group(1)), int(qm.group(2))) if qm else (0, 0)
            kbps = _measure_bundle_bitrate_kbps(bdir, referer=ref) if healthy else 0
            return {
                "url": u,
                "source": res.get("source_label") or src_name,
                "resolution": q_str,
                "width": w,
                "height": h,
                "bitrate_kbps": kbps,
                "subtitles": len(res.get("subtitles") or []),
                "healthy": healthy,
                "error": "" if healthy else "Sunucu yanıt vermiyor (502)",
            }
        except Exception as exc:
            return {
                "url": u,
                "source": src_name,
                "resolution": "-",
                "width": 0,
                "height": 0,
                "bitrate_kbps": 0,
                "subtitles": 0,
                "healthy": False,
                "error": str(exc),
            }
        finally:
            shutil.rmtree(tmp_dir, ignore_errors=True)

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(clean))) as pool:
        results = list(pool.map(_probe_one, clean))

    def _perceptual_score(r: dict) -> float:
        if not r.get("healthy"):
            return 0.0
        pixels = max(1, r["width"] * r["height"])
        kbps = r["bitrate_kbps"]
        if kbps <= 0:
            return pixels / 1000.0
        # Penalize high-resolution streams that are bitrate-starved (e.g. 1080p < 2.5 Mbps).
        bpp_ratio = min(1.0, kbps / max(1.0, pixels * 0.0012))
        res_bonus = 0.35 * min(pixels / (1920.0 * 1080.0), 1.0) * bpp_ratio
        return kbps * (1.0 + res_bonus)

    results.sort(
        key=lambda r: (1 if r["healthy"] else 0, _perceptual_score(r), r["bitrate_kbps"], r["width"] * r["height"]),
        reverse=True,
    )
    return results


def _verify_first_segment(
    bundle_dir: Path,
    server: Optional[LocalHLSServer],
    referer: str = "",
    cookie_header: str = "",
) -> bool:
    v_path = bundle_dir / "video_0.m3u8"
    if not v_path.is_file():
        return True
    first_seg = next(
        (ln.strip() for ln in v_path.read_text("utf-8", "ignore").splitlines() if ln.strip() and not ln.strip().startswith("#")),
        None,
    )
    if not first_seg:
        return True
    headers = {"User-Agent": DEFAULT_UA, "Accept": "*/*", "Range": "bytes=0-1023"}
    if not first_seg.startswith("http://127.0.0.1"):
        eff_ref = referer or (server.embed_referer if server else "")
        if eff_ref:
            headers["Referer"] = eff_ref
        if cookie_header and "hdfilmkedisi" in first_seg.lower():
            headers["Cookie"] = cookie_header
    try:
        opener, _ = _build_opener()
        req = urllib.request.Request(first_seg, headers=headers)
        with opener.open(req, timeout=8) as resp:
            return 200 <= resp.status < 400
    except Exception:
        return False


def extract_best_movie(
    urls: List[str],
    max_height: int = 1600,
    max_width: int = 2560,
    lock_single_variant: bool = True,
    output_root: Optional[Path] = None,
    cookies: Optional[Dict[str, str]] = None,
    server: Optional[LocalHLSServer] = None,
    watch_meta: Optional[dict] = None,
) -> dict:
    """Compare candidate site URLs by real HLS resolution and extract the highest-quality one."""
    clean_urls = [u.strip() for u in urls if u and u.strip()]
    if not clean_urls:
        raise ExtractionError("Oynatilacak adres bulunamadi.")
    if len(clean_urls) == 1:
        res = extract_movie(
            page_url=clean_urls[0],
            max_height=max_height,
            max_width=max_width,
            lock_single_variant=lock_single_variant,
            output_root=output_root,
            cookies=cookies,
            server=server,
        )
        if not _verify_first_segment(Path(res["bundle_dir"]), server, referer=res.get("embed_referer", ""), cookie_header=res.get("cookie_header", "")):
            raise ExtractionError(f"{res.get('source_label', 'Kaynak')} video sunucusu su an hata veriyor (502/donma).")
        if server:
            server.set_upstream_auth(res.get("cookie_header", ""), res.get("embed_referer", ""), session_id=res.get("session_id"))
        res["compared_count"] = 1
        res["watch_meta"] = watch_meta or {"title": res.get("title", ""), "url": clean_urls[0], "urls": clean_urls, "kind": "film"}
        return res

    with concurrent.futures.ThreadPoolExecutor(max_workers=min(4, len(clean_urls))) as pool:
        probed = list(pool.map(lambda u: _probe_real_resolution(u, max_width, max_height, cookies), clean_urls))

    probed.sort(key=lambda item: (item[1] * item[2], item[2]), reverse=True)
    last_err: Optional[Exception] = None
    for cand_url, _, _ in probed:
        try:
            res = extract_movie(
                page_url=cand_url,
                max_height=max_height,
                max_width=max_width,
                lock_single_variant=lock_single_variant,
                output_root=output_root,
                cookies=cookies,
                server=server,
            )
            if not _verify_first_segment(Path(res["bundle_dir"]), server, referer=res.get("embed_referer", ""), cookie_header=res.get("cookie_header", "")):
                last_err = ExtractionError(f"{res.get('source_label', 'Kaynak')} video sunucusu su an hata veriyor.")
                continue
            if server:
                server.set_upstream_auth(res.get("cookie_header", ""), res.get("embed_referer", ""), session_id=res.get("session_id"))
            res["compared_count"] = len(clean_urls)
            res["watch_key"] = (watch_meta or {}).get("watch_key") or make_watch_key(clean_urls, res.get("title", ""))
            res["watch_meta"] = watch_meta or {"title": res.get("title", ""), "url": clean_urls[0], "urls": clean_urls, "kind": "film"}
            return res
        except Exception as exc:
            last_err = exc
            continue
    raise last_err or ExtractionError("Hicbir kaynaktan akis alinamadi.")


def extract_movie(
    page_url: str,
    max_height: int = 1600,
    max_width: int = 2560,
    lock_single_variant: bool = True,
    output_root: Optional[Path] = None,
    cookies: Optional[Dict[str, str]] = None,
    source_index: int = 0,
    server: Optional[LocalHLSServer] = None,
) -> dict:
    """Resolve an hdfilmkedisi.com, diziXX.life, or dizibox page into a local locked-quality HLS bundle."""
    parsed = urllib.parse.urlparse(page_url.strip())
    host_l = parsed.netloc.lower()
    if re.search(r"(?:^|\.)dizi\d*\.life$", host_l):
        return _extract_dizi_life(
            page_url=page_url.strip(),
            max_height=max_height,
            max_width=max_width,
            lock_single_variant=lock_single_variant,
            output_root=output_root,
            server=server,
        )
    if "ddizibox." in host_l:
        return _extract_ddizibox_icu(
            page_url=page_url.strip(),
            max_height=max_height,
            max_width=max_width,
            lock_single_variant=lock_single_variant,
            output_root=output_root,
            server=server,
        )
    if "dizibox." in host_l:
        return _extract_dizibox(
            page_url=page_url.strip(),
            max_height=max_height,
            max_width=max_width,
            lock_single_variant=lock_single_variant,
            output_root=output_root,
            server=server,
        )
    if "dizipalorjinal" in host_l:
        return _extract_dizipalorjinal(
            page_url=page_url.strip(),
            max_height=max_height,
            max_width=max_width,
            lock_single_variant=lock_single_variant,
            output_root=output_root,
            cookies=cookies,
            server=server,
        )
    if "dizipal" in host_l:
        return _extract_dizipal(
            page_url=page_url.strip(),
            max_height=max_height,
            max_width=max_width,
            lock_single_variant=lock_single_variant,
            output_root=output_root,
            cookies=cookies,
            server=server,
        )
    if "hdfilmkedisi" not in host_l:
        raise ExtractionError("Bu site harici oynaticiya aktarilamiyor. HDFilmKedisi, Dizi.life veya DiziBOX sayfalarini sec.")
    path_parts = [p for p in parsed.path.split("/") if p]
    if len(path_parts) < 2 or path_parts[0] != "film":
        raise ExtractionError("Lutfen once bir film sayfasina tikla (/film/...).")

    slug = path_parts[1]
    clean_url = f"{BASE_URL}/film/{slug}"

    opener, cj = _build_opener(cookies)
    page_bytes, _ = _http_get(opener, clean_url, referer=BASE_URL + "/", timeout=15, retries=1)
    page_html = page_bytes.decode("utf-8", "ignore")

    movie_id, title, sources = _parse_movie_metadata(page_html, slug)
    chosen_source = sources[min(source_index, len(sources) - 1)]

    play_resp = _http_post_json(
        opener,
        f"{BASE_URL}/api/movies/{movie_id}/play",
        {"sourceId": chosen_source["id"]},
        referer=clean_url,
    )
    if not play_resp.get("ok") or not play_resp.get("src"):
        raise ExtractionError(str(play_resp.get("error") or "Yayin baslatilamadi."))

    embed_url = _abs_url(str(play_resp["src"]))
    embed_bytes, _ = _http_get(opener, embed_url, referer=clean_url, timeout=15, retries=1)
    embed_html = embed_bytes.decode("utf-8", "ignore")
    hfk_cookie_hdr = _cookie_header(cj)

    master_rel, text_tracks = _parse_embed_payload(embed_html)
    master_text = None

    if master_rel:
        data, ct = _http_get(opener, _abs_url(master_rel), referer=embed_url, timeout=15, retries=1)
        if "mpegurl" in ct.lower() or data.lstrip().startswith(b"#EXTM3U"):
            master_text = data.decode("utf-8", "ignore")

    if master_text is None:
        all_streams = sorted(set(re.findall(r"/api/stream/[A-Za-z0-9_-]+", embed_html)))
        known_track_urls = {t["url"] for t in text_tracks}
        for s in all_streams:
            if s in known_track_urls:
                continue
            try:
                data, ct = _http_get(opener, _abs_url(s), referer=embed_url, timeout=15, retries=1)
            except ExtractionError:
                continue
            if "mpegurl" in ct.lower() or data.lstrip().startswith(b"#EXTM3U"):
                master_text = data.decode("utf-8", "ignore")
                break
            if ("vtt" in ct.lower() or data.lstrip().startswith(b"WEBVTT")) and s not in known_track_urls:
                text_tracks.append({"url": s, "label": f"Altyazi {len(text_tracks) + 1}", "lang": "", "default": False})
                known_track_urls.add(s)

    if not master_text:
        raise ExtractionError("HLS (.m3u8) master listesi bulunamadi.")

    return _build_hls_bundle(
        opener=opener,
        master_text=master_text,
        master_base_url=BASE_URL,
        embed_url=embed_url,
        slug=slug,
        title=title,
        movie_id=movie_id,
        source_label=chosen_source.get("label", "Kedi Player"),
        text_tracks=text_tracks,
        max_height=max_height,
        max_width=max_width,
        lock_single_variant=lock_single_variant,
        output_root=output_root,
        server=server,
        force_proxy=True,
        cookie_header=hfk_cookie_hdr,
    )


# ---------------------------------------------------------------------------
# Player launcher
# ---------------------------------------------------------------------------

def find_player() -> Tuple[Optional[str], Optional[str]]:
    if sys.platform == "darwin":
        for p in (
            "/Applications/IINA.app/Contents/MacOS/iina-cli",
            str(Path.home() / "Applications/IINA.app/Contents/MacOS/iina-cli"),
        ):
            if os.path.isfile(p) and os.access(p, os.X_OK):
                return "iina", p

    mpv_bin = shutil.which("mpv")
    if mpv_bin:
        return "mpv", mpv_bin

    if sys.platform == "win32":
        local_app = os.environ.get("LOCALAPPDATA", "")
        prog_files = os.environ.get("ProgramFiles", r"C:\Program Files")
        prog_x86 = os.environ.get("ProgramFiles(x86)", r"C:\Program Files (x86)")
        mpv_candidates = [
            os.path.join(local_app, "Programs", "mpv", "mpv.exe"),
            os.path.join(local_app, "Microsoft", "WinGet", "Links", "mpv.exe"),
            os.path.join(prog_files, "mpv", "mpv.exe"),
            os.path.join(prog_x86, "mpv", "mpv.exe"),
            r"C:\mpv\mpv.exe",
        ]
        winget_dir = Path(local_app) / "Microsoft" / "WinGet" / "Packages"
        if winget_dir.is_dir():
            for match in winget_dir.glob("*mpv*/**/mpv.exe"):
                mpv_candidates.append(str(match))
        for p in mpv_candidates:
            if p and os.path.isfile(p):
                return "mpv", p

    vlc_bin = shutil.which("vlc")
    if vlc_bin:
        return "vlc", vlc_bin

    if sys.platform == "win32":
        for p in (
            r"C:\Program Files\VideoLAN\VLC\vlc.exe",
            r"C:\Program Files (x86)\VideoLAN\VLC\vlc.exe",
        ):
            if os.path.isfile(p):
                return "vlc", p

    return None, None


def _free_local_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


def _monitor_vlc_progress(proc: subprocess.Popen, ctrl_port: int, watch_key: str, watch_meta: Optional[dict] = None) -> None:
    auth = base64.b64encode(b":filmizle").decode("ascii")
    url = f"http://127.0.0.1:{ctrl_port}/requests/status.json"
    saved_any = False
    while proc.poll() is None:
        time.sleep(1.5)
        if proc.poll() is not None:
            break
        try:
            req = urllib.request.Request(url, headers={"Authorization": f"Basic {auth}"})
            with urllib.request.urlopen(req, timeout=1.5) as resp:
                st = json.loads(resp.read().decode("utf-8", "ignore"))
            pos = int(st.get("time") or 0)
            dur = int(st.get("length") or 0)
            if pos >= 5:
                save_watch_progress(watch_key, pos, dur, meta=watch_meta if not saved_any else None)
                saved_any = True
        except Exception:
            pass
    if saved_any:
        sync_push_async(force=True)


def _monitor_mpv_progress(proc: subprocess.Popen, ipc_path: str, watch_key: str, watch_meta: Optional[dict] = None) -> None:
    saved_any = False
    while proc.poll() is None:
        time.sleep(1.5)
        if proc.poll() is not None:
            break
        try:
            if sys.platform == "win32":
                with open(ipc_path, "r+b", buffering=0) as pipe:
                    pipe.write(b'{"command":["get_property","time-pos"]}\n{"command":["get_property","duration"]}\n')
                    raw = pipe.read(512).decode("utf-8", "ignore")
            else:
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
                    sock.settimeout(1.5)
                    sock.connect(ipc_path)
                    sock.sendall(b'{"command":["get_property","time-pos"]}\n{"command":["get_property","duration"]}\n')
                    raw = sock.recv(512).decode("utf-8", "ignore")
            vals: List[float] = []
            for ln in raw.splitlines():
                try:
                    d = json.loads(ln)
                    if isinstance(d.get("data"), (int, float)):
                        vals.append(float(d["data"]))
                except Exception:
                    pass
            if vals:
                pos = int(vals[0])
                dur = int(vals[1]) if len(vals) > 1 else 0
                if pos >= 5:
                    save_watch_progress(watch_key, pos, dur, meta=watch_meta if not saved_any else None)
                    saved_any = True
        except Exception:
            pass
    if saved_any:
        sync_push_async(force=True)


def launch_player(
    result: dict,
    server: LocalHLSServer,
    preferred_audio: str = "tr",
) -> Tuple[str, subprocess.Popen]:
    player_type, exe = find_player()
    if not player_type or not exe:
        raise ExtractionError(
            "mpv (veya Mac'te IINA / Windows'ta VLC) bulunamadi. "
            "BASLAT.bat dosyasini calistirip kurulumu tamamla."
        )

    master_url = server.url_for(result["session_id"], "master.m3u8")
    sub_urls = [server.url_for(result["session_id"], s["filename"]) for s in result.get("subtitles", [])]
    alang = "tr,en" if preferred_audio == "tr" else "en,tr"
    top_q = (result.get("qualities") or [""])[0]
    src_lbl = result.get("source_label", "")
    badge = f" [{top_q} • {src_lbl}]" if top_q and src_lbl else (f" [{top_q}]" if top_q else "")
    title = f"{result.get('title', 'FilmIzle')}{badge}"

    watch_key = result.get("watch_key") or make_watch_key("", result.get("title", ""))
    watch_meta = result.get("watch_meta")
    resume_sec = get_resume_seconds(watch_key)
    vlc_ctrl_port: Optional[int] = None
    mpv_ipc: Optional[str] = None

    if player_type == "iina":
        cmd = [
            exe,
            "--mpv-hwdec=videotoolbox",
            "--mpv-cache=yes",
            "--mpv-demuxer-max-bytes=150MiB",
            f"--mpv-alang={alang}",
            f"--mpv-force-media-title={title}",
            "--mpv-demuxer-lavf-o=allowed_extensions=ALL",
        ]
        if resume_sec > 0:
            cmd.append(f"--mpv-start=+{resume_sec}")
        for su in sub_urls:
            cmd.append(f"--mpv-sub-file={su}")
        cmd.append(master_url)
    elif player_type == "mpv":
        hwdec = "videotoolbox" if sys.platform == "darwin" else "auto-safe"
        mpv_ipc = (
            rf"\\.\pipe\filmizle_mpv_{int(time.time() * 1000)}"
            if sys.platform == "win32"
            else f"/tmp/filmizle_mpv_{int(time.time() * 1000)}.sock"
        )
        cmd = [
            exe,
            f"--hwdec={hwdec}",
            "--cache=yes",
            "--demuxer-max-bytes=150MiB",
            f"--alang={alang}",
            f"--force-media-title={title}",
            "--demuxer-lavf-o=allowed_extensions=ALL",
            f"--input-ipc-server={mpv_ipc}",
        ]
        if resume_sec > 0:
            cmd.append(f"--start=+{resume_sec}")
        for su in sub_urls:
            cmd.append(f"--sub-file={su}")
        cmd.append(master_url)
    else:
        vlc_ctrl_port = _free_local_port()
        cmd = [
            exe,
            f"--meta-title={title}",
            "--extraintf=http",
            "--http-host=127.0.0.1",
            f"--http-port={vlc_ctrl_port}",
            "--http-password=filmizle",
        ]
        if resume_sec > 0:
            cmd.append(f"--start-time={resume_sec}")
        sub_paths = [s["path"] for s in result.get("subtitles", []) if s.get("path")]
        if sub_paths:
            cmd.append(f"--sub-file={sub_paths[0]}")
        cmd.append(master_url)

    proc = subprocess.Popen(cmd, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if player_type == "vlc" and vlc_ctrl_port and watch_key:
        threading.Thread(
            target=_monitor_vlc_progress,
            args=(proc, vlc_ctrl_port, watch_key, watch_meta if isinstance(watch_meta, dict) else None),
            daemon=True,
        ).start()
    elif player_type == "mpv" and mpv_ipc and watch_key:
        threading.Thread(
            target=_monitor_mpv_progress,
            args=(proc, mpv_ipc, watch_key, watch_meta if isinstance(watch_meta, dict) else None),
            daemon=True,
        ).start()
    return player_type, proc
