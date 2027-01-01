// SPDX-License-Identifier: MPL-2.0
// Movable blocks on Home and on the Lab tab (owner 2026-12-31; plan .trial/plans/home-layout/plan-v9.md).
// A grip per block: drag it (SortableJS), or open its Move panel (click, tap, Enter/Space). Each committed move is saved at once through
// one queue per tab (at most one request in flight, only the latest pending order kept). The queues live in a window-level singleton:
// the pack is included in the page body, and Turbolinks runs it again on every visit.
import Sortable from 'sortablejs';

const S = window.obtHomeLayout || (window.obtHomeLayout = { queues: {}, mounts: [] });

function queue(tab) {
  if (!S.queues[tab]) {
    S.queues[tab] = {
      tab, url: null, pending: null, pendingFrom: null, inFlight: false, failed: null, intended: null, seq: 0, stale: null,
      overlapNext: false, watching: false, drained: [], view: null
    };
  }
  return S.queues[tab];
}

const busy = (q) => q.pending !== null || q.inFlight;

function csrf() {
  const meta = document.querySelector('meta[name="csrf-token"]');
  return meta ? meta.content : '';
}

function fill(text, values) {
  return Object.keys(values).reduce((s, key) => s.split(`%{${key}}`).join(values[key]), text || '');
}

function showStatus(q) {
  const view = q.view;
  if (!view) return;
  view.retry.hidden = true;
  delete view.status.dataset.failed;
  if (busy(q)) {
    view.status.textContent = view.text.saving;
  } else if (q.failed !== null) {
    view.status.textContent = view.text.failed;
    view.status.dataset.failed = '1';
    view.retry.hidden = false;
  } else {
    view.status.textContent = '';
  }
}

function drained(q) {
  const callbacks = q.drained;
  q.drained = [];
  callbacks.forEach((callback) => callback());
}

function send(q) {
  if (q.inFlight || q.pending === null || !q.url) return;
  const body = q.pending;
  const sentFrom = q.pendingFrom; // the page this action was made on (captured when it was queued)
  q.pending = null;
  q.pendingFrom = null;
  q.inFlight = true;
  q.failed = null;
  showStatus(q);
  fetch(q.url, {
    method: 'PATCH',
    credentials: 'same-origin',
    redirect: 'manual', // a CSRF failure or an expired sign-in answers with a redirect: that is a failed save, not a success
    headers: { 'Content-Type': 'application/json', Accept: 'application/json', 'X-CSRF-Token': csrf() },
    body: JSON.stringify(body)
  }).then((response) => {
    if (response.status === 204 && response.type !== 'opaqueredirect' && !response.redirected) {
      if (q.watching) q.overlapNext = true; // finished while a page request was under way: that page re-reads
      return 'ok';
    }
    return response.status === 422 ? 'stale' : 'failed';
  }, () => 'failed').then((result) => {
    q.inFlight = false;
    // a newer action queued meanwhile is the latest state: it is sent next whatever happened to this one
    // the page was opened before the visible blocks changed (Equipment turned on or off): that page, if still shown, must be reloaded;
    // a page shown after it was rendered with the current blocks
    if (result === 'stale' && q.view && q.view === sentFrom) q.stale = q.view;
    if (result === 'failed' && q.pending === null) q.failed = body;
    if (q.pending !== null) {
      send(q);
    } else {
      showStatus(q);
      drained(q);
      reloadIfStale();
    }
  });
}

// A stale page is reloaded once every queue is idle (no leave warning, no other save cut short); a failed newer action keeps Retry.
function reloadIfStale() {
  const queues = Object.values(S.queues);
  if (queues.some(busy)) return; // checked again when the busy queue drains
  if (S.mounts.some((m) => m.dragging)) return; // never in the middle of a drag: checked again when it ends
  const stale = queues.find((q) => q.stale && q.stale === q.view && q.failed === null);
  if (!stale) return;
  queues.forEach((q) => { q.stale = null; });
  stale.view.status.textContent = stale.view.text.stale;
  window.location.reload();
}

function enqueue(q, body, intended) {
  q.seq += 1;
  q.pending = body;
  q.pendingFrom = q.view;
  q.intended = intended;
  q.failed = null;
  send(q);
  showStatus(q);
}

// the blocks of a container, without SortableJS's touch drag image (a copy of the dragged block, with its id, inside the container)
const BLOCKS = ':scope > [data-obt-layout-id]:not(.sortable-fallback)';

function ids(container) {
  return [...container.querySelectorAll(BLOCKS)].map((el) => el.dataset.obtLayoutId);
}

function apply(container, order) {
  const roots = {};
  container.querySelectorAll(BLOCKS).forEach((el) => { roots[el.dataset.obtLayoutId] = el; });
  const placed = order.filter((id) => roots[id]);
  if (placed.join('|') === ids(container).filter((id) => placed.includes(id)).join('|')) return;
  const anchor = container.querySelector(BLOCKS);
  const marker = document.createComment('obt-layout');
  container.insertBefore(marker, anchor);
  placed.forEach((id) => container.insertBefore(roots[id], marker));
  marker.remove();
}

function mount(controls) {
  const tab = controls.dataset.tab;
  const container = tab === 'home'
    ? document.querySelector('.dashboard-container')
    : document.querySelector(`[data-obt-layout-container][data-tab="${tab}"]`);
  if (!container || container.dataset.obtLayoutMounted) return;
  container.dataset.obtLayoutMounted = '1';

  const q = queue(tab);
  q.url = controls.dataset.url;
  const text = JSON.parse(controls.dataset.text);
  const defaults = JSON.parse(controls.dataset.defaults || '[]');
  q.view = {
    text,
    status: controls.querySelector('[data-obt-layout-status]'),
    retry: controls.querySelector('[data-obt-layout-retry]'),
    live: controls.querySelector('[data-obt-layout-live]')
  };
  const overlapping = q.overlapNext;
  q.overlapNext = false;
  q.watching = false;

  // Home: mark the widget roots (in DOM order) with the ids the server rendered
  if (tab === 'home') {
    const data = container.querySelector('script[data-obt-layout-ids]');
    const list = data ? JSON.parse(data.textContent) : [];
    const roots = [...container.querySelectorAll(':scope > .basic-widget')];
    if (roots.length === list.length) {
      roots.forEach((el, i) => { el.dataset.obtLayoutId = list[i].id; el.dataset.obtTitle = list[i].title; });
    } else {
      console.warn('obt home layout: widget count and ids differ', roots.length, list.length); // the browser check fails on this
      container.dataset.obtLayoutMismatch = '1';
      return;
    }
  }

  const mountState = { container, dragging: false, gesture: 0, held: null, sortable: null, cleanup: [] };
  S.mounts.push(mountState);
  const roots = () => [...container.querySelectorAll(BLOCKS)];
  const title = (el) => el.dataset.obtTitle || el.dataset.obtLayoutId;

  function announce(el) {
    const all = roots();
    q.view.live.textContent = fill(text.moved, { block: title(el), position: all.indexOf(el) + 1, total: all.length });
  }

  function commit() {
    const order = ids(container);
    enqueue(q, { order }, order);
  }

  // ----- Move panel (a disclosure of native buttons) -----
  let openPanel = null;
  function closePanel(focusGrip) {
    if (!openPanel) return;
    const { panel, grip } = openPanel;
    panel.remove();
    grip.setAttribute('aria-expanded', 'false');
    openPanel = null;
    if (focusGrip) grip.focus();
  }

  function move(root, where) {
    const all = roots();
    const index = all.indexOf(root);
    const target = { earlier: index - 1, later: index + 1, start: 0, end: all.length - 1 }[where];
    if (target === index || target < 0 || target >= all.length) return;
    if (target < index) container.insertBefore(root, all[target]);
    else container.insertBefore(root, all[target].nextSibling);
    commit();
    announce(root);
  }

  function openFor(root, grip) {
    closePanel(false);
    const all = roots();
    const index = all.indexOf(root);
    const panel = document.createElement('div');
    panel.className = 'obt-layout-panel';
    panel.dataset.obtLayoutPanel = '1';
    [['earlier', index === 0], ['later', index === all.length - 1], ['start', index === 0], ['end', index === all.length - 1]]
      .forEach(([where, disabled]) => {
        const button = document.createElement('button');
        button.type = 'button';
        button.textContent = text[where];
        button.dataset.obtLayoutMove = where;
        button.disabled = disabled;
        button.addEventListener('click', () => {
          closePanel(false);
          move(root, where);
          root.querySelector('[data-obt-layout-handle]').focus();
        });
        panel.appendChild(button);
      });
    panel.addEventListener('keydown', (event) => {
      if (event.key === 'Escape') { event.preventDefault(); event.stopPropagation(); closePanel(true); }
    });
    panel.addEventListener('focusout', (event) => {
      if (openPanel && !panel.contains(event.relatedTarget) && event.relatedTarget !== grip && event.relatedTarget) closePanel(false);
    });
    grip.insertAdjacentElement('afterend', panel);
    grip.setAttribute('aria-expanded', 'true');
    openPanel = { panel, grip };
    const first = panel.querySelector('button:not(:disabled)');
    if (first) first.focus();
  }

  // ----- grips -----
  roots().forEach((root) => {
    if (root.querySelector(':scope [data-obt-layout-handle]')) return;
    const grip = document.createElement('button');
    grip.type = 'button';
    grip.className = 'obt-layout-grip';
    grip.dataset.obtLayoutHandle = '1';
    grip.setAttribute('aria-label', fill(text.move, { block: title(root) }));
    grip.setAttribute('aria-expanded', 'false');
    grip.innerHTML = '<i class="sn-icon sn-icon-drag" aria-hidden="true"></i>';
    grip.addEventListener('click', (event) => {
      event.preventDefault();
      event.stopPropagation();
      if (openPanel && openPanel.grip === grip) closePanel(true);
      else openFor(root, grip);
    });
    grip.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && openPanel) { event.preventDefault(); closePanel(true); }
    });
    const header = root.querySelector('[data-obt-layout-header]') || root.querySelector(':scope > .widget-header');
    if (header) header.prepend(grip);
    else root.prepend(grip); // Calendar: no server-rendered header; CSS places the grip top-left
  });
  const outside = (event) => { if (openPanel && !openPanel.panel.contains(event.target) && event.target !== openPanel.grip) closePanel(false); };
  document.addEventListener('click', outside);
  mountState.cleanup.push(() => document.removeEventListener('click', outside));

  // ----- re-read after a save that overlapped the navigation (Back while saving) -----
  function applyHeld() {
    const held = mountState.held;
    mountState.held = null;
    if (!held || held.seq !== q.seq || !container.isConnected) return;
    const wasOpen = !!openPanel;
    apply(container, held.order);
    if (wasOpen) closePanel(true); // its actions described the old positions
  }
  function reread() {
    const startSeq = q.seq;
    fetch(q.url, { credentials: 'same-origin', headers: { Accept: 'application/json' }, redirect: 'manual' })
      .then((response) => (response.status === 200 ? response.json() : null))
      .then((data) => {
        if (!data || !Array.isArray(data.order) || !container.isConnected) return;
        // the server shows a different set of blocks than this page (Equipment turned on or off meanwhile): reload once saves drain
        if ([...data.order].sort().join('|') !== ids(container).sort().join('|')) {
          q.stale = q.view;
          reloadIfStale();
          return;
        }
        if (q.seq !== startSeq) return; // a newer change wins
        mountState.held = { order: data.order, seq: startSeq };
        if (!mountState.dragging) applyHeld();
      }, () => {})
      .then(() => { S.rereads = (S.rereads || 0) + 1; }); // re-reads handled (applied, held or discarded); read by the browser check
  }

  // ----- drag -----
  mountState.sortable = Sortable.create(container, {
    handle: '[data-obt-layout-handle]',
    draggable: '[data-obt-layout-id]:not(.sortable-fallback)', // the touch drag image never counts in the drop index
    delay: 150,
    delayOnTouchOnly: true,
    animation: 150,
    forceFallback: !!window.obtHomeLayoutForceFallback, // test hook: the touch code path with a mouse
    ghostClass: 'obt-layout-ghost',
    chosenClass: 'obt-layout-chosen',
    // "dragging" starts when the block is picked up (onChoose), not at onStart, which SortableJS fires from a timer after the first
    // movement: a re-read or stale-page answer arriving in between must not rearrange or reload the page under the pointer.
    onChoose: () => { mountState.gesture += 1; mountState.dragging = true; },
    onStart: () => { closePanel(false); },
    onEnd: (event) => {
      mountState.gesture += 1; // cancels a pending onUnchoose release of this gesture
      mountState.dragging = false;
      if (event.oldDraggableIndex !== event.newDraggableIndex) { // a drop back in place is not a move
        commit();
        announce(event.item);
      }
      applyHeld();
      reloadIfStale(); // a refresh deferred during the drag (it waits for the drop's own save, if any)
    },
    // picked up and released without a drag (no onEnd): release the hold once any onEnd of the same gesture has run
    onUnchoose: () => {
      if (!mountState.dragging) return; // nothing was chosen (a touch released before the delay)
      const gesture = mountState.gesture;
      setTimeout(() => {
        if (mountState.gesture !== gesture || !mountState.dragging) return; // a drop or a new pick-up came first
        mountState.dragging = false;
        applyHeld();
        reloadIfStale();
      }, 0);
    }
  });

  // ----- Reset and Retry -----
  const reset = controls.querySelector('[data-obt-layout-reset]');
  const onReset = () => { apply(container, defaults); enqueue(q, { reset: true }, defaults); };
  reset.addEventListener('click', onReset);
  const retry = controls.querySelector('[data-obt-layout-retry]');
  const onRetry = () => {
    if (q.failed === null) return;
    if (q.intended) apply(container, q.intended); // the screen shows what is being saved (a re-read may have changed it)
    enqueue(q, q.failed, q.intended);
  };
  retry.addEventListener('click', onRetry);
  mountState.cleanup.push(() => { reset.removeEventListener('click', onReset); retry.removeEventListener('click', onRetry); });

  // ----- a page that overlapped a save: show the intended order, then follow the committed state -----
  if (overlapping) {
    if (busy(q)) {
      if (q.intended) apply(container, q.intended);
      q.drained.push(reread);
    } else {
      reread();
    }
  }
  showStatus(q);
}

function start() {
  document.querySelectorAll('[data-obt-layout-controls]').forEach(mount);
}

// the script runs again on each Turbolinks visit: one set of listeners only
if (!S.start) {
  S.start = start;
  document.addEventListener('turbolinks:load', () => S.start());
  document.addEventListener('DOMContentLoaded', () => S.start());
  // fired for every page request, also Back/Forward restore visits (which skip turbolinks:before-visit)
  document.addEventListener('turbolinks:request-start', () => {
    Object.values(S.queues).forEach((q) => { q.overlapNext = busy(q); q.watching = true; });
  });
  document.addEventListener('turbolinks:before-render', () => {
    S.mounts.forEach((m) => {
      if (m.sortable) m.sortable.destroy();
      m.cleanup.forEach((fn) => fn());
    });
    S.mounts = [];
    Object.values(S.queues).forEach((q) => { q.view = null; q.stale = null; }); // a replaced page needs no refresh
  });
  window.addEventListener('beforeunload', (event) => {
    if (Object.values(S.queues).some(busy)) {
      event.preventDefault();
      event.returnValue = ''; // eslint-disable-line no-param-reassign
    }
  });
}
if (document.readyState !== 'loading') S.start();
