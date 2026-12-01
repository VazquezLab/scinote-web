# Minor bugs (deferred)

Known low-priority issues found while fixing the 2026-11 QA reports. Each entry names where it came from; the full
investigation notes live with the fix that found it.

1. **Slow restarts in development.** `run.sh stop` waits for the idle delayed_job worker, which only notices TERM after
   its 60 s poll sleep. Option: start the worker with a shorter `SLEEP_DELAY` (changes job polling frequency).
   *Found by:* trial-stop-aborts-before-signaling-childless-web-process.
2. **Navigator focus on first Turbolinks entry.** Pressing Enter on "Open navigator" within ~2 s of the first
   Turbolinks visit to a task tab opens the pane but does not move focus to "Close navigator" (float-nav.js has not run
   yet). `aria-expanded` is correct. Option: load float-nav.js on every page. *Found by:* navigator-opener-omits-expanded-state.
3. **List and heading toolbar buttons have only their visible text as names** ("• list", "1. list", "☑ list", H1, H2).
   Any longer name must still contain the visible text (voice control). *Found by:* notes-toolbar-formatting-names-ambiguous.
4. **External image URLs are fetched by the editor.** Tokenless images with a stored `src` (external URLs, Markdown
   `![](url)`) make the browser request that URL when the note opens, telling the external server who viewed the note.
   The server-rendered view already shows a placeholder. *Found by:* notes-svg-attachments-show-broken-images.
5. **Yjs history growth counts against the note size limit.** A note that once held very large content and was then
   emptied can still be refused as too large, because the Yjs state keeps the deleted history. Option: compact
   (re-encode from the current snapshot) when the state is far larger than the content. *Found by:*
   notes-markdown-import-breaks-inventory-mentions.
6. **Rails logs the full multi-MB `ydoc` parameter** on internal store requests. Option: add it to
   `filter_parameters` for the internal controller. *Found by:* notes-store-envelope-reaches-cap-before-document-limit.
7. **Core dev-only `ActiveStorage::AnalyzeJob` "stack level too deep".** Core's `config/initializers/analyzable_no_touching.rb`
   re-aliases `analyze` inside `to_prepare`, so every dev code reload makes it recurse; new blobs get no analysis
   metadata in development. Production runs `to_prepare` once. Core file: report upstream rather than patch.
   *Found by:* duplicated-task-notes-lose-copied-image-reference.
