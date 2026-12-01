# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Upload of an image pasted or dropped into the collaborative Notes editor (one file per request): session auth + CSRF, task-bound,
  # Notes edit permission. Answers { token } once the image is stored; the editor then inserts an ordinary token image. See note_images.rb.
  class NoteImagesController < ::ApplicationController
    before_action { response.headers['Cache-Control'] = 'no-store' }
    rate_limit to: 60, within: 10.minutes, by: -> { current_user.id }, only: :create,
               with: -> { render json: { error: 'Too many images in a short time; try again in a few minutes' }, status: :too_many_requests }

    def create
      task = ::MyModule.find_by(id: params[:id])
      return render(json: { error: 'Not found' }, status: :not_found) unless task
      return render(json: { error: 'These notes are being copied; try again in a moment' }, status: :service_unavailable) if task.in_progress?
      return render(json: { error: 'You cannot edit these notes' }, status: :forbidden) unless allowed?(current_user, task)

      file = params[:file]
      return refuse('No image was received') unless file.is_a?(ActionDispatch::Http::UploadedFile)
      return refuse('The image is empty') if file.size.zero?
      return refuse("The image is too large (at most #{NoteImages::MAX_BYTES / 1024 / 1024} MB)", :payload_too_large) if file.size > NoteImages::MAX_BYTES

      type = NoteImages.detect(file.tempfile)
      return refuse('Only PNG, JPEG or WebP images can be added') unless NoteImages::TYPES.key?(type)
      return render(json: { error: 'The server is busy processing another image; try again in a moment' }, status: :too_many_requests) unless NoteImages::SLOT.try_lock

      begin
        width, height = NoteImages.inspect!(file.path, type)
        user_id = current_user.id
        token = NoteImages.store!(task.id, file, type, width, height, allowed: ->(locked) { (fresh = ::User.find_by(id: user_id)) && allowed?(fresh, locked) })
      ensure
        NoteImages::SLOT.unlock
      end
      render json: { token: token }
    rescue NoteImages::Refused => e
      refuse(e.message, e.status)
    end

    private

    def refuse(message, status = :unprocessable_entity) = render(json: { error: message }, status: status)

    # The Notes edit check (as NoteActionsController#check_edit) plus the note's state, for the GIVEN user (Canaid's two-argument form,
    # never the controller's current_user); evaluated in the task's team (in memory only).
    def allowed?(user, task)
      return false unless OpenbenchTaskLayout.collab_notes_enabled? && !task.archived_branch? && !task.in_progress?
      return false unless can_read_team?(user, task.team)

      user.permission_team = task.team
      can_update_my_module_description?(user, task)
    end
  end
end
