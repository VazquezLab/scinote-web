// SPDX-License-Identifier: MPL-2.0
// Core's protocols.io modal script (app/assets/javascripts/protocols/protocolsio.js) in jsdom with the app's jQuery and a stubbed
// $.ajax transport (no request leaves the process): results paging, failed searches / previews / conversions / imports.
// Run from the repository root after `yarn install` (jsdom and jquery come from the app's node_modules):
//   node addons/openbench_task_layout/test/protocols_io_modal_unit.mjs
//   (elsewhere: OBT_NODE_MODULES=<dir>; OBT_MODAL_JS=<file> checks another copy of the script)
// Prints "ok <n> checks" or the failures (exit code 1).
import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const root = resolve(dirname(fileURLToPath(import.meta.url)), '../../..');
const require = createRequire(resolve(process.env.OBT_NODE_MODULES || `${root}/node_modules`, 'x.js'));
const { JSDOM, VirtualConsole } = require('jsdom');
const source = readFileSync(process.env.OBT_MODAL_JS || `${root}/app/assets/javascripts/protocols/protocolsio.js`, 'utf8');

const failures = []; let checks = 0;
const eq = (name, got, want) => {
  checks += 1;
  if (JSON.stringify(got) !== JSON.stringify(want)) failures.push(`${name}: got ${JSON.stringify(got)}, want ${JSON.stringify(want)}`);
};
const group = (name, fn) => { try { fn(); } catch (e) { failures.push(`${name}: ${e.message}`); } };

const CARD = (id) => `<div class="protocol-card" data-id="${id}" data-show-url="/show" data-url="/build" data-protocol-source="protocolsio/v3" data-show-protocol-id="${id}"></div>`;
const MORE = (n) => `<div class="show-more-protocols-btn"><button data-next-page-id="${n}">more</button></div>`;
const FORM = `<form action="/import"><div class="general-error"><span></span></div>
  <div class="form-group"><input id="protocol_name" name="protocol[name]" value="x"><span class="help-block"></span></div>
  <input type="hidden" id="protocol_protocol_type"></form>`;

function setup() {
  const dom = new JSDOM(`<form class="protocols-search-bar"><input id="page-id" name="page_id" value="0"><input name="key">
      <input type="radio" name="sort_by" value="newest" checked></form>
    <div class="empty-text"></div><div class="list-wrapper"></div>
    <div class="empty-preview-panel"></div><div class="full-preview-panel" style="display:none">
      <div class="preview-holder"><iframe class="preview-iframe"></iframe></div></div>
    <button class="convert-protocol" disabled></button><div id="protocolsioModal"></div>
    <div id="protocol-preview-modal"><h4 class="modal-title"></h4><div class="modal-body"></div><div class="modal-footer"></div></div>`,
  { runScripts: 'outside-only', url: 'http://localhost/protocols', virtualConsole: new VirtualConsole() });
  const w = dom.window;
  w.eval(readFileSync(require.resolve('jquery'), 'utf8'));
  const $ = w.jQuery;
  const s = { $, w, flashes: [], spinner: 0, requests: [], answers: {}, submitted: [] };
  w.animateSpinner = (_el, on) => { s.spinner = on ? 1 : 0; };
  w.PerfectSb = () => ({ update_all() {} });
  w.initHandsOnTable = () => {};
  w.dropdownSelector = { init() {}, getValues() {} };
  w.HelperModule = { flashAlertMsg: (m, t) => s.flashes.push([t, m]) };
  w.I18n = { t: (k) => k };
  w.protocolsTable = { $refs: { table: { updateTable() {} } } };
  $.fn.modal = function() { return this; };
  $.fn.collapse = function() { return this; };
  // answers: { path: [status, body] }, a string body is sent as text/html
  $.ajaxTransport('+*', (o) => ({
    send(_h, done) {
      const path = o.url.split('?')[0];
      s.requests.push([path, o.url + (o.data ? `&${o.data}` : '')]);
      const [status, body] = s.answers[path];
      const text = typeof body === 'string' ? body : JSON.stringify(body);
      done(status, 'x', { text }, `Content-Type: ${typeof body === 'string' ? 'text/html' : 'application/json'}`);
    },
    abort() {}
  }));
  $.ajaxSetup({ async: false });
  // the search form is a jquery-ujs remote form: record what it would send
  $(w.document).on('submit', 'form.protocols-search-bar', (e) => { e.preventDefault(); s.submitted.push($('#page-id').val()); });
  w.eval(`${source}\nwindow.protocolsIO = protocolsIO;`);
  w.protocolsIO();
  s.list = (pageId, html) => $('form.protocols-search-bar').trigger('ajax:success', [{ page_id: pageId, html }]);
  s.ids = () => $('.list-wrapper .protocol-card').map((_, c) => $(c).data('id')).get();
  // a click or submit whose callbacks throw must not hide the rest of the check
  s.attempt = (fn) => { try { fn(); } catch (e) { s.thrown = e.message; } };
  s.preview = (id, answer) => { s.answers['/show'] = answer; s.attempt(() => $(`.protocol-card[data-id=${id}]`).trigger('click')); };
  s.convert = () => {
    s.answers['/build'] = [200, { title: 't', html: FORM, footer: '<button data-action="import_protocol" data-import_type="in_repository_draft"></button>' }];
    $('.convert-protocol').trigger('click');
  };
  s.import = (answer) => { s.answers['/import'] = answer; s.attempt(() => $('button[data-action=import_protocol]').trigger('click')); };
  return s;
}
const OK_PREVIEW = [200, { base_uri: 'https://www.protocols.io', html: '<p>x</p>' }];
const converted = () => { const s = setup(); s.list(1, CARD(7)); s.preview(7, OK_PREVIEW); s.convert(); return s; };

group('paging', () => {
  const s = setup();
  eq('opening asks for the first page (page_id is 0-based)', s.submitted, ['0']);
  s.list(1, CARD(1) + MORE(2)); // the answer's page_id is protocols.io's 1-based current_page
  s.$('.show-more-protocols-btn button').trigger('click');
  eq('more after page 1 asks for page_id 1 (the second page)', s.submitted, ['0', '1']);
  s.list(2, CARD(2) + MORE(3));
  eq('the second page is appended', s.ids(), [1, 2]);
  eq('one "more" button', s.$('.show-more-protocols-btn').length, 1);
  s.$('.show-more-protocols-btn button').trigger('click');
  eq('more after page 2 asks for page_id 2', s.submitted.at(-1), '2');
  s.list(3, CARD(3));
  eq('the last page is appended, no button left', [s.ids(), s.$('.show-more-protocols-btn').length], [[1, 2, 3], 0]);
  s.list(1, CARD(9));
  eq('a new search replaces the list', s.ids(), [9]);
});

group('failed search', () => {
  const s = setup();
  s.list(1, CARD(1) + MORE(2));
  s.$('.show-more-protocols-btn button').trigger('click');
  eq('a search while "more" is under way starts at the first page', s.$('#page-id').val(), '0');
  s.$('form.protocols-search-bar').trigger('ajax:error', [{ responseJSON: { errors: { rate_limited: 'fixed <b>message</b>' } } }]);
  eq('the message is shown as text', s.flashes, [['danger', 'fixed &lt;b&gt;message&lt;/b&gt;']]);
  eq('a search after a failed "more" starts at the first page', s.$('#page-id').val(), '0');
  s.$('form.protocols-search-bar').trigger('ajax:error', [{ status: 500 }]);
  eq('an answer without JSON: the general message', s.flashes.at(-1), ['danger', 'errors.general']);
});

group('refused preview', () => {
  const s = setup();
  s.list(1, CARD(7) + CARD(8));
  s.preview(7, OK_PREVIEW);
  eq('convert is enabled after a preview', s.$('.convert-protocol').prop('disabled'), false);
  s.preview(8, [400, { errors: [{ protocol_html_preview: 'cannot import' }] }]);
  eq('convert is disabled after a refused preview (it would convert the previous protocol)', s.$('.convert-protocol').prop('disabled'), true);
  eq('the message is shown', s.flashes, [['danger', 'cannot import']]);
  eq('no spinner left', s.spinner, 0);
  s.preview(7, OK_PREVIEW);
  eq('a good preview enables convert again', s.$('.convert-protocol').prop('disabled'), false);
});

group('refused conversion', () => {
  const s = setup();
  s.list(1, CARD(7)); s.preview(7, OK_PREVIEW);
  s.answers['/build'] = [400, { errors: { too_large: 'too large to import' } }];
  s.attempt(() => s.$('.convert-protocol').trigger('click'));
  eq('the message is shown', s.flashes, [['danger', 'too large to import']]);
});

for (const [name, answer, want] of [
  ['a text error', [429, { validation_errors: { protocol: 'busy <img src=x>' } }], 'busy <img src=x>'],
  ['no JSON', [500, '<h1>error</h1>'], 'errors.general'],
  ['JSON without validation errors', [403, { error: 'x' }], 'errors.general'],
  ['validation errors on another field', [400, { validation_errors: { protocol: { base: ['odd'] } } }], 'odd']
]) {
  group(`failed import, ${name}`, () => {
    const s = converted();
    s.import(answer);
    eq(`import error, ${name}: shown as text`, s.$('.general-error > span').text(), want);
    eq(`import error, ${name}: no markup from the message`, s.$('.general-error img').length, 0);
    eq(`import error, ${name}: no spinner left, import can be retried`, [s.spinner, s.$('button[data-action=import_protocol]').prop('disabled')], [0, false]);
  });
}

group('failed import, field error, then a retry', () => {
  const s = converted();
  s.import([400, { validation_errors: { protocol: { name: ["can't be blank"] } } }]);
  eq('the field error is at the field', s.$('.form-group .help-block').text(), "can't be blank");
  s.import([200, { message: 'done' }]);
  eq('the retry is sent', s.requests.filter(([p]) => p === '/import').length, 2);
  eq('and reported', s.flashes, [['success', 'done']]);
});

if (failures.length) { console.log(failures.join('\n')); process.exitCode = 1; } else console.log(`ok ${checks} checks`);
