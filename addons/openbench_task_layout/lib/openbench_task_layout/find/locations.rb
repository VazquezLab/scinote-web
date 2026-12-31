# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  module ItemSearch
    # The storage locations and boxes the user may read, as a tree held in memory (one query). Readability is decided per root,
    # as SciNote's can_read_storage_location? does; a child of a deleted location is not readable.
    class Locations
      Node = Struct.new(:id, :parent_id, :name, :team_id, :container, keyword_init: true)

      COLOURS = %w(red orange yellow green blue purple pink white black grey).freeze
      COLOUR_PREFIX = /\A\s*\[\s*(#{(COLOURS + ['gray']).join('|')})\s*\]/i

      # "[red] Drawer III.I" -> "red"
      def self.name_colour(name)
        found = name.to_s[COLOUR_PREFIX, 1]&.downcase
        found == 'gray' ? 'grey' : found
      end

      # readable: ->(root_storage_location) { can_read_storage_location?(root) }
      def initialize(team, readable, enabled: ::StorageLocation.storage_locations_enabled?)
        @enabled = enabled ? true : false
        @nodes = {}
        return unless @enabled

        all = ::StorageLocation.pluck(:id, :parent_id, :name, :team_id, :container)
                               .to_h { |v| [v[0], Node.new(id: v[0], parent_id: v[1], name: v[2], team_id: v[3], container: v[4])] }
        shared = ::StorageLocation.shared_with_team(team).pluck(:id).to_set
        allowed = {}
        all.each_value do |node|
          chain = chain_of(all, node)
          next unless chain

          root = chain.first
          next unless root.team_id == team.id || shared.include?(root.id)

          allowed[root.id] = readable.call(::StorageLocation.find(root.id)) unless allowed.key?(root.id)
          @nodes[node.id] = node if allowed[root.id]
        end
      end

      def enabled? = @enabled
      def readable?(id) = @nodes.key?(id)
      def node(id) = @nodes[id]
      def ids = @nodes.keys

      # root first, the location itself last
      def chain(id)
        node = @nodes[id]
        node ? chain_of(@nodes, node) || [] : []
      end

      def path(id) = chain(id).map(&:name).join(' > ')

      def subtree(id)
        return Set.new unless readable?(id)

        children = @nodes.values.group_by(&:parent_id)
        found = Set.new
        queue = [id]
        while (current = queue.shift)
          next unless found.add?(current)

          queue.concat(children.fetch(current, []).map(&:id))
        end
        found
      end

      # [[indented label, id]] in tree order, for a select box
      def options
        children = @nodes.values.group_by { |n| @nodes.key?(n.parent_id) ? n.parent_id : nil }
        walk = lambda do |parent, depth|
          children.fetch(parent, []).sort_by { |n| [n.name.to_s.downcase, n.id] }
                  .flat_map { |n| [["#{'-- ' * depth}#{n.name}", n.id]] + walk.(n.id, depth + 1) }
        end
        walk.(nil, 0)
      end

      private

      # nil if an ancestor is missing (deleted) or the chain loops
      def chain_of(nodes, node)
        out = [node]
        seen = Set[node.id]
        while (parent_id = out.first.parent_id)
          parent = nodes[parent_id]
          return nil unless parent && seen.add?(parent_id)

          out.unshift(parent)
        end
        out
      end
    end
  end
end
