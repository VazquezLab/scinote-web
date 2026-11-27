# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Deface loads app/overrides/**/*.rb from every engine; views come from app/views.
  class Engine < ::Rails::Engine
    isolate_namespace OpenbenchTaskLayout
  end
end
