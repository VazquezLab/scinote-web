# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module ProtocolImport
    # Stores a Draft as a protocol template draft in ONE transaction (create! / update! only). Images come last, under the
    # team row lock (so the formula evaluator never runs while it is held); files written before a failed COMMIT are deleted,
    # nothing is deleted when the COMMIT itself fails (its outcome is unknown).
    class Writer
      def initialize(draft, team:, user:)
        @draft = draft
        @team = team
        @user = user
        @written = []
        @rich = [] # records whose text holds image markers
      end

      def call
        body_done = false
        ::ActiveRecord::Base.transaction do
          record = create_protocol
          @draft.steps.each_with_index { |step, position| create_step(record, step, position) }
          store_images
          Activities::CreateActivityService.call(activity_type: :import_protocol_in_repository, owner: @user, subject: record,
                                                 team: @team, message_items: { protocol: record.id })
          body_done = true
          record
        end
      rescue ::ActiveRecord::LockWaitTimeout
        delete_files unless body_done
        raise Refused, 'The team is busy; try again in a moment.'
      rescue StandardError
        delete_files unless body_done
        raise
      end

      private

      def create_protocol
        protocol = ::Protocol.create!(name: @draft.title, description: @draft.description, protocol_type: :in_repository_draft,
                                      team: @team, added_by: @user, last_modified_by: @user)
        @rich << [protocol, :description] if @draft.description.match?(@draft.images.marker)
        protocol
      end

      def create_step(protocol, spec, position)
        step = ::Step.create!(protocol: protocol, name: spec[:name], position: position, completed: false, user: @user, last_modified_by: @user)
        spec[:blocks].each_with_index do |block, index|
          orderable = case block[:type]
                      when :text then create_text(step, block)
                      when :table then create_table(step, block)
                      else create_checklist(step, block)
                      end
          step.step_orderable_elements.create!(position: index, orderable: orderable)
        end
      end

      def create_text(step, block)
        text = step.step_texts.create!(text: block[:html], last_modified_by: @user)
        @rich << [text, :text] if block[:html].match?(@draft.images.marker)
        text
      end

      def create_table(step, block)
        step.tables.create!(name: block[:name], contents: { 'data' => block[:rows] }.to_json, metadata: block[:metadata],
                            created_by: @user, last_modified_by: @user, team: @team).step_table
      end

      def create_checklist(step, block)
        checklist = step.checklists.create!(name: block[:name], created_by: @user, last_modified_by: @user)
        block[:items].each_with_index do |text, position|
          checklist.checklist_items.create!(text: text, position: position, checked: false, created_by: @user, last_modified_by: @user)
        end
        checklist
      end

      def store_images
        return if @rich.empty?

        ::ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '5s'")
        ::Team.lock.find(@team.id)
        pictures = @draft.images.pictures
        needed = @rich.sum { |record, field| record.read_attribute(field).scan(@draft.images.marker).sum { |m| pictures.fetch(m).data.bytesize } }
        if NoteImages.team_bytes(@team.id) + needed > NoteImages.team_bytes_limit
          raise Refused, "This team's image storage is full; nothing was imported."
        end

        @rich.each do |record, field|
          html = record.read_attribute(field).gsub(@draft.images.marker) { |marker| image_tag(record, pictures.fetch(marker)) }
          record.update!(field => html)
        end
      end

      # one blob per occurrence: deleting one asset must not purge another's file
      def image_tag(record, picture)
        io = StringIO.new(picture.data)
        blob = ::ActiveStorage::Blob.build_after_unfurling(io: io, filename: picture.filename, content_type: picture.type, identify: false,
                                                           metadata: { analyzed: true, width: picture.width, height: picture.height })
        blob.save!
        asset = ::TinyMceAsset.create!(team_id: @team.id, object: record, saved: true)
        asset.image.attach(blob)
        raise 'attachment not saved' unless asset.reload.image.attached?

        io.rewind
        @written << blob
        blob.upload_without_unfurling(io)
        "<img src=\"\" class=\"img-responsive\" data-mce-token=\"#{Base62.encode(asset.id)}\">"
      end

      def delete_files
        @written.each do |blob|
          blob.service.delete(blob.key)
        rescue StandardError => e
          Rails.logger.error("obt protocol import: could not delete #{blob.key}: #{e.class}")
        end
        @written.clear
      end
    end
  end
end
