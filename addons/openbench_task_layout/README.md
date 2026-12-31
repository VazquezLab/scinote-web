# openbench_task_layout

SciNote add-on (Rails engine) for the task page (`my_modules/protocols`):

- **Notes and Protocol side by side, 1:1**, on screens ≥ 1280 px (Details stays full width above them; Notes stays in
  view while the protocol scrolls). Narrower screens stack Details, Notes, Protocol.
- **Floating Navigator** on the task page: it opens as an overlay over the content instead of taking a column, so the
  content width never changes. SciNote's own open / close / resize controls and the saved navigator state (shared with
  other pages) are unchanged. Keyboard: the header opener is a native button; opening it from the keyboard focuses the
  panel's Close button (a real, named button in this fork's core); Escape closes the panel when focus is in it (an open modal or
  dropdown handles Escape first). Other pages keep the in-flow navigator.
- **Collaborative Notes** (behind `OBT_COLLAB_NOTES`): Tiptap + Yjs editor synced through a Hocuspocus server
  (`sync/`), unified @mentions with notifications, earlier versions viewer, Markdown import/export. See
  `vendor/assets/obt/VENDORED.md` for the bundled libraries and [`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) for their
  licenses.
  Task copies (duplicate, copy to another experiment, experiment template) keep their Notes images: core's re-pointing of the
  copy's image tokens at its own attachments is allowed through the single-writer guard, a copy whose re-pointing fails is marked
  failed instead of done, and a copy's Notes open only once the copy has finished (`lib/openbench_task_layout/task_copy.rb`; check:
  `test/task_copy_image_check.rb`, rails runner).
  **Notes size limit.** A prerequisite for saving a note is that its HTML as rendered by the editor (what SciNote stores as the task
  description) is at most **1,000,000 characters** (Unicode code points), core's task-description limit
  (`Constants::RICH_TEXT_MAX_LENGTH`, validated on `MyModule#description`). Markup and entities count: every paragraph, mark, link,
  mention and table adds characters, and `&`/`<`/`>` become `&amp;`/`&lt;`/`&gt;`; about 1 MB of plain text. The sync server
  checks this before it sends anything; Rails re-checks the sanitized HTML (normally the same or shorter) and its refusal reports its
  own count. Two backstops also apply: the collaborative (Yjs) state at most 8 MiB (`MAX_DOC_BYTES`, `NoteDoc::MAX_BYTES`) and the
  store request at most 16 MiB - 64 KiB (base64 state + HTML + on the first save the original description; Rails route limit
  16 MiB in `lib/openbench_task_layout/body_limit.rb`). A note under the HTML limit reaches a backstop only with a very large
  editing state or much non-ASCII/escaped text. A single paste or insert over about 400 KB is refused by the editor.
  When a note is too large the status chip shows "Not saved yet: this note is too large to save: its rendered HTML has N
  characters (limit 1,000,000); remove content" (a backstop: "... would exceed the server's size limit ..."). The change stays
  unsaved in the room and, where browser storage works, in the local draft. A refusal that is repeatable for the note's state (the
  HTML limit, Rails' HTML count, the state and request caps) is not re-attempted while the note is unchanged (the editor's periodic
  re-offers are answered at once); a refusal that is not (a bare 413, a merge with a collaborator's concurrent save over the memory
  ceiling) is retried with backoff (1 s doubling to 30 s). Any change, an own trim or a collaborator's, is saved as soon as it fits, and
  the original editor's status then turns to Saved. Removing content reduces the rendered HTML; the encoded Yjs state need not
  shrink (deletions add metadata), so in rare cases a backstop can still refuse the trimmed note. Check:
  `sync/test/size_limit_check.mjs` (fake Rails + private sync servers, no database).
- **Notes toolbar, menus and lab blocks**: a fixed toolbar `Insert ▾ | H ▾ | B I U S | link |
  code | A ▾ | X₁ X¹ | • 1. ☑ | More ▾ | undo redo` (role=toolbar, one Tab stop, Alt-F10 from the text, Escape back), a selection bubble
  (Tiptap BubbleMenu; pointer shortcut, same commands), a "+" on empty lines (FloatingMenu) and a "/" command list (Tiptap Suggestion).
  Insert: Section (divider + heading, Ctrl+\\), Table…, Well plate… (6-384 wells: a table with row letters / column numbers as header
  cells, label in the corner cell), Insert image… (with optional description = alt text), Code block (insert-only, Ctrl+Alt+C), Symbol…
  (Ctrl+;), Quote, Divider; unbuilt items are listed greyed ("coming later"). More: **Critical point** / **Pause point** callouts (Tiptap
  Details nodes; collapsible on the page only, never written to the note; stored for SciNote as
  `<div class="obt-callout obt-callout--critical"><p class="obt-callout__label">Critical point</p>...` which core's sanitizer keeps, so
  reports, copies and shareable links show the kind; Markdown `> [!CRITICAL] title`). Editor schema v3 (additions only: v2 notes open
  normally; open tabs of the old build go read-only and reload). Markdown export now keeps sub/superscripts (`H<sub>2</sub>O`), writes code
  blocks with tilde fences (a "```" line inside no longer breaks re-import), normalizes import languages to one word, and asks before
  exporting merged table cells / shortening legacy code languages. Not in this phase: drag handle / block moves (Yjs has no move: a
  collaborator's concurrent edit in a moved block could be lost), font size / family.
  Checks: `test/notes_toolbar_v23_check.js` (Playwright, two editors + viewer), `test/notes_markdown_v23_unit.mjs`,
  `test/schema_compat_unit.mjs`, `sync/test/convert_fixtures.mjs`, real path `test/notes_toolbar_v23_realpath.{js,rb}` +
  `test/notes_toolbar_v23_reseed.mjs`, (the v2->v3 rollout check is archived in `test/archive/`; Versions restore is covered by `test/notes_popout_check.js`) (fixture `test/notes_toolbar_v23_fixtures.rb`).
- **Keyboard shortcut quick reference**: Alt+Shift+K (macOS Option+Shift+K) anywhere in the Notes pane, or the "?" button at the end of
  the toolbar (viewers, who have no toolbar: a "Keyboard shortcuts" button in the Notes header), opens a modal dialog listing the editor's
  shortcuts by group (Formatting, Text and blocks incl. Quote / alignment / Heading 4-6 that have no toolbar button, Insert, Editing,
  Navigation, and on the task page a pointer to Alt+0 = TinyMCE's own help in Protocol step editors). Escape or Close returns focus to
  where it was (the button, the text with the same caret, a toolbar button, or the Notes heading after access loss). One source,
  `vendor/build-tiptap/shortcuts.js`: the add-on keymap, toolbar tooltips, `aria-keyshortcuts` (ARIA key names: on macOS no "⌘" any
  more) and menu `<kbd>` labels are all derived from it; changing the opener is a one-line change there (`OPENER`). Not opened while a
  menu, picker or dialog is open, during IME composition or key repeat. Checks: `test/shortcuts_registry_unit.mjs` (every listed Tiptap
  key is still declared by its extension; reports undocumented keys after an upgrade, non-failing) and `test/notes_shortcuts_check.js`
  (Playwright: every listed chord pressed for real, dialog focus / narrow widths / viewer / emulated macOS). Manual checks still owed:
  real macOS (Safari, Chrome), Windows with two input languages (Alt+Shift switches the input language only when released without
  another key), NVDA browse and focus modes, and Alt+0 inside a Protocol step's TinyMCE editor opening its help.
- **Science blocks** (phase 1b, editor schema v4, additions only): Insert -> **Timer…**, **Protein structure…**, **Sequence
  alignment…**, **Network / pathway…** (also on "+" and "/"), More -> **Aggregate time**. Each block is one atom stored for SciNote as
  `<div class="obt-block obt-block--<kind>"><p class="obt-block__title">generated title</p><pre
  class="obt-block__data">data</pre></div>` (kept by core's sanitizer, so the fallback, version viewer, reports, copies and shareable
  links show the title and the data) and in Markdown as one fenced block (`obt-structure`, `obt-timer`, `obt-alignment`,
  `cytoscape-json`). *Protein structure*: a PDB ID + style; the 3D view (Mol*, `notes-molstar.js`, loaded only on "Load 3D structure")
  downloads `https://files.rcsb.org/download/<ID>.cif` on that click only - the ONLY request any Notes code makes outside this SciNote
  instance (`connect-src` is extended by exactly that host, app-wide); offline / no WebGL show a message and the RCSB link. *Sequence
  alignment*: FASTA (at most 200 sequences, 10,000 residues each and 512 KB in all), residue colours, 100-column pages, plain-text
  view. *Network*: Cytoscape.js elements JSON (at most 500 elements; `notes-cytoscape.js` loaded on "Show interactive view"), up to 10
  named views saved in the note (each a separate child holding its name and geometry as one value, so two people saving different
  views both keep theirs, and replacing a view that someone else re-saved meanwhile is refused), the last picked view, and a text list
  of nodes and edges. The 10-view limit applies to saving a new view: two offline saves may leave 11 or more, which are all kept,
  shown and deletable. *Timer*: the note stores only label + duration; the countdown is per person and per browser (local storage),
  never written to the note. *Aggregate time*: sums the durations in the selection ("5 min", "1:30 h", ranges count their larger end,
  "1 h 30 min" is one duration, timers in the selection included) and inserts the total as plain text. Edit dialogs refuse a save if
  someone changed the block meanwhile ("Updated by a collaborator" marks the block). Checks: `test/notes_science_blocks_check.js`
  (Playwright, two editors + viewer, synthetic mmCIF via route), `test/notes_science_blocks_unit.mjs`,
  `test/schema_compat_unit.mjs`, `sync/test/convert_fixtures.mjs` (sections 14-15), `sync/test/size_limit_check.mjs` (case k),
  real path `test/notes_science_blocks_realpath.rb` + `test/notes_science_blocks_reseed.mjs`.
- **Known limitations of science blocks.** A block's data is replaced as a whole: two people editing the same block's data at the same
  moment -> the later save wins (the other sees "Updated by a collaborator"; a stale dialog refuses to save). A copied or imported timer
  gets a new id (its countdown starts fresh). The whole note must still fit core's 1,000,000-character description, so a few large
  alignments can fill it (the 512 KB alignment cap keeps one block well under it).
- **Restore an earlier version** (Versions -> "Restore this version"): periodic snapshots taken since the feature exists and every
  "Before restoring a version" entry are restorable (they keep the note's Yjs state; older entries are view-only). The requester must be
  the only editor; the version is committed as a fresh note history in one transaction that also archives the replaced note, the
  persisted description must match the version byte for byte, no @mention notifications are sent, and every open page reloads onto it.
  Any other window or tab that has the note open FOR EDITING (yours or someone else's, incl. a Notes pop-out; read-only viewers do not
  count) blocks it: "This note is also open in another window or tab (yours or someone else's). Close the others, then try again."
- **Notes pop-out** (multi-display): the Notes header's "Open in new window" (and the plain "New tab" link, which works without script,
  with the keyboard and despite pop-up blockers) opens the core task page with `?obt_popout=notes`: only the Notes pane plus a strip
  naming the task, project and experiment; window title "Notes · <task> · SciNote". No new route, permission or CSP change (an invalid
  value renders the normal page). The pop-out is simply another client of the same note, like a second tab: the main window keeps both
  panes, edits converge, offline drafts merge. Each click opens a new window; it stays on its task when the main window moves on; size
  and position of the last pop-out are passed as a hint only (no Window Management permission). Following a link inside the pop-out
  shows a normal page; Back renders the pop-out again. The core Protocol / Details apps still load hidden in the pop-out. Check:
  `test/notes_popout_check.js` (Playwright). Not built: a Protocol pop-out (core's Protocol UI is last-write-wins for step names,
  checklists, tables, order and files), "follow the main window", hiding the pane in the main window.
- **Known limitation: simultaneous structural edits of one block.** A structural change (• list, 1. list, ☑ list, quote, H1/H2, code
  block) replaces the block in the shared Yjs document. If two people make one to the SAME block before either sees the other's (within
  a network round trip, or while one of them is offline), both results are kept: the text then appears twice (e.g. two adjacent
  "Convert me" lists), and a formatting or text change made to that block at the same moment by the other person can be lost. This is a
  limit of the Yjs/ProseMirror binding (`@tiptap/y-tiptap`, y-prosemirror; no upstream fix). It is deliberately not resolved
  automatically (removing one copy would race with edits made in it). Nothing is hidden: all sessions converge on the same note, and
  each person whose edit collided gets the notice "Edited at the same moment as someone else: nearby blocks now contain the same text
  (...). Review both before making changes." (best effort, 6 s in the status line; not shown if one copy was already changed before
  the other arrived). Compare both blocks and delete the unwanted one by hand. Detector: `vendor/build-tiptap/concurrent-dupes.js`
  (read-only); checks: `test/notes_concurrent_dupes_unit.mjs` (node) and `test/notes_concurrent_dupes_check.js` (Playwright, forced race).

- **Pop-ups on phones** (all pages): below 917 px every modal dialog is capped to the screen width minus a 16 px gutter, a
  flex-layout dialog's content may shrink with it, and rows of buttons in a dialog body wrap when they do not fit (uses CSS
  `:has()`: iOS Safari 15.4+, Chrome/Edge 105+, Firefox 121+). Desktop dialog sizes are unchanged. The page itself keeps
  SciNote's minimum width (it scrolls sideways on phones).

- **Closed comments sidebar out of the tab order** (all pages, shared task links included): while the comments sidebar is
  closed its panel is hidden (`visibility: hidden`, applied after the 0.3 s slide-out), so Tab and Shift+Tab never land on the
  off-screen "Add a new comment..." field (for example after "Forgot your password?" on the sign-in page) and screen readers
  do not read the closed panel. Opening it, also from the keyboard with Enter on a comment button, still moves focus into the
  comment field. `app/overrides/layouts/comments_sidebar_closed.rb` adds the styles and a small inlined script to
  `layouts/application` and `layouts/shareable_links`.

- **Password visibility toggles** (sign-in, simple sign-in, password reset, invitation, settings, 2FA disable): the eye icon
  after each password field is a native button named "Show password", reached with Tab right after the field, operated with
  Enter or Space, with a visible focus ring and `aria-pressed` reporting whether the password is shown. Look and position are
  unchanged.

- **Dashboard "New task" by keyboard**: the quick action is a native button (Tab reaches it, Enter or Space opens the
  create-task dialog, core's `.btn:focus` ring shows), and focus returns to it when the dialog closes without creating a task
  (Escape, X, backdrop, Cancel). The quick-start icons are `aria-hidden`. `app/overrides/dashboards/quick_start_new_task.rb`
  replaces the button and hides the icons; `app/overrides/layouts/dashboard_new_task_focus.rb` adds the inlined focus-return
  script to `layouts/application` and `layouts/shareable_links`.

- **No dead "Create with AI" buttons**: core shows "Create with AI" in the protocol templates toolbar (users who may create templates)
  and in the task page's "Protocol actions" menu (users who may manage the task's protocol), but only SciNote's closed add-on renders the `#importWithAI` element they click, so here they did nothing
  (a browser TypeError). `app/views/openbench_task_layout/ai_import/_hook.html.erb` (one `<style id="obt-ai-import-hide">`, added by
  `app/overrides/protocols/ai_import_hook.rb` to `protocols/index/_protocol_preview_modal` and `my_modules/protocols`) hides both,
  also from the tab order. The hook is not added to `protocols/index` itself: Deface re-serializes that view and breaks the Vue props
  of `<protocols-table>`. A later local AI import renders its trigger in this partial instead of the style when enabled, which
  shows core's buttons again. Needs CSS `:has()` (as core's own button layout does). Check: `test/ai_import_hidden_check.js`
  (Playwright; admin + a normal member from `test/ai_import_hidden_fixtures.rb`).

- **Inventory notices** (owner 2026-12-28): low-stock alerts and -80 C overdue lots use SciNote's "repository stock" notification
  setting: shown in the app **and mailed** by default. Reminders - "are you still using?" and its escalation, take-over notices and
  the weekly check - have their own group "Inventory reminders" (`repository_reminders`, subtype `obt_inventory_reminder`): in the
  app only by default. Core leaves these settings unset (= hidden and not mailed); migrations 20261228020000 and 20261228030000 set
  them for existing users. Each user can change them under Settings > Preferences. Email needs the production mail relay.
- **Aliquots** (owner 2026-12-28: container sizes are never collapsed). Each size is its own row, a child of the source, named
  "<source> - <size> aliquot", counted in a counted unit. The item card's *Containers* section lists the source and its aliquot rows
  (largest first, e.g. 8 bottle, 10 x 100 mL, 100 x 10 mL) and offers *Make aliquots*: "use N <source containers> to make M x
  <size> aliquots in <unit>" takes N off the source and adds M to that size's row (a copy of the source with the source as its only
  parent, created once and reused), in one transaction with ledger entries naming each other. Needs stock rights. `aliquots.rb`.
- **Stock follows the box slots** (owner 2026-12-28: stock is descriptive). For an item counted in containers (`OBT_CONTAINER_UNITS`,
  default vial, tube, bottle, aliquot): after a placement is created or moved (Assign, replace, move, box import, the add-on's own
  writes) its stock is raised to its filled grid slots minus its open "slot not known" vials, with a ledger entry "Raised to N ... to
  match the filled box slots". An item without stock gets one in its inventory's most used counted unit. Taking a container out of
  a slot never lowers the stock (it may be on the bench or moving; a discard is a Record use or a stock edit); a removal by hand
  resolves one open "slot not known" vial. Measured units are untouched. `stock_from_slots.rb`, migration 20261228050000.
- **Spreadsheet preview** (add-on only): opening a CSV, TSV, TXT or XLSX attachment in the file viewer shows its cells in a read-only
  AG Grid (sort - numbers as numbers -, filter, resize, select text; "First row is a header" toggle; sheet tabs for XLSX). The server
  reads the file (`GET /obt/files/:id/sheet_preview`, same permission as core's viewer) with limits: 10 MB, 2,000 rows, 100 columns,
  500 characters per cell; XLSX archives are checked for their real decompressed size first. Values only: no formatting, merged cells
  or charts; formulas show their saved result. Core's Office (WOPI) and PDF previews win where they apply; `.xls`, `.ods` and the
  public shareable-link pages are not covered. The grid code is an add-on webpack pack loaded only when a spreadsheet is opened.
- **Inventory import preview saves nothing** (core fix): "Import items" -> Import preview no longer creates the new stock units,
  list items, statuses or checklist items it shows; they are created only when the import is confirmed. A confirmed import
  whose rejected row had created a new label no longer silently skips later rows' updates. `lib/openbench_task_layout/inventory_import.rb`
  (prepended to `RepositoryImportParser::Importer`); check: `test/inventory_import_preview_check.rb` (rails runner).

- **Inventory import reads stock values strictly** (core fix): SciNote took the longest number-looking prefix and the following
  run of non-digits as the unit and silently dropped the rest (`1.2.3 mL` -> 1.2 with a new unit ".", `5 cm2` -> 5 with a new
  unit "cm"). Now the amount must be one whole number: `5`, `.5`, `5.`, `-3`, exponents (`1e3`, `1.5E-3`), thousands
  separators (`1,234.5`, `1,234,567`) or a decimal comma (`1,5`, `0,750`); `1,234` is rejected as ambiguous (SciNote has no
  number locale), as are `1.234,5`, `01,234`, `1e`, `5.mL` (write `5 mL` or `5. mL`) and amounts of 1e100 or more. The rest
  of the cell is the unit, matched EXACTLY (case-sensitive) against the column's configured units, so units with digits work
  when configured (`5 cm2`, `2 x10^6 cells`, `10 µL/well`; a configured unit that starts with a digit, ".", "," or an
  exponent-like "e" needs a space before it). An unknown unit is still created on import unless it contains a digit or
  starts with `.` `,` `-` `+` (then the cell is invalid: add the unit to the column first); a unit that cannot be created
  (50 units per column) makes the cell invalid instead of importing the amount without its unit. Tabs/line breaks inside a
  cell and control characters are rejected. Excel number cells in a stock column use the cell's stored value, not its
  display text (`#,##0` "1,234" -> 1234, `0.00E+00` "1.23E+03" -> 1234.5) for plain number formats (General, `0`, `0.00`,
  `#,##0(.00)`, scientific, `@`, negatives in parentheses/red); percent, currency, accounting-with-symbol, custom-literal,
  date/time formats and error cells (`#DIV/0!`, imported by core as 0) are invalid: type quantities with units as text
  (`5 mL`). Other columns, the column-mapping step and the storage-location import are unchanged. The preview also rolls back
  the labels created by each row that ends invalid, so near the unit cap it shows what the confirmed import will do.
  Rejected cells show "incorrect format" in the preview and are not imported. Not covered (core/Roo, see docs/minor-bugs.md):
  workbooks Roo cannot read (formula with an empty cached value, `#SPILL!`, a first data row whose format crashes Roo's
  formatter). `StockImportText`, `StockText`, `XlsxStockCells` in `lib/openbench_task_layout/inventory_import.rb`; check:
  `test/inventory_import_stock_text_check.rb` (rails runner).

- **Where used** (item card, always on). Below *Assigned*, every item card lists where the item was used, where it is assigned, and every
  Notes, step text and result text that mentions it (the `@` picker or core's `#`), with who saved it last and a link that opens the page
  at the mention and outlines it. Archived places are red with the word "archived" and still open; deleted ones are red and open a small
  box with the last names, dates and persons. Every member of the team sees every line, whatever their role in a project. The record is
  written by the system only, in the same transaction as the text (`lib/openbench_task_layout/item_mentions.rb`, table
  `obt_item_mentions`; there is no route that changes it); a nightly repair at 03:30 in the worker (needs
  `SCINOTE_SCHEDULER_ENABLED=true`) catches writes that bypass it. Names and archived/deleted states are read when the card is opened
  (`where_used.rb`, `GET /obt/items/:id/where_used`). In collaborative Notes a click on an item chip opens the item card (in the
  Notes-only window: the inventory in a new tab); archived items keep their name and link. Core's team importer leaves the exporter's
  item ids in step and result texts: they are pointed to the imported items, and mentions of items that were not exported become plain
  text. **Upgrade:** stop the app and worker while the migration runs (the deploy kit does); it fills the table from all existing texts.
  Not listed: mentions in tables, checklists, comments and protocol descriptions. Checks: `test/item_mentions_check.rb` (through
  `.trial/bin/guards.sh`), `test/item_mentions_browser_check.js`.
- **Vials in stock** (always on). The item card of a cell line shows its vials in stock: per owner, then per passage every lot with its
  count and box slots. Resting the pointer on an item (inventory list, boxes, relationships, assigned items, step and result texts, Notes)
  for 0.4 s shows the table per owner; keyboard focus does the same, Escape closes it, touch screens have the card. A lot shows its line, a
  pooled lot each of its lines. Computed on each call from lots, stock and slots (`vials.rb`, `GET /obt/vials`), nothing is stored.
  Lines are the items of the inventory `Cell_Lines` (`OBT_LINE_INVENTORIES`), lots the active items of `Cell_Lots`
  (`OBT_LOT_INVENTORIES`) with the line as parent; columns `Passage`, `Owner`, `Status` are read by name. `P12`, `p12` and `12` are one
  passage. Only stock in the unit `vial` counts; lots without it are mentioned, archived ones are not. Hold and Closed lots count and are
  named. **Upgrade:** core's `RepositoryItemSidebar.vue` tells the panel after an edit of a column or relationship (`refreshItemPanel`),
  `RepositoryStockValue.vue` after one of the stock, and a click in the table does not close the card (`#obt-vials-tip`);
  `vials.js` relies on core's class `record-info-link` and the links `/repository_rows/<id>` and `~rep_item~<code>`.
  Checks: `test/vials_check.rb`, `test/vials_browser_check.js`.
- **Recorded uses** (`OBT_USED_IN_NOTES=false` switches the button in Notes off). *Used…* in the item picker of collaborative Notes, or *Record
  use* on the task, records one use of an item: amount, box slots, comment, recipient. Stock, slot, assignment and use are saved in one
  transaction, exactly once (a retry after a lost answer adds nothing; after Back the page itself asks again until it knows; no new form opens until then, nor until an "Items used" list on the page, if there is one, was read again). A mention alone never changes stock. A wrong use is undone, never
  edited: *Undo* returns the stock, puts the tube back in a slot (or leaves it: "still in its slot") and keeps the use, marked; everyone in the team may undo, also in an archived task. The sentence in the note is only text; the use is the
  record. Items counted in containers (`OBT_CONTAINER_UNITS`, default `vial,tube,bottle`) are taken in whole numbers, each from a slot, from
  outside the box, or from "slot not known" (always saves; the item is flagged until the box is right). In `OBT_GRID_INVENTORIES` (default
  `Cell_Lots,Samples`) the slots are always asked. `Status` Hold or Closed: refused. An item with stock 0 can only be used without an amount, and only with *Monitor stock* off. Core's own Consume on a boxed item cannot be
  raised (use *Record use*). When it is lowered, the page asks for every returned container where it is now (still in its slot, a free slot, not in
  a box) and saves stock, slots and comment together; a measured tube still in its slot needs only the comment. REST sends the answer as
  `stock_return: { slots: [{ location_id, position: [row, column] }], outside, kept, freed }` (`freed`: old slots to empty,
  as listed in the refusal) Code: `item_uses.rb`, `item_uses_controller.rb`, `vendor/assets/obt/uses.js`, table
  `obt_item_uses`. Checks: `test/item_uses_check.rb`, `test/item_uses_browser_check.js`.
- **Monitor stock and the low-stock alert.** Every item card with stock has the switch *Monitor stock* (**off by default**, owner 2026-12-28; only an explicit switch counts; anyone in the team may
  change it, table `obt_item_monitoring`). On: one alert each time the stock falls to its threshold, 0 included, sent after the save
  (core's own repeats at every save and is silent at 0; replaced in `monitoring.rb`). Off: no alert, not in the weekly check, and the amount of a use is optional.
- **Automatic Owner.** In an inventory with a column named `Owner` (list or text, any case), whoever creates an item (New item, task
  output, API v1) becomes its Owner unless one was picked, and whoever duplicates an item becomes the copy's Owner. Imports are left as
  the file says. A list gets the person's name as a new option when needed. Owner is a label, not a permission (owner decision
  2026-12-27). Setting it never fails the create. Code: `item_owner.rb`. Check: `test/item_owner_check.rb`.
- **In use, with a weekly "still using?"** In an inventory with a date column `In use since` (optional person column `In use by`),
  the item card's panel offers *Mark in use* (asks "Make me the Owner?"), *Take over* on someone else's open bottle (In use by
  becomes you, In use since stays, offers "Make me the Owner", the previous holder - and the previous Owner if it changes - is told
  in the app), *Still using* (the week starts again) and *Finished* (1 of
  the item's unit off its stock, never below 0, both columns cleared). Daily at 06:15 a week after the last mark, answer or reminder,
  only the Owner is asked (else `In use by`, else the lab manager); from the third reminder in a row without an answer (two weeks) the
  lab manager (`OBT_LAB_MANAGER_EMAIL`, never the PI) gets a copy. Manual edits of these columns and of Owner wait for the check
  (StockGate). Owner decisions 2026-12-27. Code: `in_use.rb`, table `obt_item_monitoring` (in_use_* columns). Check: `test/in_use_check.rb`.
- **Daily -80 °C check** (06:00, worker with `SCINOTE_SCHEDULER_ENABLED=true`). Items with stock at -80 °C whose date column `Move_By` is
  missing or past are set to `Status` Hold, and the team's Owners get one notice. At -80 °C: the box or any location above it has "-80" in its
  name (`OBT_MINUS80_NAME`). Time zone of all jobs and of "today": `OBT_LAB_TIME_ZONE` (default `America/New_York`). Edits of `Status` and
  `Move_By` and moves of a box wait for the check and have the last word. Code: `minus80.rb`.
- **Mail-in box timer** (owner 2026-12-29; 06:00, same worker). One no-grid box for plasmids that arrive by mail, named by its SciNote code
  in `OBT_HOLDING_BOX` (e.g. `SL123`; unset = off). Each item placed in it starts its own clock (placement date, lab time zone; an item
  replaced in place starts again). Days 1, 3, 5, 6, 7: a reminder in the app and by e-mail (notification group "Mail-in box reminders", on by
  default, each person can switch it off) to whoever placed it and to the item's Owner (members who can read it); if neither, the lab
  manager's account. A run sends only the latest due reminder (missed days are not replayed). From day 8: one summary e-mail a day to
  `OBT_LAB_MANAGER_EMAIL` ("Holding box: confirm that this is banked and discard immediately after") listing every overdue item, until each
  is taken out of the box; without that address the run logs an error and the weekly check shows it. Taking an item out (unassign, move) or
  archiving it stops its clock; nothing in the inventory is changed. Sends are claimed once (`obt_holding_notices`), together with the queued
  delivery. Weekly check: section "Mail-in box: bank and discard" (information, not counted). Code: `holding_box.rb`; check
  `test/holding_box_check.rb`.
- **Recall report and weekly inventory check** (links on the item card; read-only; CSV). Recall: all descendants, also through removed links, and every task
  they reached (used, consumed, sent, undone, assigned, only mentioned). Weekly check (`/obt/audit`, notice to the Owners on Monday 07:00): boxes and
  stock that disagree, lots too long at -80 °C, double names, no parent (`OBT_PARENT_INVENTORIES`, default `Samples,Cell_Lines,Cell_Lots`,
  and Supplies lots), expired but Available, new list options, things not open to everyone. Code: `reports/`. Check: `test/inventory_jobs_check.rb`.
- **Inventory guards** (always on; no access restriction). Every absolute stock write (Consume, stock dialogs, cells, REST) carries
  the stock revision it was opened with (id of the newest ledger record); an old or missing one is refused with 409 and nothing is
  saved. REST clients read `value.revision` (inventory cells) or `stock_revision` (task items) and send it back in the same field
  (`?stock_revision=` when deleting a cell; `new` for a first value of an existing item). A REST consumption update must state the amount (0 clears it). **Stock precision** (core change, owner decision 2026-12-27): every stock amount (stock, low-stock threshold, task consumption, Record use, import) is entered and kept with up to 8 decimals in every inventory, exactly (PostgreSQL numeric, never float); more is refused with "Stock amounts can have at most 8 decimals". The stock column's decimals setting is now how many are always shown: with 2, 10.5 shows `10.50` and 0.0012 shows `0.0012`. Only typed amounts are checked, so an older balance with more decimals can still change. Exports show the exact amount; re-importing an older export (rounded to the column's decimals) counts as unchanged. A stock unit can still change while the stock has not moved (at most its first ledger entry, no use, no task consumption, no box slot); after that it stays. A unit change writes one ledger entry with no delta ("Unit changed: was X, now Y"). Import never
  changes the stock of existing items. An item consumed in a task cannot be unassigned until the consumption is 0, and protocol
  "replace" keeps it. Items, tasks, Stock columns, inventories, experiments, projects and teams with consumption history cannot be
  deleted (archive them). Removed assignments and parent-child links are kept in `obt_link_history`. Pages show the reason
  (`app/overrides/layouts/stock_conflict.rb`). Code: `stock_gate.rb`, `stock_guards.rb`, `stock_consumption.rb`, `delete_guards.rb`,
  `link_history.rb`, `ExistingStock` in `inventory_import.rb`. Check: `test/inventory_guards_check.rb`, only through
  `.trial/bin/guards.sh` (disposable database and files, because consumed test data cannot be deleted).

- **One item per storage grid slot, also under concurrency** (core fix): two people placing different items into the same empty
  box position at the same moment could both succeed (core only runs an `exists?` check). An add-on migration adds the partial
  unique index `obt_storage_slot_unique` (kept placements, per location and `metadata->'position'`, any non-null position); the
  losing placement waits for the winner and then gets SciNote's own "Position already taken" (assign/move modal flash, import
  modal message; nothing saved). Also: replacing an occupied slot re-checks the occupant under a lock (changed meanwhile -> "The
  item in this position changed since you selected it ... Refresh and try again." instead of a 500), `move` and `update` re-read
  their placement under a lock (two moves of the same item no longer both succeed), `update` saves once, and a database deadlock
  between two such requests returns 409 "Someone else changed this box at the same time ..." instead of a 500; digit-string
  coordinates from form-encoded requests are stored as integers and a grid position must be exactly two positive integers
  ("Invalid position: a box position is a column and a row.") so one slot has one stored form. Tightening: a
  placement in a container without a grid can no longer be given the same position as another one through the (UI-unused)
  placement `update` route. `lib/openbench_task_layout/storage_slots.rb` (prepended to `StorageLocationRepositoryRow`,
  `StorageLocations::ImportService`, `StorageLocationRepositoryRowsController`, `StorageLocationsController`) and
  `db/migrate/20261130120000_obt_unique_storage_slot.rb`; check: `test/storage_slot_race_check.rb` (rails runner, in-process
  requests + live HTTP smoke).

- **Notes "Import .md" takes text only**: the file is decoded strictly as UTF-8 (BOM optional) or UTF-16 with a BOM; a file
  with undecodable bytes or control characters (other than tab / line breaks / form feed), i.e. a binary or mislabeled file,
  or an empty file, is refused with a status notice and the note is left untouched (same UX as the 1 MB limit).
  `vendor/build-tiptap/entry.js` (rebuilt `notes.js`); check: `test/notes_import_text_check.js` (Playwright, disposable task).

- **Notes Markdown export -> import keeps @mentions**: exported person / inventory tokens (`[@user~id]`, `[#item~rep_item~id]`)
  import as mentions with the same kind and id, never as strikethrough text or a chip without kind / id; names are resolved, as
  for every chip, through the task's mention resolve endpoint (a deleted or unreadable record shows "Unavailable reference"). A
  line starting with a chip followed by `: word` is no longer dropped as a link reference definition. Precedence choice: exported
  tokens are reserved for mentions, also as Markdown link or reference labels (`[#item~rep_item~7](/x)` gives the chip and the
  text `(/x)`; a definition `[@user~1]: /x` is a chip and text), as in core. Not covered (hand-written Markdown): tokens with
  other (legacy) labels are not Markdown syntax (a person token in plain text becomes a mention via the plain-text token pass; a
  legacy item token's `~rep_item~` reads as strikethrough, as before); a raw `~` earlier in the paragraph can start strikethrough
  (exports escape it); URL text directly before a token, bare or in `<...>`, becomes a link whose address includes the token text
  (the chip is kept). `vendor/build-tiptap/mention-node.js` (Markdown tokenizer), `markdown.js` (the page's Markdown converter);
  checks: `test/notes_markdown_mentions_unit.mjs` (node), `test/notes_markdown_mentions_check.js` (Playwright, disposable task).
- **Pasted / dropped images in Notes** (owner decisions 2026-12-01): a screenshot or image file pasted or dropped ON ITS OWN
  (also "Copy image" from a browser) is stored as a task image (core's `TinyMceAsset`, owned by the task, in the task's team) and
  inserted where it was pasted / dropped, for every collaborator. One image at a time; PNG, JPEG or WebP, static only (GIF, animated
  PNG / WebP, SVG, TIFF refused), at most 10 MB, 16384 px per side and 25 megapixels, checked by content with a full libvips decode
  BEFORE anything is stored (compressed PNG metadata inflated under a 1 MiB budget, at most 16 such chunks). Who: whoever may edit the
  task's Notes (`POST /obt/tasks/:id/notes/images`; viewers 403). The note is not changed until the image is stored: the spot is a
  Yjs relative position (survives collaborators' edits), the insertion is one undoable insert-only step right AFTER a selection (the
  selected text is kept), and a failed upload, a removed spot, a code block, a composition in progress or a lost connection insert
  nothing (status chip notice). Offline, or with Shift held (plain-text paste), or into a code block, nothing is uploaded.
  Lifecycle (core's `saved` column): an upload is `saved: false` until a committed note (store or restore) references it, then
  `true` for good; core's own 1-day `delete_unsaved_image` job (made row-lock-safe) removes uploads no committed note ever showed. An
  image inserted while connected whose note is not committed before that job runs (e.g. a long offline period) shows "Image
  unavailable" (the note still saves). Until claimed, a stored image can be seen by the task's readers (owner decision). Images
  removed from the note are KEPT (earlier versions may show them) and listed in Versions -> "Images removed from the note", with the
  versions that still show them (paged, newest first; the 500 most recent versions / 20 MB are searched). Task copies keep only the
  images their notes reference. Limits per upload admission: 20 unclaimed images per task, 200 per team, all task images of a team
  <= `OBT_NOTE_IMAGES_TEAM_BYTES` (default 5 GiB; copies and core uploads are not capped), 60 uploads / 10 min per user, one upload
  decoding at a time per process (busy -> retry), 5 s lock wait. Storage: the Disk service (writes are synchronous; a process killed
  in the millisecond between the write and the commit can leave one unreferenced file); object stores are out of scope.
  Images inside pasted WEB CONTENT (`data:` images, inline `<svg>`) are never stored: each becomes the text "[Image not pasted]" and
  the chip says so; files next to text (a caption) are left out with a notice; a spreadsheet range (table + its PNG rendering) pastes
  as before. `lib/openbench_task_layout/note_images.rb`, `app/controllers/openbench_task_layout/note_images_controller.rb`,
  `vendor/build-tiptap/upload.js` + `paste-guard.js` + `entry.js`; checks: `test/notes_image_upload_check.rb` (rails runner, incl.
  live HTTP), `test/notes_paste_upload_check.js` and `test/notes_paste_images_check.js` (Playwright; fixture
  `test/notes_paste_images_check.rb`).
- **SVG figures in Notes, sanitized**: a task's SVG image (TinyMceAsset) renders in the editor, the version viewer and the saved-note
  fallback from the task-bound route `GET /obt/tasks/:task_id/images/:token/svg` (`ImagesController#svg`, same read permission as
  the image resolver) instead of the "Image unavailable" box. Each request re-sanitizes the stored file (`SvgSanitizer`: a new
  document built from an allowlist for flat vector figures - shapes, groups, text, gradients, simple clip paths, `<use>` of a plain
  shape in `<defs>`; no script, CSS, links, external references, images, filters, masks, animation; `style` declarations become
  checked presentation attributes; size 2 MB and element/work/figure-size budgets) and serves it as `image/svg+xml` with
  `Content-Security-Policy: sandbox; default-src 'none'; ...`, `nosniff`, `private, no-store`, shown only through `<img>`
  (max-height 80vh). Embedded bitmaps (e.g. matplotlib `imshow`), filters and stylesheets are dropped; an SVG with nothing
  left, an unsupported DOCTYPE/entity, or over a budget shows the box. The stored original is unchanged and still downloads as an
  attachment; core reports (DOCX/PDF) still omit SVG figures. Checks: `test/svg_sanitizer_check.rb`, `test/svg_display_check.rb`
  (rails runner), `test/svg_display_check.js` (Playwright, Chromium only); fixture `test/fixtures/matplotlib_flat.svg`
  (untouched matplotlib 3.10.8 export).
- **libvips only**: the engine refuses to boot (web and worker) unless `ActiveStorage.variant_processor == :vips`, so Active
  Storage's ImageMagick path (CVE-2026-122006; the bundled mini_magick 4.13 cannot apply Rails' ImageMagick policy) stays unused.
  Defense in depth outside the add-on: the local app image (`.trial/scinote-dev.def`) replaces `/etc/ImageMagick-7/policy.xml`
  with a deny-all policy (delegate/coder/module/filter `*` denied, `@*` paths denied, resource limits); a production image
  (Dockerfile.production) should do the same - ImageMagick only comes with the `ruby:3.4-trixie` base and SciNote never calls it.

Implementation: `deface` overrides (`app/overrides/my_modules/side_by_side.rb`) add a CSS class, the style partial,
the Notes pane and the native opener button; `app/overrides/layouts/password_toggle.rb` adds the password-toggle styles and the
inlined `vendor/assets/obt/password-toggle.js` to `layouts/application` (script also on `layouts/shareable_links`) and, for the
simple sign-in, to `users/sessions/new` (`layouts/sign_in_halt` starts with ERB before `<!DOCTYPE>`, which Deface cannot parse
as a document); routes are added by the engine (`config/routes.rb` is untouched). No
SciNote template, controller or Vue component file is modified. Enable by adding to the Gemfile:

    gem 'openbench_task_layout', path: 'addons/openbench_task_layout'

Run `rake db:migrate` after enabling (the engine adds its migration path). It also rewrites core
`db/structure.sql`; revert that file to keep core unchanged. Restart the app after a migration.

Checks (`test/`, `sync/test/`; each file's header says how to run it and what it needs). Playwright checks (`test/*_check.js`) run
through the Playwright MCP `browser_run_code_unsafe` with the file as `filename` and cannot read environment variables: set the
constants at the top of the file (`BASE`, the app under test, default `http://127.0.0.1:3000`; `narrow_viewports_check.js` targets a
separate QA instance on `:3200`; `PASSWORD_FILE`, `TASK`, ...). Ruby checks run with `bin/rails runner`; the live-HTTP parts of
`notes_image_upload_check.rb` and `storage_slot_race_check.rb` run only when `OBT_BASE` and `OBT_PASSWORD_FILE` are set.

## Dark mode

Settings menu (gear): **Light / Dark / Match System Default** (the default, also when signed out). The choice is the user setting
`theme` (`{"mode": ...}`, core's `PUT /user_settings/theme`; no migration, no route). Attached images and drawn graphics
(structures, alignments, networks, sequence maps, label previews, PDF pages) stay light; print, e-mail and PDF/DOCX reports
stay light. Dark needs Chrome/Edge 123, Firefox 120 or Safari 17.5; older browsers stay light.

How it works:
- `script/build_dark.mjs` (rake `obt:dark:build`, part of `assets:precompile`, after the webpack, sass and tailwind builds)
  adds `light-dark(original, mapped)` after every color declaration in `app/assets/builds/*.css`, appends
  `app/javascript/dark_mode/overrides.css` to `application.css` and `theme.js` to `application_pack.js`, and writes
  `obt_ove_dark.css` (the sequence editor). Nothing generated is committed. Colors are mapped in `dark_mode/color_map.js`.
- **In development**, any `yarn build`, `yarn build:css` or `tailwindcss:build` overwrites `builds/` without the dark code:
  run `bin/rails obt:dark:rewrite` afterwards.
- `theme.js` sets `<html data-obt-theme>` (and `data-obt-dark` while dark), themes TinyMCE and sequence editor iframes, and
  lightens colors users typed into rich text with screen-only CSS rules. Content is never changed.
- Core files changed: only the dark blocks in `public/{403,404,406-unsupported-browser,422,500,maintenance}.html` and
  `app/views/errors/{403,404,422}.html.erb` (they follow the OS only; `400.html` already did).

**Writing new screens** (also check after merging another branch):
- SCSS, Tailwind classes and Vue `<style>` blocks are themed by the build step.
- Inline `<style>` partials, add-on CSS and JavaScript styles are NOT: write `color: #667085; color: light-dark(#667085, #a9b4c2);`
  in CSS, or `color:var(--obt-muted, #667085)` in JavaScript (tokens `--obt-ink`, `--obt-muted`, `--obt-red`, `--obt-line`,
  `--obt-panel`, defined in `overrides.css`). `node script/build_dark.mjs --convert <file.css|file.erb>` adds the CSS form
  (needs a built `app/assets/builds`); it does not read JavaScript.
- Inline SVG uses `currentColor`. Heatmap and floor-plan scales define light and dark values. Drawn graphics join the
  `:is(...)` list in `overrides.css` and `GRAPHICS` in `test/dark_mode_check.js`.
- **Lint**: `node script/dark_lint.mjs` (the whole add-on; exit 1 on findings), `--diff <base>` for only the lines added since
  `<base>` including core inline styles, `--root <checkout>` for another checkout. `obt-dark-ok` in a comment accepts a line.
- Every new page or modal joins the page list of `test/dark_mode_check.js` (screenshots, light backgrounds, contrast,
  light mode unchanged, menu and saving, iframes, print). Rerun it after every upstream merge.

## Running the checks

- **Runner checks** (rails runner, synthetic data, never the dev database): `.trial/bin/guards.sh --all` runs every check listed in
  `.trial/run/guards-suite.txt` in ONE disposable copy (clone, Puma on :3110, a job worker), waits for the job queue between scripts and
  prints a pass/fail summary; `guards.sh <check.rb ...>` runs only those. Names carry a per-run tag (`inventory_helpers.rb` `uniq`), and
  the copy's admin password is shared through `OBT_PASSWORD_FILE`, so checks can share a copy; each still runs in its own process. Shared
  helpers: `test/inventory_helpers.rb` (`member`, `pair`, `list_column`, inventories, items, tasks, clients).
- **Unit checks** (Node, no database): `.trial/bin/run-units.sh` runs every `test/*_unit.mjs` (schema compatibility, converters, shortcuts,
  date parser, protocols.io modal).
- **Browser checks** (`test/*_check.js`, Playwright MCP `browser_run_code_unsafe`): each file's header says its fixture and constants.
  Not listed elsewhere: `navigator_opener_state_check.js` (Open navigator's aria-expanded on every path), `notes_mention_people_check.js`
  (same-name people in the @ picker), `notes_offline_draft_loss_check.js` (local draft store removed while offline), `notes_image_formats_check.js`
  (SVG/TIFF/PNG/undecodable images in Notes), `trial_fixes_browser_check.js` (fixture `trial_fixes_browser_fixtures.rb`: the agent trial's
  fixes - typed dates, grant-access role, @ picker while searching, relationship search out of order, Owner on a new row, in use, upload
  to a Result, Navigator keyboard close).
- **Core specs** guarding patched core code: `.trial/bin/guard-specs.sh <log>` (list in `.trial/run/guard-specs.txt`).
- **On a deployed instance** (a rehearsal root; production env, precompiled views): `test/staging_smoke_check.rb` (pages through the real stack
  with the public HTTPS host, same-origin direct upload, Result upload, image analysis + libvips, PDF report, daily jobs; cleans up) and
  `test/restore_drill_seed.rb` (synthetic Notes document / version / image, Result file, stock in a slot, in-use state, then a fingerprint
  that must be identical after `restore.sh` into another root), `test/migration_rehearsal_check.rb` (400 synthetic lines and lots through
  the importer, crosswalk relationships, box imports, counts verified; cleans up). Run with `scinote-run.sh exec bin/rails runner "$(cat <file>)"`.
- Retired checks are kept in `test/archive/` (not run).

## Enabled SciNote features

The open-source build ships several features off behind `ApplicationSettings` flags (it shows a "disabled by default in open
source SciNote" page instead). They are in core's code, need no licence and no outside service. Migration
`db/migrate/20261212120000_obt_enable_features.rb` stores them as JSON `true` in the single `settings` row (type
`ApplicationSettings`): Groups (`user_groups_enabled`), Label templates (`label_templates_enabled`), Forms (`forms_enabled`),
Equipment booking (`equipment_booking_enabled`), inventory stock + reminders (`stock_management_enabled`), item relationships
(`repository_row_connections_enabled`), storage locations (`storage_locations_enabled`), all file versions + restore
(`versioned_attachments_enabled`), locking step contents in protocol templates (`protocol_content_locking_enabled`).
It runs with every `db:migrate` (first install and upgrades) and keeps any key already present, so to switch a feature off set
its key to `false` (`bin/rails runner` with `ApplicationSettings.first` + `update_column(:values, ...)`); no restart is needed.
Core's `db/structure.sql` must never list this version (`deploy/bin/build-release.sh` refuses a release that does).
The sequence editor (Open Vector Editor, bundled) needs `SCINOTE_OVE_ENABLED=true` in the env (`deploy/bin/common.sh`; core reads
it with `ENV.fetch`, so without it opening a sequence fails with HTTP 500).
`lib/openbench_task_layout/label_preview.rb`: without `LABEL_PREVIEW_URL`, the label template preview shows a fixed "Preview and
validation are unavailable on this server. Test-print the label before using it on samples." image instead of calling SciNote's AWS Lambda (an image, not an error, because core's editor saves ZPL
edits only after a successful preview; ZPL is therefore not validated before saving: check new templates with a test print).
An older release never runs against the migrated flags: `upgrade.sh` stops web/jobs before `db:migrate` and `r3.sh` restores the
pre-upgrade data; even so, without `AWS_REGION` (never set by the kit) core's old path fails building the AWS client before any request.
Production check (shipped, run by `first-run.sh`): `script/check_enabled_features.rb` (FEATURES_OK / FEATURES_FAILED). Check: `test/enabled_features_check.rb`.
Left off on purpose (owner decision): task/experiment reports from templates (`analytical_reporting_enabled`,
`experiment_reporting_enabled?`; LibreOffice on uploaded templates), Office previews (`ACTIVESTORAGE_ENABLE_PDF_PREVIEWS`),
deletion prevention (`DELETION_PREVENTION_ENABLED`), the REST API (`CORE_API_V1_ENABLED`/`V2`, `CORE_API_KEY_ENABLED`; any
non-empty value enables), webhooks (`ENABLE_WEBHOOKS`).

## Import a template from a document

Protocol templates > Import > "Import from document" (`/obt/protocol_imports/new`, permission: create templates) makes a template
**draft** from Markdown (`.md`), Word (`.docx`) or PDF: preview first (writes nothing), then "Create draft"; editing is done in
SciNote's editor. Code: `lib/openbench_task_layout/protocol_import*`; tests: `spec/protocol_import_spec.rb` (synthetic files only).

- Images: a Markdown reference uses the attached file with the same name (case-sensitive; web images are never downloaded);
  otherwise a visible placeholder with name, alt text and title. Word pictures are embedded (cropped ones: placeholder). PDF
  images are not extracted. PNG, JPEG, WebP; at most 30, 10 MiB each, 40 MiB together; never inside table cells or checklists.
- Tables: a header `Name := [A] * [B]` becomes a column formula; one that cannot be applied stays as an empty column with its
  expression written under the table. Cells starting with `=` stay text.
- PDF: text only. Tables and headings are lost and `10^6` can read `106`: check every number.
- Needs `node` (formulas), poppler (`pdfinfo`, `pdftotext`, `pdfimages`) and the gem `commonmarker` (2.x).
- Core change: one menu item in `app/javascript/vue/protocols/table.vue` (needs a webpack build).

## protocols.io import

Core's "Import from protocols.io" (protocol templates page) searches public protocols.io protocols, previews one and imports it
as a protocol template (formatted text, steps, inline tables, images). Core switches it on when `PROTOCOLS_IO_ACCESS_TOKEN` is set; the deploy kit sets it
only with `PROTOCOLS_IO_ENABLED=true` in `deploy.env` and the owner-supplied `secrets/protocols_io_token` (web and `run` only).
The token is the **client access token of a dedicated protocols.io account** (no private protocols, no workspace memberships: a
client token also reads its owner's private content), from https://www.protocols.io/developers (sign in, copy the client access
token). The API refuses every request without it (status 1218).
**API versions** (apidoc.protocols.io, read 2026-12-13): search and latest publications stay on v3 (`GET /api/v3/protocols`,
`/api/v3/publications`; v4 has no public protocol search); the protocol detail uses v4
(`GET /api/v4/protocols/<numeric id>?content_format=json`, body capped at 10 MB / 30 s while streaming): rich text comes as
Draft.js JSON (the only format that carries table data; the API's HTML rendering leaves "%s" in many tables and fails on some
steps), steps with a `previous_guid` chain. The preview is built from the same v4 data (the public `/view/<uri>.html` page is
rendered in the browser now). Refused in this release (the modal's error, nothing imported): protocols whose steps have cases
(branches), a step chain that is not one complete linear chain, rich text that is not a Draft.js document, a table beyond 10,000
cells, work beyond the renderer's budget, a conversion whose form would exceed 3.5 MiB (Rack's urlencoded limit is 4 MiB) or a
step beyond core's rich-text limit, and an answer for another id.
**Formatting** (`lib/openbench_task_layout/protocols_io_draft.rb`, owner decisions 2026-12-14): paragraphs, headings, alignment,
nested lists, bold / italic / underline / strike / sup / sub / code, code blocks; tables INLINE in the step text where they stand
(header row from column titles, bold and alignment from cell metadata, merged cells, legend as caption; printed values, formulas
never evaluated), so they are HTML tables, not SciNote spreadsheet tables; quantities (amount, concentration, temperature,
duration as "1 h 5 min", centrifuge) and reagents as chips (fixed inline styles: dark text on a light tint with a border, the
kind in `title`; the text alone carries the meaning); notes / safety information / expected results as boxes with a bold label
first; commands as code blocks; emoji as their character (trade mark, registered, copyright) or name (`:snowflake:`); software, citations (DOI link), files (link, not downloaded), go-to-step references with the
protocols.io step number; step names "Step 12.1: <section>". A component that cannot be rendered shows a visible
`[protocols.io <type> not imported]` marker. The description starts with the source line (title linked to the version on
protocols.io, authors, version, DOI, date, "converted automatically"; no licence is stated: the API does not give one) followed
by the description, the other sections (before start, guidelines, warnings, disclaimer, materials, references,
acknowledgements, ethics statement, manuscript citation) and the materials list. All of it passes one import policy
(`ProtocolsIo.sanitize_import`, a subset of core's display allowlist; styles only as the renderer writes them; links http(s) or
protocols.io-relative; file-host URLs with a query or fragment never kept, also not as text) at conversion AND again on the
posted form at import (`validate_import!`: shape, sizes, steps rebuilt as name/position/description, posted tables and files
dropped). Two builder hooks hand the rendered HTML to core.
**Images are copied into SciNote** at import (`lib/openbench_task_layout/protocols_io_images.rb`): only the conversion's own
image URLs (a signed, 2-hour list bound to team and user in the form), only from files.protocols.io / content.protocols.io over
https:443, no token or cookies, redirects never followed, every resolved address public (the connection is pinned to it), at
most 30 images / 60 occurrences / 10 MB each / 60 MB per import, 1 s between requests, one 40 s deadline for the whole phase,
one image phase per process (a second import meanwhile gets 429). Validated like pasted note images (PNG / JPEG / WebP, no
animation, decode, size and pixel limits), stored as team images (TinyMceAsset) on the template's step text or description,
within the note-image team quota (same team-row lock). An image that cannot be copied becomes a visible marker with a link to
the original; the import goes on. Copied images are served by Active Storage's redirect URLs (permanent for whoever has one; the
service URL behind it expires); the figures are public protocols.io content.
What leaves the server, to www.protocols.io with the token: search terms typed by users, sort and page, and the chosen
protocol's numeric id (one v4 request per preview and one per conversion). To files.protocols.io / content.protocols.io without
the token: one GET per copied image, at import. Nothing from SciNote's database is sent. The preview loads nothing in the browser
(no images, links, scripts or styles); the conversion form shows the images from protocols.io (in the user's browser) before
they are copied. Rate limit: 100 requests/min per token (answers 429 / 1266 give the modal's error).
`lib/openbench_task_layout/protocols_io.rb` (+ `app/overrides/protocols/protocols_io.rb`): step files are never downloaded (core
fetched any URL of the client-submitted step JSON on the server: a request forgery); the import form says so. The API
client follows no redirects and parses JSON only; one checker maps every answer (3xx, 429, 1266, 1218, 1219, non-200,
status_code != 0) to core's typed errors with a fixed local message (no upstream text reaches users or the log); ids are numeric
only (a Deface override makes the search card's preview id the same numeric id the import uses); a protocol is used only if
protocols.io marks it `public` (private and nonexistent give the same error); search, preview and build need read access to the
team; the preview is cleaned to a small element/attribute allowlist and shown in a sandboxed iframe; an import always records
the protocols.io activity and requested team access.
Turn on (rehearsal root first): place the token file (600), set `PROTOCOLS_IO_ENABLED=true`, run
`deploy/bin/scinote-run.sh exec bin/rails runner addons/openbench_task_layout/script/check_protocols_io.rb` (read-only, 4 API
requests; `PROTOCOLS_IO_OK`, `..._FAILED <step>: <error>` exit 1, `..._DISABLED` exit 3; it builds and previews the first hit for
"PCR") and only then restart web; then, as a normal team member, search, preview and import one public protocol and open the
template. **Release gate for the v4 port**: the live check passes; one real protocol with quantities, a table, a file link and
images is imported and compared with protocols.io (protocols.io id 117877); the browser check
below passes. Egress: the image client needs https to the two file hosts only; restrict the server's outbound traffic there if
the deployment allows. Off / rollback: `PROTOCOLS_IO_ENABLED=false`, restart web. Rotation: replace the file, restart web.
Locally: `.trial/secrets/protocols_io_token`.
Checks: `spec/protocols_io_spec.rb` (rspec, offline, header says how; includes the check script; its fixture
`spec/protocols_io_draft_fixture.rb` is SYNTHETIC: invented text in the structures of real answers. Real protocols are third-party
content and stay out of the repository: the spec's "real protocols.io fixtures" group reads them from `OBT_PIO_REAL_FIXTURES` and
is skipped without them), `test/protocols_io_preview_check.js`
(real modal JS, stubbed answers from `test/protocols_io_preview_fixtures.rb`; the preview frame must make no request),
`test/protocols_io_modal_unit.mjs` (node + jsdom, offline: core's modal script with stubbed answers: paging, failed searches,
previews, conversions and imports), `deploy/test/protocols-io-env-test.sh <app SIF>`. Core's own specs for the parts the add-on
replaces (`attachments_builder_spec`, `protocol_intermediate_object_spec`, `import_protocol_service_spec`,
`protocols_io/v3/api_client_spec`, `external_protocols_controller_spec`) are adapted in this fork ("Fork" comments) to assert the
replaced behaviour: no step-file requests, v4 detail, no public-page fetch, numeric ids, JSON-array steps. An upstream merge that
brings the old examples back makes them fail.
**Core change** (`app/assets/javascripts/protocols/protocolsio.js`; the add-on has no hook inside that script): "Load more" asks for
the next page (protocols.io's `page_id` starts at 0, `current_page` at 1: core skipped page 2) and appends it; refused searches,
previews and conversions show the server's message; "Convert" is disabled while nothing is previewed; a failed import shows its
message and can be retried.

## Upstream dependencies (check on every SciNote upgrade)

Enabled features: the flag names above and their gates (`UserGroup.enabled?`, `LabelTemplate.enabled?`, `Form.forms_enabled?`,
`Repository.equipment_booking_enabled?`, `RepositoryBase.stock_management_enabled?` / `repository_row_connections_enabled?`,
`StorageLocation.storage_locations_enabled?`, `VersionedAttachments.enabled?`, `Protocol.content_locking_enabled?`),
`OpenVectorEditorService.enabled?` (`SCINOTE_OVE_ENABLED`) and the private `LabelTemplatesPreviewService#generate_zpl_preview_from_lambda!`
(the add-on refuses to boot if it disappears). `test/enabled_features_check.rb` asserts all of them.

protocols.io: `Protocol.protocols_io_enabled?` (`PROTOCOLS_IO_ACCESS_TOKEN`), `ProtocolImporters::AttachmentsBuilder.generate`,
`ExternalProtocolsController#index/show/new/create` and their JSON contract (`base_uri`, `html`; `protocolsio.js`), the iframe
`iframe.preview-iframe` in `protocols/index/_protocolsio_modal_body`, `div.import-protocol-preview-description` in
`protocol_importers/_import_form`, `div.protocol-card` (`data-id`, `data-show-protocol-id`) in `protocol_importers/_protocol_card`,
`ProtocolImporters::ProtocolsIo::V3::ApiClient` (HTTParty class options; `single_protocol`, `protocol_html_preview`, private
`check_for_response_errors` / `with_handle_network_errors`, redefined on the class), `V3::ProtocolNormalizer#normalize_protocol` /
`#normalize_list` (redefined, core's originals called), the normalized-hash contract of `ProtocolIntermediateObject`,
`ProtocolImporters::StepDescriptionBuilder.generate` / `ProtocolDescriptionBuilder.generate` (prepended), `ImportProtocolService`
calling `TinyMceAsset.update_images` for the protocol and each step text inside its transaction (prepended:
`TinyMceAsset.update_images`), `TinyMceAsset` tokens (`data-mce-token`, `generate_url`), `Extends::RICH_TEXT_FIELD_MAPPINGS`,
`Constants::RICH_TEXT_MAX_LENGTH`, Rack's urlencoded limit (`RACK_QUERY_PARSER_BYTESIZE_LIMIT`, 4 MiB), the source key
`protocolsio/v3`.

Create with AI (hidden): `data-e2e="e2e-BT-topToolbar-import_ai"` inside `data-e2e="e2e-CO-topToolbar"` (`protocols/table.vue`,
`shared/datatable/toolbar.vue`), the menu item `li > button > .sn-icon-ai` in the `.dropdown-menu` after
`data-e2e="e2e-DD-task-protocol-actions"` (`protocol/protocolOptions.vue`; no data-e2e of its own), `div#protocol-preview-modal` in
`protocols/index/_protocol_preview_modal` and `div.my-module-position-container`. `test/ai_import_hidden_check.js` fails if one moves.

The floating Navigator relies on these core layout hooks; a redesign of them breaks it silently:

- CSS: `.sci--layout` (grid with areas `left navigator content`), `[data-navigator-collapsed]`,
  `.sci--layout-navigation-navigator`, `.sci--layout--navigator-open`, variables `--navigator-navigation-width`,
  `--left-navigation-width`, `--navbar-height` (`app/assets/stylesheets/navigation/general.scss`).
- JS: `window.navigatorContainer.toggleNavigatorState(collapsed)` (`app/javascript/packs/vue/navigation/navigator.js`)
  and the delegated click handler on `.sci--layout--navigator-open` (`app/javascript/packs/application.js`).
- Markup: the opener `<i class="... sci--layout--navigator-open ...">` in `app/views/my_modules/_header.html.erb`
  (replaced by a button) and the pane `div.sci--layout-navigation-navigator` in `app/views/layouts/application.html.erb`.
- The task page's `div.my-module-position-container` and `#myModuleShow` (side-by-side grid).

The password toggles rely on: the global `initShowPassword()` (`app/assets/javascripts/sitewide/show_password.js`; if it
disappears, a document MutationObserver takes over), the classes `show-password`, `sn-icon-visibility-show` and
`sn-icon-visibility-hide`, the delegated click handler on `.show-password`, and `@simple_sign_in` choosing `layouts/sign_in_halt`
in `Users::SessionsController`.

The closed comments sidebar relies on: the markup `.comments-sidebar > .sidebar-content` and the `open` class on
`.comments-sidebar` (`app/views/shared/comments/_comments_sidebar.html.erb` and the shared-link step and result sidebars), the
0.3 s `width` transition on `.comments-sidebar` (`app/assets/stylesheets/shared/comments_sidebar.scss`; the hide delay matches
it), the class `comment-input-field`, and the global `CommentsSidebar.open` (`app/assets/javascripts/sitewide/comments_sidebar.js`),
which focuses the field before it adds `open`. If `CommentsSidebar.open` disappears, the closed sidebar still leaves the tab
order, but opening it no longer moves focus into the field.

The Dashboard "New task" button relies on: the core line `<div class="new-task btn btn-secondary">` in
`app/views/dashboards/_quick_start.html.erb` (matched by Deface `original:`), the click handler on `.quick-start-buttons .new-task`
(`app/assets/javascripts/dashboard/quick_start.js`), the dialog id `#create-task-modal` and Bootstrap 3's `hidden.bs.modal`
event. If these change, the button may lose its handler or focus return does nothing (it never throws).

The task-copy hooks (`task_copy.rb`) rely on core `MyModule#copy_content` calling `clone_tinymce_assets(target, team)` on the
source task (which re-points the copy's tokens with a plain `update` and returns its result), `MyModules::CopyContentJob#perform(user_id,
source_id, target_id, **)` running the copy in one `MyModule.transaction` and saving `provisioning_status` (`done`/`in_progress`/`failed`)
on the copy, every copy path creating the copy `in_progress` with the source description, and `MyModulesController#update_description`
(set up by `load_vars`, then `update` + `TinyMceAsset.update_images`). Run the check script after an upgrade.

The inventory import fix relies on core `RepositoryImportParser::Importer` (`app/utilities/repository_import_parser/importer.rb`):
`#run` (no arguments) returning the result already serialized by `import_rows!`, the preview flag in `@preview`, `#import_row`
returning nil when it rolled its row back, and `@columns` holding the mapped columns whose cached options the
`Repository{Stock,List,Status,Checklist}Value.import_from_text` methods read and extend. Run the check script after an upgrade.
The malformed-stock check copies core's split pattern `/(^-?\d*\.?\d*)(\D*)/` from `RepositoryStockValue.import_from_text`
(`app/models/repository_stock_value.rb`) and relies on the importer turning a nil value into an invalid row; if core changes
that grammar, update `StrictStockText` and re-run `test/inventory_import_stock_text_check.rb`.

The Notes size limit copies core's `Constants::RICH_TEXT_MAX_LENGTH` (1,000,000, `config/initializers/constants.rb`) into
`MAX_HTML_CHARS` in `sync/server.mjs`; if core changes it, update that constant and run `sync/test/size_limit_check.mjs`.

The inventory guards rely on core as follows; run `.trial/bin/guards.sh` after an upgrade. Stock is written only through
`RepositoryStockValue#update_data!`, `RepositoryCell.create_with_value!`, `RepositoryStockValuesController#create!`,
`MyModuleRepositoryRow#consume_stock` and the importer. `#update_consumption` and REST `task_inventory_items#update` are core's actions
re-implemented with the revision passed on; compare them. Dialogs post to the `update_url` / `stock_url` they were given. Protocol
"replace" (`Protocol#destroy_contents`) removes items with `my_module.my_module_repository_rows.destroy_all`. Assignments and item
links are removed with callbacks only (the check scans for `delete_all`). Discarded inventories are emptied by
`RepositoryBase#destroy_discarded` (delayed_job, in the same database). `StockGate.respond` clears `@_response_body` (Rails 8.1).
The message script needs XHR-based axios and `HelperModule.flashAlertMsg`; without it a refused save shows core's generic error.
One core edit: new storage boxes default to 10x10 (`app/javascript/vue/storage_locations/modals/new_edit.vue`).

The item mentions rely on core as follows; run `test/item_mentions_check.rb` after an upgrade. Texts with mentions are
`my_modules.description`, `step_texts.text` and `result_texts.text`, written with callbacks (exceptions are repaired nightly); the token
pattern is `SmartAnnotations::TagToHtml::ITEMS_REGEX`; steps and results are destroyed child first; results are discarded
(`Discard::Model`), and `MyModule#results` leaves discarded ones out, so the add-on destroys those before the task. `TeamImporter`:
`import_from_dir`, `import_experiment_template_from_dir`, `update_smart_annotations`, `update_smart_annotations_in_project`,
`update_annotation` and the `@..._mappings` hashes. Pages: `#stepContainer<id>`, `#stepBody<id>`, `.result-wrapper[data-id]`,
`#resultBody<id>`, the text block's `data-e2e` ending in `-textElement<id>`, the archive page's `mode`, `step_id`, `result_id`.
Core edit: `app/javascript/vue/repository_item_sidebar/RepositoryItemSidebar.vue` (empty `#obt-item-panel`, event `obt:item-card`, and
only the answer to the latest request fills the card).

Recorded uses, monitoring and reports: `RepositoryStockValue` (`amount`, `low_stock_threshold`, private
`send_low_stock_notification`, which is replaced), `RepositoryLedgerRecord` (`my_module_references`), `MyModuleRepositoryRow#consume_stock`,
`StorageLocationRepositoryRow` (`Discard::Model`, `metadata.position`), `LowStockNotification.send_notifications` and its parameters, `BaseNotification`
(`subtype` `item_low_stock_reminder` must exist in `NotificationExtends::NOTIFICATIONS_GROUPS`), `Rufus::Scheduler.singleton` in the worker, the
layout `fluid`, `RepositoryCell.create_with_value!`, `PermissionExtends`, `team_assignments` / `user_assignments` of projects, experiments, tasks and inventories.

Also `RepositoryRowsController#show` (`CardTeam` in `where_used.rb`: the card opens in the task's team), `StorageLocationsController#update` / `#move`
with `check_read_permissions` and `check_manage_permissions`, and the columns named `Status` and `Move_By`.
Core edits: `RepositoryStockValue#data_different?` (a REST change of only `low_stock_threshold` is saved) and the `catch` of `updateConsume` in
`app/javascript/vue/my_module/assigned_items/repository.vue` (opens `obtUses.returned` for the answer `obt_return`; `uses.js` is
loaded by an override of `my_modules/_header`).

The storage slot guard (`storage_slots.rb` + the `obt_storage_slot_unique` index) relies on core's
`storage_location_repository_rows` table (`storage_location_id`, `metadata` jsonb with `position` = `[column, row]`,
`discarded_at` from `Discard::Model`), the grid-only validator `StorageLocationRepositoryRow#position_must_be_present` (extended
with the [column, row] shape check), the error key `activerecord.errors.models.storage_location.not_uniq_position`, every
placement write going through `save`/`save!` (create, move, update, import; no `insert_all`), `StorageLocations::ImportService`
rescuing `RecordInvalid` in `import_items` and reporting `@error_message` (filled by the add-on from `import_row!`),
`StorageLocationRepositoryRowsController#create` (grid branch) calling the private `discard_storage_location_repository_rows` with
`find_by(id: position[2][:id])` for `occupied` positions and rescuing `RecordInvalid` into `{errors: [...]}` 422, and on the Vue
modals showing `errors.join(', ')` (`storage_locations/modals/assign.vue`) and `message` (`modals/import.vue`). `move` and `update`
of that controller are re-implemented in the add-on (copies of core's actions plus the locked re-read): diff them against core on
every upgrade. If an upgrade ever stores positions in another shape or on non-grid placements, revisit the index predicate. Run
`test/storage_slot_race_check.rb` after an upgrade.

Home views (`home_dashboards.rb`, `quick_add.rb`): `DashboardsController#show` (prepended: redirect to the person's view),
`dashboards/show` with `div.dashboard-header` (tab strip), `app/permissions/repository.rb` and `storage_location.rb`, the stock
dialog endpoints (`repository_stock_value/new|edit.json` give `stock_url` and `stock_value`; the POST body as in
`stock_value_modal.vue`). "Quick add" repeats the checks and activities of `RepositoryRowsController#create`,
`RepositoryRowConnectionsController#create` and `StorageLocationRepositoryRowsController#create`: diff them on every upgrade. The lab
view reads `repository_ledger_records` (task use: `MyModuleRepositoryRow`, positive = removed; edits: `RepositoryBase`, amount =
new - old) and date cells (`value_type` `RepositoryDateTimeValueBase`). Run `test/home_dashboards_check.rb` after an upgrade.
`OBT_PI_USER_IDS` (user ids; empty = nobody) is who gets the PI view; `OBT_LAB_MANAGER_EMAIL` also picks that person's default tab.

## Editor font

MesloLGS Nerd Font Mono (Nerd Fonts v3.5.1; the owner's reference was powerlevel10k's "MesloLGS NF") is the font of the writing and
reading surfaces: collaborative Notes (editable, read-only, fallback, versions viewer), every TinyMCE editor, the label template ZPL
editor, Handsontable data cells and cell editor, rendered rich text (step/result/description views, shareable links) and inventory item
cells. UI chrome (menus, toolbars, buttons, table headers) keeps SciNote's font; font size is unchanged. Files, provenance, licenses
(accepted by the owner on 2026-12-15): `vendor/assets/obt/fonts/` (README.md, LICENSE). Wiring: `app/overrides/layouts/editor_font.rb`
(style + a small head script that re-renders Handsontable grids built before the font loaded); check: `test/editor_font_check.js` (run it
after a core upgrade: it relies on core cloning `#font-css-pack` into each TinyMCE iframe and on Handsontable 6 globals).
