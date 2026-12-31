// SPDX-License-Identifier: MPL-2.0
// The lab calendar grid (/obt/calendar): @schedule-x month / week / day, everything placed in the lab time zone. SciNote's dates come
// from /obt/calendar/events; subscribed calendars come as sanitized ICS text from /obt/calendar/feed_data and are expanded here with
// ical.js, only for the range on screen. Nothing from an event is ever set as HTML.
import 'temporal-polyfill/global';
import {
  createCalendar, createViewDay, createViewWeek, createViewMonthGrid
} from '@schedule-x/calendar';
import { createEventsServicePlugin } from '@schedule-x/events-service';
import { createEventRecurrencePlugin } from '@schedule-x/event-recurrence';
import { createCalendarControlsPlugin } from '@schedule-x/calendar-controls';
import { createScrollControllerPlugin } from '@schedule-x/scroll-controller';
import ICAL from '../../../vendor/assets/obt/ical/ical.js';

// steps of one recurrence rule: enough for a daily event that began decades ago
const MAX_STEPS = 20000;
const STORE = 'obt-calendar-hidden';
// [main, container, onContainer] for light pages, then for dark ones (dark mode: theme.js sets <html data-obt-dark>)
const COLORS = { // obt-dark-ok: each layer has its own dark set below, passed to schedule-x as darkColors
  task: ['#3b6fd8', '#dbe6fb', '#10295c'], // obt-dark-ok
  experiment: ['#6f2dc1', '#efdfff', '#2b004a'], // obt-dark-ok
  booking: ['#b7791f', '#fff0d2', '#4a2b00'], // obt-dark-ok
  university_holiday: ['#c4314b', '#ffe0e8', '#4d0017'], // obt-dark-ok
  lab: ['#1f7a5c', '#d6f2e8', '#06331f'], // obt-dark-ok
  federal: ['#667085', '#eaecf0', '#1d2939'] // obt-dark-ok
};
const DARK_COLORS = {
  task: ['#8ab4f8', '#1d2f52', '#dbe6fb'], // obt-dark-ok: dark set
  experiment: ['#c4a3f5', '#33204f', '#efdfff'], // obt-dark-ok: dark set
  booking: ['#f0b75e', '#3d2b0c', '#fff0d2'], // obt-dark-ok: dark set
  university_holiday: ['#f28da0', '#4a1a25', '#ffe0e8'], // obt-dark-ok: dark set
  lab: ['#6fcfa6', '#12382b', '#d6f2e8'], // obt-dark-ok: dark set
  federal: ['#a9b4c2', '#2a313d', '#eaecf0'] // obt-dark-ok: dark set
};
const isDarkPage = () => document.documentElement.hasAttribute('data-obt-dark');
const layerOf = (kind) => {
  if (kind === 'closure') return 'university_holiday';
  if (kind === 'conference' || kind === 'field_trip') return 'lab';
  return kind;
};
const colorSet = ([main, container, onContainer]) => ({ main, container, onContainer });
const plainDate = (t) => Temporal.PlainDate.from({ year: t.year, month: t.month, day: t.day });
const plainDateTime = (t) => Temporal.PlainDateTime.from({
  year: t.year, month: t.month, day: t.day, hour: t.hour, minute: t.minute, second: t.second
});

// an ICAL.Time -> Temporal in the lab zone. tzid: the property's own, for zones the file does not define.
function when(time, tzid, zone) {
  if (time.isDate) return plainDate(time);
  if (time.zone && time.zone !== ICAL.Timezone.localTimezone) {
    return Temporal.Instant.fromEpochMilliseconds(time.toUnixTime() * 1000).toZonedDateTimeISO(zone);
  }
  const wall = plainDateTime(time);
  if (tzid) {
    try {
      return wall.toZonedDateTime(tzid).withTimeZone(zone);
    } catch (e) { /* unknown name: the lab's wall clock */ }
  }
  return wall.toZonedDateTime(zone);
}

const isDay = (value) => value instanceof Temporal.PlainDate;
const dayOf = (value) => (isDay(value) ? value : value.toPlainDate());
// inclusive days on both sides
const overlaps = (start, end, from, to) => Temporal.PlainDate.compare(dayOf(start), to) <= 0
  && Temporal.PlainDate.compare(dayOf(end), from) >= 0;

// ---- subscribed calendars -------------------------------------------------------------------------------------------------------
function occurrence(event, startTime, endTime, tzid, zone, from, to, out) {
  const component = event.component;
  if (String(component.getFirstPropertyValue('status') || '').toUpperCase() === 'CANCELLED') return;

  const start = when(startTime, tzid, zone);
  let end = when(endTime, component.getFirstProperty('dtend')?.getParameter('tzid') || tzid, zone);
  // ICS ends all-day events on the day after; the grid wants the last day
  if (isDay(start)) {
    end = isDay(end) ? end.subtract({ days: 1 }) : start;
    if (Temporal.PlainDate.compare(end, start) < 0) end = start;
  }
  if (!overlaps(start, end, from, to)) return;

  out.push({
    title: event.summary || '(no title)', location: event.location || '', start, end
  });
}

function expandSeries(master, exceptions, zone, from, to, out) {
  const event = new ICAL.Event(master, { exceptions, strictExceptions: true });
  const tzid = master.getFirstProperty('dtstart').getParameter('tzid');
  if (!event.isRecurring()) {
    occurrence(event, event.startDate, event.endDate, tzid, zone, from, to, out);
    return;
  }
  // one day of slack for zone differences; moved instances are drawn from their own dates below
  const limit = to.add({ days: 2 }).toString();
  const iterator = event.iterator();
  for (let step = 0; step < MAX_STEPS; step += 1) {
    const next = iterator.next();
    if (!next || plainDate(next).toString() > limit) break;

    const details = event.getOccurrenceDetails(next);
    const { item } = details;
    // an instance with its own override is drawn from that override below; "this and all following" (RANGE) also
    // changes the later instances, which only exist here
    if (item === event) {
      occurrence(event, details.startDate, details.endDate, tzid, zone, from, to, out);
    } else if (item.modifiesFuture() && item.recurrenceId.compare(next) !== 0) {
      const itemTzid = item.component.getFirstProperty('dtstart').getParameter('tzid') || tzid;
      occurrence(item, details.startDate, details.endDate, itemTzid, zone, from, to, out);
    }
  }
}

// every occurrence of a sanitized calendar that touches the days [from, to]
function expand(ics, zone, from, to) {
  const calendar = new ICAL.Component(ICAL.parse(ics));
  const series = new Map();
  calendar.getAllSubcomponents('vevent').forEach((component, index) => {
    const uid = component.getFirstPropertyValue('uid') || `no-uid-${index}`;
    if (!series.has(uid)) series.set(uid, { masters: [], exceptions: [] });
    series.get(uid)[component.hasProperty('recurrence-id') ? 'exceptions' : 'masters'].push(component);
  });
  const out = [];
  series.forEach(({ masters, exceptions }) => {
    // one broken event must not hide the others
    masters.forEach((master) => {
      try { expandSeries(master, exceptions, zone, from, to, out); } catch (e) { console.warn('calendar: event skipped', e.name); }
    });
    exceptions.forEach((component) => {
      try {
        const event = new ICAL.Event(component);
        const tzid = component.getFirstProperty('dtstart').getParameter('tzid');
        occurrence(event, event.startDate, event.endDate, tzid, zone, from, to, out);
      } catch (e) { console.warn('calendar: event skipped', e.name); }
    });
  });
  return out;
}

// ---- SciNote's own items --------------------------------------------------------------------------------------------------------
// Recurring bookings carry the lab's wall-clock time: expanded as floating times, so 10:00 stays 10:00 across DST.
function expandItem(item, zone, from, to) {
  const make = (start, end) => ({
    title: item.title, url: item.url, kind: item.kind, start, end
  });
  if (!item.rrule) {
    if (item.all_day) return [make(Temporal.PlainDate.from(item.start), Temporal.PlainDate.from(item.end))];

    const at = (s) => Temporal.Instant.from(s).toZonedDateTimeISO(zone);
    return [make(at(item.start), at(item.end))];
  }
  const parse = (s) => (item.all_day ? ICAL.Time.fromDateString(s.slice(0, 10)) : ICAL.Time.fromDateTimeString(s));
  const first = parse(item.start);
  const Plain = item.all_day ? Temporal.PlainDate : Temporal.PlainDateTime;
  const length = Plain.from(item.start).until(Plain.from(item.end));
  const iterator = ICAL.Recur.fromString(item.rrule).iterator(first);
  const out = [];
  for (let step = 0; step < MAX_STEPS; step += 1) {
    const next = iterator.next();
    if (!next || plainDate(next).toString() > to.toString()) break;

    const local = item.all_day ? plainDate(next) : plainDateTime(next);
    const start = item.all_day ? local : local.toZonedDateTime(zone);
    const end = item.all_day ? local.add(length) : local.add(length).toZonedDateTime(zone);
    if (overlaps(start, end, from, to)) out.push(make(start, end));
  }
  return out;
}

// ---- the page -------------------------------------------------------------------------------------------------------------------
function hiddenLayers() {
  try { return new Set(JSON.parse(window.localStorage.getItem(STORE) || '[]')); } catch (e) { return new Set(); }
}

async function getJson(url) {
  const response = await fetch(url, { headers: { Accept: 'application/json' }, credentials: 'same-origin' });
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

async function mount(element) {
  const zone = element.dataset.zone;
  const status = document.getElementById('obt-calendar-status');
  const detail = document.getElementById('obt-calendar-detail');
  const layers = document.getElementById('obt-calendar-layers');
  const hidden = hiddenLayers();
  const token = {};
  element.obtMount = token;
  let calendar = null;
  let feeds = [];
  let themeWatch = null;

  // registered before the first request: leaving the page while it is still loading must not cache a "mounted" empty grid
  document.addEventListener('turbolinks:before-cache', () => {
    themeWatch?.disconnect();
    calendar?.destroy();
    element.replaceChildren();
    delete element.dataset.mounted;
    feeds.forEach((feed) => layers.querySelector(`input[data-layer="feed-${feed.id}"]`)?.parentElement.remove());
  }, { once: true });

  try {
    feeds = (await getJson(element.dataset.feedsUrl)).feeds;
  } catch (e) {
    status.textContent = 'The subscribed calendars could not be loaded.';
  }
  // left (and possibly restored and mounted again) in the meantime
  if (!element.isConnected || element.obtMount !== token) return;

  const stale = feeds.filter((f) => f.stale_since).map((f) => `${f.name}: stale since ${f.stale_since}`);
  if (stale.length) status.textContent = stale.join('. ');

  const calendars = {};
  Object.entries(COLORS).forEach(([name, set]) => {
    calendars[name] = { colorName: name, lightColors: colorSet(set), darkColors: colorSet(DARK_COLORS[name]) };
  });
  feeds.forEach((feed) => {
    const name = `feed-${feed.id}`;
    // a feed's own color stays its main color; the tint and the text follow the page
    calendars[name] = { colorName: name, lightColors: colorSet([feed.color, `${feed.color}26`, '#101828']), // obt-dark-ok: darkColors next
                        darkColors: colorSet([feed.color, `${feed.color}40`, '#e5e7eb']) }; // obt-dark-ok: dark set
    const label = document.createElement('label');
    const box = document.createElement('input');
    box.type = 'checkbox';
    box.dataset.layer = name;
    const swatch = document.createElement('span');
    swatch.className = 'obt-cal__swatch';
    swatch.style.background = feed.color;
    label.append(box, swatch, feed.name);
    layers.append(label);
  });

  const events = createEventsServicePlugin();
  const controls = createCalendarControlsPlugin();
  let shown = new Map();
  let range = null;
  let items = [];
  let request = 0;

  function paint() {
    if (!range) return;
    const [from, to] = range;
    const all = [];
    items.forEach((item) => {
      const layer = layerOf(item.kind);
      if (!hidden.has(layer)) expandItem(item, zone, from, to).forEach((o) => all.push({ ...o, layer }));
    });
    feeds.forEach((feed) => {
      const layer = `feed-${feed.id}`;
      if (hidden.has(layer) || !feed.ics) return;
      try {
        expand(feed.ics, zone, from, to)
          .filter((o) => !feed.title_filter.length || feed.title_filter.some((t) => o.title.toLowerCase().includes(t)))
          .forEach((o) => all.push({ ...o, layer, source: feed.name }));
      } catch (e) {
        status.textContent = `${feed.name}: this calendar could not be read.`;
      }
    });
    shown = new Map();
    events.set(all.map((o, i) => {
      const id = `e${i}`;
      shown.set(id, o);
      return {
        id, title: o.title, start: o.start, end: o.end, calendarId: o.layer
      };
    }));
  }

  async function load(value) {
    const from = dayOf(value.start);
    const to = dayOf(value.end);
    range = [from, to];
    detail.hidden = true;
    const mine = ++request;
    paint();
    try {
      const data = await getJson(`${element.dataset.eventsUrl}?from=${from}&to=${to}`);
      if (mine !== request) return;
      items = data.items;
      paint();
    } catch (e) {
      status.textContent = 'The dates could not be loaded.';
    }
  }

  function showDetail(event) {
    const o = shown.get(String(event.id));
    if (!o) return;
    const format = (v) => (isDay(v) ? v.toString() : `${v.toPlainDate()} ${v.toPlainTime().toString().slice(0, 5)}`);
    const title = document.createElement(o.url ? 'a' : 'strong');
    title.textContent = o.title;
    if (o.url) title.href = o.url;
    const time = document.createElement('span');
    const first = format(o.start);
    const last = format(o.end);
    time.textContent = first === last ? first : `${first} - ${last}`;
    detail.replaceChildren(title, time);
    [o.location, o.source].filter(Boolean).forEach((text) => {
      const part = document.createElement('span');
      part.textContent = text;
      detail.append(part);
    });
    detail.hidden = false;
  }

  calendar = createCalendar({
    calendars,
    isDark: isDarkPage(),
    timezone: zone,
    selectedDate: Temporal.Now.plainDateISO(zone),
    firstDayOfWeek: 7, // Sunday, as SciNote's bookings page
    views: [createViewMonthGrid(), createViewWeek(), createViewDay()],
    defaultView: createViewMonthGrid().name,
    weekOptions: { timeAxisFormatOptions: { hour: '2-digit', hourCycle: 'h23' } },
    monthGridOptions: { nEventsPerDay: 6 },
    events: [],
    callbacks: {
      onRangeUpdate: (value) => { load(value); },
      onEventClick: showDetail
    }
  }, [createEventRecurrencePlugin(), events, controls, createScrollControllerPlugin({ initialScroll: '07:50' })]);
  calendar.render(element);
  load(controls.getRange());
  // follow a theme change made while the page is open (gear menu, or the OS switching under "Match System Default")
  themeWatch = new MutationObserver(() => { calendar.setTheme(isDarkPage() ? 'dark' : 'light'); });
  themeWatch.observe(document.documentElement, { attributes: true, attributeFilter: ['data-obt-dark'] });

  layers.querySelectorAll('input[data-layer]').forEach((box) => {
    box.checked = !hidden.has(box.dataset.layer);
    box.addEventListener('change', () => {
      if (box.checked) hidden.delete(box.dataset.layer); else hidden.add(box.dataset.layer);
      try { window.localStorage.setItem(STORE, JSON.stringify([...hidden])); } catch (e) { /* private mode */ }
      detail.hidden = true;
      paint();
    });
  });

}

function start() {
  const element = document.getElementById('obt-calendar');
  if (!element || element.dataset.mounted) return;
  element.dataset.mounted = '1';
  mount(element);
}

// the script runs again on each Turbolinks visit: one set of listeners only
if (!window.obtCalendarStart) {
  window.obtCalendarStart = start;
  document.addEventListener('turbolinks:load', () => window.obtCalendarStart());
  document.addEventListener('DOMContentLoaded', () => window.obtCalendarStart());
}
if (document.readyState !== 'loading') window.obtCalendarStart();
