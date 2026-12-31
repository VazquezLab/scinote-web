// SPDX-License-Identifier: MPL-2.0
// Recorded uses of inventory items: the "Used..." / "Record use" form, the Undo form and the "Items used" list on the task page.
// window.obtUses.record({ taskId, item }) -> the saved use, or null when cancelled; .returned(question): "Where is it now?" after Consume. Server: item_uses_controller.rb. Text only, never HTML.
(function () {
  if (window.obtUses) return;
  var RED = 'var(--obt-red, #b42318)', GREY = 'color:var(--obt-muted, #667085);font-size:12px;overflow-wrap:anywhere';

  function el(tag, text, style) {
    var e = document.createElement(tag);
    if (text != null) e.textContent = text;
    if (style) e.style.cssText = style;
    return e;
  }
  function button(text, kind, run) {
    var b = el('button', text); b.type = 'button'; b.className = 'btn btn-' + kind;
    b.addEventListener('click', run); return b;
  }
  function field(label, input, hint) {
    var l = el('label', null, 'display:block;margin:0 0 12px;font-weight:600');
    l.append(el('span', label), input);
    input.style.cssText += ';display:block;width:100%;margin-top:4px;font-weight:400';
    if (input.type !== 'checkbox') input.classList.add('sci-input-field');
    if (hint) l.append(el('span', hint, GREY + ';font-weight:400'));
    var wrap = el('div'); wrap.append(l);   // `hidden` works on this one: the label's own display would win over it
    return wrap;
  }
  function choice(options) {
    var s = el('select');
    options.forEach(function (o) { var x = el('option', o[1]); x.value = o[0]; s.append(x); });
    return s;
  }
  function check(label) {
    var i = el('input'), l = el('label', null, 'display:flex;gap:8px;align-items:center;margin:0 0 12px'); i.type = 'checkbox';
    l.append(i, el('span', label)); return { box: i, label: l };
  }
  function uuid() {                                       // crypto.randomUUID needs https; the lab server may be opened by plain address
    var b = crypto.getRandomValues(new Uint8Array(16)); b[6] = (b[6] & 15) | 64; b[8] = (b[8] & 63) | 128;
    var h = Array.from(b, function (x) { return x.toString(16).padStart(2, '0'); }).join('');
    return [h.slice(0, 8), h.slice(8, 12), h.slice(12, 16), h.slice(16, 20), h.slice(20)].join('-');
  }

  // Resolves to the answer; rejects with { text, lost } (lost: no answer came, so it is unknown whether it was saved).
  function ask(url, body) {
    var o = { credentials: 'same-origin', headers: { Accept: 'application/json' }, signal: AbortSignal.timeout(20000) };
    if (body) {
      o.method = 'POST'; o.body = JSON.stringify(body); o.headers['Content-Type'] = 'application/json';
      o.headers['X-CSRF-Token'] = (document.querySelector('meta[name="csrf-token"]') || {}).content || '';
    }
    return fetch(url, o).then(function (r) {
      return r.json().catch(function () { return null; }).then(function (j) {
        if (r.ok && j) return j;
        throw { text: (j && j.obt_message) || 'The server answered with an error (' + r.status + ').', lost: r.ok || r.status >= 500, stale: r.status === 409 };
      });
    }, function () { throw { text: 'No answer from the server.', lost: true }; });
  }

  // Saves still waiting for their answer. Back can close the form meanwhile: no new form until the answer is there, then the list is read again.
  var pending = 0, unseen = [];                           // unseen: saved, but no list on the page has shown it yet
  window.addEventListener('beforeunload', function (e) { if (pending) e.preventDefault(); });
  function waiting() {
    if (pending) window.alert('The last entry is still being saved. Wait a moment, then look in "Items used".');
    return pending > 0;
  }
  // Saves; when the form is gone and no answer came, sends the same entry again (the server saves it once) until there is one.
  function settle(save, d) {
    pending += 1;
    var free = function () { pending -= 1; };
    return save().then(function (answer) {
      if (d.isConnected || !document.getElementById('obt-uses')) free();
      else document.dispatchEvent(new CustomEvent('obt:uses-changed', { detail: free }));   // free again once the list shows it
      return answer;
    }, function (error) {
      if (!d.isConnected && error.lost) return new Promise(function (again) { setTimeout(again, 3000); }).then(function () { free(); return settle(save, d); });
      free();
      if (!d.isConnected) window.alert((error.unsure ? '' : 'The last entry was not saved. ') + error.text);
      throw error;
    });
  }

  // One dialog; resolves when it closes. build(body, setSave) fills it; setSave gives the function that saves (returns a promise).
  function dialog(title, saveText, build) {
    return new Promise(function (resolve) {
      var d = el('dialog', null, 'width:min(520px,calc(100vw - 24px));max-height:calc(100vh - 48px);overflow:auto;border:0;border-radius:8px;padding:20px;box-shadow:0 8px 40px rgba(0,0,0,.3)');
      d.className = 'obt-use-dialog'; d.setAttribute('aria-label', title);
      var body = el('form'), message = el('div', null, 'color:' + RED + ';margin:0 0 12px'), save = null, busy = false, lost = false, result = null;
      message.setAttribute('role', 'alert');
      var ok = el('button', saveText); ok.type = 'submit'; ok.className = 'btn btn-primary'; ok.disabled = true;
      var row = el('div', null, 'display:flex;gap:8px;justify-content:flex-end;margin-top:16px');
      // While an answer is pending nothing closes; after a lost answer only on purpose: the use may be saved, a new form would take stock again.
      var leave = function () {
        if (busy) return false;
        if (lost && !window.confirm('This may already be saved. Close anyway? Then look on the task what was saved before you enter it again.')) return false;
        if (lost) {
          document.dispatchEvent(new CustomEvent('obt:uses-changed'));
          var root = document.getElementById('obt-uses');   // the Notes-only window hides the list: here it is needed
          if (root && !root.offsetParent) root.style.setProperty('display', 'block', 'important');
        }
        return true;
      };
      var cancel = button('Cancel', 'secondary', function () { if (leave()) d.close(); });
      row.append(cancel, ok);
      d.append(el('h3', title, 'margin:0 0 16px;font-size:18px;overflow-wrap:anywhere'), body);
      var fields = el('div'); body.append(fields, message, row);
      body.addEventListener('submit', function (e) {
        e.preventDefault();
        if (busy || !save) return;
        busy = true; ok.disabled = cancel.disabled = true; message.textContent = ''; fields.inert = true;
        settle(save, d).then(function (answer) { result = answer; d.close(); }, function (error) {
          busy = false; ok.disabled = cancel.disabled = false; lost = !!error.lost;
          message.textContent = error.text + (error.lost ? ' It may have been saved: press Retry (it is never saved twice).' : '');
          ok.textContent = error.lost ? 'Retry' : saveText;
          fields.inert = !!error.lost;                    // Retry must send exactly the same form
        });
      });
      d.addEventListener('cancel', function (e) { if (!leave()) e.preventDefault(); });
      d.addEventListener('keydown', function (e) { e.stopPropagation(); });   // page shortcuts stay out of the form
      d.addEventListener('close', function () { d.remove(); resolve(result); });
      document.addEventListener('turbolinks:before-render', function () {
        var unknown = d.open && lost && !busy;            // left by Back after a lost answer: find out
        d.close(); d.remove();
        if (unknown) settle(save, d).catch(function () { /* told by settle */ });
      }, { once: true });
      document.body.append(d); d.showModal();
      build(fields, function (run) { save = run; ok.disabled = !run; }, function (text) { message.textContent = text; });
    });
  }

  function record(o) {
    if (waiting()) return Promise.resolve(null);
    var base = '/obt/tasks/' + o.taskId + '/uses', id = uuid();
    return dialog('Record use', 'Save', function (body, setSave, say) {
      body.append(el('div', 'Loading…'));
      ask(base + '/form?item=' + encodeURIComponent(o.item)).then(function (f) {
        body.replaceChildren(el('div', f.name, 'font-weight:600;overflow-wrap:anywhere'),
                             el('div', f.stock ? 'In stock: ' + f.balance : 'This item has no stock value: only the use is recorded.', GREY + ';margin:0 0 12px'));
        if (f.refusal) { say(f.refusal); return; }
        var amount = null, places = el('div'), emptied = null, emptySlot = null;
        if (f.stock) {
          amount = el('input'); amount.type = 'number'; amount.min = '0'; amount.step = f.counted ? '1' : 'any'; amount.inputMode = 'decimal';
          amount.required = f.amount_required; if (f.counted) amount.value = '1';
          body.append(field('Amount' + (f.unit ? ' (' + f.unit + ')' : ''), amount, f.amount_required ? null : 'Leave empty to record the use without changing the stock.'));
        }
        if (f.counted) {
          var draw = function () {
            var n = Math.min(Math.max(Math.floor(Number(amount.value)) || 0, 0), 200), kept = places.querySelectorAll('select');
            for (var i = kept.length - 1; i >= n; i--) kept[i].closest('label').remove();
            for (var k = kept.length; k < n; k++) {
              var s = choice([['', 'Choose…']].concat(f.slots.map(function (x) { return [String(x.id), x.label]; }), [['outside', 'Not from a box'], ['unknown', 'Slot not known']]));
              s.required = true;
              if (f.slots.length === 1 && k === 0) s.value = String(f.slots[0].id);
              if (!f.slots.length) s.value = 'outside';
              places.append(field('Container ' + (k + 1) + ' came from', s));
            }
          };
          amount.addEventListener('input', draw); body.append(places); draw();
        } else if (f.stock) {
          emptied = check('The container is now empty'); body.append(emptied.label);
          if (f.slots.length) {
            emptySlot = choice((f.slots.length > 1 ? [['', 'Choose…']] : []).concat(f.slots.map(function (x) { return [String(x.id), x.label]; }), [['none', 'Leave the boxes as they are']]));
            var where = field('Slot to free', emptySlot); where.hidden = true; body.append(where);
            emptied.box.addEventListener('change', function () { where.hidden = !emptied.box.checked; emptySlot.required = emptied.box.checked; });
          }
        }
        var comment = el('input'); comment.maxLength = 1000; body.append(field('Comment (optional)', comment));
        var sent = check('Sent to someone else'), to = el('input'), place = el('input'), who = el('div'); who.hidden = true;
        to.maxLength = place.maxLength = 1000; who.append(field('Recipient', to), field('Destination', place)); body.append(sent.label, who);
        var either = function () { to.setCustomValidity(sent.box.checked && !to.value.trim() && !place.value.trim() ? 'Fill in the recipient or the destination.' : ''); };
        to.addEventListener('input', either); place.addEventListener('input', either);
        sent.box.addEventListener('change', function () { who.hidden = !sent.box.checked; either(); });
        (amount || comment).focus();
        setSave(function () {
          var chosen = Array.from(places.querySelectorAll('select'), function (s) { return s.value; });
          var count = function (v) { return chosen.filter(function (x) { return x === v; }).length; };
          var slots = chosen.filter(function (x) { return /^\d/.test(x); });
          if (emptied && emptied.box.checked && emptySlot && emptySlot.value !== 'none') slots = [emptySlot.value];
          return ask(base, { uuid: id, item: o.item, amount: amount ? amount.value : '', slots: slots, outside: count('outside'), unknown: count('unknown'),
                             emptied: !!(emptied && emptied.box.checked), comment: comment.value,
                             recipient: sent.box.checked ? to.value : '', destination: sent.box.checked ? place.value : '' })
            .then(function (use) { document.dispatchEvent(new CustomEvent('obt:uses-changed')); return use; });
        });
      }).catch(function (e) { body.replaceChildren(); say(e.text || String(e)); });
    });
  }

  function slotKey(x) { return JSON.stringify([x.location_id, x.position]); }
  // One question per container: where is it now? f: { task, places, boxes }; own(i): more answers for container i; chosen(i): preselected.
  // Returns a function that gives { slots, outside, kept }.
  function places(body, say, f, own, chosen) {
    var rows = [];
    for (var i = 0; i < f.places; i++) (function (i) {
      var mine = own(i), first = choice((mine.length || f.boxes.length ? [['', 'Choose…']] : []).concat(mine, [['outside', 'Not in a box']],
        f.boxes.map(function (b) { return ['box:' + b.id, 'In another slot of ' + b.name + '…']; })));
      first.required = true;
      if (chosen(i)) first.value = chosen(i);
      var second = choice([]), more = field('Slot', second), latest = 0; more.hidden = true;
      first.addEventListener('change', function () {
        var m = /^box:(\d+)$/.exec(first.value); more.hidden = !m; second.required = !!m; second.replaceChildren(); var asked = ++latest;
        if (!m) return;
        ask('/obt/tasks/' + f.task + '/free_slots?box=' + m[1]).then(function (r) {
          if (asked !== latest) return;
          second.append.apply(second, choice([['', r.free.length ? 'Choose…' : 'This box is full']].concat(r.free.map(function (x) { return [slotKey(x), x.label]; }))).children);
        }, function (e) { say(e.text); });
      });
      body.append(field(f.places > 1 ? 'Container ' + (i + 1) + ' is now' : 'The container is now', first), more);
      rows.push(function () { return /^box:/.test(first.value) ? second.value : first.value; });
    })(i);
    return function () {
      var now = rows.map(function (r) { return r(); }), count = function (v) { return now.filter(function (x) { return x === v; }).length; };
      return { outside: count('outside'), kept: count('kept'), slots: now.filter(function (x) { return x !== 'outside' && x !== 'kept'; })
        .map(function (x) { var s = JSON.parse(x); return { location_id: s[0], position: s[1] }; }) };
    };
  }

  // Core's Consume was lowered for an item kept in boxes (stock_consumption.rb): stock and slots are saved together, to Consume's own address.
  function returned(f) {
    if (waiting()) return Promise.resolve(null);
    return dialog('Where is it now?', 'Save', function (body, setSave, say) {
      var unsure = false, comment = el('input');
      body.append(el('div', f.name + ': ' + f.text + ' back in stock', 'font-weight:600;margin:0 0 12px;overflow-wrap:anywhere'));
      var now = places(body, say, f, function () { return f.shown.length ? [['kept', 'Still in its slot: the boxes are right']] : []; },
                       function () { return null; });
      var old = f.shown.map(function (x) { var c = check(x.label); c.id = x.id; return c; });
      if (old.length) {
        var box = el('fieldset', null, 'max-height:160px;overflow:auto;margin:0 0 12px;border:0;padding:0');
        box.append(el('legend', 'Old slots that are empty now (tick to free them)', 'font-size:inherit;font-weight:600;border:0;margin:0 0 4px')); old.forEach(function (c) { c.label.style.marginBottom = '4px'; box.append(c.label); }); body.append(box);
      }
      comment.maxLength = 1000; comment.required = true; comment.value = f.comment; body.append(field('Comment', comment, 'Why it comes back.'));
      setSave(function () {
        return ask(f.url, { stock_consumption: f.total, comment: comment.value,
          places: Object.assign({ freed: old.filter(function (c) { return c.box.checked; }).map(function (c) { return c.id; }) }, now()) }).then(function () { return true; }, function (e) {
          // sent again after a lost answer it is refused as outdated if the first one was saved: never counted twice
          if (unsure && e.stale) throw { text: 'The stock or the box has changed meanwhile, perhaps by this entry. Close this form and look at the consumed amount.', unsure: true };
          unsure = unsure || !!e.lost; throw e;
        });
      });
    });
  }

  function undo(use) {
    if (waiting()) return Promise.resolve(null);
    return dialog('Undo this use', 'Undo', function (body, setSave, say) {
      body.append(el('div', 'Loading…'));
      ask('/obt/uses/' + use.id + '/undo_form').then(function (f) {
        body.replaceChildren(el('div', f.item + ' (' + f.text + ')', 'font-weight:600;margin:0 0 12px;overflow-wrap:anywhere'));
        var reason = choice([['', 'Choose…'], ['mistake', 'Recorded by mistake'], ['returned', 'It went back unused']]); reason.required = true;
        body.append(field('Why', reason, 'Taken out and then thrown away is a use: do not undo it, write it in a comment.'));
        var now = places(body, say, f, function (i) {
          return f.freed.filter(function (x) { return x.free; }).map(function (x) { return [slotKey(x), 'Back in ' + x.label]; })
            .concat(f.unknown ? [['kept', 'Still in its slot: the boxes were right']] : []);
        }, function (i) { return f.freed[i] && f.freed[i].free ? slotKey(f.freed[i]) : null; });
        var comment = el('input'); comment.maxLength = 1000; body.append(field('Comment (optional)', comment));
        body.append(el('div', 'The text in the note stays as it is: correct it there.', GREY));
        reason.focus();
        setSave(function () {
          return ask('/obt/uses/' + use.id + '/undo', Object.assign({ reason: reason.value, comment: comment.value }, now()));
        });
      }).catch(function (e) { body.replaceChildren(); say(e.text || String(e)); });
    });
  }

  // Which item? Same search as in Notes.
  function pick(taskId, searchUrl) {
    return new Promise(function (resolve) {
      var chosen = null;
      dialog('Record use: choose the item', 'Next', function (body, setSave) {
        var q = el('input'), list = el('div', null, 'max-height:300px;overflow:auto'), latest = 0; q.type = 'search'; q.autocomplete = 'off';
        body.append(field('Item name or ID', q), list);
        var search = function () {
          var asked = ++latest; chosen = null; setSave(null);
          fetch(searchUrl + '?task_id=' + taskId + '&q=' + encodeURIComponent(q.value.trim()), { credentials: 'same-origin', headers: { Accept: 'application/json' } })
            .then(function (r) { return r.ok ? r.json() : Promise.reject(r.status); })
            .then(function (j) {
              if (asked !== latest) return;
              var items = j.inventory || [];
              list.replaceChildren.apply(list, items.length ? items.map(function (i) {
                var l = el('label', null, 'display:flex;gap:8px;margin:0;padding:6px 0;cursor:pointer;overflow-wrap:anywhere'), radio = el('input'); radio.type = 'radio'; radio.name = 'obt-item';
                radio.addEventListener('change', function () { chosen = i.id; setSave(function () { return Promise.resolve(true); }); });
                l.append(radio, el('span', i.name + ' · ' + i.code + ' · ' + i.inventory)); return l;
              }) : [el('div', 'No matches')]);
            }).catch(function () { if (asked === latest) list.replaceChildren(el('div', 'Search unavailable')); });
        };
        var wait; q.addEventListener('input', function () { clearTimeout(wait); wait = setTimeout(search, 250); });
        q.focus(); search();
      }).then(function (ok) { resolve(ok ? chosen : null); });
    });
  }

  function list() {
    var root = document.getElementById('obt-uses');
    if (!root || root.dataset.ready) return;
    root.dataset.ready = '1';
    var taskId = root.dataset.taskId, rows = el('ul', null, 'margin:0;padding:0'), head = root.querySelector('[data-obt=uses-head]'), all = false;
    var add = button('Record use', 'secondary', function () {
      pick(taskId, root.dataset.searchUrl).then(function (item) { if (item) record({ taskId: taskId, item: item }); });
    });
    add.hidden = true; head.append(add); root.append(rows);
    function line(u, can) {
      var li = el('li', null, 'list-style:none;padding:8px 0;border-top:1px solid var(--obt-line, #eaecf0)'), a = el('a', u.name, 'overflow-wrap:anywhere');
      if (u.url) {
        a.href = u.url; a.className = 'text-sn-science-blue record-info-link';
      }
      var what = el('div'); what.append(a, el('span', ' (' + u.text + ')', u.undone ? 'text-decoration:line-through' : '')); li.append(what);
      li.append(el('div', [u.at, u.by, u.sent_to && 'sent to ' + u.sent_to, u.comment].filter(Boolean).join(', '), GREY));
      if (u.undone) {
        li.append(el('div', ['Undone ' + u.undone.at, u.undone.by, u.undone.reason === 'mistake' ? 'recorded by mistake' : 'went back unused', u.undone.places.join(', '), u.undone.comment].filter(Boolean).join(', '), GREY));
      } else {
        var actions = el('div', null, 'display:flex;gap:4px;flex-wrap:wrap');
        actions.append(button('Undo', 'light', function () { undo(u).then(function (done) { if (done) load(); }); }));
        if (document.getElementById('obt-notes-root') && can) {
          var insert = button('Insert into Notes', 'light', function () { document.dispatchEvent(new CustomEvent('obt:insert-use', { detail: u })); });
          insert.dataset.obtInsert = '1'; insert.hidden = !root.dataset.writable; actions.append(insert);
        }
        li.append(actions);
      }
      return li;
    }
    var latest = 0;
    function load(then) {
      if (typeof then === 'function') unseen.push(then); // (as a click handler it gets the event)
      var asked = ++latest;                                // an older answer never replaces a newer one
      ask('/obt/tasks/' + taskId + '/uses' + (all ? '?all=1' : '')).then(function (j) {
        if (asked !== latest) return;
        add.hidden = !j.can_record;
        rows.replaceChildren.apply(rows, j.uses.length ? j.uses.map(function (u) { return line(u, j.can_record); }) : [el('li', 'Nothing recorded yet.', 'list-style:none;' + GREY)]);
        if (j.uses.length < j.total) rows.append(button('Show all', 'light', function () { all = true; load(); }));
        if (root.isConnected) unseen.splice(0).forEach(function (free) { free(); });
      }, function (e) { if (asked === latest) rows.replaceChildren(el('li', e.text, 'list-style:none;color:' + RED), button('Retry', 'light', load)); });
    }
    document.addEventListener('obt:uses-changed', function changed(e) { if (root.isConnected) load(e.detail); else document.removeEventListener('obt:uses-changed', changed); });
    load();
  }
  // notes.js says when the note can be written (Insert into Notes needs it)
  document.addEventListener('obt:notes-writable', function (e) {
    var root = document.getElementById('obt-uses'); if (!root) return;
    if (e.detail) root.dataset.writable = '1'; else delete root.dataset.writable;
    root.querySelectorAll('[data-obt-insert]').forEach(function (b) { b.hidden = !e.detail; });
  });
  // Back shows a copy of the page without its listeners: keep the empty list in it, so list() builds it again
  document.addEventListener('turbolinks:before-cache', function () {
    var root = document.getElementById('obt-uses'); if (!root || !root.dataset.ready) return;
    root.querySelectorAll(':scope > ul, :scope > [data-obt=uses-head] > button').forEach(function (e) { e.remove(); });
    delete root.dataset.ready; delete root.dataset.writable;
    document.querySelectorAll('dialog.obt-use-dialog').forEach(function (e) { e.remove(); });
  });
  document.addEventListener('turbolinks:load', list);
  if (document.readyState !== 'loading') list(); else document.addEventListener('DOMContentLoaded', list);
  window.obtUses = { record: record, returned: returned };
})();
