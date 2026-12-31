// SPDX-License-Identifier: MPL-2.0
// "Report a bug": a non-modal panel (gear menu, or Alt+Shift+B; Alt+Shift+S takes a screenshot) that stays open while the user works.
// It hangs off <html>, outside <body>, so Turbolinks visits keep it, its captures and the screen share. All styles are in its own shadow
// root; user text is only ever written with textContent / value. Server: BugReportsController.
(function () {
  'use strict';

  if (window.__obtBug) return;
  window.__obtBug = true;

  const MAX_SHOTS = 10;
  const MAX_FILE = 10 * 1024 * 1024;
  const MAX_REPORT = 30 * 1024 * 1024;
  const RECORD_MS = 10000;
  const IDLE_MS = 5 * 60 * 1000;
  const TTL_MS = 4 * 60 * 60 * 1000;
  const IMAGE_TYPES = ['image/png', 'image/jpeg', 'image/webp'];
  const WARNING = 'Title and description are posted PUBLICLY on GitHub. No names, unpublished data or sample IDs. ' +
    'Screenshots and video stay on the lab server.';

  const meta = (name) => (document.querySelector(`meta[name="${name}"]`) || {}).content || null;
  const emptyDraft = () => ({ title: '', expected: '', saw: '', shots: [], video: null, surface: '', preview: null });
  const textKey = (d) => JSON.stringify([d.title, d.expected, d.saw]);

  let userId = meta('current-user-id');
  let draft = emptyDraft();
  let host = null;
  let ui = null;
  let stream = null;
  let video = null; // hidden <video> fed by the stream, for screenshots
  let recorder = null;
  let idleTimer = null;
  let saveTimer = null;
  let generation = 0; // bumped on reset: late async results of an earlier draft are dropped
  let busy = false;
  let closes = 0; // bumped by the close button: a capture still waiting for the share picker is then dropped
  let sharing = null; // the one share request in flight
  let starting = false; // a recording waiting to start
  let urls = [];

  // ---- draft (IndexedDB) ---------------------------------------------------------------------------------------------------------
  function openDb() {
    return new Promise((resolve, reject) => {
      const req = indexedDB.open('obt-bug', 1);
      req.onupgradeneeded = () => req.result.createObjectStore('drafts');
      req.onsuccess = () => {
        req.result.onversionchange = () => req.result.close(); // the sign-in page deletes the database
        resolve(req.result);
      };
      req.onerror = () => reject(req.error);
    });
  }

  async function withStore(mode, fn) {
    if (!window.indexedDB) return null;
    try {
      const db = await openDb();
      return await new Promise((resolve, reject) => {
        const tx = db.transaction('drafts', mode);
        const result = fn(tx.objectStore('drafts'));
        tx.oncomplete = () => { db.close(); resolve(result && result.result); };
        tx.onerror = tx.onabort = () => { db.close(); reject(tx.error); };
      });
    } catch (e) {
      return null; // private windows and full disks: the report still works, only the draft is not kept
    }
  }

  function saveDraft() {
    clearTimeout(saveTimer);
    if (!userId) return;
    const empty = !draft.title && !draft.expected && !draft.saw && !draft.shots.length && !draft.video;
    const record = { ...draft, shots: draft.shots.slice(), savedAt: Date.now() };
    const key = userId;
    withStore('readwrite', (store) => (empty ? store.delete(key) : store.put(record, key)));
  }

  function saveSoon() {
    clearTimeout(saveTimer);
    saveTimer = setTimeout(saveDraft, 300);
  }

  async function loadDraft() {
    const gen = generation;
    const key = userId;
    await withStore('readwrite', (store) => {
      store.openCursor().onsuccess = (e) => {
        const cursor = e.target.result;
        if (!cursor) return;
        if (cursor.key !== key || Date.now() - cursor.value.savedAt > TTL_MS) cursor.delete();
        cursor.continue();
      };
    });
    const saved = await withStore('readonly', (store) => store.get(key));
    if (saved && gen === generation && !draft.shots.length && !draft.video && !draft.title && !draft.saw && !draft.expected) {
      draft = { ...emptyDraft(), ...saved, surface: stream ? draft.surface : saved.surface || '' };
      if (ui) fill();
    }
  }

  // ---- panel ---------------------------------------------------------------------------------------------------------------------
  // jQuery (Bootstrap modals keep the focus inside themselves) watches focus in the capture phase on the document: stop it above that.
  ['focus', 'focusin'].forEach((type) => {
    window.addEventListener(type, (e) => { if (host && e.target === host) e.stopPropagation(); }, true);
  });

  const CSS = `
    :host { all: initial; color-scheme: inherit; } /* all: initial also resets color-scheme: keep the page's, so light-dark() follows it */
    * { box-sizing: border-box; font-family: system-ui, sans-serif; font-size: 13px; line-height: 1.4; }
    .panel { position: fixed; right: 16px; bottom: 16px; width: 360px; max-width: calc(100vw - 24px); max-height: calc(100vh - 100px);
      overflow: auto; background: #fff; background: light-dark(#fff, #1b212b); color: #1d2939; color: light-dark(#1d2939, #e5e7eb); border: 1px solid #98a2b3; border: 1px solid light-dark(#98a2b3, #343c49); border-radius: 8px;
      box-shadow: 0 8px 30px rgba(0,0,0,.25); padding: 12px; }
    header { display: flex; align-items: center; gap: 6px; margin-bottom: 8px; }
    header b { flex: 1; font-size: 15px; }
    label { display: block; margin: 6px 0 2px; font-weight: 600; }
    input[type=text], textarea { width: 100%; border: 1px solid #98a2b3; border: 1px solid light-dark(#98a2b3, #6b7486); border-radius: 4px; padding: 6px; background: #fff; background: light-dark(#fff, #1b212b); color: #1d2939; color: light-dark(#1d2939, #e5e7eb); }
    textarea { resize: vertical; min-height: 54px; }
    button { border: 1px solid #98a2b3; border: 1px solid light-dark(#98a2b3, #6b7486); border-radius: 4px; background: #f2f4f7; background: light-dark(#f2f4f7, #14181f); color: #1d2939; color: light-dark(#1d2939, #e5e7eb); padding: 5px 9px; cursor: pointer; }
    button.primary { background: #104da9; border-color: #104da9; color: #fff; }
    button:disabled { opacity: .5; cursor: default; }
    .row { display: flex; flex-wrap: wrap; gap: 6px; margin: 8px 0; }
    .media { display: flex; flex-wrap: wrap; gap: 6px; }
    .shot { position: relative; }
    .shot img { width: 76px; height: 50px; object-fit: cover; border: 1px solid #98a2b3; border: 1px solid light-dark(#98a2b3, #343c49); border-radius: 4px; display: block; }
    .shot button, .clip button { position: absolute; top: 0; right: 0; padding: 0 5px; }
    .clip { position: relative; width: 100%; }
    .clip video { width: 100%; max-height: 180px; background: #000; }
    .note { color: #475467; color: light-dark(#475467, #e5e7eb); margin: 4px 0; }
    .warn { background: #fffaeb; background: light-dark(#fffaeb, #14181f); border: 1px solid #f79009; border: 1px solid light-dark(#f79009, #7c4607); border-radius: 4px; padding: 6px; margin: 6px 0; }
    .status { margin: 6px 0; font-weight: 600; white-space: pre-wrap; }
    .status.error { color: #b42318; color: light-dark(#b42318, #f99080); }
    pre { white-space: pre-wrap; overflow-wrap: anywhere; background: #f2f4f7; background: light-dark(#f2f4f7, #14181f); border-radius: 4px; padding: 6px; margin: 4px 0;
      max-height: 160px; overflow: auto; font-family: ui-monospace, monospace; font-size: 12px; }
    .pill { position: fixed; right: 16px; bottom: 16px; background: #b42318; border-color: #b42318; color: #fff; }
    [hidden] { display: none !important; }
  `;

  function el(tag, props, ...children) {
    const node = document.createElement(tag);
    Object.entries(props || {}).forEach(([k, v]) => {
      if (k.startsWith('on')) node.addEventListener(k.slice(2), v);
      else if (k in node) node[k] = v;
      else node.setAttribute(k, v);
    });
    node.append(...children.filter((c) => c !== null && c !== undefined));
    return node;
  }

  const button = (text, onclick, props) => el('button', { type: 'button', textContent: text, onclick, ...props });

  function build() {
    host = el('div', { id: 'obt-bug-host' });
    host.style.cssText = 'position:fixed;z-index:2147483000;top:0;left:0;width:0;height:0;';
    const root = host.attachShadow({ mode: 'open' });
    // The page's own handlers must not see what happens in the panel: Bootstrap modals would pull the focus back, app hotkeys would fire
    // while typing, and paste handlers would upload a pasted screenshot a second time.
    ['keydown', 'keyup', 'keypress', 'click', 'paste', 'drop', 'dragover'].forEach((type) => {
      host.addEventListener(type, (e) => e.stopPropagation());
    });
    host.addEventListener('input', touch);
    host.addEventListener('paste', onPaste, true);

    const field = (name, label, tag, max) => {
      const input = el(tag, { id: `bug-${name}`, maxLength: max, ...(tag === 'input' ? { type: 'text' } : { rows: 3 }) });
      input.addEventListener('input', () => { draft[name] = input.value; render(); saveSoon(); });
      ui.fields[name] = input;
      return [el('label', { htmlFor: `bug-${name}`, textContent: label }), input];
    };

    ui = { fields: {} };
    ui.file = el('input', { type: 'file', accept: IMAGE_TYPES.join(','), multiple: true, hidden: true });
    ui.file.addEventListener('change', () => { addImages([...ui.file.files]); ui.file.value = ''; });
    ui.shotButton = button('Screenshot', () => screenshot(), { title: 'Alt+Shift+S' });
    ui.recordButton = button('Record 10 s', () => record());
    ui.media = el('div', { className: 'media' });
    ui.clip = el('div', { className: 'clip' });
    ui.surface = el('div', { className: 'warn', hidden: true,
      textContent: 'You are sharing a whole screen: other windows can appear in screenshots and video. Share this tab instead.' });
    ui.previewButton = button('Preview the text', () => preview());
    ui.preview = el('div', { hidden: true });
    ui.submit = button('Save', () => submit(), { className: 'primary' });
    ui.status = el('div', { className: 'status', role: 'status' });
    ui.unsent = el('div');

    ui.panel = el('div', { className: 'panel', role: 'dialog', 'aria-label': 'Report a bug' },
      el('header', {},
        el('b', { textContent: 'Report a bug' }),
        button('Discard', () => discard()),
        button('✕', () => close(), { title: 'Close (the draft is kept)', 'aria-label': 'Close' })),
      ...field('title', 'Title', 'input', 150),
      ...field('expected', 'Expected', 'textarea', 4000),
      ...field('saw', 'What I saw', 'textarea', 4000),
      el('div', { className: 'row' }, ui.shotButton, ui.recordButton, button('Choose images', () => ui.file.click()), ui.file),
      el('div', { className: 'note', textContent: 'You can also paste (Ctrl+V) a screenshot into this panel.' }),
      ui.surface, ui.media, ui.clip,
      el('div', { className: 'row' }, ui.previewButton),
      ui.preview,
      el('div', { className: 'row' }, ui.submit),
      ui.status, ui.unsent);
    ui.pill = button('Recording… stop', () => stopRecording(), { className: 'pill', hidden: true });
    root.append(el('style', { textContent: CSS }), ui.panel, ui.pill);
    document.documentElement.append(host);
    fill();
  }

  function fill() {
    Object.entries(ui.fields).forEach(([name, input]) => { input.value = draft[name]; });
    renderMedia();
    render();
  }

  function renderMedia() {
    urls.forEach((u) => URL.revokeObjectURL(u));
    urls = [];
    const url = (blob) => { urls.push(URL.createObjectURL(blob)); return urls[urls.length - 1]; };
    ui.media.replaceChildren(...draft.shots.map((blob, i) => el('div', { className: 'shot' },
      el('img', { src: url(blob), alt: `Screenshot ${i + 1}` }),
      button('✕', () => { draft.shots.splice(i, 1); changedMedia(); }, { 'aria-label': `Delete screenshot ${i + 1}` }))));
    ui.clip.replaceChildren(...(draft.video ? [
      el('video', { src: url(draft.video), controls: true, muted: true }),
      button('✕', () => { draft.video = null; changedMedia(); }, { 'aria-label': 'Delete recording' }),
    ] : []));
  }

  function changedMedia() {
    touch();
    saveDraft();
    if (!ui) return;
    renderMedia();
    render();
  }

  function render() {
    if (!ui) return;
    const current = draft.preview && draft.preview.key === textKey(draft) ? draft.preview : null;
    ui.preview.hidden = !current;
    if (current) {
      ui.preview.replaceChildren(
        el('div', { className: 'note', textContent: current.posting ? 'Exactly this will be posted:' : 'GitHub posting is off. Saved text:' }),
        el('pre', { textContent: `${current.title}\n\n${current.body}` }),
        el('div', { className: 'warn', textContent: current.posting ? WARNING : 'Nothing leaves the lab server.' }));
    }
    const label = current && (current.posting ? 'Save and post publicly' : 'Save on lab server only');
    ui.submit.textContent = label || 'Preview the text first';
    Object.values(ui.fields).forEach((input) => { input.disabled = busy; });
    ui.submit.disabled = busy || !current || !!recorder;
    ui.previewButton.disabled = busy;
    ui.shotButton.disabled = busy || draft.shots.length >= MAX_SHOTS || !canCapture();
    ui.recordButton.disabled = busy || !canCapture() || !window.MediaRecorder || !!recorder;
    ui.recordButton.textContent = draft.video ? 'Record 10 s again (replaces)' : 'Record 10 s';
    ui.surface.hidden = !(stream && draft.surface === 'monitor');
  }

  function say(text, error) {
    if (!ui) return;
    ui.status.textContent = text || '';
    ui.status.classList.toggle('error', !!error);
  }

  async function open(focus = true) {
    userId = meta('current-user-id');
    if (!userId) return;
    if (!host) {
      build();
      if (!canCapture()) say('Screen capture needs HTTPS. Paste or choose images instead.');
      const gen = generation;
      await loadDraft();
      if (gen !== generation || !host) return; // discarded or signed out meanwhile
      loadUnsent();
    }
    host.hidden = false;
    ui.panel.hidden = !!recorder;
    touch();
    if (focus && !recorder) ui.fields.title.focus({ preventScroll: true });
  }

  function close() {
    closes += 1;
    stopStream();
    if (host) host.hidden = true;
    saveDraft();
  }

  // Forget everything in memory and remove the panel (discard, saved, or another user / signed out).
  function reset() {
    generation += 1;
    clearTimeout(saveTimer);
    clearTimeout(idleTimer);
    stopStream();
    urls.forEach((u) => URL.revokeObjectURL(u));
    urls = [];
    if (host) host.remove();
    host = null;
    ui = null;
    busy = false;
    draft = emptyDraft();
  }

  function discard() {
    const key = userId;
    reset();
    withStore('readwrite', (store) => store.delete(key));
  }

  // ---- capture -------------------------------------------------------------------------------------------------------------------
  const canCapture = () => !!(window.isSecureContext && navigator.mediaDevices && navigator.mediaDevices.getDisplayMedia);

  function touch() {
    clearTimeout(idleTimer);
    idleTimer = setTimeout(() => { if (!recorder) stopStream(); }, IDLE_MS);
  }

  function stopStream() {
    if (recorder && recorder.state !== 'inactive') recorder.stop();
    if (stream) stream.getTracks().forEach((t) => t.stop());
    stream = null;
    if (video) video.srcObject = null;
    video = null;
    render();
  }

  // Must be called straight from a click or key press (browsers require a user gesture to start sharing). Callers that arrive while the
  // browser's picker is open get the same request: a second stream could never be stopped.
  function share() {
    if (stream && stream.getVideoTracks().some((t) => t.readyState === 'live')) return Promise.resolve(stream);
    if (!sharing) sharing = startSharing().finally(() => { sharing = null; });
    return sharing;
  }

  async function startSharing() {
    const gen = generation;
    const shut = closes;
    const next = await navigator.mediaDevices.getDisplayMedia({ preferCurrentTab: true, audio: false, video: true });
    const stop = () => next.getTracks().forEach((t) => t.stop());
    const feed = el('video', { muted: true, playsInline: true });
    feed.srcObject = next;
    try {
      await feed.play();
    } catch (e) {
      stop();
      throw e;
    }
    if (gen !== generation || shut !== closes) {
      stop();
      throw new Error('the panel was closed');
    }
    stream = next;
    video = feed;
    draft.surface = next.getVideoTracks()[0].getSettings().displaySurface || '';
    next.getVideoTracks()[0].addEventListener('ended', () => { if (stream === next) stopStream(); });
    render();
    return next;
  }

  const within = (ms, register) => new Promise((resolve) => {
    const timer = setTimeout(resolve, ms);
    register(() => { clearTimeout(timer); resolve(); });
  });

  let shooting = false;
  async function screenshot() {
    if (!canCapture()) { await open(false); say('Screen capture needs HTTPS. Paste or choose images instead.', true); return; }
    if (shooting || busy) return;
    if (draft.shots.length >= MAX_SHOTS) { say(`At most ${MAX_SHOTS} screenshots.`, true); return; }
    shooting = true;
    const gen = generation;
    const shut = closes;
    const dropped = () => gen !== generation || shut !== closes;
    try {
      await share();
      if (dropped()) return;
      if (host) host.style.visibility = 'hidden';
      // two painted frames without the panel, then a new video frame
      await within(200, (done) => requestAnimationFrame(() => requestAnimationFrame(done)));
      await within(300, (done) => { if (video && video.requestVideoFrameCallback) video.requestVideoFrameCallback(done); });
      if (dropped()) return;
      if (!video) throw new Error('screen sharing ended');
      const width = video.videoWidth;
      const height = video.videoHeight;
      if (!width || !height) throw new Error('no picture yet');
      const scale = Math.min(1, 1920 / width);
      const canvas = el('canvas', { width: Math.round(width * scale), height: Math.round(height * scale) });
      canvas.getContext('2d').drawImage(video, 0, 0, canvas.width, canvas.height);
      const encode = (type, quality) => new Promise((resolve) => canvas.toBlob(resolve, type, quality));
      let blob = await encode('image/png');
      if (blob && blob.size > MAX_FILE) blob = await encode('image/jpeg', 0.9);
      if (dropped() || !blob) return;
      await open(false);
      if (dropped()) return;
      addImages([blob]);
    } catch (e) {
      if (!dropped()) { await open(false); say(`No screenshot: ${e.name === 'NotAllowedError' ? 'screen sharing was not allowed' : e.message}`, true); }
    } finally {
      shooting = false;
      if (host) host.style.visibility = '';
    }
  }

  async function record() {
    if (recorder || starting || busy) return;
    starting = true;
    const gen = generation;
    const shut = closes;
    try {
      await share();
      if (gen !== generation || shut !== closes) return;
      if (!stream) throw new Error('screen sharing ended');
      const type = ['video/webm;codecs=vp9', 'video/webm;codecs=vp8', 'video/webm', 'video/mp4'].find((t) => MediaRecorder.isTypeSupported(t));
      const chunks = [];
      const rec = new MediaRecorder(stream, { ...(type ? { mimeType: type } : {}), videoBitsPerSecond: 2500000 });
      let limit = null;
      rec.ondataavailable = (e) => { if (e.data.size) chunks.push(e.data); };
      rec.onstop = () => {
        clearTimeout(limit);
        if (recorder === rec) recorder = null;
        if (gen !== generation) return;
        const blob = new Blob(chunks, { type: (rec.mimeType || type || 'video/webm').split(';')[0] });
        ui.pill.hidden = true;
        ui.panel.hidden = false;
        if (!blob.size) say('Nothing was recorded.', true);
        else if (blob.size > MAX_FILE) say('The recording is over 10 MB and was not kept.', true);
        else { draft.video = blob; say('Recording added.'); }
        changedMedia();
      };
      rec.start(1000);
      limit = setTimeout(() => stopRecording(), RECORD_MS);
      recorder = rec;
      ui.panel.hidden = true; // keep the panel out of the video; the pill stops early
      ui.pill.hidden = false;
      render();
    } catch (e) {
      if (gen === generation && shut === closes) say(`No recording: ${e.name === 'NotAllowedError' ? 'screen sharing was not allowed' : e.message}`, true);
    } finally {
      starting = false;
    }
  }

  function stopRecording() {
    if (recorder && recorder.state !== 'inactive') recorder.stop();
  }

  function addImages(files) {
    const images = files.filter((f) => IMAGE_TYPES.includes(f.type));
    const fitting = images.filter((f) => f.size > 0 && f.size <= MAX_FILE);
    const taken = fitting.slice(0, MAX_SHOTS - draft.shots.length);
    draft.shots.push(...taken);
    if (taken.length < files.length) say('Some files were not added (PNG, JPEG or WebP, at most 10 MB each, 10 in all).', true);
    else if (taken.length) say(`${draft.shots.length} screenshot${draft.shots.length === 1 ? '' : 's'} attached.`);
    changedMedia();
  }

  function onPaste(e) {
    const files = [...(e.clipboardData ? e.clipboardData.files : [])].filter((f) => f.type.startsWith('image/'));
    if (!files.length) return;
    e.preventDefault();
    addImages(files);
  }

  // ---- server --------------------------------------------------------------------------------------------------------------------
  async function api(path, options = {}) {
    const res = await fetch(`/obt/bug_reports${path}`, {
      credentials: 'same-origin',
      ...options,
      headers: { Accept: 'application/json', 'X-CSRF-Token': meta('csrf-token') || '', ...(options.headers || {}) },
    });
    let data = null;
    try { data = await res.json(); } catch (e) { /* not JSON */ }
    if (!res.ok || !data) throw new Error((data && data.error) || `The server answered ${res.status}; reload the page and try again.`);
    return data;
  }

  async function working(fn) {
    if (busy) return;
    busy = true;
    const gen = generation;
    render();
    try {
      await fn(gen);
    } catch (e) {
      if (gen === generation) say(e.message, true);
    } finally {
      if (gen === generation) { busy = false; render(); }
    }
  }

  const preview = () => working(async (gen) => {
    say('');
    const key = textKey(draft);
    const data = await api('/preview', {
      method: 'POST', headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ title: draft.title, expected: draft.expected, saw: draft.saw }),
    });
    if (gen !== generation) return;
    draft.preview = { ...data, key };
    saveDraft();
  });

  const submit = () => working(async (gen) => {
    const p = draft.preview;
    if (!p || p.key !== textKey(draft) || meta('current-user-id') !== userId) return;
    const size = draft.shots.reduce((sum, b) => sum + b.size, 0) + (draft.video ? draft.video.size : 0);
    if (size > MAX_REPORT) throw new Error('The attachments are over 30 MB together; delete some.');
    const form = new FormData();
    const viewport = `${window.innerWidth}x${window.innerHeight}`;
    Object.entries({ id: p.id, title: draft.title, expected: draft.expected, saw: draft.saw, post: String(p.posting),
      page_path: window.location.pathname, viewport, surface: draft.surface }).forEach(([k, v]) => form.append(k, v));
    draft.shots.forEach((blob, i) => form.append('screenshots[]', blob, `shot-${i + 1}`));
    if (draft.video) form.append('recording', draft.video, 'recording');
    stopStream();
    say('Saving…');
    const result = await api('', { method: 'POST', body: form });
    if (gen !== generation) return;
    saved(result);
  });

  function saved(result) {
    const key = userId;
    draft = emptyDraft();
    clearTimeout(saveTimer);
    withStore('readwrite', (store) => store.delete(key));
    fill();
    say(outcome(result), result.state === 'failed');
    if (result.issue_url) ui.status.append(el('br'), issueLink(result.issue_url));
    loadUnsent();
  }

  function outcome(r) {
    if (r.state === 'sent') return `Saved as ${r.id} and posted to GitHub.`;
    if (r.state === 'failed') return `Saved on the lab server as ${r.id}. Posting to GitHub failed: ${r.error}. You can retry below.`;
    if (r.state === 'pending') return `Saved on the lab server as ${r.id}. Not posted yet; retry below.`;
    return `Saved on the lab server as ${r.id}.`;
  }

  const issueLink = (url) => el('a', { href: url.startsWith('https://') ? url : '#', target: '_blank', rel: 'noopener noreferrer', textContent: url });

  async function loadUnsent() {
    const gen = generation;
    let data;
    try { data = await api('/unsent'); } catch (e) { return; }
    if (gen !== generation || !ui) return;
    ui.unsent.replaceChildren(...(data.reports.length ? [el('label', { textContent: 'Not yet on GitHub' })] : []), ...data.reports.map((r) => el('div', {},
      el('pre', { textContent: `${r.title}\n\n${r.body}` }),
      el('div', { className: 'note', textContent: r.error || 'Not posted yet.' }),
      data.posting ? el('div', { className: 'warn', textContent: WARNING }) : null,
      button('Retry: post publicly', () => retry(r.id), { disabled: !data.posting }))));
  }

  const retry = (id) => working(async (gen) => {
    say('Sending…');
    const result = await api(`/${encodeURIComponent(id)}/retry`, { method: 'POST' });
    if (gen !== generation) return;
    say(outcome(result), result.state !== 'sent');
    if (result.issue_url) ui.status.append(el('br'), issueLink(result.issue_url));
    await loadUnsent();
  });

  // ---- entry points --------------------------------------------------------------------------------------------------------------
  // preventDefault only: the Vue dropdown still gets the click and closes.
  document.addEventListener('click', (e) => {
    if (!e.target.closest || !e.target.closest('a[href$="#obt-bug"]')) return;
    e.preventDefault();
    open();
  }, true);

  document.addEventListener('keydown', (e) => {
    if (!e.altKey || !e.shiftKey || e.ctrlKey || e.metaKey || e.repeat) return;
    if (e.code !== 'KeyB' && e.code !== 'KeyS') return;
    if (!meta('current-user-id')) return;
    e.preventDefault();
    if (e.code === 'KeyB') open();
    else screenshot(); // no click, so open dropdowns stay open in the picture
  }, true);

  // Turbolinks keeps this script: after a sign-out or another sign-in nothing of the previous user may remain.
  document.addEventListener('turbolinks:load', () => {
    const now = meta('current-user-id');
    if (now !== userId) {
      reset();
      userId = now;
      if (userId) loadDraft();
    }
  });

  window.addEventListener('pagehide', () => { if (host) saveDraft(); });

  if (userId) loadDraft(); // purges other users' and expired drafts
})();
