// SPDX-License-Identifier: MPL-2.0
// Home "Lab activity" widget: a 53-week grid (weeks start Sunday), "Lab | Me" toggle, the tasks of a clicked day.
(function () {
  'use strict';
  if (window.obtHeatmapInit) { window.obtHeatmapInit(); return; }

  var KEY = 'obtHeatmapScope';
  var DAY = 24 * 60 * 60 * 1000;

  function format(iso, options) {
    return new Date(iso + 'T00:00:00Z').toLocaleDateString('en-US', Object.assign({ timeZone: 'UTC' }, options));
  }
  function longDate(iso) { return format(iso, { month: 'short', day: 'numeric', year: 'numeric' }); }
  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text) node.textContent = text;
    return node;
  }
  function getJson(url) {
    return fetch(url, { credentials: 'same-origin', headers: { Accept: 'application/json' } }).then(function (response) {
      if (!response.ok) throw new Error('HTTP ' + response.status);
      return response.json();
    });
  }
  function storedScope() {
    try { return window.localStorage.getItem(KEY) === 'me' ? 'me' : 'lab'; } catch (e) { return 'lab'; }
  }

  function setUp(widget) {
    var grid = widget.querySelector('.obt-heatmap-grid');
    var scroll = widget.querySelector('.obt-heatmap-scroll');
    var list = widget.querySelector('.obt-heatmap-day');
    var toggles = widget.querySelectorAll('button[data-scope]');
    var scope = storedScope();
    var loads = 0; // answers to superseded requests are ignored
    var days = 0;

    function cell(column, row, node) {
      node.style.gridColumn = column;
      node.style.gridRow = row;
      grid.appendChild(node);
    }

    function draw(data) {
      grid.textContent = '';
      ['Mon', 'Wed', 'Fri'].forEach(function (name, i) { cell(1, 3 + 2 * i, el('span', 'obt-heatmap-label', name)); });
      var from = Date.parse(data.from + 'T00:00:00Z');
      var total = Math.round((Date.parse(data.to + 'T00:00:00Z') - from) / DAY) + 1;
      var month = '';
      for (var i = 0; i < total; i += 1) {
        var iso = new Date(from + i * DAY).toISOString().slice(0, 10);
        var column = 2 + Math.floor(i / 7);
        if (i % 7 === 0 && iso.slice(0, 7) !== month) {
          month = iso.slice(0, 7);
          // the range's first month is named only if it spans three weeks, so it cannot run into the next name
          if (i > 0 || new Date(from + 14 * DAY).toISOString().slice(0, 7) === month) {
            var name = el('span', 'obt-heatmap-label', format(iso, { month: 'short' }));
            // in the last week column the name extends inward, never past the grid (the card is exactly as wide as the grid)
            if (column === 2 + Math.floor((total - 1) / 7)) name.style.direction = 'rtl';
            cell(column, 1, name);
          }
        }
        var entry = data.days[iso];
        var count = entry ? entry[0] : 0;
        var label = (count === 1 ? '1 contribution' : (count || 'No') + ' contributions') + ' on ' + longDate(iso) +
          (count ? ' (one per person per task per day)' : '');
        var square = el(count ? 'button' : 'span', 'obt-heatmap-cell');
        square.dataset.level = entry ? entry[1] : 0;
        square.dataset.date = iso;
        square.title = label;
        square.setAttribute('aria-label', label);
        if (count) {
          square.type = 'button';
          square.setAttribute('aria-pressed', 'false');
        } else {
          square.setAttribute('role', 'img');
        }
        cell(column, 2 + (i % 7), square);
      }
      scroll.scrollLeft = scroll.scrollWidth; // narrow screens start at today
    }

    function load() {
      var request = ++loads;
      days += 1;
      list.textContent = '';
      toggles.forEach(function (button) {
        var active = button.dataset.scope === scope;
        button.classList.toggle('active', active);
        button.setAttribute('aria-pressed', String(active));
      });
      getJson(widget.dataset.url + '?scope=' + scope).then(function (data) {
        if (request === loads) draw(data);
      }).catch(function () {
        if (request !== loads) return;
        grid.textContent = '';
        list.textContent = 'Could not load activity. Reload the page to try again.';
      });
    }

    function showDay(square) {
      var iso = square.dataset.date;
      var request = ++days;
      grid.querySelectorAll('button[aria-pressed="true"]').forEach(function (b) { b.setAttribute('aria-pressed', 'false'); });
      square.setAttribute('aria-pressed', 'true');
      getJson(widget.dataset.dayUrl + '?scope=' + scope + '&date=' + iso).then(function (data) {
        if (request !== days) return;
        list.textContent = '';
        list.appendChild(el('strong', '', 'Tasks worked on ' + longDate(iso)));
        var items = el('ul');
        data.tasks.forEach(function (task) {
          var link = el('a', '', task.name);
          link.href = task.url;
          var item = el('li');
          item.appendChild(link);
          items.appendChild(item);
        });
        if (data.hidden > 0) items.appendChild(el('li', '', '+' + data.hidden + ' more'));
        list.appendChild(items);
        list.scrollIntoView({ block: 'nearest' });
      }).catch(function () {
        if (request === days) list.textContent = 'Could not load that day.';
      });
    }

    // on* handlers (not addEventListener): a page restored from the Turbolinks cache is set up again without doubling them
    grid.onclick = function (event) {
      var square = event.target.closest('button.obt-heatmap-cell');
      if (square) showDay(square);
    };
    toggles.forEach(function (button) {
      button.onclick = function () {
        scope = button.dataset.scope;
        try { window.localStorage.setItem(KEY, scope); } catch (e) { /* not remembered */ }
        load();
      };
    });
    load();
  }

  window.obtHeatmapInit = function () {
    document.querySelectorAll('.obt-heatmap-widget').forEach(function (widget) {
      if (widget.obtHeatmap) return; // a DOM property: not copied into the Turbolinks cache snapshot
      widget.obtHeatmap = true;
      setUp(widget);
    });
  };
  document.addEventListener('turbolinks:load', window.obtHeatmapInit);
  if (document.readyState !== 'loading') window.obtHeatmapInit();
}());
