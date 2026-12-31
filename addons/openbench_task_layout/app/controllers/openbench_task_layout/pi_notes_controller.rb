# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The PI's research notes about one member of the selected team (pi_note.rb). A note is only ever looked up within
  # (team, member).
  class PiNotesController < PiBaseController
    before_action :load_member
    before_action :load_note, only: %i(edit update destroy)

    def index
      load_notes
      @note = PiNote.new(kind: 'meeting', note_date: Minus80.today)
    end

    def create
      @note = scope.new(note_params.merge(author_id: current_user.id))
      return redirect_to(main_app.obt_home_pi_member_path(@member.id), status: :see_other) if @note.save

      load_notes
      render :index, status: :unprocessable_content
    end

    def edit; end

    def update
      if @note.update(note_params.merge(lock_version: params.dig(:note, :lock_version).to_i))
        redirect_to main_app.obt_home_pi_member_path(@member.id), status: :see_other
      else
        render :edit, status: :unprocessable_content
      end
    rescue ActiveRecord::StaleObjectError
      # keep what was typed, show what is saved now; saving again from this page replaces it on purpose
      @saved = scope.find(@note.id)
      @note.lock_version = @saved.lock_version
      render :edit, status: :conflict
    end

    def destroy
      @note.destroy!
      redirect_to main_app.obt_home_pi_member_path(@member.id), status: :see_other
    end

    private

    def load_member
      return if performed?

      @member = current_team.users.find_by(id: params[:member_id])
      render_404 unless @member
    end

    def load_note
      return if performed?

      @note = scope.find_by(id: params[:id])
      render_404 unless @note
    end

    def load_notes
      @notes = scope.order(note_date: :desc, id: :desc).to_a
    end

    def scope = PiNote.where(team_id: current_team.id, member_id: @member.id)

    def note_params
      params.require(:note).permit(:kind, :note_date, :body)
    end
  end
end
