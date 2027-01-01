# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Deface loads app/overrides/**/*.rb from every engine; views come from app/views.
  class Engine < ::Rails::Engine
    isolate_namespace OpenbenchTaskLayout

    # Let the host app run this engine's migrations (db/migrate) without copying them.
    initializer 'openbench_task_layout.migrations' do |app|
      config.paths['db/migrate'].expanded.each { |path| app.config.paths['db/migrate'] << path }
    end

    # The internal store sends the full Yjs state as base64 `ydoc` (up to several MB): keep it out of the request logs.
    initializer 'openbench_task_layout.filter_ydoc' do |app|
      app.config.filter_parameters += [:ydoc]
    end

    # A calendar feed's URL is a secret, and the stored calendars are not for the logs either (calendar.rb).
    initializer 'openbench_task_layout.filter_calendar' do |app|
      app.config.filter_parameters += %i(ics_url ics_text url_ciphertext)
    end

    # Byte limits for the add-on's POST bodies, enforced before Rails touches parameters.
    initializer 'openbench_task_layout.body_limit' do |app|
      require_relative 'body_limit'
      app.config.middleware.insert_before 0, OpenbenchTaskLayout::BodyLimit
    end

    # ONE writer for task descriptions while collaborative Notes are enabled (see description_guard.rb). Included on every code reload.
    config.to_prepare do
      require_relative 'description_guard'
      ::MyModule.include(OpenbenchTaskLayout::DescriptionGuard) unless ::MyModule < OpenbenchTaskLayout::DescriptionGuard
      # Task copies: core's image-token remap may write the copy's description; the copy job never leaves a task in progress (task_copy.rb).
      require_relative 'task_copy'
      OpenbenchTaskLayout::TaskCopy.install!
    end

    # Notes images: pasted / dropped images stored as task images; core's cleanup of never-saved ones made lock-safe (note_images.rb).
    config.to_prepare do
      require_relative 'note_images'
      OpenbenchTaskLayout::NoteImages.install!
    end

    # Column formulas of step / result tables, calculated on every write; Notes table headers kept in DOCX (table_formulas.rb).
    config.to_prepare do
      require_relative 'table_formulas'
      ::Table.include(OpenbenchTaskLayout::TableFormulas::Model) unless ::Table < OpenbenchTaskLayout::TableFormulas::Model
      ::Reports::HtmlToWordConverter.prepend(OpenbenchTaskLayout::DocxHeaderCells) unless ::Reports::HtmlToWordConverter < OpenbenchTaskLayout::DocxHeaderCells
    end

    # Notes <-> protocol step links: a step's copies keep its link id (step_links.rb).
    config.to_prepare do
      require_relative 'step_links'
      OpenbenchTaskLayout::StepLinks.install!
    end

    # Inventory import fixes (see inventory_import.rb). Prepended on every code reload.
    config.to_prepare do
      require_relative 'inventory_import'
      OpenbenchTaskLayout::InventoryImport.install!
    end

    # Inventory guards, always on: stale stock writes refused, consumed items stay assigned, anything with stock history stays
    # undeletable, removed links recorded (stock_gate.rb, stock_guards.rb, stock_consumption.rb, delete_guards.rb, link_history.rb).
    config.to_prepare do
      %w(stock_gate stock_guards stock_consumption item_uses delete_guards link_history item_owner).each { |file| require_relative file }
      OpenbenchTaskLayout::StockGate.install!
      OpenbenchTaskLayout::ItemOwner.install! # before StockGuards: its create hook then runs inside StockGate.service
      OpenbenchTaskLayout::StockGuards.install!
      OpenbenchTaskLayout::StockConsumption.install!
      OpenbenchTaskLayout::DeleteGuards.install!
      OpenbenchTaskLayout::LinkHistoryHooks.install!
    end

    # Which note mentions which item, and the item card's "Where used" panel (item_mentions.rb, where_used.rb).
    config.to_prepare do
      %w(item_mentions vials where_used).each { |file| require_relative file }
      OpenbenchTaskLayout::ItemMentions.install!
      ::RepositoryRowsController.prepend(OpenbenchTaskLayout::CardTeam) unless ::RepositoryRowsController < OpenbenchTaskLayout::CardTeam
    end

    # Ontology-backed tissue / cell-type values: the UBERON + CL store, option IDs kept through copies, import and export hooks
    # (ontology.rb, ontology_import.rb, ontology_export.rb; plan .trial/plans/ontology-menus/plan-v4.md).
    config.to_prepare do
      require_relative 'ontology'
      OpenbenchTaskLayout::Ontology.install!
      require_relative 'ontology_import'
      OpenbenchTaskLayout::OntologyImport.install!
      require_relative 'ontology_export'
      OpenbenchTaskLayout::OntologyExport.install!
    end

    # Nested rows: cell lines with their lots (computed Vials / Passages / Parent line columns, expandable lots; nested_rows.rb).
    config.to_prepare do
      require_relative 'nested_rows'
      OpenbenchTaskLayout::NestedRows.install
    end

    # The lab calendar page (calendar.rb) and its entry in the left menu, after Equipment bookings.
    config.to_prepare do
      require_relative 'calendar'
      require_relative 'calendar/menu'
      OpenbenchTaskLayout::Calendar::Menu.install!
    end

    # "Monitor stock" and the low-stock alert, the daily -80 C check, the recall report and the weekly check.
    config.to_prepare do
      %w(monitoring minus80 in_use aliquots reports/recall reports/audit).each { |file| require_relative file }
      OpenbenchTaskLayout::Monitoring.install!
    end

    # Nightly repair, daily -80 C check and weekly check, in the process that runs core's own scheduler (config/initializers/scheduler.rb).
    config.after_initialize do
      if ENV['SCINOTE_SCHEDULER_ENABLED'] == 'true'
        require 'rufus-scheduler'
        [OpenbenchTaskLayout::ItemMentions, OpenbenchTaskLayout::Minus80, OpenbenchTaskLayout::InUse, OpenbenchTaskLayout::HoldingBox, OpenbenchTaskLayout::Reports::Audit, OpenbenchTaskLayout::Calendar::Feeds].each { |job| job.schedule(Rufus::Scheduler.singleton) }
      end
    end

    # The Lab and PI views of Home (home_dashboards.rb): a listed PI and the lab manager land on their view.
    config.to_prepare do
      %w(home_dashboards quick_add home_layout).each { |file| require_relative file }
      ::DashboardsController.prepend(OpenbenchTaskLayout::HomeDashboards::DefaultTab) unless ::DashboardsController < OpenbenchTaskLayout::HomeDashboards::DefaultTab
    end

    # One kept item per storage grid slot under concurrency (see storage_slots.rb; index from the add-on migration).
    config.to_prepare do
      require_relative 'storage_slots'
      OpenbenchTaskLayout::StorageSlots.install!
      require_relative 'stock_from_slots' # stock follows the box slots (owner 2026-12-28)
      OpenbenchTaskLayout::StockFromSlots.install!
      require_relative 'holding_box' # the mail-in box timer (owner 2026-12-29)
      OpenbenchTaskLayout::HoldingBox.install!
    end

    # Clean installs (OBT_EXAMPLE_PROJECT=false): no "SciNote Examples" project (see no_example_project.rb).
    config.to_prepare do
      require_relative 'no_example_project'
      OpenbenchTaskLayout::NoExampleProject.install!
    end

    # CSV / TSV / TXT / XLSX attachments shown as a table in the file viewer (sheet_preview.rb, packs/obt_sheet_preview.js).
    config.to_prepare do
      require_relative 'sheet_preview'
    end

    # Label templates are enabled: the ZPL preview never falls back to SciNote's AWS Lambda (see label_preview.rb).
    config.to_prepare do
      require_relative 'label_preview'
      OpenbenchTaskLayout::LabelPreview.install!
    end

    # protocols.io import: v4 Draft.js rendering, images copied from the file hosts only, no step-file downloads, no redirects,
    # validated ids, cleaned preview (see protocols_io.rb, protocols_io_draft.rb, protocols_io_images.rb).
    config.to_prepare do
      require_relative 'protocols_io'
      OpenbenchTaskLayout::ProtocolsIo.install!
    end

    # "Report a bug": gear-menu item, its routes and the CSP media-src for the recording preview (bug_reports.rb).
    config.to_prepare do
      require_relative 'bug_reports'
      OpenbenchTaskLayout::BugReports.install!
    end

    initializer 'openbench_task_layout.bug_report_routes' do |app|
      app.routes.prepend do
        scope '/obt/bug_reports', module: 'openbench_task_layout', format: false do
          post 'preview', to: 'bug_reports#preview'
          get 'unsent', to: 'bug_reports#unsent'
          post '/', to: 'bug_reports#create', as: :obt_bug_reports
          post ':id/retry', to: 'bug_reports#retry', constraints: { id: /BUG-[0-9a-f-]+/ }
        end
      end
    end

    # Protocol templates imported from Markdown, Word or PDF (protocol_import.rb, protocol_imports_controller.rb).
    config.to_prepare do
      %w(sheet_preview note_images table_formulas protocol_import).each { |file| require_relative file }
    end

    # "Find an item" across inventories (find/, find_controller.rb).
    config.to_prepare do
      %w(find/catalog find/locations find/floor_map floor_map_hooks).each { |file| require_relative file }
      OpenbenchTaskLayout::FloorMapHooks.install!
    end

    # Refuse to boot with missing, short or shared credentials, or a malformed public sync URL.
    config.after_initialize do
      OpenbenchTaskLayout::Secrets.validate!
      require_relative 'sync_url'
      OpenbenchTaskLayout::SyncUrl.validate!
    end

    # Images are processed with libvips only: Active Storage's ImageMagick path (CVE-2026-122006) and the bundled mini_magick (< 5.1, so
    # Rails' ImageMagick policy is not applied) stay unused. Refuse to boot (web and worker alike) if the processor ever changes. Registered
    # from an initializer after Active Storage's, so it runs after Active Storage has set the effective processor in its own after_initialize.
    initializer 'openbench_task_layout.vips_only', after: 'active_storage.configs' do
      config.after_initialize do
        processor = ActiveStorage.variant_processor
        raise "openbench_task_layout: Active Storage must use the :vips variant processor (got #{processor.inspect})" unless processor == :vips
      end
    end

    # Inventory notices use SciNote's per-user notification settings, which core leaves unset for these groups: unset = not shown in
    # the app and not mailed, so they reached nobody (found in the agent trial; migrations 20261228020000 and 20261228030000).
    # Owner 2026-12-28: low stock and -80 C warnings in the app and by email; reminders (in use, take over, weekly check) in their own
    # group "repository_reminders", in the app only (migration 20261228030000 updates existing users).
    config.to_prepare do
      ::Extends::DEFAULT_USER_NOTIFICATION_SETTINGS[:repository_stock] = { email: true, in_app: true }
      ::Extends::DEFAULT_USER_NOTIFICATION_SETTINGS[:repository_reminders] = { email: false, in_app: true }
      groups = ::NotificationExtends::NOTIFICATIONS_GROUPS[:repository]
      groups[:repository_reminders] = %i(obt_inventory_reminder) unless groups.key?(:repository_reminders)
      ::NotificationExtends::NOTIFICATIONS_TYPES[:obt_inventory_reminder] ||= { recipients_module: :RepositoryItemRecipients }
      # Mail-in box reminders (holding_box.rb; owner 2026-12-29): in the app and by e-mail (migration 20261229100000 for existing users).
      ::Extends::DEFAULT_USER_NOTIFICATION_SETTINGS[:repository_holding_box] = { email: true, in_app: true }
      groups[:repository_holding_box] = %i(obt_holding_box) unless groups.key?(:repository_holding_box)
      ::NotificationExtends::NOTIFICATIONS_TYPES[:obt_holding_box] ||= { recipients_module: :RepositoryItemRecipients }
    end

    # Home "Lab activity" heatmap: recorded Notes edits (note_activity.rb), the query (activity_heatmap.rb) and one dashboard
    # widget appended to core's list (to_prepare runs again on reload: append once).
    config.to_prepare do
      require_relative 'note_activity'
      require_relative 'activity_heatmap'
      partial = 'openbench_task_layout/activity_heatmap_widget'
      unless ::Extends::DEFAULT_DASHBOARD_CONFIGURATION.any? { |w| w[:partial] == partial }
        ::Extends::DEFAULT_DASHBOARD_CONFIGURATION << { partial: partial, visible: true, size: 'obt-heatmap-widget', position: 4 }
      end
    end

    # Allow the browser to open a websocket to the sync server. Core builds its CSP from a mutable list
    # (Extends::EXTERNAL_CONNECT_SERVICES) in its own to_prepare block, which runs before ours, so also patch the built policy.
    # The source is the exact OBT_SYNC_PUBLIC_URL when set (production, behind the proxy), else OBT_SYNC_ORIGIN (development); see sync_url.rb.
    config.to_prepare do
      require_relative 'sync_url'
      origin = OpenbenchTaskLayout::SyncUrl.csp_source
      if origin.present?
        list = ::Extends::EXTERNAL_CONNECT_SERVICES
        list << origin unless list.include?(origin)
        policy = Rails.application.config.content_security_policy
        current = Array(policy&.directives&.[]('connect-src'))
        policy&.connect_src(*(current + [origin]).uniq)
      end
      # Protein structure blocks (plan-v35): after a click, the browser downloads the mmCIF file from RCSB PDB. Only that one origin,
      # connect-src only. App-wide on purpose: Turbolinks keeps the first page's CSP for later pages, so a per-page policy would fail.
      rcsb = 'https://files.rcsb.org'
      list = ::Extends::EXTERNAL_CONNECT_SERVICES
      list << rcsb unless list.include?(rcsb)
      policy = Rails.application.config.content_security_policy
      current = Array(policy&.directives&.[]('connect-src'))
      policy&.connect_src(*(current + [rcsb]).uniq)
    end

    # Dark mode choices in the header Settings menu (theme_menu.rb).
    config.to_prepare do
      require_relative 'theme_menu'
      ::NavigationsController.include(OpenbenchTaskLayout::ThemeMenu) unless ::NavigationsController < OpenbenchTaskLayout::ThemeMenu
    end

    # Routes are added to the host app, so SciNote's config/routes.rb stays untouched.
    initializer 'openbench_task_layout.routes' do |app|
      app.routes.prepend do
        scope '/obt' do
          get 'tasks/:id/notes', to: 'openbench_task_layout/notes#show', format: false, as: :obt_task_notes
          patch 'tasks/:id/notes', to: 'openbench_task_layout/notes#update', format: false
          get 'assets/:file', to: 'openbench_task_layout/notes#asset', format: false, as: :obt_asset,
                              constraints: { file: /[\w.-]+/ }
          # Collaborative Notes: browser ticket, editor actions, versions, image/mention resolvers, and the sync-server-only internal API.
          get 'tasks/:id/notes/ticket', to: 'openbench_task_layout/sync#ticket', format: false, as: :obt_note_ticket
          # editor actions on the collaborative note (session auth + CSRF, task-bound, edit permission)
          get 'tasks/:id/notes/versions', to: 'openbench_task_layout/versions#index', format: false, as: :obt_note_versions,
                                           constraints: { id: /\d+/ }
          get 'tasks/:id/notes/versions/:version_id', to: 'openbench_task_layout/versions#show', format: false, as: :obt_note_version,
                                                      constraints: { id: /\d+/, version_id: /\d+/ }
          get 'tasks/:id/notes/removed_images', to: 'openbench_task_layout/versions#removed_images', format: false,
                                                as: :obt_note_removed_images, constraints: { id: /\d+/ }
          post 'tasks/:id/notes/approve', to: 'openbench_task_layout/note_actions#approve', format: false, as: :obt_note_approve,
                                          constraints: { id: /\d+/ }
          post 'tasks/:id/notes/acknowledge_external', to: 'openbench_task_layout/note_actions#acknowledge_external', format: false,
                                                       as: :obt_note_acknowledge_external, constraints: { id: /\d+/ }
          # protocol step links in Notes (step_links.rb)
          get 'tasks/:id/step_links', to: 'openbench_task_layout/step_links#index', format: false, as: :obt_step_links,
                                      constraints: { id: /\d+/ }
          post 'tasks/:id/step_links', to: 'openbench_task_layout/step_links#create', format: false, constraints: { id: /\d+/ }
          # Notes "Insert": attachment, sub-templates, inventory lookup and saved filters (inserts_controller.rb)
          scope 'tasks/:id/inserts', constraints: { id: /\d+/ } do
            post 'attachment', to: 'openbench_task_layout/inserts#attach', format: false
            get 'templates', to: 'openbench_task_layout/inserts#templates', format: false, as: :obt_inserts
            post 'templates', to: 'openbench_task_layout/inserts#create_template', format: false
            delete 'templates/:template_id', to: 'openbench_task_layout/inserts#destroy_template', format: false
            get 'inventories', to: 'openbench_task_layout/inserts#inventories', format: false
            get 'inventories/:repository_id/items', to: 'openbench_task_layout/inserts#items', format: false
            get 'inventories/:repository_id/lookup', to: 'openbench_task_layout/inserts#lookup', format: false
            get 'inventories/:repository_id/filters', to: 'openbench_task_layout/inserts#filters', format: false
          end
          # Home "Lab activity" heatmap (activity_heatmap_controller.rb)
          get 'activity_heatmap', to: 'openbench_task_layout/activity_heatmap#index', format: false, as: :obt_activity_heatmap
          get 'activity_heatmap/day', to: 'openbench_task_layout/activity_heatmap#day', format: false,
                                      as: :obt_activity_heatmap_day
          get 'vials', to: 'openbench_task_layout/items#vials', format: false, as: :obt_vials
          # UBERON / CL terms for ontology-bound columns (ontology.rb)
          get 'ontology/children', to: 'openbench_task_layout/ontology#children', format: false, as: :obt_ontology_children
          get 'ontology/search', to: 'openbench_task_layout/ontology#search', format: false, as: :obt_ontology_search
          get 'ontology/column_terms', to: 'openbench_task_layout/ontology#column_terms', format: false, as: :obt_ontology_column_terms
          get 'items/:id/where_used', to: 'openbench_task_layout/items#where_used', format: false, as: :obt_item_where_used,
                                      constraints: { id: /\d+/ }
          patch 'items/:id/monitoring', to: 'openbench_task_layout/items#monitoring', format: false, constraints: { id: /\d+/ }
          get 'items/:id/in_use', to: 'openbench_task_layout/items#in_use_card', format: false, constraints: { id: /\d+/ }
          post 'items/:id/in_use', to: 'openbench_task_layout/items#in_use', format: false, constraints: { id: /\d+/ }
          post 'items/:id/aliquots', to: 'openbench_task_layout/items#aliquots', format: false, constraints: { id: /\d+/ }
          get 'items/:id/recall', to: 'openbench_task_layout/reports#recall', format: false, as: :obt_item_recall, constraints: { id: /\d+/ }
          get 'audit', to: 'openbench_task_layout/reports#audit', format: false, as: :obt_audit
          get 'find', to: 'openbench_task_layout/find#show', format: false, as: :obt_find
          # floor plan of the lab (floor_map_controller.rb)
          get 'map', to: 'openbench_task_layout/floor_map#show', format: false, as: :obt_map
          post 'map/plans', to: 'openbench_task_layout/floor_map#create_plan', format: false, as: :obt_map_plans
          post 'map/plans/:id', to: 'openbench_task_layout/floor_map#update_plan', format: false, as: :obt_map_plan, constraints: { id: /\d+/ }
          delete 'map/plans/:id', to: 'openbench_task_layout/floor_map#destroy_plan', format: false, constraints: { id: /\d+/ }
          get 'map/plans/:id/image', to: 'openbench_task_layout/floor_map#image', format: false, as: :obt_map_plan_image,
                                     constraints: { id: /\d+/ }
          post 'map/markers', to: 'openbench_task_layout/floor_map#create_marker', format: false, as: :obt_map_markers
          patch 'map/markers/:id', to: 'openbench_task_layout/floor_map#update_marker', format: false, as: :obt_map_marker,
                                   constraints: { id: /\d+/ }
          delete 'map/markers/:id', to: 'openbench_task_layout/floor_map#destroy_marker', format: false, constraints: { id: /\d+/ }
          # Home: the Lab view with its quick widget, and the PI view with the PI's notes (home_dashboards.rb)
          get 'home/lab', to: 'openbench_task_layout/home#lab', format: false, as: :obt_home_lab
          get 'home/items', to: 'openbench_task_layout/home#items', format: false, as: :obt_home_items
          get 'home/items/:id', to: 'openbench_task_layout/home#template', format: false, as: :obt_home_item, constraints: { id: /[0-9a-zA-Z]{1,10}/ }
          get 'home/inventories/:id/schema', to: 'openbench_task_layout/home#schema', format: false, as: :obt_home_schema, constraints: { id: /\d+/ }
          get 'home/inventories/:id/same_name', to: 'openbench_task_layout/home#same_name', format: false, constraints: { id: /\d+/ }
          post 'home/quick_add', to: 'openbench_task_layout/home#quick_add', format: false, as: :obt_home_quick_add
          get 'home/pi', to: 'openbench_task_layout/pi#show', format: false, as: :obt_home_pi
          # order of the Home and Lab blocks per user (home_layout.rb)
          get 'home/layout/:tab', to: 'openbench_task_layout/home_layout#show', format: false, as: :obt_home_layout, constraints: { tab: /home|lab/ }
          patch 'home/layout/:tab', to: 'openbench_task_layout/home_layout#update', format: false, constraints: { tab: /home|lab/ }
          scope 'home/pi/members/:member_id', constraints: { member_id: /\d+/ } do
            get '', to: 'openbench_task_layout/pi_notes#index', format: false, as: :obt_home_pi_member
            post 'notes', to: 'openbench_task_layout/pi_notes#create', format: false, as: :obt_home_pi_notes
            get 'notes/:id/edit', to: 'openbench_task_layout/pi_notes#edit', format: false, constraints: { id: /\d+/ }, as: :obt_home_pi_note_edit
            patch 'notes/:id', to: 'openbench_task_layout/pi_notes#update', format: false, constraints: { id: /\d+/ }, as: :obt_home_pi_note
            delete 'notes/:id', to: 'openbench_task_layout/pi_notes#destroy', format: false, constraints: { id: /\d+/ }
          end
          # recorded uses of inventory items (item_uses.rb)
          get 'tasks/:id/uses', to: 'openbench_task_layout/item_uses#index', format: false, as: :obt_task_uses, constraints: { id: /\d+/ }
          get 'tasks/:id/uses/form', to: 'openbench_task_layout/item_uses#form', format: false, constraints: { id: /\d+/ }
          get 'tasks/:id/free_slots', to: 'openbench_task_layout/item_uses#slots', format: false, constraints: { id: /\d+/ }
          post 'tasks/:id/uses', to: 'openbench_task_layout/item_uses#create', format: false, constraints: { id: /\d+/ }
          get 'uses/:use_id/undo_form', to: 'openbench_task_layout/item_uses#undo_form', format: false, constraints: { use_id: /\d+/ }
          post 'uses/:use_id/undo', to: 'openbench_task_layout/item_uses#undo', format: false, constraints: { use_id: /\d+/ }
          # the lab calendar (calendar.rb)
          get 'calendar', to: 'openbench_task_layout/calendar#show', format: false, as: :obt_calendar
          get 'calendar/events', to: 'openbench_task_layout/calendar#events', format: false, as: :obt_calendar_events
          get 'calendar/holidays', to: 'openbench_task_layout/calendar#holidays', format: false, as: :obt_calendar_holidays
          get 'calendar/feed_data', to: 'openbench_task_layout/calendar#feed_data', format: false, as: :obt_calendar_feed_data
          get 'calendar/download', to: 'openbench_task_layout/calendar#download', format: false, as: :obt_calendar_download
          post 'calendar/days', to: 'openbench_task_layout/calendar_days#create', format: false, as: :obt_calendar_days
          patch 'calendar/days/:id', to: 'openbench_task_layout/calendar_days#update', format: false, as: :obt_calendar_day,
                                     constraints: { id: /\d+/ }
          delete 'calendar/days/:id', to: 'openbench_task_layout/calendar_days#destroy', format: false, constraints: { id: /\d+/ }
          post 'calendar/feeds', to: 'openbench_task_layout/calendar_feeds#create', format: false, as: :obt_calendar_feeds
          patch 'calendar/feeds/:id', to: 'openbench_task_layout/calendar_feeds#update', format: false, as: :obt_calendar_feed,
                                      constraints: { id: /\d+/ }
          delete 'calendar/feeds/:id', to: 'openbench_task_layout/calendar_feeds#destroy', format: false, constraints: { id: /\d+/ }
          post 'calendar/feeds/:id/file', to: 'openbench_task_layout/calendar_feeds#file', format: false, as: :obt_calendar_feed_file,
                                          constraints: { id: /\d+/ }
          post 'calendar/feeds/:id/refresh', to: 'openbench_task_layout/calendar_feeds#refresh', format: false,
                                             as: :obt_calendar_feed_refresh, constraints: { id: /\d+/ }
          get 'mentions/search', to: 'openbench_task_layout/mentions#search', format: false, as: :obt_mentions_search
          post 'mentions/resolve', to: 'openbench_task_layout/mentions#resolve', format: false, as: :obt_mentions_resolve
          post 'images/resolve', to: 'openbench_task_layout/images#resolve', format: false, as: :obt_images_resolve
          # the cells of a CSV / TSV / TXT / XLSX attachment for the file viewer's grid (sheet_previews_controller.rb)
          get 'files/:id/sheet_preview', to: 'openbench_task_layout/sheet_previews#show', format: false, as: :obt_sheet_preview,
                                         constraints: { id: /\d+/ }
          # protocol template import from a document (protocol_imports_controller.rb)
          get 'protocol_imports/new', to: 'openbench_task_layout/protocol_imports#new', format: false, as: :obt_new_protocol_import
          post 'protocol_imports/preview', to: 'openbench_task_layout/protocol_imports#preview', format: false,
                                           as: :obt_protocol_import_preview
          post 'protocol_imports', to: 'openbench_task_layout/protocol_imports#create', format: false, as: :obt_protocol_imports
          # images pasted / dropped into Notes become task images (note_images.rb)
          post 'tasks/:id/notes/images', to: 'openbench_task_layout/note_images#create', format: false, as: :obt_note_images,
                                         constraints: { id: /\d+/ }
          get 'tasks/:task_id/images/:token/svg', to: 'openbench_task_layout/images#svg', format: false, as: :obt_image_svg,
                                                  constraints: { task_id: /\d+/, token: /[0-9a-zA-Z]{1,16}/ }
          get 'internal/docs/:id', to: 'openbench_task_layout/internal#show', format: false, constraints: { id: /\d+/ }
          post 'internal/docs/:id', to: 'openbench_task_layout/internal#store', format: false, constraints: { id: /\d+/ }
          get 'internal/docs/:id/versions/:version_id', to: 'openbench_task_layout/internal#version_source', format: false,
                                                        constraints: { id: /\d+/, version_id: /\d+/ }
          post 'internal/docs/:id/restore', to: 'openbench_task_layout/internal#restore', format: false, constraints: { id: /\d+/ }
          post 'internal/notifications/sweep', to: 'openbench_task_layout/internal#sweep_notifications', format: false
          post 'internal/authz', to: 'openbench_task_layout/internal#authz', format: false
        end
      end
    end
  end
end
