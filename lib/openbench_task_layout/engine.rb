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

    # Byte limits for the add-on's POST bodies, enforced before Rails touches parameters.
    initializer 'openbench_task_layout.body_limit' do |app|
      require_relative 'body_limit'
      app.config.middleware.insert_before 0, OpenbenchTaskLayout::BodyLimit
    end

    # Refuse to boot with missing, short or shared credentials.
    config.after_initialize { OpenbenchTaskLayout::Secrets.validate! }

    # Allow the browser to open a websocket to the sync server. Core builds its CSP from a mutable list
    # (Extends::EXTERNAL_CONNECT_SERVICES) in its own to_prepare block, which runs before ours, so also patch the built policy.
    config.to_prepare do
      origin = ENV['OBT_SYNC_ORIGIN'].to_s.split(',').first
      if origin.present?
        list = ::Extends::EXTERNAL_CONNECT_SERVICES
        list << origin unless list.include?(origin)
        policy = Rails.application.config.content_security_policy
        current = Array(policy&.directives&.[]('connect-src'))
        policy&.connect_src(*(current + [origin]).uniq)
      end
    end

    # Routes are added to the host app, so SciNote's config/routes.rb stays untouched.
    initializer 'openbench_task_layout.routes' do |app|
      app.routes.prepend do
        scope '/obt' do
          get 'tasks/:id/notes', to: 'openbench_task_layout/notes#show', format: false, as: :obt_task_notes
          patch 'tasks/:id/notes', to: 'openbench_task_layout/notes#update', format: false
          get 'assets/:file', to: 'openbench_task_layout/notes#asset', format: false, as: :obt_asset,
                              constraints: { file: /[\w.-]+/ }
          # Collaborative editor (P0 spike): browser ticket + spike page, and sync-server-only internal API.
          get 'tasks/:id/notes/ticket', to: 'openbench_task_layout/sync#ticket', format: false, as: :obt_note_ticket
          get 'spike/:id', to: 'openbench_task_layout/sync#spike', format: false, as: :obt_spike
          get 'mentions/search', to: 'openbench_task_layout/mentions#search', format: false, as: :obt_mentions_search
          post 'mentions/resolve', to: 'openbench_task_layout/mentions#resolve', format: false, as: :obt_mentions_resolve
          get 'internal/docs/:id', to: 'openbench_task_layout/internal#show', format: false, constraints: { id: /\d+/ }
          post 'internal/docs/:id', to: 'openbench_task_layout/internal#store', format: false, constraints: { id: /\d+/ }
          post 'internal/authz', to: 'openbench_task_layout/internal#authz', format: false
        end
      end
    end
  end
end
