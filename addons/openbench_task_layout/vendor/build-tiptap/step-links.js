// SPDX-License-Identifier: MPL-2.0
// Notes <-> protocol step links. A link is an ordinary link "#obt-step-<uid>"; its section is the heading above it. Here: the step
// picker of Insert / "/", following a link (expand and scroll to the step), and the button on each step header (go to the Notes
// section that links to the step, or add a link there).
import { openPanel, openMenu } from './ui.js';

export const STEP_HREF = '#obt-step-';

export function createStepLinks({ root, editor, csrf, signal, notice, owner, popout }) {
  const url = root.dataset.stepLinksUrl;
  const fetchSteps = () => fetch(url, { credentials: 'same-origin', headers: { Accept: 'application/json' }, signal })
    .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`HTTP ${r.status}`)))).then((j) => j.steps);
  const mint = (stepId) => fetch(url, { method: 'POST', credentials: 'same-origin', signal,
    headers: { Accept: 'application/json', 'Content-Type': 'application/json', 'X-CSRF-Token': csrf }, body: JSON.stringify({ step_id: stepId }) })
    .then((r) => (r.ok ? r.json() : Promise.reject(new Error(`HTTP ${r.status}`)))).then((j) => j.uid);
  const editable = () => !editor.isDestroyed && editor.isEditable;
  const label = (s) => `${s.position}. ${s.name}`;

  const linkText = (step, uid) => editor.schema.text(`Step: ${step.name}`, [editor.schema.marks.link.create({ href: `${STEP_HREF}${uid}` })]);

  // ---- following a link ----------------------------------------------------------------------------------------------------------
  const open = (toggleSelector, bodyId) => {
    const body = document.getElementById(bodyId);
    if (body && !body.classList.contains('in')) document.querySelector(toggleSelector)?.click();
  };
  const reveal = (stepId) => {
    const step = document.getElementById(`stepContainer${stepId}`);
    if (!step) return false;
    open('[href="#protocol-content"], [data-target="#protocol-content"]', 'protocol-content');
    open(`[href="#stepBody${stepId}"]`, `stepBody${stepId}`);
    setTimeout(() => step.scrollIntoView({ behavior: 'smooth', block: 'start' }), 350);   // after the collapse animation
    return true;
  };
  const follow = async (uid) => {
    let step;
    try { step = (await fetchSteps()).find((s) => s.uid === uid); } catch { notice('The step could not be looked up.'); return; }
    if (!step) { notice('This step no longer exists.'); return; }
    if (popout || !reveal(step.step_id)) window.open(`${root.dataset.protocolUrl}?step_id=${step.step_id}`, '_blank', 'noopener');
  };
  document.addEventListener('click', (e) => {
    const a = e.target.closest?.(`a[href^="${STEP_HREF}"]`);
    if (!a || !a.closest('#obt-notes-root, .obt-versions__view')) return;
    e.preventDefault();
    e.stopPropagation();
    a.closest('dialog')?.close();
    follow(a.getAttribute('href').slice(STEP_HREF.length));
  }, { capture: true, signal });

  // ---- Insert / "/": pick a step -------------------------------------------------------------------------------------------------
  // place() -> the range to replace now, or null when it is gone
  async function pick(anchor, place) {
    let steps;
    try { steps = await fetchSteps(); } catch { notice('The steps could not be loaded.'); return; }
    if (!steps.length) { notice('This task has no protocol steps to link to.'); return; }
    openPanel(owner, { anchor, label: 'Protocol step link', onDone: () => editable() && editor.view.focus(), build: (body, close) => {
      const buttons = steps.map((step) => {
        const b = document.createElement('button'); b.type = 'button'; b.className = 'obt-panel__btn obt-step-pick'; b.textContent = label(step);
        b.addEventListener('click', async () => {
          close('run');
          let uid;
          try { uid = step.uid || await mint(step.step_id); } catch { notice('The step link could not be made.'); return; }
          const range = editable() && place();
          if (!range) { notice('The place for the link changed meanwhile; nothing was inserted.'); return; }
          editor.view.dispatch(editor.state.tr.replaceWith(range.from, range.to, linkText(step, uid)).scrollIntoView());
          editor.view.focus();
        });
        body.append(b);
        return b;
      });
      return buttons[0];
    } });
  }

  // ---- the button on step headers ------------------------------------------------------------------------------------------------
  // top-level headings and, per step uid, the positions of the links under them
  const sections = () => {
    const headings = [], links = new Map();
    let title = 'Top of Notes';
    editor.state.doc.forEach((node, offset) => {
      if (node.type.name === 'heading') { title = node.textContent || '(untitled heading)'; headings.push({ title, level: node.attrs.level, offset, size: node.nodeSize }); }
      node.descendants((child, pos) => {
        const href = child.marks.find((m) => m.type.name === 'link')?.attrs.href;
        if (href?.startsWith(STEP_HREF)) {
          const uid = href.slice(STEP_HREF.length);
          links.set(uid, [...(links.get(uid) || []), { title, pos: offset + 1 + pos }]);
        }
      });
    });
    return { headings, links };
  };
  // where a section ends: before the next heading of the same or a higher level
  const sectionEnd = (heading) => {
    const next = sections().headings.find((h) => h.offset > heading.offset && h.level <= heading.level);
    return next ? next.offset : editor.state.doc.content.size;
  };
  const append = async (stepId, heading) => {
    let step, uid;
    try {
      step = (await fetchSteps()).find((s) => s.step_id === stepId);
      uid = step && (step.uid || await mint(step.step_id));
    } catch { uid = null; }
    if (!uid || !editable()) { notice('The step link could not be added.'); return; }
    const now = heading && sections().headings.find((h) => h.title === heading.title && h.level === heading.level);
    if (heading && !now) { notice('That heading changed meanwhile; nothing was added.'); return; }
    const at = now ? sectionEnd(now) : editor.state.doc.content.size;
    const paragraph = editor.schema.nodes.paragraph.create(null, linkText(step, uid));
    editor.view.dispatch(editor.state.tr.insert(at, paragraph));
    showLink(at + 1);
    notice('Link added to Notes.');
  };
  const showLink = (pos) => {
    const body = root.querySelector('#obt-notes-body');
    if (body?.hidden) root.querySelector('[data-obt="toggle"]')?.click();
    const dom = editor.view.domAtPos(pos).node;
    (dom.nodeType === 1 ? dom : dom.parentElement)?.scrollIntoView({ behavior: 'smooth', block: 'center' });
  };
  const menuFor = async (stepId, button) => {
    let step;
    try { step = (await fetchSteps()).find((s) => s.step_id === stepId); } catch { notice('The step could not be looked up.'); return; }
    if (!step) return;
    const { headings, links } = sections();
    const items = (links.get(step.uid) || []).map((l) => ({ label: `Go to: ${l.title}`, run: () => showLink(l.pos) }));
    if (items.length) items.push({ separator: true });
    if (editable()) {
      items.push({ group: 'Link to Notes: add at the end of' });
      headings.forEach((h) => items.push({ label: h.title, run: () => append(stepId, h) }));
      items.push({ label: 'End of Notes', run: () => append(stepId, null) });
    } else items.push({ label: 'Link to Notes…', disabled: true, hint: '— Notes cannot be edited here' });
    openMenu(owner, { anchor: button.getBoundingClientRect(), label: 'Notes links of this step', items, onDone: () => {} });
  };

  const decorate = () => {
    document.querySelectorAll('.step-container[id^="stepContainer"]').forEach((step) => {
      const name = step.querySelector('.step-header .step-name-container');
      if (!name || step.querySelector('.obt-step-notes')) return;
      const stepId = Number(step.id.slice('stepContainer'.length));
      const button = document.createElement('button');
      button.type = 'button'; button.className = 'btn btn-light icon-btn obt-step-notes'; button.innerHTML = '<i class="sn-icon sn-icon-page" aria-hidden="true"></i>';
      button.setAttribute('aria-label', 'Notes links of this step');
      button.title = 'Go to the Notes section that links to this step, or add a link to Notes';
      button.addEventListener('click', () => menuFor(stepId, button));
      name.after(button);
    });
  };
  if (!popout) {
    let scheduled = false;
    const observer = new MutationObserver(() => {
      if (scheduled) return;
      scheduled = true;
      requestAnimationFrame(() => { scheduled = false; if (!signal.aborted) decorate(); });
    });
    observer.observe(document.body, { childList: true, subtree: true });
    signal.addEventListener('abort', () => { observer.disconnect(); document.querySelectorAll('.obt-step-notes').forEach((b) => b.remove()); });
    decorate();
    // "?step_id=" (a link followed from the pop-out): core scrolls there; open it as well
    const wanted = new URLSearchParams(window.location.search).get('step_id');
    if (/^\d+$/.test(wanted || '')) {
      let tries = 40;
      const wait = () => { if (!signal.aborted && !reveal(Number(wanted)) && (tries -= 1) > 0) setTimeout(wait, 500); };
      wait();
    }
  }

  return { pick, follow };
}
