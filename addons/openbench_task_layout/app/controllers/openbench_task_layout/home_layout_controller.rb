# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Saves the order of the Home and Lab blocks for the signed-in user (home_layout.rb). Team member check and Rails CSRF protection come
  # from HomeBaseController / ApplicationController; the client treats anything but an unredirected 204 as a failed save.
  class HomeLayoutController < HomeBaseController
    before_action :load_tab

    def show
      render json: { order: HomeLayout.order(current_user, @tab) }
    end

    def update
      if params.key?(:reset)
        raise HomeLayout::Invalid unless params[:reset] == true # only a JSON true resets; "no", "0", ... are refused

        HomeLayout.reset!(current_user, @tab)
      else
        HomeLayout.save!(current_user, @tab, params[:order].is_a?(Array) ? params[:order].map { |id| id.is_a?(String) ? id : nil } : nil)
      end
      head :no_content
    rescue HomeLayout::Invalid
      head :unprocessable_entity
    end

    private

    def load_tab
      @tab = params[:tab].to_s
      head :not_found unless HomeLayout.tab?(@tab)
    end
  end
end
