import Foundation

/// Embedded offline HTML5 classroom live viewer for the embedded host.
enum CollabWebViewerHTML {
    static let content = ###"""
<!doctype html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no,viewport-fit=cover">
<title>SampiFolio 实时课堂观看</title>
<style>
  :root {
    --bg: #16181c;
    --bar: rgba(28, 31, 37, 0.82);
    --border: rgba(255, 255, 255, 0.12);
    --fg: #f3f4f6;
    --muted: #9ca3af;
    --accent: #409cff;
    --ok: #22c55e;
    --warn: #f59e0b;
    --err: #ef4444;
  }
  @media (prefers-color-scheme: light) {
    :root {
      --bg: #eae9e4;
      --bar: rgba(255, 255, 255, 0.84);
      --border: rgba(0, 0, 0, 0.10);
      --fg: #111827;
      --muted: #6b7280;
      --accent: #007aff;
    }
  }
  * { box-sizing: border-box; -webkit-tap-highlight-color: transparent; }
  html, body {
    margin: 0; padding: 0; width: 100%; height: 100%;
    overflow: hidden; background: var(--bg); color: var(--fg);
    font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", sans-serif;
    touch-action: none; user-select: none;
  }
  #stage {
    position: fixed; inset: 0; overflow: hidden;
    display: flex; align-items: center; justify-content: center;
  }
  .layer {
    position: absolute; left: 0; top: 0;
    transform-origin: 0 0; will-change: transform;
    pointer-events: none;
  }
  #baseCanvas {
    box-shadow: 0 12px 38px rgba(0,0,0,0.28);
    border-radius: 6px;
    background: #fff;
  }
  #topBar {
    position: fixed; top: max(12px, env(safe-area-inset-top)); left: 50%;
    transform: translateX(-50%);
    display: flex; align-items: center; gap: 8px;
    padding: 6px 12px; border-radius: 999px;
    background: var(--bar); border: 1px solid var(--border);
    backdrop-filter: blur(18px); -webkit-backdrop-filter: blur(18px);
    box-shadow: 0 6px 24px rgba(0,0,0,0.16);
    font-size: 13px; max-width: calc(100vw - 24px); white-space: nowrap;
    z-index: 20;
  }
  .dot {
    width: 8px; height: 8px; border-radius: 50%;
    background: var(--warn); flex: 0 0 auto;
    transition: background 0.2s ease;
  }
  .dot.ok { background: var(--ok); }
  .dot.err { background: var(--err); }
  .sep { width: 1px; height: 14px; background: var(--border); flex: 0 0 auto; }
  .btn {
    border: 0; background: transparent; color: var(--fg);
    font-size: 13px; font-weight: 500; padding: 5px 9px;
    border-radius: 999px; cursor: pointer; display: inline-flex;
    align-items: center; gap: 4px;
  }
  .btn:hover { background: rgba(128,128,128,0.16); }
  .btn:disabled { opacity: 0.35; cursor: default; }
  .btn.primary {
    background: var(--accent); color: #fff; font-weight: 600;
  }
  #followBanner {
    position: fixed; top: calc(max(12px, env(safe-area-inset-top)) + 52px); left: 50%;
    transform: translateX(-50%);
    padding: 7px 16px; border-radius: 999px; border: 0;
    background: var(--accent); color: #fff;
    font-size: 13px; font-weight: 600; cursor: pointer;
    box-shadow: 0 6px 20px rgba(0, 122, 255, 0.32);
    z-index: 20; display: none;
  }
  #bottomBar {
    position: fixed; bottom: max(14px, env(safe-area-inset-bottom)); left: 50%;
    transform: translateX(-50%);
    display: flex; align-items: center; gap: 6px;
    padding: 5px 10px; border-radius: 999px;
    background: var(--bar); border: 1px solid var(--border);
    backdrop-filter: blur(18px); -webkit-backdrop-filter: blur(18px);
    box-shadow: 0 6px 24px rgba(0,0,0,0.14);
    font-size: 12px; z-index: 20;
  }
  #emptyHint {
    position: fixed; inset: 0; display: flex; flex-direction: column;
    align-items: center; justify-content: center; gap: 8px;
    color: var(--muted); font-size: 14px; pointer-events: none; z-index: 5;
  }
  #roomBadge { font-variant-numeric: tabular-nums; font-weight: 600; }
  #viewerCount, #pageIndicator { font-variant-numeric: tabular-nums; color: var(--muted); }
</style>
</head>
<body>
<div id="stage">
  <canvas id="baseCanvas" class="layer"></canvas>
  <canvas id="liveCanvas" class="layer"></canvas>
</div>

<div id="emptyHint">
  <div style="font-weight:600;color:var(--fg);">等待老师端推送页面…</div>
  <div id="emptySub">连接后将自动同步当前板书与实时笔迹</div>
</div>

<div id="topBar">
  <span id="connDot" class="dot" title="连接状态"></span>
  <span id="roomBadge">------</span>
  <span class="sep"></span>
  <span id="viewerCount">观看 0</span>
  <span class="sep"></span>
  <span id="modeLabel" style="color:var(--accent);font-weight:600;">跟随老师</span>
</div>

<button id="followBanner" type="button">回到老师视角</button>

<div id="bottomBar">
  <button id="prevPage" class="btn" type="button" title="上一页">‹ 上页</button>
  <span id="pageIndicator">1 / 1</span>
  <button id="nextPage" class="btn" type="button" title="下一页">下页 ›</button>
  <span class="sep"></span>
  <button id="shotBtn" class="btn" type="button" title="保存当前页截图">截图</button>
  <button id="fsBtn" class="btn" type="button" title="切换全屏">全屏</button>
</div>

<script>
(() => {
  'use strict';
  const match = location.pathname.match(/\/r\/([0-9]{6})/);
  const room = match ? match[1] : (new URLSearchParams(location.search).get('room') || '');
  const query = new URLSearchParams(location.search);
  const viewToken = query.get('t') || '';
  const wsProto = location.protocol === 'https:' ? 'wss:' : 'ws:';
  const requestedPort = query.get('ws') || location.port;
  const wsPort = /^[0-9]{1,5}$/.test(requestedPort) && +requestedPort > 0 && +requestedPort <= 65535
    ? requestedPort : location.port;
  const hostWithPort = wsPort ? `${location.hostname}:${wsPort}` : location.hostname;
  const wsURL = `${wsProto}//${hostWithPort}/ws`;
  const clientId = 'web-' + Math.random().toString(36).slice(2, 10) + Date.now().toString(36);

  const stage = document.getElementById('stage');
  const baseCanvas = document.getElementById('baseCanvas');
  const liveCanvas = document.getElementById('liveCanvas');
  const baseCtx = baseCanvas.getContext('2d');
  const liveCtx = liveCanvas.getContext('2d');
  const connDot = document.getElementById('connDot');
  const roomBadge = document.getElementById('roomBadge');
  const viewerCountEl = document.getElementById('viewerCount');
  const modeLabel = document.getElementById('modeLabel');
  const followBanner = document.getElementById('followBanner');
  const emptyHint = document.getElementById('emptyHint');
  const emptySub = document.getElementById('emptySub');
  const prevPageBtn = document.getElementById('prevPage');
  const nextPageBtn = document.getElementById('nextPage');
  const pageIndicator = document.getElementById('pageIndicator');
  const shotBtn = document.getElementById('shotBtn');
  const fsBtn = document.getElementById('fsBtn');

  roomBadge.textContent = room || '未指定';

  let pageW = 1190, pageH = 1684;
  let currentPage = 0;
  let currentEpoch = 0;
  let imageLoadSeq = 0;
  let loadedRevByPage = new Map();
  let latestRequestedRevByPage = new Map();
  let latestReqSeqByPage = new Map();
  let pageMetas = new Map();
  let hostPage = 0;
  let hostViewport = null;
  let followTeacher = true;

  // Live strokes: Map<seq, {page, seq, rev, tool, color, alpha, width, points, ended}>
  const liveStrokes = new Map();
  // Laser trail: Array<{x, y, color, t}>
  let laserTrail = [];
  let laserEndedAt = 0;
  let lastImg = null;

  // Camera state (screen transform from world coordinates)
  let cam = { cx: pageW / 2, cy: pageH / 2, scale: 0.5 };
  let targetCam = { cx: pageW / 2, cy: pageH / 2, scale: 0.5 };

  function resizeCanvases() {
    const dpr = Math.min(window.devicePixelRatio || 1, 3);
    if (baseCanvas.width !== pageW || baseCanvas.height !== pageH) {
      baseCanvas.width = pageW;
      baseCanvas.height = pageH;
      baseCanvas.style.width = `${pageW}px`;
      baseCanvas.style.height = `${pageH}px`;
    }
    const targetLiveW = Math.max(1, Math.round(pageW * dpr));
    const targetLiveH = Math.max(1, Math.round(pageH * dpr));
    if (liveCanvas.width !== targetLiveW || liveCanvas.height !== targetLiveH) {
      liveCanvas.width = targetLiveW;
      liveCanvas.height = targetLiveH;
      liveCanvas.style.width = `${pageW}px`;
      liveCanvas.style.height = `${pageH}px`;
    }
    liveCtx.setTransform(dpr, 0, 0, dpr, 0, 0);
    if (lastImg) {
      baseCtx.clearRect(0, 0, pageW, pageH);
      baseCtx.drawImage(lastImg, 0, 0, pageW, pageH);
    }
    applyTransform();
  }

  function fitPageToStage() {
    const sw = stage.clientWidth || window.innerWidth;
    const sh = stage.clientHeight || window.innerHeight;
    const padX = 24, padY = 120;
    const s = Math.max(0.15, Math.min((sw - padX * 2) / pageW, (sh - padY) / pageH));
    cam = { cx: pageW / 2, cy: pageH / 2, scale: s };
    targetCam = { ...cam };
    applyTransform();
  }

  function applyTransform() {
    const sw = stage.clientWidth || window.innerWidth;
    const sh = stage.clientHeight || window.innerHeight;
    const tx = sw * 0.5 - cam.cx * cam.scale;
    const ty = sh * 0.5 - cam.cy * cam.scale;
    const t = `translate3d(${tx}px, ${ty}px, 0) scale(${cam.scale})`;
    baseCanvas.style.transform = t;
    liveCanvas.style.transform = t;
  }

  function setFollowMode(follow) {
    followTeacher = follow;
    modeLabel.textContent = follow ? '跟随老师' : '自由浏览';
    modeLabel.style.color = follow ? 'var(--accent)' : 'var(--muted)';
    followBanner.style.display = follow ? 'none' : 'inline-block';
    if (follow) {
      if (currentPage !== hostPage && pageMetas.has(hostPage)) {
        switchToPage(hostPage, false);
      }
      if (hostViewport) {
        targetCam = { cx: hostViewport.centerX, cy: hostViewport.centerY, scale: hostViewport.scale };
      } else {
        fitPageToStage();
      }
    }
  }

  function updatePageButtons() {
    const keys = Array.from(pageMetas.keys()).sort((a, b) => a - b);
    const total = Math.max(1, keys.length);
    const idx = Math.max(0, keys.indexOf(currentPage));
    pageIndicator.textContent = `${currentPage + 1} / ${Math.max(total, currentPage + 1)}`;
    prevPageBtn.disabled = keys.length <= 1 || idx <= 0;
    nextPageBtn.disabled = keys.length <= 1 || idx >= keys.length - 1;
  }

  function withToken(url) {
    if (!viewToken || /[?&]t=/.test(url)) return url;
    return `${url}${url.includes('?') ? '&' : '?'}t=${encodeURIComponent(viewToken)}`;
  }

  function resetNotebookSession(nextEpoch) {
    currentEpoch = nextEpoch;
    imageLoadSeq += 1;
    currentPage = 0;
    hostPage = 0;
    hostViewport = null;
    lastImg = null;
    loadedRevByPage.clear();
    latestRequestedRevByPage.clear();
    latestReqSeqByPage.clear();
    pageMetas.clear();
    liveStrokes.clear();
    laserTrail = [];
    baseCtx.clearRect(0, 0, pageW, pageH);
    liveCtx.clearRect(0, 0, pageW, pageH);
    emptyHint.style.display = 'flex';
    updatePageButtons();
  }

  function loadPageSnapshot(meta) {
    if (!meta || meta.page !== currentPage) return;
    if (meta.epoch != null && meta.epoch !== currentEpoch && currentEpoch !== 0) return;
    const rev = meta.rev ?? 0;
    const knownLoaded = loadedRevByPage.get(meta.page) ?? -1;
    if (rev < knownLoaded || rev < (latestRequestedRevByPage.get(meta.page) ?? -1)) return;
    const reqEpoch = currentEpoch;
    const reqSeq = ++imageLoadSeq;
    latestReqSeqByPage.set(meta.page, reqSeq);
    const prevRequested = latestRequestedRevByPage.get(meta.page) ?? -1;
    latestRequestedRevByPage.set(meta.page, Math.max(prevRequested, rev));

    const epochParam = meta.epoch != null ? `&e=${encodeURIComponent(meta.epoch)}` : '';
    const rawUrl = meta.url || `/api/rooms/${encodeURIComponent(room)}/pages/${meta.page}?rev=${rev}${epochParam}`;
    const url = withToken(rawUrl);
    const img = new Image();
    img.crossOrigin = 'anonymous';
    img.onload = () => {
      const alreadyLoaded = loadedRevByPage.get(meta.page) ?? -1;
      const newestRequested = latestRequestedRevByPage.get(meta.page) ?? -1;
      const activeSeq = latestReqSeqByPage.get(meta.page) ?? -1;
      if (reqEpoch !== currentEpoch || meta.page !== currentPage || rev < alreadyLoaded || rev < newestRequested) return;
      if (reqSeq !== activeSeq) return;
      pageW = Math.max(1, Math.round(meta.width || img.naturalWidth || 1190));
      pageH = Math.max(1, Math.round(meta.height || img.naturalHeight || 1684));
      lastImg = img;
      emptyHint.style.display = 'none';
      resizeCanvases();
      baseCtx.clearRect(0, 0, pageW, pageH);
      baseCtx.drawImage(img, 0, 0, pageW, pageH);

      loadedRevByPage.set(meta.page, rev);

      // Deduplicate: drop live strokes already baked into loadedRev.
      for (const [seq, st] of liveStrokes.entries()) {
        if (st.page === meta.page && st.ended && (st.rev || 0) <= rev) {
          liveStrokes.delete(seq);
        }
      }
      if (alreadyLoaded < 0 && !hostViewport) {
        fitPageToStage();
      }
    };
    img.src = url;
  }

  function switchToPage(pageIdx, manual) {
    if (manual) setFollowMode(false);
    currentPage = pageIdx;
    lastImg = null;
    baseCtx.clearRect(0, 0, pageW, pageH);
    const meta = pageMetas.get(pageIdx);
    if (meta) {
      loadPageSnapshot(meta);
    }
    updatePageButtons();
  }

  function fetchPagesList() {
    if (!room) return;
    const socket = ws;
    fetch(withToken(`/api/rooms/${encodeURIComponent(room)}/pages`), { cache: 'no-store' })
      .then(r => r.ok ? r.json() : null)
      .then(data => {
        if (socket !== ws || !data || !Array.isArray(data.pages)) return;
        if (data.epoch < currentEpoch) return;
        if (typeof data.epoch === 'number' && data.epoch !== currentEpoch) {
          resetNotebookSession(data.epoch);
        }
        for (const p of data.pages) {
          if (p.epoch != null && p.epoch !== currentEpoch) continue;
          if ((pageMetas.get(p.page)?.rev ?? -1) < p.rev) pageMetas.set(p.page, p);
        }
        updatePageButtons();
        if (followTeacher && pageMetas.has(currentPage) && !lastImg) {
          loadPageSnapshot(pageMetas.get(currentPage));
        }
      })
      .catch(() => {});
  }

  function renderLiveLayer() {
    liveCtx.clearRect(0, 0, pageW, pageH);
    liveCtx.lineCap = 'round';
    liveCtx.lineJoin = 'round';

    for (const st of liveStrokes.values()) {
      if (st.page !== currentPage || !st.points || st.points.length === 0) continue;
      if (st.tool === 'eraser') continue;
      liveCtx.save();
      liveCtx.globalAlpha = st.tool === 'highlighter' ? Math.min(0.45, st.alpha || 0.35) : (st.alpha ?? 1.0);
      liveCtx.strokeStyle = st.color || '#1f2937';
      liveCtx.lineWidth = Math.max(1, st.width || 3.0);
      liveCtx.beginPath();
      const pts = st.points;
      liveCtx.moveTo(pts[0][0], pts[0][1]);
      for (let i = 1; i < pts.length; i++) {
        const prev = pts[i - 1], cur = pts[i];
        const mx = (prev[0] + cur[0]) * 0.5, my = (prev[1] + cur[1]) * 0.5;
        liveCtx.quadraticCurveTo(prev[0], prev[1], mx, my);
      }
      if (pts.length === 1) {
        liveCtx.lineTo(pts[0][0] + 0.1, pts[0][1] + 0.1);
      } else {
        const last = pts[pts.length - 1];
        liveCtx.lineTo(last[0], last[1]);
      }
      liveCtx.stroke();
      liveCtx.restore();
    }

    // 600ms fading laser trail
    const now = performance.now();
    laserTrail = laserTrail.filter(pt => now - pt.t < 600);
    if (laserTrail.length > 0) {
      for (let i = 1; i < laserTrail.length; i++) {
        const a = laserTrail[i - 1], b = laserTrail[i];
        const age = (now - b.t) / 600;
        const alpha = Math.max(0, 1 - age);
        liveCtx.save();
        liveCtx.strokeStyle = b.color || '#ef4444';
        liveCtx.globalAlpha = alpha * 0.85;
        liveCtx.lineWidth = 6 * alpha + 2;
        liveCtx.beginPath();
        liveCtx.moveTo(a.x, a.y);
        liveCtx.lineTo(b.x, b.y);
        liveCtx.stroke();
        liveCtx.restore();
      }
      const head = laserTrail[laserTrail.length - 1];
      const ha = Math.max(0, 1 - (now - head.t) / 600);
      liveCtx.save();
      liveCtx.fillStyle = head.color || '#ef4444';
      liveCtx.globalAlpha = ha;
      liveCtx.beginPath();
      liveCtx.arc(head.x, head.y, 7, 0, Math.PI * 2);
      liveCtx.fill();
      liveCtx.restore();
    }
  }

  function tick() {
    if (followTeacher) {
      const k = 0.22;
      cam.cx += (targetCam.cx - cam.cx) * k;
      cam.cy += (targetCam.cy - cam.cy) * k;
      cam.scale += (targetCam.scale - cam.scale) * k;
      applyTransform();
    }
    renderLiveLayer();
    requestAnimationFrame(tick);
  }
  requestAnimationFrame(tick);

  // Gestures: wheel zoom, pointer drag, touch pinch-zoom
  const pointers = new Map();
  let lastPinchDist = 0;

  stage.addEventListener('wheel', e => {
    e.preventDefault();
    setFollowMode(false);
    const factor = e.deltaY < 0 ? 1.12 : 1 / 1.12;
    const nextScale = Math.max(0.15, Math.min(8.0, cam.scale * factor));
    const sw = stage.clientWidth, sh = stage.clientHeight;
    const wx = (e.clientX - sw * 0.5) / cam.scale + cam.cx;
    const wy = (e.clientY - sh * 0.5) / cam.scale + cam.cy;
    cam.scale = nextScale;
    cam.cx = wx - (e.clientX - sw * 0.5) / cam.scale;
    cam.cy = wy - (e.clientY - sh * 0.5) / cam.scale;
    targetCam = { ...cam };
    applyTransform();
  }, { passive: false });

  stage.addEventListener('pointerdown', e => {
    pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
    stage.setPointerCapture(e.pointerId);
    if (pointers.size === 2) {
      const [a, b] = Array.from(pointers.values());
      lastPinchDist = Math.hypot(a.x - b.x, a.y - b.y);
    }
  });
  stage.addEventListener('pointermove', e => {
    const prev = pointers.get(e.pointerId);
    if (!prev) return;
    const cur = { x: e.clientX, y: e.clientY };
    pointers.set(e.pointerId, cur);
    if (pointers.size === 1) {
      const dx = cur.x - prev.x, dy = cur.y - prev.y;
      if (Math.hypot(dx, dy) > 1.5) {
        setFollowMode(false);
        cam.cx -= dx / cam.scale;
        cam.cy -= dy / cam.scale;
        targetCam = { ...cam };
        applyTransform();
      }
    } else if (pointers.size === 2) {
      const [a, b] = Array.from(pointers.values());
      const dist = Math.hypot(a.x - b.x, a.y - b.y);
      if (lastPinchDist > 8) {
        setFollowMode(false);
        cam.scale = Math.max(0.15, Math.min(8.0, cam.scale * (dist / lastPinchDist)));
        targetCam = { ...cam };
        applyTransform();
      }
      lastPinchDist = dist;
    }
  });
  const endPtr = e => {
    pointers.delete(e.pointerId);
    if (pointers.size < 2) lastPinchDist = 0;
  };
  stage.addEventListener('pointerup', endPtr);
  stage.addEventListener('pointercancel', endPtr);

  followBanner.addEventListener('click', () => setFollowMode(true));
  prevPageBtn.addEventListener('click', () => {
    const keys = Array.from(pageMetas.keys()).sort((a, b) => a - b);
    const idx = keys.indexOf(currentPage);
    if (idx > 0) switchToPage(keys[idx - 1], true);
  });
  nextPageBtn.addEventListener('click', () => {
    const keys = Array.from(pageMetas.keys()).sort((a, b) => a - b);
    const idx = keys.indexOf(currentPage);
    if (idx >= 0 && idx < keys.length - 1) switchToPage(keys[idx + 1], true);
  });
  fsBtn.addEventListener('click', () => {
    if (!document.fullscreenElement) {
      document.documentElement.requestFullscreen?.().catch(() => {});
    } else {
      document.exitFullscreen?.().catch(() => {});
    }
  });
  shotBtn.addEventListener('click', () => {
    const out = document.createElement('canvas');
    out.width = pageW; out.height = pageH;
    const octx = out.getContext('2d');
    octx.drawImage(baseCanvas, 0, 0);
    octx.drawImage(liveCanvas, 0, 0);
    out.toBlob(blob => {
      if (!blob) return;
      const a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = `SampiFolio-${room}-p${currentPage + 1}.png`;
      a.click();
      setTimeout(() => URL.revokeObjectURL(a.href), 1500);
    }, 'image/png');
  });

  window.addEventListener('resize', () => {
    resizeCanvases();
    if (followTeacher && !hostViewport) fitPageToStage();
    else applyTransform();
  });

  // WebSocket with exponential backoff (1s -> 2s -> 4s)
  let ws = null;
  let retryMs = 1000;
  function connect() {
    if (!room) {
      connDot.className = 'dot err';
      emptySub.textContent = '链接中缺少 6 位房间码';
      return;
    }
    connDot.className = 'dot';
    try {
      ws = new WebSocket(wsURL);
    } catch {
      scheduleReconnect();
      return;
    }
    ws.onopen = () => {
      // The host replays complete live strokes when a socket rejoins.
      liveStrokes.clear();
      laserTrail = [];
      retryMs = 1000;
      connDot.className = 'dot ok';
      ws.send(JSON.stringify({
        type: 'join',
        room,
        create: false,
        id: clientId,
        name: '浏览器观众',
        client: 'web',
        viewToken
      }));
      fetchPagesList();
    };
    ws.onmessage = ev => {
      let msg;
      try { msg = JSON.parse(ev.data); } catch { return; }
      handleMessage(msg);
    };
    ws.onerror = () => { connDot.className = 'dot err'; };
    ws.onclose = () => {
      ws = null;
      latestReqSeqByPage.clear();
      connDot.className = 'dot err';
      scheduleReconnect();
    };
  }
  function scheduleReconnect() {
    const delay = retryMs;
    retryMs = Math.min(4000, retryMs * 2);
    setTimeout(connect, delay);
  }

  function handleMessage(msg) {
    switch (msg.type) {
      case 'error':
        emptySub.textContent = msg.message || '连接被拒绝';
        connDot.className = 'dot err';
        break;
      case 'members':
        viewerCountEl.textContent = `观看 ${msg.webViewers ?? 0}`;
        break;
      case 'web_notebook_reset': {
        const nextEpoch = typeof msg.epoch === 'number' ? msg.epoch : (currentEpoch + 1);
        if (nextEpoch > currentEpoch) {
          resetNotebookSession(nextEpoch);
        }
        break;
      }
      case 'web_page_meta': {
        if (msg.epoch < currentEpoch) return;
        if (typeof msg.epoch === 'number' && msg.epoch !== currentEpoch) {
          resetNotebookSession(msg.epoch);
        }
        const meta = {
          page: msg.page | 0,
          rev: Number(msg.rev ?? 0),
          epoch: typeof msg.epoch === 'number' ? msg.epoch : currentEpoch,
          width: msg.width || 1190,
          height: msg.height || 1684,
          url: msg.url
        };
        if (meta.rev < (pageMetas.get(meta.page)?.rev ?? -1)) return;
        pageMetas.set(meta.page, meta);
        hostPage = meta.page;
        updatePageButtons();
        if (followTeacher) {
          if (currentPage !== meta.page) {
            currentPage = meta.page;
            lastImg = null;
            baseCtx.clearRect(0, 0, pageW, pageH);
            updatePageButtons();
          }
          loadPageSnapshot(meta);
        } else if (meta.page === currentPage) {
          loadPageSnapshot(meta);
        }
        break;
      }
      case 'web_stroke_live': {
        const seq = msg.seq;
        if (seq == null || !Array.isArray(msg.points)) return;
        let st = liveStrokes.get(seq);
        if (!st) {
          st = {
            page: msg.page | 0,
            seq,
            rev: Number(msg.rev ?? 0),
            tool: msg.tool || 'pen',
            color: msg.color || '#1f2937',
            alpha: msg.alpha ?? 1.0,
            width: msg.width || 3.0,
            points: [],
            ended: false
          };
          if (liveStrokes.size >= 64) liveStrokes.delete(liveStrokes.keys().next().value);
          liveStrokes.set(seq, st);
        }
        if (st.ended) return;
        for (const p of msg.points) {
          if (st.points.length >= 4096) break;
          if (Array.isArray(p) && p.length >= 2) st.points.push([p[0], p[1]]);
        }
        if (msg.rev != null) st.rev = Number(msg.rev ?? 0);
        break;
      }
      case 'web_stroke_end': {
        const st = liveStrokes.get(msg.seq);
        if (st) {
          st.ended = true;
          if (msg.rev != null) st.rev = Number(msg.rev ?? 0);
        }
        break;
      }
      case 'web_laser': {
        const now = performance.now();
        if (msg.ended) {
          laserEndedAt = now;
          break;
        }
        if (Array.isArray(msg.points) && (msg.page | 0) === currentPage) {
          const color = msg.color || '#ef4444';
          for (const p of msg.points) {
            if (Array.isArray(p) && p.length >= 2) {
              laserTrail.push({ x: p[0], y: p[1], color, t: now });
            }
          }
        }
        break;
      }
      case 'viewport_sync': {
        if (!msg.body) break;
        let pkt;
        try { pkt = JSON.parse(msg.body); } catch { break; }
        const vp = pkt && pkt.viewport;
        if (!vp || !Number.isFinite(vp.centerX) || !Number.isFinite(vp.centerY) || !Number.isFinite(vp.scale) || vp.scale < 0.1 || vp.scale > 8.0) break;
        hostViewport = vp;
        if (typeof vp.pageIndex === 'number') hostPage = vp.pageIndex;
        if (followTeacher) {
          if (currentPage !== hostPage && pageMetas.has(hostPage)) {
            switchToPage(hostPage, false);
          }
          targetCam = { cx: vp.centerX, cy: vp.centerY, scale: vp.scale };
        }
        break;
      }
      default:
        break;
    }
  }

  resizeCanvases();
  fitPageToStage();
  connect();
})();
</script>
</body>
</html>
"""###
}
