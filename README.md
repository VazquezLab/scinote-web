# openbench_task_layout

SciNote add-on (Rails engine) that shows a task's **Notes** and **Protocol** side by side on wide screens
(≥ 1280 px). Details stays full width above them; Notes stays in view while the protocol scrolls.
Narrower screens keep SciNote's stacked layout.

Implementation: two `deface` overrides on `my_modules/protocols` (a CSS class and a style partial).
No SciNote template, controller or Vue component is modified. Enable by adding to the Gemfile:

    gem 'openbench_task_layout', path: 'addons/openbench_task_layout'

## Markdown Notes (v0.2, in progress)

Replaces SciNote's TinyMCE Notes on the task page with a WYSIWYG **markdown** editor that autosaves
(700 ms after the last edit), with **Import .md / Export .md** for offline use. Notes and Protocol are both open
by default.

- Storage: `obt_task_notes` (markdown source + `revision` for conflict detection). The sanitized HTML is mirrored
  into `my_modules.description`, so SciNote's own views, search and exports still show the notes.
- Existing HTML notes are converted to markdown the first time a task is opened (saved after the first edit).
- API (routes are added by the engine, `config/routes.rb` is untouched): `GET|PATCH /obt/tasks/:id/notes`,
  `GET /obt/assets/:file` (vendored editor files).
- Activity log: one `change_module_description` entry per 10 minutes of autosaves, not one per save.
- Not supported yet: images, smart annotations (`#`/`@` mentions), annotation notifications.
- Run `rake db:migrate` after enabling (the engine adds its migration path). It also rewrites core
  `db/structure.sql`; revert that file to keep core unchanged.
- Editor: Toast UI Editor 3.2.2 (MIT), bundled with its ProseMirror dependencies; see `vendor/assets/obt/VENDORED.md`.
