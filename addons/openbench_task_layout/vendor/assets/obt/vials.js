// SPDX-License-Identifier: MPL-2.0
// "Vials in stock" of a cell line (vials.rb): the section on the item card (called by _where_used_script.html.erb) and the table shown when
// the pointer rests on an item link or a Notes chip (GET /obt/vials). Text only through textContent. Numbers are never kept: only "this
// item has no such table" is remembered while the page is open.
(function () {
  if (window.obtVials) return;
  var GREY = 'color:var(--obt-muted, #667085);font-size:12px;overflow-wrap:anywhere', RED = 'color:var(--obt-red, #b42318);font-size:12px;overflow-wrap:anywhere', CELL = 'padding:4px 12px 4px 0;text-align:left;vertical-align:top;';

  function el(tag, text, style) { var e = document.createElement(tag); if (text != null) e.textContent = text; if (style) e.style.cssText = style; return e; }
  function vials(n) { return n + (n === '1' ? ' vial' : ' vials'); }

  function owners(g) {
    var t = el('table', null, 'border-collapse:collapse;width:100%;font-size:14px;margin:0'), head = el('tr'), body = el('tbody'), top = el('thead');
    ['Owner', 'Vials', 'By passage'].forEach(function (h) { var th = el('th', h, CELL + 'font-weight:600;border-bottom:1px solid var(--obt-line, #d0d5dd)'); th.scope = 'col'; head.append(th); });
    top.append(head);
    g.owners.forEach(function (o) {
      var tr = el('tr'), n = el('td', o.vials, CELL);
      if (o.blocked) n.append(el('div', o.blocked, GREY));
      tr.append(el('td', o.owner, CELL + 'overflow-wrap:anywhere'), n, el('td', o.passages.map(function (p) { return p.passage + ': ' + p.vials; }).join(', '), CELL + 'overflow-wrap:anywhere'));
      body.append(tr);
    });
    if (g.owners.length > 1) {
      var sum = el('tr'); [['Total'], [g.total], ['']].forEach(function (c) { sum.append(el('td', c[0], CELL + 'font-weight:600;border-top:1px solid var(--obt-line, #d0d5dd)')); }); body.append(sum);
    }
    t.append(top, body);
    return t;
  }
  function uncounted(g) { return g.uncounted ? el('div', g.uncounted + (g.uncounted === 1 ? ' lot is' : ' lots are') + ' not counted (no stock in vials).', GREY) : null; }

  function lot(l) {
    var li = el('li', null, 'margin:0 0 8px;list-style:none'), name = l.current ? el('span', l.name + ' (this lot)', 'font-weight:600;overflow-wrap:anywhere') : el('a', l.name, 'overflow-wrap:anywhere');
    if (!l.current) { name.href = l.url; name.className = 'record-info-link text-sn-science-blue hover:text-sn-science-blue hover:no-underline'; }
    li.append(name, el('div', [l.vials != null && vials(l.vials), l.owner, l.status].filter(Boolean).join(', '), GREY));
    l.slots.forEach(function (s) { li.append(el('div', s, 'font-size:12px;overflow-wrap:anywhere')); });
    if (l.note) li.append(el('div', l.note, GREY));
    if (l.warning) li.append(el('div', l.warning, RED));
    return li;
  }

  function section(data) {
    var root = el('div', null, 'margin:24px 0 0'); root.id = 'obt-vials';
    data.groups.forEach(function (g) {
      root.append(el('div', 'Vials in stock' + (g.line ? ': ' + g.line.name : ''), 'font-size:18px;font-weight:600;margin:0 0 8px;overflow-wrap:anywhere'));
      if (g.owners.length) root.append(owners(g)); else root.append(el('div', 'No vials in stock.', GREY));
      var more = uncounted(g); if (more) root.append(more);
      g.passages.forEach(function (p) {
        var ul = el('ul', null, 'margin:0;padding:0'); p.lots.forEach(function (l) { ul.append(lot(l)); });
        root.append(el('div', p.passage + ': ' + vials(p.vials) + (p.lots.length > 1 ? ' in ' + p.lots.length + ' lots' : ''), 'font-weight:600;margin:12px 0 6px'), ul);
      });
      root.append(el('div', null, 'height:12px'));
    });
    return root;
  }

  // After an edit on the card: this section only.
  var asked = 0;
  function refresh(id) {
    var mine = ++asked;
    fetch('/obt/vials?id=' + id, { credentials: 'same-origin', headers: { Accept: 'application/json' } }).then(function (r) { if (!r.ok) throw new Error(r.status); return r.json(); }).then(function (data) {
      var panel = document.getElementById('obt-item-panel'), old = document.getElementById('obt-vials');
      if (data && old && mine === asked && panel && panel.dataset.itemId === String(id)) old.replaceWith(section(data));
    }).catch(function () { /* the next opening shows it */ });
  }

  // ---- hover ----
  var over = null, tip = null, opening = 0, closing = 0, running = null, touched = 0, nothing = {};

  // 'id=12' or 'key=1aB' of the item an element leads to, else null
  function target(e) {
    var a = e && e.closest && e.closest('a.record-info-link, .obt-mention[data-kind="item"]');
    if (!a) return null;
    if (a.classList.contains('obt-mention')) return /^[0-9a-zA-Z]{1,12}$/.test(a.dataset.id || '') ? { a: a, q: 'key=' + a.dataset.id } : null;
    var m;   // by the address, never by the item's name in it
    if ((m = /^\/repositories\/\d+\/repository_rows\/(\d+)/.exec(a.pathname))) return { a: a, q: 'id=' + m[1] };
    return a.pathname === '/sa' && (m = /~rep_item~([0-9a-zA-Z]{1,12})\]?$/.exec(new URLSearchParams(a.search).get('tag') || '')) ? { a: a, q: 'key=' + m[1] } : null;
  }
  function close() {
    clearTimeout(opening); clearTimeout(closing); if (running) running.abort();
    if (tip) tip.remove();
    if (over) over.a.removeAttribute('aria-describedby');
    over = tip = running = null;
  }
  function later() { if (!tip) return close(); clearTimeout(closing); closing = setTimeout(close, 150); }   // time to reach the table

  function open(t) {
    var mine = running = new AbortController();
    fetch('/obt/vials?' + t.q, { credentials: 'same-origin', headers: { Accept: 'application/json' }, signal: mine.signal }).then(function (r) {
      if (r.status === 404) return null;
      if (!r.ok) throw new Error(r.status);
      return r.json();
    }).then(function (data) {
      if (!data) { nothing[t.q] = true; return; }
      if (over !== t || running !== mine || !t.a.isConnected) return;
      tip = el('div', null, 'position:fixed;z-index:10000;max-width:min(420px,calc(100vw - 16px));overflow:auto;background:var(--obt-panel, #fff);color:var(--obt-ink, #1d2939);' +
        'border:1px solid var(--obt-line, #d0d5dd);border-radius:8px;box-shadow:0 8px 24px rgba(16,24,40,.18);padding:12px 16px;text-align:left;white-space:normal');
      tip.id = 'obt-vials-tip'; tip.setAttribute('role', 'tooltip');
      data.groups.forEach(function (g, i) {
        tip.append(el('div', (g.line ? g.line.name + ': ' : '') + (g.owners.length ? vials(g.total) + ' in stock' : 'no vials in stock'), 'font-weight:600;overflow-wrap:anywhere;margin:' + (i ? '12px' : '0') + ' 0 4px'));
        if (g.owners.length) tip.append(owners(g));
        var more = uncounted(g); if (more) tip.append(more);
      });
      tip.addEventListener('pointerenter', function () { clearTimeout(closing); }); tip.addEventListener('pointerleave', later);
      document.body.append(tip); t.a.setAttribute('aria-describedby', tip.id);
      // below the item, or above when there is more room; never over the item itself
      var r = t.a.getBoundingClientRect(), under = window.innerHeight - r.bottom - 12, above = r.top - 12, up = under < Math.min(tip.offsetHeight, 360) && above > under;
      tip.style.maxHeight = Math.max(80, Math.min(360, up ? above : under)) + 'px';
      tip.style.left = Math.max(8, Math.min(r.left, window.innerWidth - tip.offsetWidth - 8)) + 'px';
      tip.style.top = (up ? r.top - tip.offsetHeight - 4 : r.bottom + 4) + 'px';
    }).catch(function () { /* moved away, or no connection: the card says so when it is opened */ });
  }
  function enter(e) {
    var t = target(e.target);
    if (!t || (over && over.a === t.a)) { if (t) clearTimeout(closing); return; }   // still inside the same link
    close();
    if (nothing[t.q]) return;
    over = t; opening = setTimeout(function () { open(t); }, 400);
  }
  document.addEventListener('pointerover', function (e) { if (e.pointerType !== 'touch') enter(e); });
  document.addEventListener('pointerout', function (e) { if (over && over.a.contains(e.target) && !over.a.contains(e.relatedTarget)) later(); });
  document.addEventListener('focusin', function (e) { if (Date.now() - touched > 1000 && e.target.matches && e.target.matches(':focus-visible')) enter(e); });
  document.addEventListener('focusout', function (e) { if (over && over.a.contains(e.target)) later(); });
  document.addEventListener('pointerdown', function (e) { if (e.pointerType === 'touch') touched = Date.now(); if (!tip || !tip.contains(e.target)) close(); }, true);
  document.addEventListener('keydown', function (e) { if (e.key === 'Escape' || e.key === 'Enter') close(); }, true);
  document.addEventListener('scroll', function (e) { if (over && !(tip && tip.contains(e.target))) close(); }, true);
  ['turbolinks:before-visit', 'turbolinks:before-cache'].forEach(function (name) { document.addEventListener(name, function () { close(); nothing = {}; }); });

  window.obtVials = { section: section, refresh: refresh };
})();
