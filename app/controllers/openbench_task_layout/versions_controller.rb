# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Earlier versions of a task's note: list + read-only view. Task-bound; every request re-checks read access.
  class VersionsController < ::ApplicationController
    include ::TeamsHelper

    before_action :load_task
    before_action :check_access
    before_action { response.headers['Cache-Control'] = 'no-store' }

    def index
      versions = NoteVersion.where(my_module_id: @task.id).order(created_at: :desc, id: :desc)
                            .select(:id, :kind, :created_at, :generation, Arel.sql('octet_length(content) AS bytes'))
      list = versions.map { |v| { id: v.id, kind: v.kind, label: v.label, created_at: v.created_at.iso8601, generation: v.generation, bytes: v.bytes } }
      # the earlier Toast UI Markdown note is readable from the cutover on, BEFORE the first collaborative save archives it (id 0)
      legacy = legacy_markdown
      list << { id: 0, kind: 'original_markdown', label: NoteVersion::LABELS['original_markdown'], created_at: legacy.updated_at.iso8601,
                generation: nil, bytes: legacy.markdown.bytesize } if legacy
      render json: { versions: list.sort_by { |v| v[:created_at] }.reverse }
    end

    def show
      if params[:version_id].to_i.zero? && (legacy = legacy_markdown)
        return render json: { id: 0, kind: 'original_markdown', label: NoteVersion::LABELS['original_markdown'], created_at: legacy.updated_at.iso8601,
                              html: "<pre class=\"obt-version-markdown\">#{ERB::Util.html_escape(legacy.markdown)}</pre>", digest: nil }
      end
      v = NoteVersion.find_by(my_module_id: @task.id, id: params[:version_id])
      return head :not_found unless v

      body = if v.kind == 'original_markdown'
               # SciNote has no Markdown renderer: show the original Markdown source itself, honestly labelled
               "<pre class=\"obt-version-markdown\">#{ERB::Util.html_escape(v.content)}</pre>"
             else
               NoteRenderer.render(v.content, @task, view_context)
             end
      # an external revision carries its digest: "Continue editing" binds to exactly the revision on screen
      digest = v.kind == 'external' ? Digest::SHA256.hexdigest(v.content.to_s) : nil
      render json: { id: v.id, kind: v.kind, label: v.label, created_at: v.created_at.iso8601, html: body, digest: digest }
    end

    private

    # a Toast UI note not yet archived as a version (no collaborative commit yet)
    def legacy_markdown
      note = TaskNote.find_by(my_module_id: @task.id)
      return nil if note.nil? || note.markdown.blank?
      return nil if NoteVersion.exists?(my_module_id: @task.id, kind: 'original_markdown')

      note
    end

    def load_task
      @task = ::MyModule.find_by(id: params[:id])
      head :not_found unless @task
    end

    def check_access
      current_team_switch(@task.team) if current_team != @task.team
      render_403 unless can_read_my_module?(@task) && can_read_team?(@task.team)
    end
  end
end
