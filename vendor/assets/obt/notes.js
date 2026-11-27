// SPDX-License-Identifier: MPL-2.0
// Markdown Notes panel: WYSIWYG editor (Toast UI), autosave, import/export of .md files.
(function () {
  'use strict';
  var SAVE_DELAY = 700;          // ms after the last edit
  var MAX_BYTES = 1000000;       // matches SciNote's rich-text limit
  var RETRY = [2000, 5000, 15000, 30000];

  function loadCss(href) {
    if (document.querySelector('link[data-obt-css="' + href + '"]')) return;
    var l = document.createElement('link');
    l.rel = 'stylesheet'; l.href = href; l.setAttribute('data-obt-css', href);
    document.head.appendChild(l);
  }
  function loadScript(src) {
    return new Promise(function (resolve, reject) {
      if (window.toastui && window.toastui.Editor) return resolve();
      var s = document.createElement('script');
      s.src = src; s.onload = resolve; s.onerror = function () { reject(new Error('editor failed to load')); };
      document.head.appendChild(s);
    });
  }
  function csrf() {
    var m = document.querySelector('meta[name="csrf-token"]');
    return m ? m.content : '';
  }
  function api(url, opts) {
    opts = opts || {};
    var headers = { Accept: 'application/json', 'X-CSRF-Token': csrf() };
    if (opts.body) headers['Content-Type'] = 'application/json';
    return fetch(url, { method: opts.method || 'GET', credentials: 'same-origin', headers: headers,
                        body: opts.body, keepalive: !!opts.keepalive });
  }

  function init(root) {
    if (root.getAttribute('data-obt-ready')) return;
    root.setAttribute('data-obt-ready', '1');
    var q = function (n) { return root.querySelector('[data-obt="' + n + '"]'); };
    var statusEl = q('status'), banner = q('banner'), body = q('body'), toggle = q('toggle');
    var importBtn = q('import'), exportBtn = q('export'), fileInput = q('file');
    var url = root.getAttribute('data-url');
    var editor = null, canEdit = false, revision = 0;
    var timer = null, inFlight = false, dirty = false, suppress = false, retryIdx = 0, lastSaved = null;

    function setStatus(text, kind) { statusEl.textContent = text; statusEl.setAttribute('data-kind', kind || ''); }
    function showBanner(nodes) {
      banner.textContent = '';
      nodes.forEach(function (n) { banner.appendChild(typeof n === 'string' ? document.createTextNode(n) : n); });
      banner.hidden = nodes.length === 0;
    }
    function btn(label, fn) {
      var b = document.createElement('button');
      b.type = 'button'; b.className = 'btn btn-secondary'; b.textContent = label; b.addEventListener('click', fn);
      return b;
    }
    function setContent(md) {
      suppress = true;
      try { editor.setMarkdown(md, false); } finally { suppress = false; }
    }

    // ---- autosave -------------------------------------------------------------------------
    function schedule() {
      if (!canEdit) return;
      dirty = true;
      setStatus('Unsaved changes…', 'dirty');
      clearTimeout(timer);
      timer = setTimeout(save, SAVE_DELAY);
    }
    function payload() {
      return JSON.stringify({ markdown: editor.getMarkdown(), html: editor.getHTML(), base_revision: revision });
    }
    function save(opts) {
      opts = opts || {};
      clearTimeout(timer);
      if (!dirty || inFlight) return;           // an in-flight save re-checks `dirty` when it finishes
      dirty = false; inFlight = true;
      setStatus('Saving…', 'saving');
      api(url, { method: 'PATCH', body: payload(), keepalive: opts.keepalive })
        .then(function (res) {
          return res.json().catch(function () { return {}; }).then(function (data) { return { res: res, data: data }; });
        })
        .then(function (r) {
          inFlight = false;
          if (r.res.ok) {
            revision = r.data.revision; retryIdx = 0; lastSaved = new Date();
            if (dirty) return save();
            setStatus('Saved ' + lastSaved.toLocaleTimeString(), 'saved');
          } else if (r.res.status === 409) {
            conflict(r.data);
          } else {
            fail(r.res.status === 403 ? 'You no longer have permission to edit these notes.' : null, r.res.status === 403);
          }
        })
        .catch(function () { inFlight = false; fail(); });
    }
    function fail(message, fatal) {
      dirty = true;
      if (fatal) { setStatus('Not saved', 'error'); showBanner([message]); return; }
      var wait = RETRY[Math.min(retryIdx++, RETRY.length - 1)];
      setStatus('Save failed, retrying in ' + Math.round(wait / 1000) + 's…', 'error');
      timer = setTimeout(save, wait);
    }
    function conflict(data) {
      dirty = true; clearTimeout(timer);
      setStatus('Edit conflict', 'error');
      showBanner([
        'These notes were changed somewhere else since you opened them. ',
        btn('Load the latest version', function () {
          setContent(data.markdown || ''); revision = data.revision; dirty = false; showBanner([]);
          setStatus('Loaded latest version', 'saved');
        }),
        ' ',
        btn('Keep my version', function () { revision = data.revision; showBanner([]); schedule(); })
      ]);
    }

    // ---- import / export ------------------------------------------------------------------
    function exportMd() {
      var md = (editor ? editor.getMarkdown() : '').replace(/\n*$/, '\n');
      var blob = new Blob([md], { type: 'text/markdown;charset=utf-8' });
      var a = document.createElement('a');
      a.href = URL.createObjectURL(blob);
      a.download = (root.getAttribute('data-filename') || 'notes') + '.md';
      document.body.appendChild(a); a.click(); a.remove();
      setTimeout(function () { URL.revokeObjectURL(a.href); }, 1000);
    }
    function importMd(file) {
      if (!file) return;
      if (file.size > MAX_BYTES) { showBanner(['That file is larger than 1 MB, so it was not imported.']); return; }
      var reader = new FileReader();
      reader.onload = function () {
        var text = String(reader.result).replace(/^﻿/, '').replace(/\r\n?/g, '\n');
        if (editor.getMarkdown().trim() &&
            !window.confirm('Replace the current notes with "' + file.name + '"?\n\n' +
                            'Tip: use Export .md first if you want to keep a copy of the current notes.')) return;
        setContent(text);
        showBanner([]);
        schedule();
      };
      reader.onerror = function () { showBanner(['Could not read that file.']); };
      reader.readAsText(file, 'utf-8');
    }

    toggle.addEventListener('click', function () {
      var open = body.hidden;
      body.hidden = !open;
      toggle.setAttribute('aria-expanded', String(open));
      toggle.firstElementChild.innerHTML = open ? '&#9662;' : '&#9656;';
    });
    exportBtn.addEventListener('click', exportMd);
    importBtn.addEventListener('click', function () { fileInput.value = ''; fileInput.click(); });
    fileInput.addEventListener('change', function () { importMd(fileInput.files[0]); });
    window.addEventListener('pagehide', function () { if (dirty) save({ keepalive: true }); });
    window.addEventListener('beforeunload', function (e) { if (dirty || inFlight) { e.preventDefault(); e.returnValue = ''; } });

    // ---- boot -----------------------------------------------------------------------------
    loadCss(root.getAttribute('data-editor-css'));
    Promise.all([loadScript(root.getAttribute('data-editor-js')), api(url).then(function (r) {
      if (!r.ok) throw new Error('HTTP ' + r.status);
      return r.json();
    })]).then(function (res) {
      var data = res[1];
      canEdit = !!data.can_edit; revision = data.revision;
      var Editor = window.toastui.Editor;
      var common = { el: q('editor'), usageStatistics: false };
      if (canEdit) {
        editor = new Editor(Object.assign(common, {
          height: '60vh', initialEditType: 'wysiwyg', previewStyle: 'vertical', hideModeSwitch: false,
          placeholder: 'Write notes in Markdown or use the toolbar…',
          toolbarItems: [['heading', 'bold', 'italic', 'strike'], ['hr', 'quote'], ['ul', 'ol', 'task'],
                         ['table', 'link'], ['code', 'codeblock']],
          // Images would be inlined as huge base64 blobs; not supported yet.
          hooks: { addImageBlobHook: function () { showBanner(['Images are not supported in Notes yet.']); } },
          events: { change: function () { if (!suppress) schedule(); } }
        }));
      } else {
        editor = Editor.factory(Object.assign(common, { viewer: true }));
      }
      if (data.markdown !== null && data.markdown !== undefined) {
        if (canEdit) setContent(data.markdown); else editor.setMarkdown(data.markdown);
      } else if (data.legacy_html) {
        // First open: convert SciNote's existing HTML Notes to markdown (saved only after the next edit).
        if (canEdit) { suppress = true; editor.setHTML(data.legacy_html); suppress = false; }
        else editor.setHTML(data.legacy_html);
      }
      if (!canEdit) { editor.getMarkdown = function () { return data.markdown || ''; }; }
      importBtn.disabled = !canEdit; exportBtn.disabled = false;
      setStatus(canEdit ? 'Autosave on' : 'Read only', canEdit ? 'saved' : '');
    }).catch(function (err) {
      setStatus('Could not load notes', 'error');
      showBanner(['Could not load the Notes editor (' + err.message + '). Reload the page to try again.']);
    });
  }

  document.querySelectorAll('[data-obt-notes]').forEach(init);
})();
