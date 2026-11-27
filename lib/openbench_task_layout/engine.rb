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

    # Routes are added to the host app, so SciNote's config/routes.rb stays untouched.
    initializer 'openbench_task_layout.routes' do |app|
      app.routes.prepend do
        scope '/obt' do
          get 'tasks/:id/notes', to: 'openbench_task_layout/notes#show', as: :obt_task_notes
          patch 'tasks/:id/notes', to: 'openbench_task_layout/notes#update'
          get 'assets/:file', to: 'openbench_task_layout/notes#asset', as: :obt_asset,
                              constraints: { file: /[\w.-]+/ }
        end
      end
    end
  end
end
