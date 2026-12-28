# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The ONLY place that touches SciNote internals for mentions (permission scopes, per-object permission checks,
  # team user search, base62 ids, token grammar). Contract tests (test/mention_contract_check.rb) must pass on every SciNote upgrade.
  module MentionAdapter
    LIMIT = 8
    MAX_TAGS = 200
    ID_FORMAT = /\A[0-9a-zA-Z]{1,12}\z/
    KINDS = %w(user item).freeze
    # Fixed, non-identifying labels: core requires a label inside the token but renders the live (permission-checked) name itself.
    LABELS = { 'user' => 'user', 'item' => 'item' }.freeze

    class << self
      include Canaid::Helpers::PermissionsHelper

      # Deterministic, viewer-independent token text understood by SmartAnnotations::TagToHtml.
      def token(kind, id)
        raise ArgumentError, 'invalid mention' unless KINDS.include?(kind) && id.to_s.match?(ID_FORMAT)

        kind == 'user' ? "[@#{LABELS['user']}~#{id}]" : "[##{LABELS['item']}~rep_item~#{id}]"
      end

      # CONTRACT: core's permission checks run in `user.permission_team` (default: the selected team), so callers must set it to the
      # task's team first (MentionsController does, request-scoped, without saving the selection). Core's search scopes also trust
      # the `team` argument and do NOT check membership, so callers must also require can_read_team? (MentionsController does).
      # Inventories this user may read, by the DB-level scope core uses for search AND the per-object check chips use.
      def eligible_repository_ids(user, team)
        Repository.readable_by_user(user, team).active.select { |repo| can_read_repository?(user, repo) }.map(&:id)
      end

      def search(user, team, query)
        q = query.to_s.strip[0, 100]
        { people: search_people(team, q), inventory: search_items(user, team, q) }
      end

      def search_people(team, query)
        # email: the secondary identifier core's own @-picker (AtWhoController#users, same team scope + can_read_team?) shows every
        # team reader, so same-name accounts can be told apart. Picker only: resolve (chips), tokens and exports stay name/id-only.
        team.search_users(query).order(:full_name, :id).limit(LIMIT).map do |u|
          { id: u.id.base62_encode, name: u.full_name, email: u.email }
        end
      end

      def search_items(user, team, query)
        ids = eligible_repository_ids(user, team)
        return [] if ids.empty?

        like = "%#{ActiveRecord::Base.sanitize_sql_like(query)}%"
        prefix = "#{ActiveRecord::Base.sanitize_sql_like(query)}%"
        rank = ActiveRecord::Base.sanitize_sql_array(['CASE WHEN trim_html_tags(repository_rows.name) ILIKE ? THEN 0 ELSE 1 END', prefix])
        RepositoryRow.active.joins(:repository).includes(:repository)
                     .where(repository_id: ids, repositories: { archived: false })
                     .where("trim_html_tags(repository_rows.name) ILIKE :q OR (#{RepositoryRow::PREFIXED_ID_SQL}) ILIKE :q", q: like)
                     .reorder(Arel.sql(rank), updated_at: :desc).limit(LIMIT)
                     .map { |r| { id: r.id.base62_encode, name: r.name, code: r.code, inventory: r.repository.name } }
      end

      # tags: [{ kind:, id: }] -> same order, each { kind, id, state: 'ok'|'unavailable', name?, code?, url?, inventory_url?, archived? }.
      # Invalid entries are not echoed (kind/id dropped); anything cross-team, private or deleted is 'unavailable' with no metadata.
      # Archived items resolve (as in core's own links) and say so; the picker offers active items only.
      def resolve(user, team, tags)
        tags = Array(tags).first(MAX_TAGS).map do |t|
          kind = t[:kind].to_s; id = t[:id].to_s
          KINDS.include?(kind) && id.match?(ID_FORMAT) ? { kind: kind, id: id } : nil
        end
        user_ids = tags.compact.select { |t| t[:kind] == 'user' }.filter_map { |t| OpenbenchTaskLayout.db_id(t[:id]) }
        row_ids = tags.compact.select { |t| t[:kind] == 'item' }.filter_map { |t| OpenbenchTaskLayout.db_id(t[:id]) }
        users = user_ids.empty? ? {} : team.users.where(id: user_ids).index_by(&:id)
        rows = row_ids.empty? ? {} : readable_rows(user, team, row_ids)
        tags.map do |t|
          next { state: 'unavailable' } unless t

          rec = t[:kind] == 'user' ? users[OpenbenchTaskLayout.db_id(t[:id])] : rows[OpenbenchTaskLayout.db_id(t[:id])]
          next t.merge(state: 'unavailable') unless rec

          t[:kind] == 'user' ? t.merge(state: 'ok', name: rec.full_name) : t.merge(state: 'ok', **item(rec))
        end
      end

      def item(row)
        urls = Rails.application.routes.url_helpers
        { name: row.name, code: row.code, archived: row.archived || row.repository.archived,
          url: urls.repository_repository_row_path(row.repository_id, row.id),
          inventory_url: urls.repository_path(row.repository_id, landing_page: true, row_id: row.id) }
      end

      # Only the repositories of the referenced rows are permission-checked (not every readable inventory).
      def readable_rows(user, team, row_ids)
        candidates = RepositoryRow.where(id: row_ids).includes(:repository).to_a
        repo_ids = candidates.map(&:repository_id).uniq
        allowed = Repository.readable_by_user(user, team).where(id: repo_ids).select { |repo| can_read_repository?(user, repo) }.map(&:id)
        candidates.select { |r| allowed.include?(r.repository_id) }.index_by(&:id)
      end
    end
  end
end
