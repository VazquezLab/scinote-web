# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The Lab view and its quick widget, open to every member of the team; what they can change is decided by SciNote's permissions.
  # The quick stock update posts to core's own stock endpoints; only "quick add" writes here (quick_add.rb).
  class HomeController < HomeBaseController
    def lab
      @lab = HomeDashboards::Lab.new(current_user, current_team)
      @appendable = @lab.repositories.select { |repository| QuickAdd.can?(:create_repository_rows, current_user, repository) }
    end

    def items
      query = params[:q].is_a?(String) ? params[:q].strip[0, 100] : ''
      # as text: SciNote's serializer adapter would turn an empty list into {"data": []}
      render json: MentionAdapter.search_items(current_user, current_team, query).to_json
    end

    # One item: what the stock widget and the quick-add form need. :id is the base62 id the search returns.
    def template
      return head :not_found unless (item = load_item)

      data = QuickAdd.template(current_user, current_team, item, readable_ids)
      data[:stock][:form_url] = stock_form_url(item, data[:stock]) if data[:stock][:manageable]
      render json: data.merge(id: item.id, id_key: item.id.base62_encode, name: item.name, code: item.code, repository_id: item.repository_id,
                              inventory: item.repository.name, url: main_app.repository_path(item.repository_id, landing_page: true, row_id: item.id))
    end

    def schema
      return head :not_found unless (repository = load_repository)

      render json: QuickAdd.schema(current_user, current_team, repository)
    end

    def same_name
      return head :not_found unless (repository = load_repository)

      render json: QuickAdd.same_name(repository, params[:name]).map { |row| { id: row.id.base62_encode, name: row.name, code: row.code } }.to_json
    end

    def quick_add
      StockGate.request(self) do
        repository = readable.find { |r| r.id.to_s == params[:repository_id].to_s }
        next head(:not_found) unless repository

        row = QuickAdd.create!(user: current_user, team: current_team, repository: repository, readable_ids: readable_ids,
                               name: params[:name].is_a?(String) ? params[:name] : '', cells: params[:cells],
                               stock: hash_param(:stock), parent_ids: params[:parent_ids], location: hash_param(:location))
        render json: { id: row.id, code: row.code, name: row.name, url: main_app.repository_path(repository.id, landing_page: true, row_id: row.id) }
      end
    end

    private

    def readable = @readable ||= HomeDashboards.inventories(current_user, current_team)
    def readable_ids = readable.map(&:id)

    def load_repository
      readable.find { |r| r.id.to_s == params[:id] }
    end

    def load_item
      item = ::RepositoryRow.find_by(id: params[:id].to_s[/\A[0-9a-zA-Z]{1,10}\z/]&.base62_decode)
      item if item && !item.archived && readable_ids.include?(item.repository_id)
    end

    def hash_param(key)
      value = params[key]
      value if value.respond_to?(:key?)
    end

    # core's own stock form (units, current amount, the URL to post to)
    def stock_form_url(item, stock)
      action = stock[:exists] ? :edit_repository_stock_repository_repository_row_path : :new_repository_stock_repository_repository_row_path
      main_app.public_send(action, item.repository_id, item.id, format: :json)
    end
  end
end
