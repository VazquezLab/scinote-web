# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # UBERON / CL terms for the menus of an ontology-bound column (ontology.rb): browse one level at a time, search by label, synonym or
  # any ID spelling, and the label <-> ID list of the column's options (for scripts). Read-only; anyone who can read the inventory.
  # Arrays are rendered as JSON text: core's json_api serializer adapter would wrap an empty array in {"data": []}.
  class OntologyController < ::ApplicationController
    before_action :load_column

    # GET /obt/ontology/children?column_id=ID&node=CURIE (node omitted: the scope's roots)
    def children
      render json: Ontology.children(@scope, params[:node].presence && Ontology.normalize(params[:node])).to_json
    end

    # GET /obt/ontology/search?column_id=ID&q=TEXT (at most 50)
    def search
      render json: Ontology.search(@scope, params[:q].to_s[0, 200]).to_json
    end

    # GET /obt/ontology/column_terms?column_id=ID: [{ id, label, curie, purl }] for the column's options (curie nil for lab terms)
    def column_terms
      curies = OptionTerm.map_for(@column)
      render json: @column.items.order(:data).map { |o|
        { id: o.id, label: o.data, curie: curies[o.id], purl: curies[o.id] && "http://purl.obolibrary.org/obo/#{curies[o.id].tr(':', '_')}" }
      }.to_json
    end

    private

    def load_column
      @column = ::RepositoryColumn.find_by(id: params[:column_id].to_s[/\A\d+\z/])
      return head :not_found unless @column && can_read_repository?(@column.repository)

      @scope = Ontology.scope_of(@column)
      head :unprocessable_entity unless @scope
      response.headers['Cache-Control'] = 'no-store'
    end
  end
end
