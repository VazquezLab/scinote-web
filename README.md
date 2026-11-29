# openbench_task_layout

SciNote add-on (Rails engine) for the task page (`my_modules/protocols`):

- **Notes and Protocol side by side, 1:1**, on screens ≥ 1280 px (Details stays full width above them; Notes stays in
  view while the protocol scrolls). Narrower screens stack Details, Notes, Protocol.
- **Floating Navigator** on the task page: it opens as an overlay over the content instead of taking a column, so the
  content width never changes. SciNote's own open / close / resize controls and the saved navigator state (shared with
  other pages) are unchanged. Keyboard: the header opener is a native button; opening it from the keyboard focuses a
  "Close navigator" button at the top of the panel; Escape closes the panel when focus is in it (an open modal or
  dropdown handles Escape first). Other pages keep the in-flow navigator.
- **Collaborative Notes** (behind `OBT_COLLAB_NOTES`): Tiptap + Yjs editor synced through a Hocuspocus server
  (`sync/`), unified @mentions with notifications, earlier versions viewer, Markdown import/export. See
  `vendor/assets/obt/VENDORED.md` for the bundled libraries.
- **Restore an earlier version** (Versions -> "Restore this version"): periodic snapshots taken since the feature exists and every
  "Before restoring a version" entry are restorable (they keep the note's Yjs state; older entries are view-only). The requester must be
  the only editor; the version is committed as a fresh note history in one transaction that also archives the replaced note, the
  persisted description must match the version byte for byte, no @mention notifications are sent, and every open page reloads onto it.

- **Pop-ups on phones** (all pages): below 917 px every modal dialog is capped to the screen width minus a 16 px gutter, a
  flex-layout dialog's content may shrink with it, and rows of buttons in a dialog body wrap when they do not fit (uses CSS
  `:has()`: iOS Safari 15.4+, Chrome/Edge 105+, Firefox 121+). Desktop dialog sizes are unchanged. The page itself keeps
  SciNote's minimum width (it scrolls sideways on phones).

Implementation: `deface` overrides (`app/overrides/my_modules/side_by_side.rb`) add a CSS class, the style partial,
the Notes pane and the native opener button; routes are added by the engine (`config/routes.rb` is untouched). No
SciNote template, controller or Vue component file is modified. Enable by adding to the Gemfile:

    gem 'openbench_task_layout', path: 'addons/openbench_task_layout'

Run `rake db:migrate` after enabling (the engine adds its migration path). It also rewrites core
`db/structure.sql`; revert that file to keep core unchanged. Restart the app after a migration.

## Upstream dependencies (check on every SciNote upgrade)

The floating Navigator relies on these core layout hooks; a redesign of them breaks it silently:

- CSS: `.sci--layout` (grid with areas `left navigator content`), `[data-navigator-collapsed]`,
  `.sci--layout-navigation-navigator`, `.sci--layout--navigator-open`, variables `--navigator-navigation-width`,
  `--left-navigation-width`, `--navbar-height` (`app/assets/stylesheets/navigation/general.scss`).
- JS: `window.navigatorContainer.toggleNavigatorState(collapsed)` (`app/javascript/packs/vue/navigation/navigator.js`)
  and the delegated click handler on `.sci--layout--navigator-open` (`app/javascript/packs/application.js`).
- Markup: the opener `<i class="... sci--layout--navigator-open ...">` in `app/views/my_modules/_header.html.erb`
  (replaced by a button) and the pane `div.sci--layout-navigation-navigator` in `app/views/layouts/application.html.erb`.
- The task page's `div.my-module-position-container` and `#myModuleShow` (side-by-side grid).
