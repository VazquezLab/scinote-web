// SPDX-License-Identifier: MPL-2.0
// Floor plan, edit mode: a drag on the room's picture fills the position fields of the "add a rectangle" form (floor_map.html.erb).
(function() {
  if (window.obtFloorMap) return;
  window.obtFloorMap = true;

  let drag = null;
  const clamp = (v) => Math.min(100, Math.max(0, v));
  const at = (canvas, event) => {
    const box = canvas.getBoundingClientRect();
    return [clamp(((event.clientX - box.left) / box.width) * 100), clamp(((event.clientY - box.top) / box.height) * 100)];
  };

  const show = (canvas, x, y, w, h) => {
    const preview = canvas.querySelector('[data-obt-map-preview]');
    [['x', x], ['y', y], ['width', w], ['height', h]].forEach(([name, value]) => preview.setAttribute(name, `${value}%`));
  };

  document.addEventListener('pointerdown', (event) => {
    const canvas = event.target.closest('[data-obt-map-draw]');
    if (!canvas || event.button !== 0) return;

    event.preventDefault();
    canvas.setPointerCapture(event.pointerId);
    drag = { canvas, from: at(canvas, event) };
  });

  document.addEventListener('pointermove', (event) => {
    if (!drag) return;

    const to = at(drag.canvas, event);
    const x = Math.min(drag.from[0], to[0]);
    const y = Math.min(drag.from[1], to[1]);
    drag.box = [x, y, Math.abs(to[0] - drag.from[0]), Math.abs(to[1] - drag.from[1])];
    show(drag.canvas, ...drag.box);
  });

  document.addEventListener('pointerup', () => {
    const { box } = drag || {};
    drag = null;
    const form = document.querySelector('[data-obt-map-form]');
    if (!form || !box || box[2] < 0.5 || box[3] < 0.5) return;

    // round down the size so that left + width never passes 100 %
    const [x, y, w, h] = box.map((v) => Math.floor(v * 10) / 10);
    Object.entries({ x, y, w, h }).forEach(([name, value]) => { form.elements[name].value = value; });
    form.elements.location.focus();
  });

  // typed numbers move the preview too
  document.addEventListener('input', (event) => {
    const form = event.target.closest('[data-obt-map-form]');
    const canvas = document.querySelector('[data-obt-map-draw]');
    if (!form || !canvas) return;

    show(canvas, ...['x', 'y', 'w', 'h'].map((name) => clamp(Number(form.elements[name].value) || 0)));
  });
}());
