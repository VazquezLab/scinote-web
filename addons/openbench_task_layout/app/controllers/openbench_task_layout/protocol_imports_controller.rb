# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # "Import from document" (lib/openbench_task_layout/protocol_import.rb): the page, a read-only preview and "Create draft".
  # Nothing is staged and nothing built by the browser is accepted: both actions parse the uploaded files themselves.
  class ProtocolImportsController < ::ApplicationController
    include ::Rails.application.routes.url_helpers
    helper ::Rails.application.routes.url_helpers
    layout 'fluid'

    before_action { response.headers['Cache-Control'] = 'no-store' }
    before_action :check_permission

    def new
      return head :not_acceptable unless request.format.html? || request.format == Mime::ALL

      render 'openbench_task_layout/protocol_imports/new', formats: [:html]
    end

    def preview
      draft = build
      render partial: 'openbench_task_layout/protocol_imports/outline', formats: [:html], locals: { draft: draft }
    rescue ProtocolImport::Refused => e
      refuse(e.message)
    end

    def create
      draft = build
      protocol = ProtocolImport::Writer.new(draft, team: current_team, user: current_user).call
      render json: { url: main_app.protocol_path(protocol) }
    rescue ProtocolImport::Refused => e
      refuse(e.message)
    rescue ActiveRecord::RecordInvalid => e
      refuse("The template could not be created: #{e.record.class.model_name.human}: #{e.record.errors.full_messages.to_sentence}")
    end

    private

    def check_permission
      render_403 unless current_team && can_create_protocols_in_repository?(current_team)
    end

    def build
      document = params[:document]
      raise ProtocolImport::Refused, 'Choose a document.' unless document.respond_to?(:tempfile)

      ProtocolImport.build(document, Array(params[:images]).select { |f| f.respond_to?(:tempfile) }, params[:rule])
    end

    def refuse(message)
      render json: { error: message }, status: :unprocessable_entity
    end
  end
end
