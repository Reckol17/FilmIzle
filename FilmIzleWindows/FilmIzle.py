"""
FilmIzle - Desktop WebView launcher (HDFilmKedisi + Dizi.life auto domain).
"""

from __future__ import annotations

import atexit
import json
import os
import shutil
import socket
import threading
import urllib.parse
import urllib.request
import webbrowser
from pathlib import Path
from typing import Dict, Optional

import extractor as _extractor
from extractor import (
    BASE_URL,
    ExtractionError,
    LocalHLSServer,
    _doh_resolve,
    dismiss_watch_progress,
    extract_best_movie,
    extract_movie,
    find_ddizibox_domain,
    find_dizi_domain,
    find_dizipal_domain,
    find_dizipalorjinal_domain,
    find_player,
    get_dizi_home,
    get_favorites,
    get_series_episodes,
    get_sync_key,
    get_watch_history,
    launch_player,
    list_stream_sources,
    search_catalog,
    set_sync_key,
    sync_pull_and_merge,
    sync_push_async,
    toggle_favorite,
)

try:
    import webview
except ImportError:
    webview = None


INJECT_BAR_JS = r"""
(() => {
    if (location.hostname === '127.0.0.1' || location.hostname === 'localhost') return;
    if (!window.__filmIzlePopupBlocked) {
        window.__filmIzlePopupBlocked = true;
        window.open = function() { return null; };
        const isAllowedHost = (h) => {
            if (!h) return true;
            h = h.toLowerCase();
            return (
                h === '127.0.0.1' || h === 'localhost' ||
                h.endsWith('hdfilmkedisi.com') ||
                /(?:^|\.)dizi\d*\.life$/.test(h) ||
                h.endsWith('dizibox.live') ||
                /(?:^|\.)ddizibox\.(?:live|icu|com|net|org|tv)$/.test(h) ||
                /(?:^|\.)dizipal\d*\.com$/.test(h) ||
                /(?:^|\.)dizipalorjinal\d*\.com$/.test(h)
            );
        };
        const blockHandler = (e) => {
            const a = e.target && e.target.closest ? e.target.closest('a') : null;
            if (!a) return;
            const href = a.getAttribute('href') || '';
            if (a.getAttribute('target') === '_blank') {
                a.removeAttribute('target');
            }
            if (/^https?:\/\//i.test(href)) {
                try {
                    const u = new URL(href);
                    if (!isAllowedHost(u.hostname)) {
                        e.preventDefault();
                        e.stopPropagation();
                        e.stopImmediatePropagation();
                        return false;
                    }
                } catch (_) {}
            }
        };
        document.addEventListener('click', blockHandler, true);
        document.addEventListener('auxclick', blockHandler, true);
    }
    if (document.getElementById('__filmizle_bar')) return;

    const bar = document.createElement('div');
    bar.id = '__filmizle_bar';
    bar.style.cssText = [
        'position: fixed', 'top: 0', 'left: 0', 'right: 0', 'height: 46px',
        'z-index: 2147483647', 'background: rgba(12, 14, 22, 0.96)',
        'border-bottom: 1px solid rgba(255, 255, 255, 0.14)',
        'backdrop-filter: blur(10px)', 'display: flex', 'align-items: center',
        'gap: 6px', 'padding: 0 10px',
        'font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif',
        'font-size: 12px', 'color: #f1f5f9', 'box-sizing: border-box',
    ].join(';');

    const btnStyle = [
        'background: #1e293b', 'color: #f8fafc',
        'border: 1px solid rgba(255,255,255,0.16)', 'border-radius: 6px',
        'padding: 5px 9px', 'cursor: pointer', 'font-size: 12px',
        'line-height: 1.2', 'white-space: nowrap',
    ].join(';');

    const siteBtnStyle = [
        'background: #0f172a', 'color: #cbd5e1',
        'border: 1px solid rgba(255,255,255,0.18)', 'border-radius: 6px',
        'padding: 5px 10px', 'cursor: pointer', 'font-size: 12px',
        'font-weight: 600', 'white-space: nowrap',
    ].join(';');

    const playBtnStyle = [
        'background: #e11d48', 'color: #ffffff', 'border: none',
        'border-radius: 6px', 'padding: 6px 14px', 'cursor: pointer',
        'font-size: 12px', 'font-weight: 600', 'white-space: nowrap',
    ].join(';');

    bar.innerHTML = `
        <button id="__fi_lib" style="${siteBtnStyle}; background:#e11d48; color:#fff; border-color:#e11d48;">Kutuphane</button>
        <button id="__fi_back" title="Geri" style="${btnStyle}">◀</button>
        <button id="__fi_fwd" title="Ileri" style="${btnStyle}">▶</button>
        <button id="__fi_reload" title="Yenile" style="${btnStyle}">⟳</button>
        <select id="__fi_sites" style="${siteBtnStyle}; outline:none;">
            <option value="">Siteler ▾</option>
            <option value="hfk">HDFilmKedisi</option>
            <option value="dizi">Dizi.life</option>
            <option value="dizipal">DiziPAL</option>
            <option value="dizipalorj">DiziPAL Orj</option>
            <option value="dbox">DiziBOX</option>
            <option value="ddbox">DDiziBOX</option>
        </select>
        <span id="__fi_status" style="flex:1; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; color:#94a3b8; padding:0 6px;">
            Max 2K sabit kalite — Bir film veya bolum secip "Izle" butonuna bas.
        </span>
        <button id="__fi_play" style="${playBtnStyle}">▶ Izle</button>
    `;

    (document.documentElement || document.body).appendChild(bar);
    if (document.body) {
        const pad = parseInt(getComputedStyle(document.body).paddingTop || '0', 10);
        if (pad < 46) document.body.style.paddingTop = '46px';
    }

    const setStatus = (msg, isErr) => {
        const el = document.getElementById('__fi_status');
        if (!el) return;
        el.textContent = msg;
        el.style.color = isErr ? '#fb7185' : '#cbd5e1';
    };

    document.getElementById('__fi_lib').onclick = async () => {
        location.href = await window.pywebview.api.get_app_url();
    };
    document.getElementById('__fi_back').onclick = () => history.back();
    document.getElementById('__fi_fwd').onclick = () => history.forward();
    document.getElementById('__fi_reload').onclick = () => location.reload();
    document.getElementById('__fi_sites').onchange = async (e) => {
        const val = e.target.value;
        e.target.value = '';
        if (!val) return;
        if (val === 'hfk') { location.href = 'https://hdfilmkedisi.com/'; return; }
        if (val === 'dbox') { location.href = 'https://www.dizibox.live/'; return; }
        setStatus('Guncel adres araniyor...', false);
        try {
            if (val === 'ddbox') location.href = await window.pywebview.api.resolve_ddizibox_url();
            else if (val === 'dizi') location.href = await window.pywebview.api.resolve_dizi_url();
            else if (val === 'dizipal') location.href = await window.pywebview.api.resolve_dizipal_url();
            else if (val === 'dizipalorj') location.href = await window.pywebview.api.resolve_dizipalorjinal_url();
        } catch (err) {
            setStatus('Site adresi bulunamadi: ' + err, true);
        }
    };

    const playBtn = document.getElementById('__fi_play');
    playBtn.onclick = async () => {
        document.querySelectorAll('video').forEach(v => { try { v.pause(); } catch(e) {} });
        playBtn.disabled = true;
        playBtn.style.opacity = '0.65';
        setStatus('Akis hazirlaniyor (max 2K sabit)...', false);
        try {
            const res = await window.pywebview.api.open_in_player(location.href);
            setStatus((res && res.message) || 'Hata.', !(res && res.ok));
        } catch (err) {
            setStatus('Hata: ' + err, true);
        } finally {
            playBtn.disabled = false;
            playBtn.style.opacity = '1';
        }
    };
})();
"""


STANDALONE_HTML = """<!doctype html>
<html lang="tr">
<head>
<meta charset="utf-8" />
<meta name="viewport" content="width=device-width, initial-scale=1" />
<title>FilmIzle</title>
<style>
  :root {
    --bg: #090d16;
    --panel: #111827;
    --card: #161f30;
    --border: rgba(255,255,255,0.10);
    --text: #f1f5f9;
    --muted: #94a3b8;
    --accent: #e11d48;
  }
  * { box-sizing: border-box; }
  body {
    margin: 0;
    background: var(--bg);
    color: var(--text);
    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  }
  header {
    position: sticky; top: 0; z-index: 20;
    display: flex; align-items: center; gap: 10px;
    padding: 12px 18px;
    background: rgba(9, 13, 22, 0.94);
    backdrop-filter: blur(12px);
    border-bottom: 1px solid var(--border);
  }
  .brand {
    font-weight: 800; font-size: 17px; letter-spacing: 0.3px;
    color: #fff; white-space: nowrap; cursor: pointer;
  }
  .brand span { color: var(--accent); }
  .search-wrap {
    flex: 1; display: flex; gap: 6px; max-width: 520px;
  }
  input[type="text"] {
    flex: 1; padding: 8px 12px; border-radius: 8px;
    border: 1px solid var(--border); background: #0f172a;
    color: #fff; font-size: 13px; outline: none;
  }
  input[type="text"]:focus { border-color: var(--accent); }
  button {
    border: 1px solid var(--border); background: #1e293b; color: #f8fafc;
    border-radius: 8px; padding: 8px 13px; font-size: 12.5px;
    font-weight: 600; cursor: pointer; white-space: nowrap;
  }
  button:hover { background: #273549; }
  button.primary { background: var(--accent); border-color: var(--accent); color: #fff; }
  button.primary:hover { filter: brightness(1.08); }
  button:disabled { opacity: 0.55; cursor: wait; }
  .status-bar {
    padding: 9px 18px; font-size: 12.5px; color: var(--muted);
    background: #0d1320; border-bottom: 1px solid var(--border);
    display: flex; justify-content: space-between; align-items: center;
  }
  .status-bar.err { color: #fb7185; }
  .status-bar.ok { color: #34d399; }
  main { padding: 18px; max-width: 1280px; margin: 0 auto; }
  .section-title { font-size: 15px; font-weight: 700; margin: 0 0 14px; color: #e2e8f0; }
  .grid {
    display: grid;
    grid-template-columns: repeat(auto-fill, minmax(165px, 1fr));
    gap: 14px;
  }
  .card {
    background: var(--card); border: 1px solid var(--border);
    border-radius: 10px; overflow: hidden; cursor: pointer;
    transition: transform .12s ease, border-color .12s ease;
    display: flex; flex-direction: column; position: relative;
  }
  .fav-btn {
    position: absolute; top: 8px; right: 8px; z-index: 3;
    width: 28px; height: 28px; padding: 0; border-radius: 50%;
    background: rgba(9,13,22,0.82); color: #94a3b8;
    border: 1px solid var(--border); font-size: 14px; line-height: 26px; text-align: center;
  }
  .fav-btn.on { color: #fbbf24; border-color: rgba(251,191,36,0.6); }
  .continue-row {
    display: grid; grid-template-columns: repeat(auto-fill, minmax(210px, 1fr));
    gap: 12px; margin-bottom: 22px;
  }
  .cont-card {
    position: relative; display: flex; gap: 10px; align-items: center; padding: 9px 28px 9px 9px;
    background: var(--panel); border: 1px solid rgba(245,158,11,0.35);
    border-radius: 10px; cursor: pointer;
  }
  .cont-card:hover { border-color: var(--accent); }
  .cont-card img { width: 46px; height: 68px; object-fit: cover; border-radius: 6px; background: #0f172a; flex-shrink: 0; }
  .cont-del {
    position: absolute; top: 6px; right: 6px; width: 20px; height: 20px; padding: 0;
    border-radius: 50%; border: none; background: rgba(15,23,42,0.85); color: #94a3b8;
    font-size: 11px; line-height: 20px; text-align: center; cursor: pointer;
  }
  .cont-del:hover { color: #fb7185; background: rgba(225,29,72,0.22); }
  .modal-bg {
    position: fixed; inset: 0; z-index: 50; background: rgba(0,0,0,0.72);
    display: none; align-items: center; justify-content: center; padding: 18px;
  }
  .modal-bg.open { display: flex; }
  .modal-box {
    width: 100%; max-width: 520px; background: var(--panel); border: 1px solid var(--border);
    border-radius: 12px; padding: 16px; box-shadow: 0 24px 60px rgba(0,0,0,0.6);
  }
  .src-row {
    display: flex; justify-content: space-between; align-items: center; gap: 10px;
    padding: 10px 12px; border: 1px solid var(--border); border-radius: 9px;
    background: var(--card); margin-top: 8px; cursor: pointer;
  }
  .src-row:hover { border-color: var(--accent); }
  .src-row.bad { opacity: 0.55; }
  .card:hover { transform: translateY(-2px); border-color: rgba(225,29,72,0.6); }
  .poster-box {
    position: relative; width: 100%; aspect-ratio: 2/3;
    background: #0f172a; overflow: hidden;
  }
  .poster-box img { width: 100%; height: 100%; object-fit: cover; display: block; }
  .badge {
    position: absolute; top: 8px; left: 8px;
    padding: 3px 7px; border-radius: 5px; font-size: 10.5px; font-weight: 700;
    background: rgba(9,13,22,0.85); color: #fff; border: 1px solid var(--border);
  }
  .badge.dizi { background: rgba(225,29,72,0.9); border-color: transparent; }
  .card-body { padding: 9px 10px; }
  .card-title {
    font-size: 13px; font-weight: 600; color: #f8fafc;
    display: -webkit-box; -webkit-line-clamp: 2; -webkit-box-orient: vertical;
    overflow: hidden; line-height: 1.3;
  }
  .card-meta { font-size: 11px; color: var(--muted); margin-top: 4px; }
  .detail-head {
    display: flex; gap: 18px; align-items: flex-start;
    background: var(--panel); border: 1px solid var(--border);
    border-radius: 12px; padding: 16px; margin-bottom: 18px;
  }
  .detail-head img {
    width: 130px; border-radius: 8px; object-fit: cover; background: #0f172a;
  }
  .seasons { display: flex; flex-wrap: wrap; gap: 8px; margin-bottom: 16px; }
  .season-btn.active { background: var(--accent); border-color: var(--accent); color: #fff; }
  .ep-grid {
    display: grid; grid-template-columns: repeat(auto-fill, minmax(150px, 1fr));
    gap: 10px;
  }
  .ep-btn {
    text-align: left; padding: 11px 12px; background: var(--card);
    border: 1px solid var(--border); border-radius: 9px;
    display: flex; flex-direction: column; gap: 4px;
  }
  .ep-btn:hover { border-color: var(--accent); background: #1e293b; }
  .ep-btn.playing { border-color: #38bdf8; }
  .ep-btn.completed {
    background: rgba(16, 185, 129, 0.16);
    border-color: #10b981;
    color: #6ee7b7;
  }
  .ep-btn.partial {
    background: rgba(245, 158, 11, 0.16);
    border-color: #f59e0b;
    color: #fcd34d;
  }
  .ep-sub { font-size: 11px; opacity: 0.85; font-weight: 500; }
  .card-progress {
    margin-top: 5px; font-size: 11px; font-weight: 600;
  }
  .card-progress.completed { color: #34d399; }
  .card-progress.partial { color: #fbbf24; }
</style>
</head>
<body>
<header>
  <div class="brand" id="btnHome">Film<span>Izle</span></div>
  <div class="search-wrap">
    <input id="qInput" type="text" placeholder="Dizi veya film ara (orn. Gibi, Breaking Bad, Dune)..." />
    <button id="btnSearch" class="primary">Ara</button>
  </div>
  <button id="btnShowcase">Vitrin</button>
  <button id="btnListem">★ Listem</button>
  <button id="btnSync" title="Mac / Windows Esitle">🔄 Sync</button>
  <button id="btnMacUpd" title="Ayni agdaki Mac'e guncelleme gonder">📲 Mac</button>
  <select id="siteSelect" style="background:#1a1e2e;color:#e2e8f0;border:1px solid #2b3247;border-radius:8px;padding:7px 10px;font-size:12.5px;font-weight:600;cursor:pointer;outline:none;">
    <option value="">Siteler ▾</option>
    <option value="hfk">Web: HDFilmKedisi</option>
    <option value="dizi">Web: Dizi.life</option>
    <option value="dizipal">Web: DiziPAL</option>
    <option value="dizipalorj">Web: DiziPAL Orj</option>
    <option value="dbox">Web: DiziBOX</option>
    <option value="ddbox">Web: DDiziBOX</option>
  </select>
</header>
<div id="statusBar" class="status-bar">
  <span id="statusText">Siteden bagimsiz oynatici — Bir dizi veya film secip dogrudan oynat.</span>
  <span>Max 2K Sabit</span>
</div>
<main id="appRoot"></main>
<div id="srcModal" class="modal-bg">
  <div class="modal-box">
    <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;">
      <strong id="srcModalTitle" style="font-size:14px;">Kaynak Secimi (En Kaliteliden En Dusuge)</strong>
      <button id="srcModalClose" style="padding:4px 10px;">Kapat</button>
    </div>
    <div id="srcModalBody"></div>
  </div>
</div>

<script>
const root = document.getElementById('appRoot');
const statusBar = document.getElementById('statusBar');
const statusText = document.getElementById('statusText');
const qInput = document.getElementById('qInput');

let currentSeries = null;
let currentSeason = null;
let currentItems = null;
let currentHeading = '';
let watchHistory = {};
let favorites = [];
let showContinueRow = false;

function fmtTime(sec) {
  sec = Math.max(0, Math.floor(Number(sec) || 0));
  const h = Math.floor(sec / 3600);
  const m = Math.floor((sec % 3600) / 60);
  const s = sec % 60;
  const pad = n => String(n).padStart(2, '0');
  return h > 0 ? `${h}:${pad(m)}:${pad(s)}` : `${m}:${pad(s)}`;
}

async function refreshWatchHistory() {
  try {
    const res = await window.pywebview.api.get_watch_state();
    if (res && res.ok) {
      watchHistory = res.history || {};
    }
    const fRes = await window.pywebview.api.get_favorites();
    if (fRes && fRes.ok) {
      favorites = fRes.items || [];
    }
  } catch (_) {}
}

function isFav(title) {
  const norm = String(title || '').toLowerCase().trim();
  return favorites.some(f => String(f.title || '').toLowerCase().trim() === norm);
}

async function onToggleFav(it, ev) {
  if (ev) { ev.stopPropagation(); ev.preventDefault(); }
  try {
    const res = await window.pywebview.api.toggle_favorite(it);
    if (res && res.ok) {
      favorites = res.items || [];
      if (currentSeries) renderSeries();
      else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow);
    }
  } catch (_) {}
}

function setStatus(msg, mode) {
  statusText.textContent = msg;
  statusBar.className = 'status-bar' + (mode ? ' ' + mode : '');
}

function esc(s) {
  return String(s || '').replace(/[&<>"']/g, c => ({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
}

function renderCatalog(items, heading, withContinue) {
  currentSeries = null;
  currentItems = items;
  currentHeading = heading;
  showContinueRow = !!withContinue;

  let contHtml = '';
  const contEntries = [];
  if (showContinueRow) {
    Object.keys(watchHistory).forEach(wk => {
      const st = watchHistory[wk];
      if (st && st.status === 'in_progress' && st.position >= 10 && (st.url || (st.urls && st.urls.length))) {
        contEntries.push({ wk, st });
      }
    });
    contEntries.sort((a, b) => (b.st.updated_at || 0) - (a.st.updated_at || 0));
    if (contEntries.length) {
      contHtml = `<h2 class="section-title">Kaldığın Yerden Devam Et</h2><div class="continue-row">${
        contEntries.slice(0, 8).map((c, ci) => `
          <div class="cont-card" data-ci="${ci}">
            <button class="cont-del" data-ci="${ci}" title="Listeden Kaldir">✕</button>
            ${c.st.poster ? `<img src="${esc(c.st.poster)}" alt="">` : ''}
            <div style="min-width:0;">
              <div style="font-size:13px;font-weight:600;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;">${esc(c.st.title || 'Devam Et')}</div>
              <div style="font-size:11.5px;color:#fbbf24;margin-top:4px;">⏸ ${fmtTime(c.st.position)}'de kaldı</div>
            </div>
          </div>
        `).join('')
      }</div>`;
    }
  }

  if (!items || !items.length) {
    root.innerHTML = contHtml + `<h2 class="section-title">${esc(heading)}</h2><p style="color:#94a3b8;">Sonuc bulunamadi.</p>`;
  } else {
    root.innerHTML = contHtml + `<h2 class="section-title">${esc(heading)} (${items.length})</h2><div class="grid">${
      items.map((it, idx) => {
        const st = it.watch_key ? watchHistory[it.watch_key] : null;
        let progHtml = '';
        if (st && st.status === 'completed') {
          progHtml = `<div class="card-progress completed">✓ İzlendi</div>`;
        } else if (st && st.status === 'in_progress' && st.position >= 10) {
          progHtml = `<div class="card-progress partial">⏸ ${fmtTime(st.position)}'de kaldı</div>`;
        }
        const favOn = isFav(it.title);
        return `
        <div class="card" data-idx="${idx}">
          <button class="fav-btn ${favOn ? 'on' : ''}" data-fidx="${idx}" title="Listeme Ekle/Cikar">${favOn ? '★' : '☆'}</button>
          <div class="poster-box">
            ${it.poster ? `<img src="${esc(it.poster)}" loading="lazy" alt="">` : ''}
            <span class="badge ${it.kind === 'dizi' ? 'dizi' : ''}">${it.kind === 'dizi' ? 'DİZİ' : 'FİLM'}</span>
          </div>
          <div class="card-body">
            <div class="card-title">${esc(it.title)}</div>
            ${it.meta ? `<div class="card-meta">${esc(it.meta)}</div>` : ''}
            ${progHtml}
          </div>
        </div>`;
      }).join('')
    }</div>`;
  }
  root.querySelectorAll('.cont-del').forEach(b => {
    b.onclick = async (e) => {
      e.stopPropagation();
      const wk = contEntries[Number(b.dataset.ci)].wk;
      const res = await window.pywebview.api.delete_watch_progress(wk);
      if (res && res.history) {
        watchHistory = res.history;
        renderCatalog(currentItems, currentHeading, showContinueRow);
      }
    };
  });
  root.querySelectorAll('.cont-card').forEach(el => {
    el.onclick = () => {
      const c = contEntries[Number(el.dataset.ci)];
      const u = (c.st.urls && c.st.urls.length) ? c.st.urls : [c.st.url];
      playUrl(u, c.st.title || 'Devam Et', null, Object.assign({ watch_key: c.wk }, c.st));
    };
  });
  root.querySelectorAll('.fav-btn').forEach(b => {
    b.onclick = (e) => onToggleFav(items[Number(b.dataset.fidx)], e);
  });
  root.querySelectorAll('.card').forEach(el => {
    el.onclick = () => openItem(items[Number(el.dataset.idx)]);
  });
}

async function openItem(it) {
  const urls = (it.urls && it.urls.length) ? it.urls : [it.url];
  if (it.kind === 'dizi') {
    setStatus(`"${it.title}" bolumleri yukleniyor...`, '');
    try {
      const data = await window.pywebview.api.get_series_detail(urls);
      if (!data || !data.ok) {
        setStatus((data && data.message) || 'Bolumler alinamadi.', 'err');
        return;
      }
      currentSeries = data;
      const seasonKeys = Object.keys(data.seasons || {}).sort((a,b) => Number(a) - Number(b));
      currentSeason = seasonKeys[0] || null;
      renderSeries();
      setStatus(`${data.title} — Izlemek istedigin bolume tikla.`, '');
    } catch (e) {
      setStatus('Hata: ' + e, 'err');
    }
  } else {
    playUrl(urls, it.title, null, it);
  }
}

function renderSeries() {
  const s = currentSeries;
  const seasonKeys = Object.keys(s.seasons || {}).sort((a,b) => Number(a) - Number(b));
  const eps = (currentSeason && s.seasons[currentSeason]) || [];
  const favOn = isFav(s.title);
  root.innerHTML = `
    <div style="margin-bottom:12px; display:flex; gap:8px; align-items:center;">
      <button id="btnBackHome">◀ Listeye Don</button>
      <button id="btnSeriesFav">${favOn ? '★ Listemde' : '☆ Listeme Ekle'}</button>
      <button id="btnNextEp" class="primary" style="display:none;">Sonraki Bölüm →</button>
    </div>
    <div class="detail-head">
      ${s.poster ? `<img src="${esc(s.poster)}" alt="">` : ''}
      <div>
        <h2 style="margin:0 0 8px;">${esc(s.title)}</h2>
        <div style="color:#94a3b8; font-size:13px;">${seasonKeys.length} Sezon</div>
      </div>
    </div>
    <div class="seasons">${
      seasonKeys.map(k => `<button class="season-btn ${k === currentSeason ? 'active' : ''}" data-s="${k}">${k}. Sezon</button>`).join('')
    }</div>
    <div class="ep-grid">${
      eps.map((ep, i) => {
        const st = ep.watch_key ? watchHistory[ep.watch_key] : null;
        let cls = 'ep-btn';
        let sub = ep.date ? `<span class="ep-sub" style="color:#94a3b8;">${esc(ep.date)}</span>` : '';
        if (st && st.status === 'completed') {
          cls += ' completed';
          sub = `<span class="ep-sub">✓ İzlendi${ep.date ? ' · ' + esc(ep.date) : ''}</span>`;
        } else if (st && st.status === 'in_progress' && st.position >= 10) {
          cls += ' partial';
          sub = `<span class="ep-sub">⏸ ${fmtTime(st.position)}'de kaldı${ep.date ? ' · ' + esc(ep.date) : ''}</span>`;
        }
        return `<button class="${cls}" data-ei="${i}"><span>▶ ${esc(ep.title)}</span>${sub}</button>`;
      }).join('')
    }</div>
  `;
  document.getElementById('btnBackHome').onclick = loadHome;
  document.getElementById('btnSeriesFav').onclick = () => onToggleFav({ title: s.title, url: s.url, kind: 'dizi', poster: s.poster });
  root.querySelectorAll('.season-btn').forEach(b => {
    b.onclick = () => { currentSeason = b.dataset.s; renderSeries(); };
  });
  root.querySelectorAll('.ep-btn').forEach(b => {
    b.onclick = () => {
      const idx = Number(b.dataset.ei);
      const ep = eps[idx];
      const epUrls = (ep.urls && ep.urls.length) ? ep.urls : [ep.url];
      const meta = { title: `${s.title} - ${currentSeason}. Sezon ${ep.title}`, url: epUrls[0], urls: epUrls, kind: 'dizi', poster: s.poster, watch_key: ep.watch_key };
      const onStarted = () => {
        const nextBtn = document.getElementById('btnNextEp');
        if (nextBtn && idx + 1 < eps.length) {
          const nep = eps[idx + 1];
          nextBtn.style.display = 'inline-block';
          nextBtn.textContent = `Sonraki: ${nep.title} →`;
          nextBtn.onclick = () => root.querySelectorAll('.ep-btn')[idx + 1].click();
        }
      };
      playUrl(epUrls, meta.title, b, meta, onStarted);
    };
  });
}

async function playUrl(urlOrUrls, label, btnEl, watchMeta, onStarted) {
  const urls = Array.isArray(urlOrUrls) ? urlOrUrls : [urlOrUrls];
  if (urls.length > 1) {
    if (btnEl) btnEl.disabled = true;
    setStatus(`"${label}" icin ${urls.length} sitede gercek cozunurluk ve bitrate olculuyor...`, '');
    try {
      const pRes = await window.pywebview.api.probe_sources(urls);
      if (pRes && pRes.ok && pRes.sources && pRes.sources.length) {
        if (btnEl) btnEl.disabled = false;
        showSourcePicker(pRes.sources, label, btnEl, watchMeta, onStarted);
        return;
      }
    } catch (_) {}
  }
  await launchDirect(urls, label, btnEl, watchMeta, onStarted);
}

function showSourcePicker(sources, label, btnEl, watchMeta, onStarted) {
  const modal = document.getElementById('srcModal');
  const body = document.getElementById('srcModalBody');
  document.getElementById('srcModalTitle').textContent = `${label} — Kaynak Sec`;
  body.innerHTML = sources.map((s, i) => {
    const mbps = s.bitrate_kbps > 0 ? ` • ${(s.bitrate_kbps / 1000).toFixed(1)} Mbps` : '';
    const subTxt = s.subtitles > 0 ? ` • ${s.subtitles} altyazi` : '';
    const info = s.healthy ? `${s.resolution}${mbps}${subTxt}` : (s.error || 'Erisilemiyor');
    const tag = (i === 0 && s.healthy) ? '<span style="color:#34d399;font-size:11px;margin-left:6px;">★ En Kaliteli</span>' : '';
    const needsVerify = !s.healthy && /dizipal/i.test(s.source || s.url || '') && /dogrulama/i.test(s.error || '');
    const btnTxt = needsVerify ? '🔐 Dogrula' : '▶ Ac';
    return `<div class="src-row ${s.healthy ? '' : 'bad'}" data-si="${i}">
      <div>
        <div style="font-size:13px;font-weight:700;">${esc(s.source)}${tag}</div>
        <div style="font-size:11.5px;color:#94a3b8;margin-top:3px;">${esc(info)}</div>
      </div>
      <button class="${i === 0 && s.healthy ? 'primary' : ''}" style="padding:6px 12px;">${btnTxt}</button>
    </div>`;
  }).join('');
  modal.classList.add('open');
  setStatus('Kalite siralamasi hazir — Istedigin kaynagi sec.', '');
  body.querySelectorAll('.src-row').forEach(row => {
    row.onclick = () => {
      const picked = sources[Number(row.dataset.si)];
      modal.classList.remove('open');
      if (!picked.healthy && /dizipal/i.test(picked.source || picked.url || '') && /dogrulama/i.test(picked.error || '') && picked.url) {
        location.href = picked.url;
        return;
      }
      launchDirect([picked.url], label, btnEl, watchMeta, onStarted);
    };
  });
  document.getElementById('srcModalClose').onclick = () => {
    modal.classList.remove('open');
    setStatus('Hazir — Bir dizi veya film sec.', '');
  };
}

let wasPlayerRunning = false;

async function launchDirect(urls, label, btnEl, watchMeta, onStarted) {
  if (btnEl) btnEl.disabled = true;
  setStatus(`"${label}" icin akis hazirlaniyor (max 2K sabit)...`, '');
  try {
    const res = await window.pywebview.api.open_in_player(urls, watchMeta || null);
    setStatus((res && res.message) || 'Hata.', (res && res.ok) ? 'ok' : 'err');
    if (res && res.ok) {
      wasPlayerRunning = true;
      document.querySelectorAll('.ep-btn.playing').forEach(el => el.classList.remove('playing'));
      if (btnEl) btnEl.classList.add('playing');
      if (typeof onStarted === 'function') onStarted();
    }
  } catch (e) {
    setStatus('Hata: ' + e, 'err');
  } finally {
    if (btnEl) btnEl.disabled = false;
  }
}

async function loadHome() {
  setStatus('Vitrin yukleniyor...', '');
  try {
    await refreshWatchHistory();
    const res = await window.pywebview.api.get_home_catalog();
    if (!res.ok) { setStatus(res.message, 'err'); return; }
    renderCatalog(res.items, 'One Cikan Dizi ve Filmler', true);
    setStatus('Hazir — Bir dizi veya film sec.', '');
  } catch (e) {
    setStatus('Hata: ' + e, 'err');
  }
}

async function loadFavorites() {
  await refreshWatchHistory();
  renderCatalog(favorites, 'Takip Listem', false);
  setStatus(`${favorites.length} favori listelendi.`, '');
}

async function doSearch() {
  const q = qInput.value.trim();
  if (!q) { loadHome(); return; }
  setStatus(`"${q}" araniyor...`, '');
  try {
    await refreshWatchHistory();
    const res = await window.pywebview.api.search_catalog(q);
    if (!res.ok) { setStatus(res.message, 'err'); return; }
    renderCatalog(res.items, `"${q}" Arama Sonuclari`, false);
    setStatus(`${res.items.length} sonuc bulundu.`, '');
  } catch (e) {
    setStatus('Hata: ' + e, 'err');
  }
}

setInterval(async () => {
  const prevJson = JSON.stringify(watchHistory);
  let playerRunning = false;
  try {
    const st = await window.pywebview.api.get_watch_state();
    if (st && st.ok) {
      watchHistory = st.history || {};
      playerRunning = !!st.player_running;
    }
  } catch (_) {}
  if (wasPlayerRunning && !playerRunning) {
    wasPlayerRunning = false;
    document.querySelectorAll('.ep-btn.playing').forEach(el => el.classList.remove('playing'));
    setStatus('Oynatici kapatildi — Kaldigin dakika kaydedildi.', '');
  }
  if (JSON.stringify(watchHistory) !== prevJson) {
    if (currentSeries) renderSeries();
    else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow);
  }
}, 2500);

document.getElementById('btnSearch').onclick = doSearch;
document.getElementById('btnShowcase').onclick = loadHome;
document.getElementById('btnListem').onclick = loadFavorites;
document.getElementById('btnSync').onclick = async () => {
  const modal = document.getElementById('srcModal');
  const body = document.getElementById('srcModalBody');
  document.getElementById('srcModalTitle').textContent = 'Mac <-> Windows Esitleme (Sync)';
  let curKey = '';
  try {
    const st = await window.pywebview.api.get_sync_status();
    curKey = (st && st.sync_key) || '';
  } catch (_) {}
  body.innerHTML = `
    <div style="font-size:12.5px;color:#cbd5e1;margin-bottom:10px;line-height:1.5;">
      Iki cihazda da <b>ayni gizli kodu</b> gir (ornegin <code>benim-sinema-2026</code>).<br>
      Cihazlardan biri kapaliyken bile kaldigin en ileri yer otomatik esitlenir.
    </div>
    <div style="display:flex;gap:8px;margin-bottom:8px;">
      <input id="syncKeyInput" type="text" value="${esc(curKey)}" placeholder="Gizli sync kodunu yaz..." style="flex:1;padding:8px 10px;border-radius:8px;border:1px solid #334155;background:#0f172a;color:#f8fafc;outline:none;" />
      <button id="btnSaveSync" class="primary" style="padding:8px 14px;">Kaydet & Esitle</button>
    </div>
    <div id="syncModalMsg" style="font-size:12px;color:#94a3b8;"></div>
  `;
  modal.classList.add('open');
  document.getElementById('srcModalClose').onclick = () => modal.classList.remove('open');
  document.getElementById('btnSaveSync').onclick = async () => {
    const val = (document.getElementById('syncKeyInput').value || '').trim();
    const msgEl = document.getElementById('syncModalMsg');
    if (!val) { msgEl.style.color = '#fb7185'; msgEl.textContent = 'Lutfen bir kod gir.'; return; }
    msgEl.style.color = '#cbd5e1';
    msgEl.textContent = 'Esitleniyor...';
    const r = await window.pywebview.api.configure_sync(val);
    if (r && r.ok) {
      if (r.history) watchHistory = r.history;
      msgEl.style.color = '#34d399';
      msgEl.textContent = 'Sync aktif ve esitlendi!';
      if (currentSeries) renderSeries();
      else if (currentItems) renderCatalog(currentItems, currentHeading, showContinueRow);
    } else {
      msgEl.style.color = '#fb7185';
      msgEl.textContent = (r && r.message) || 'Sync hatasi.';
    }
  };
};
document.getElementById('btnMacUpd').onclick = () => {
  const modal = document.getElementById('srcModal');
  const body = document.getElementById('srcModalBody');
  document.getElementById('srcModalTitle').textContent = 'Yerel Agdan Mac Guncelleme';
  body.innerHTML = `
    <div style="font-size:12.5px;color:#cbd5e1;margin-bottom:10px;line-height:1.5;">
      Mac ve Windows ayni Wi-Fi aginda acikken guncel <code>FilmIzleMac.zip</code> paketini dogrudan Mac'e gonderip otomatik kurar.<br>
      IP bos birakilirsa agda otomatik arar.
    </div>
    <div style="display:flex;gap:8px;margin-bottom:8px;">
      <input id="macIpInput" type="text" placeholder="Otomatik (veya Mac IP: orn. 192.168.1.45)" style="flex:1;padding:8px 10px;border-radius:8px;border:1px solid #334155;background:#0f172a;color:#f8fafc;outline:none;" />
      <button id="btnSendMac" class="primary" style="padding:8px 14px;">Gonder & Kur</button>
    </div>
    <div id="macUpdMsg" style="font-size:12px;color:#94a3b8;"></div>
  `;
  modal.classList.add('open');
  document.getElementById('srcModalClose').onclick = () => modal.classList.remove('open');
  document.getElementById('btnSendMac').onclick = async () => {
    const ip = (document.getElementById('macIpInput').value || '').trim();
    const msgEl = document.getElementById('macUpdMsg');
    msgEl.style.color = '#cbd5e1';
    msgEl.textContent = 'Mac araniyor ve paket gonderiliyor...';
    const r = await window.pywebview.api.send_mac_update(ip);
    msgEl.style.color = (r && r.ok) ? '#34d399' : '#fb7185';
    msgEl.textContent = (r && r.message) || 'Hata.';
  };
};
document.getElementById('btnHome').onclick = loadHome;
qInput.addEventListener('keydown', e => { if (e.key === 'Enter') doSearch(); });
document.addEventListener('keydown', e => {
  if ((e.key === '/' && document.activeElement !== qInput) || ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === 'f')) {
    e.preventDefault(); qInput.focus(); qInput.select();
  } else if (e.key === 'Escape' && currentSeries) {
    loadHome();
  }
});
document.getElementById('siteSelect').onchange = async (e) => {
  const val = e.target.value;
  e.target.value = '';
  if (!val) return;
  if (val === 'hfk') { location.href = 'https://hdfilmkedisi.com/'; return; }
  if (val === 'dbox') { location.href = 'https://www.dizibox.live/'; return; }
  setStatus('Guncel site adresi araniyor...', '');
  if (val === 'ddbox') location.href = await window.pywebview.api.resolve_ddizibox_url();
  else if (val === 'dizi') location.href = await window.pywebview.api.resolve_dizi_url();
  else if (val === 'dizipal') location.href = await window.pywebview.api.resolve_dizipal_url();
  else if (val === 'dizipalorj') location.href = await window.pywebview.api.resolve_dizipalorjinal_url();
};

window.addEventListener('pywebviewready', loadHome);
</script>
</body>
</html>
"""


class BridgeAPI:
    def __init__(self, server: LocalHLSServer) -> None:
        self._server = server
        self._lock = threading.Lock()
        self._window = None

    def attach_window(self, window) -> None:
        self._window = window

    def _read_domain_cookies(self, target_url: str) -> Dict[str, str]:
        out: Dict[str, str] = {}
        if not self._window or not target_url:
            return out
        try:
            from webview.platforms.winforms import BrowserView, Func, Type, Semaphore
            inst = BrowserView.instances.get(self._window.uid)
            if not inst or not getattr(inst, "browser", None):
                return out
            raw_list = []
            sem = Semaphore(0)

            def _get() -> None:
                b = inst.browser
                saved = b.url
                try:
                    b.url = target_url
                    b.get_cookies(raw_list, sem)
                finally:
                    b.url = saved

            inst.Invoke(Func[Type](_get))
            sem.acquire()
            for item in raw_list:
                try:
                    for name, morsel in item.items():
                        out[name] = morsel.value
                except Exception:
                    continue
        except Exception:
            pass
        return out

    def _read_cookies(self, extra_urls: Optional[List[str]] = None) -> Optional[Dict[str, str]]:
        if not self._window:
            return None
        cookies: Dict[str, str] = {}
        try:
            raw = self._window.get_cookies()
            for item in raw or []:
                try:
                    for name, morsel in item.items():
                        cookies[name] = morsel.value
                except Exception:
                    continue
        except Exception:
            pass
        domain_urls: List[str] = []
        if extra_urls:
            for u in extra_urls:
                if u and "dizipal" in str(u).lower():
                    domain_urls.append(str(u))
        try:
            cfg = _extractor._load_config()
            dp_num = int(cfg.get("dizipal_last_num", 2168))
            if dp_num < 2100:
                dp_num = 2168
            dp_url = cfg.get("dizipal_last_url") if int(cfg.get("dizipal_last_num", 0)) >= 2100 else f"https://dizipal{dp_num}.com/"
            domain_urls.append(str(dp_url))
        except Exception:
            pass
        for du in domain_urls:
            try:
                for k, v in self._read_domain_cookies(du).items():
                    cookies.setdefault(k, v)
            except Exception:
                continue
        return cookies or None

    def resolve_ddizibox_url(self) -> str:
        return find_ddizibox_domain()

    def resolve_dizi_url(self) -> str:
        return find_dizi_domain()

    def resolve_dizipal_url(self) -> str:
        return find_dizipal_domain()

    def resolve_dizipalorjinal_url(self) -> str:
        return find_dizipalorjinal_domain()

    def get_app_url(self) -> str:
        return f"http://127.0.0.1:{self._server.port}/app.html"

    def send_mac_update(self, manual_ip: str = "") -> dict:
        here = Path(__file__).resolve().parent
        zip_cand = next((p for p in (here / "FilmIzleMac.zip", here.parent / "FilmIzleMac.zip") if p.is_file()), None)
        if not zip_cand:
            return {"ok": False, "message": "FilmIzleMac.zip bulunamadi."}

        target_ip = str(manual_ip or "").strip()
        tcp_port = 45679
        if not target_ip:
            sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
            try:
                sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
                sock.settimeout(0.9)
                for _ in range(3):
                    sock.sendto(b"FILMIZLE_DISCOVER", ("255.255.255.255", 45678))
                    try:
                        data, addr = sock.recvfrom(512)
                        msg = data.decode("utf-8", "ignore")
                        if msg.startswith("FILMIZLE_MAC:"):
                            target_ip = addr[0]
                            tcp_port = int(msg.split(":", 1)[1].strip() or 45679)
                            break
                    except socket.timeout:
                        continue
            except Exception:
                pass
            finally:
                sock.close()

        if not target_ip:
            return {"ok": False, "message": "Agda acik Mac bulunamadi. Mac uygulamasinin acik oldugundan emin ol veya Mac IP adresini elle yaz."}

        try:
            payload = zip_cand.read_bytes()
            req = urllib.request.Request(
                f"http://{target_ip}:{tcp_port}/update",
                data=payload,
                headers={"Content-Type": "application/zip"},
                method="POST",
            )
            with urllib.request.urlopen(req, timeout=20) as resp:
                body = json.loads(resp.read().decode("utf-8", "ignore") or "{}")
            return {"ok": True, "message": f"Mac'e gonderildi ({target_ip})! Mac otomatik kurup yeniden baslatacak. ({body.get('message', '')})"}
        except Exception as exc:
            return {"ok": False, "message": f"Gonderim hatasi ({target_ip}): {exc}"}

    def get_sync_status(self) -> dict:
        return {"ok": True, "sync_key": get_sync_key()}

    def configure_sync(self, sync_key: str) -> dict:
        try:
            clean = set_sync_key(sync_key)
            if not clean:
                return {"ok": False, "message": "Sync kodu bos olamaz."}
            res = sync_pull_and_merge()
            sync_push_async(force=True)
            return {
                "ok": bool(res.get("ok")),
                "sync_key": clean,
                "history": res.get("history") or get_watch_history(),
                "message": res.get("message") or "Esitlendi.",
            }
        except Exception as exc:
            return {"ok": False, "message": str(exc)}

    def get_watch_state(self) -> dict:
        try:
            now = __import__("time").time()
            if get_sync_key() and (now - getattr(self, "_last_sync_pull", 0.0)) >= 20.0:
                self._last_sync_pull = now
                try:
                    sync_pull_and_merge()
                except Exception:
                    pass
            return {
                "ok": True,
                "history": get_watch_history(),
                "player_running": bool(getattr(self, "_active_proc", None) and self._active_proc.poll() is None),
            }
        except Exception as exc:
            return {"ok": False, "history": {}, "message": str(exc)}

    def delete_watch_progress(self, watch_key: str) -> dict:
        try:
            return {"ok": True, "history": dismiss_watch_progress(str(watch_key or ""))}
        except Exception as exc:
            return {"ok": False, "history": {}, "message": str(exc)}

    def get_home_catalog(self) -> dict:
        try:
            return {"ok": True, "items": get_dizi_home(cookies=self._read_cookies())}
        except Exception as exc:
            return {"ok": False, "message": f"Vitrin yuklenemedi: {exc}", "items": []}

    def search_catalog(self, query: str) -> dict:
        try:
            return {"ok": True, "items": search_catalog(query, cookies=self._read_cookies())}
        except Exception as exc:
            return {"ok": False, "message": f"Arama hatasi: {exc}", "items": []}

    def get_series_detail(self, url_or_urls) -> dict:
        try:
            return get_series_episodes(url_or_urls, cookies=self._read_cookies())
        except Exception as exc:
            return {"ok": False, "message": f"Dizi bilgileri alinamadi: {exc}"}

    def get_favorites(self) -> dict:
        try:
            return {"ok": True, "items": get_favorites()}
        except Exception as exc:
            return {"ok": False, "items": [], "message": str(exc)}

    def toggle_favorite(self, item: dict) -> dict:
        try:
            return {"ok": True, "items": toggle_favorite(item)}
        except Exception as exc:
            return {"ok": False, "items": [], "message": str(exc)}

    def probe_sources(self, urls) -> dict:
        try:
            url_list = [urls] if isinstance(urls, str) else list(urls or [])
            return {"ok": True, "sources": list_stream_sources(url_list, cookies=self._read_cookies(url_list))}
        except Exception as exc:
            return {"ok": False, "sources": [], "message": str(exc)}

    def open_in_player(self, url_or_urls, watch_meta: Optional[dict] = None) -> dict:
        with self._lock:
            try:
                urls = [url_or_urls] if isinstance(url_or_urls, str) else list(url_or_urls or [])
                cookies = self._read_cookies(urls)
                result = extract_best_movie(
                    urls=urls,
                    max_height=1600,
                    max_width=2560,
                    lock_single_variant=True,
                    output_root=self._server.root_dir,
                    cookies=cookies,
                    server=self._server,
                    watch_meta=watch_meta,
                )
                self._server.set_upstream_auth(
                    result.get("cookie_header", ""),
                    result.get("embed_referer", ""),
                    session_id=result.get("session_id"),
                )
                self._server.cleanup_old(keep_session_id=result["session_id"])
                player_type, proc = launch_player(
                    result=result,
                    server=self._server,
                    preferred_audio="tr",
                )
                self._active_proc = proc
                top_q = result["qualities"][0] if result["qualities"] else "?"
                src_lbl = result.get("source_label", "")
                cmp_cnt = result.get("compared_count", 1)
                cmp_note = f", {cmp_cnt} kaynak karsilastirildi" if cmp_cnt > 1 else ""
                sub_cnt = len(result["subtitles"])
                return {
                    "ok": True,
                    "message": f"{player_type.upper()} acildi: {result['title']} — Gercek: {top_q} ({src_lbl}{cmp_note}, {sub_cnt} altyazi)",
                }
            except ExtractionError as exc:
                return {"ok": False, "message": str(exc)}
            except Exception as exc:
                return {"ok": False, "message": f"Beklenmeyen hata: {exc}"}


def _inject_loop(window, stop_event: threading.Event) -> None:
    while not stop_event.is_set():
        try:
            window.evaluate_js(INJECT_BAR_JS)
        except Exception:
            pass
        stop_event.wait(1.2)


def _configure_webview2_doh() -> None:
    """Force Edge WebView2 to resolve via 1.1.1.1 DoH + direct host-resolver-rules."""
    args = [
        "--dns-over-https-mode=secure",
        "--dns-over-https-templates=https://1.1.1.1/dns-query{?dns}",
    ]
    rules = []
    for resolver in (find_dizi_domain, find_dizipal_domain, find_dizipalorjinal_domain):
        try:
            host = urllib.parse.urlparse(resolver()).hostname
            if host:
                ip = _doh_resolve(host)
                if ip:
                    rules.append(f"MAP {host} {ip}")
        except Exception:
            pass
    if rules:
        args.append(f'--host-resolver-rules="{", ".join(rules)}"')
    extra_str = " ".join(args)
    existing = os.environ.get("WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", "").strip()
    os.environ["WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS"] = f"{existing} {extra_str}".strip()

    # pywebview EdgeChrome sets props.AdditionalBrowserArguments directly, which overrides
    # WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS; inject our DoH flags before EnsureCoreWebView2Async.
    try:
        import webview.platforms.edgechromium as ec
        if not getattr(ec.EdgeChrome.__init__, "_fi_doh_patched", False):
            orig_init = ec.EdgeChrome.__init__

            def _patched_init(self, form, window, cache_dir):
                def _on_added(sender, e):
                    try:
                        ctrl = e.Control
                        props = getattr(ctrl, "CreationProperties", None)
                        if props is not None:
                            cur = getattr(props, "AdditionalBrowserArguments", "") or ""
                            if "--dns-over-https-mode=" not in cur:
                                props.AdditionalBrowserArguments = f"{cur} {extra_str}".strip()
                    except Exception:
                        pass

                try:
                    form.ControlAdded += _on_added
                except Exception:
                    pass
                orig_init(self, form, window, cache_dir)

            _patched_init._fi_doh_patched = True
            ec.EdgeChrome.__init__ = _patched_init
    except Exception:
        pass


def main() -> int:
    if webview is None:
        print("HATA: 'pywebview' kutuphanesi kurulu degil.")
        print("BASLAT.bat dosyasini cift tikla.")
        return 1

    _configure_webview2_doh()

    # Prevent WebView2 NewWindowRequested from launching external Chrome/Edge tabs
    webbrowser.open = lambda *args, **kwargs: False
    webbrowser.open_new = lambda *args, **kwargs: False
    webbrowser.open_new_tab = lambda *args, **kwargs: False

    player_type, player_path = find_player()
    print(f"Algilanan oynatici: {player_type or 'YOK'} ({player_path or '-'})")

    server = LocalHLSServer()
    stop_event = threading.Event()

    def _cleanup() -> None:
        stop_event.set()
        try:
            server.shutdown()
        except Exception:
            pass
        try:
            shutil.rmtree(server.root_dir, ignore_errors=True)
        except OSError:
            pass

    atexit.register(_cleanup)

    (server.root_dir / "app.html").write_text(STANDALONE_HTML, encoding="utf-8")
    api = BridgeAPI(server)
    window = webview.create_window(
        "FilmIzle — Reklamsiz Sinema",
        url=f"http://127.0.0.1:{server.port}/app.html",
        width=1180,
        height=760,
        min_size=(860, 560),
        js_api=api,
    )
    api.attach_window(window)

    def _on_loaded() -> None:
        try:
            if not getattr(_on_loaded, "_ua_synced", False):
                ua = window.evaluate_js("navigator.userAgent")
                if isinstance(ua, str) and ua.startswith("Mozilla/"):
                    _extractor.DEFAULT_UA = ua
                    _on_loaded._ua_synced = True
        except Exception:
            pass
        try:
            window.evaluate_js(INJECT_BAR_JS)
        except Exception:
            pass

    window.events.loaded += _on_loaded

    watcher = threading.Thread(target=_inject_loop, args=(window, stop_event), daemon=True)
    watcher.start()

    if get_sync_key():
        def _startup_sync_once() -> None:
            try:
                sync_pull_and_merge()
                sync_push_async(force=True)
            except Exception:
                pass
        threading.Thread(target=_startup_sync_once, daemon=True).start()

    ico_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "AppIcon.ico")
    if os.path.isfile(ico_path):
        webview.start(private_mode=False, icon=ico_path)
    else:
        webview.start(private_mode=False)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
