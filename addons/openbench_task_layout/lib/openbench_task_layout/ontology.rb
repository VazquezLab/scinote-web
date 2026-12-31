# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'digest'

module OpenbenchTaskLayout
  # Ontology-backed tissue / cell-type values (plan .trial/plans/ontology-menus/plan-v4.md, owner 2026-12-31).
  # A read-only copy of one pinned UBERON + CL release (uberon/composite-vertebrate-basic.obo) serves the menus (browse, search) and the
  # import; the values stay in SciNote's own list / checklist columns. Each option of an ontology-bound column carries its CURIE
  # (OptionTerm) - the stable key behind the simple label people see. Lab terms (fibroblast-like, tumor, other…) have none.
  module Ontology
    # The pinned release: the full composite (uberon/composite-vertebrate.obo, UBERON + CL). The "-basic" variant has the same terms and
    # is_a / part_of hierarchy but no synonyms, definitions, alt_ids or obsolete terms, which the synonym search, typo matching and old-ID
    # resolution need; only is_a and part_of are kept from the full file. The OBO never enters git (32 MB > make-prod's 5 MB limit):
    # deploy/bin/ontology.sh downloads it into $SCINOTE_ROOT/data/ontology, checks this sha256 and runs script/ontology_load.rb with the
    # file bound read-only at /ontology.
    RELEASE = {
      version: '2026-11-05',
      url: 'https://github.com/obophenotype/uberon/releases/download/v2026-11-05/composite-vertebrate.obo',
      sha256: 'ed04f8c6cd521efdb5f22aa19611cac5c569361b5a3a28498c95e013e7f1a6f5'
    }.freeze
    PREFIXES = %w(UBERON CL).freeze
    PART_OF = 'BFO:0000050'
    SCOPES = {
      'anatomy' => { prefix: 'UBERON', roots: ['UBERON:0001062'], relations: %w(is_a part_of) }, # anatomical entity
      'cell' => { prefix: 'CL', roots: ['CL:0000000'], relations: %w(is_a) }                     # cell
    }.freeze
    SEARCH_LIMIT = 50
    # UBERON:0002107, uberon_0002107, UBERON 2107, the OBO PURL; the digits are zero-padded to seven.
    ID_PATTERN = %r{(?:https?://purl\.obolibrary\.org/obo/)?\b(UBERON|CL)(?:[:_]|\s+)(\d{1,7})\b}i

    class ChecksumMismatch < StandardError; end

    module_function

    # ---- IDs ----------------------------------------------------------------------------------------------------------------------

    # The canonical CURIE for one typed ID, or nil. The whole text must be the ID.
    def normalize(text)
      m = text.to_s.strip.match(/\A#{ID_PATTERN.source}\z/i)
      m && "#{m[1].upcase}:#{m[2].rjust(7, '0')}"
    end

    # The first ID inside a longer text ("heart [UBERON:0000948]") and the text without it, e.g. ["UBERON:0000948", "heart"].
    def split(text)
      text = text.to_s
      m = text.match(ID_PATTERN)
      return [nil, text.squish] unless m

      rest = (m.pre_match + ' ' + m.post_match).gsub(/[\[\]()]/, ' ').squish
      ["#{m[1].upcase}:#{m[2].rjust(7, '0')}", rest]
    end

    # The live term for a CURIE: itself, its replacement when obsolete, or the term that lists it as alt_id. nil when unknown.
    def resolve(curie)
      return nil if curie.blank?

      # a live term; else an obsolete one's replacement; else the live term listing it as an alt_id (merged terms also leave an
      # obsolete stub with the old ID in the full release, so the alt_id lookup runs for obsolete hits too)
      term = OntologyTerm.find_by(curie: curie)
      return term if term && !term.obsolete

      replacement = term&.replaced_by.present? ? OntologyTerm.live.find_by(curie: term.replaced_by) : nil
      replacement || OntologyTerm.live.where('alt_ids @> ?::jsonb', [curie].to_json).first
    end

    def scope_of(column)
      SCOPES[column.respond_to?(:ontology) ? column.ontology&.dig('scope') : nil]
    end

    def in_scope?(term, scope) = term && scope && term.prefix == scope[:prefix]

    # ---- browse and search -------------------------------------------------------------------------------------------------------

    # Children of a node (or the scope's roots), one level: [{curie, label, relation, has_children, path}].
    def children(scope, node = nil)
      if node.blank?
        terms = OntologyTerm.live.where(curie: scope[:roots]).order(:label).to_a
        return terms.map { |t| entry(t, nil, scope, []) }
      end
      parent = OntologyTerm.find_by(curie: node)
      return [] unless in_scope?(parent, scope)

      edges = OntologyEdge.where(parent: node, relation: scope[:relations]).pluck(:child, :relation)
      terms = OntologyTerm.live.where(curie: edges.map(&:first), prefix: scope[:prefix]).index_by(&:curie)
      base = path_labels(parent, scope) + [parent.label]
      edges.filter_map { |child, relation| terms[child] && entry(terms[child], relation, scope, base) }
           .uniq { |e| e[:curie] }.sort_by { |e| e[:label].downcase }
    end

    # Terms matching a typed text: an ID resolves exactly; otherwise exact label, label prefix, synonym, contains, then similar labels.
    def search(scope, query, limit: SEARCH_LIMIT)
      q = query.to_s.squish
      return [] if q.empty?

      if (curie = normalize(q))
        term = resolve(curie)
        return in_scope?(term, scope) ? [entry(term, nil, scope, path_labels(term, scope))] : []
      end
      found = candidates(scope, q, limit)
      found.map { |t| entry(t, nil, scope, path_labels(t, scope)) }
    end

    def candidates(scope, q, limit)
      base = OntologyTerm.live.where(prefix: scope[:prefix])
      like = "%#{ActiveRecord::Base.sanitize_sql_like(q.downcase)}%"
      rows = base.where('LOWER(label) LIKE :l OR EXISTS (SELECT 1 FROM jsonb_array_elements_text(synonyms) s WHERE LOWER(s) LIKE :l)', l: like)
                 .limit(500).to_a
      if rows.size < limit && q.length >= 3
        sim = base.where('similarity(label, ?) > 0.3', q).order(Arel.sql(ActiveRecord::Base.sanitize_sql_array(['similarity(label, ?) DESC', q])))
                  .limit(limit).to_a
        rows |= sim
      end
      down = q.downcase
      rank = lambda do |t|
        label = t.label.downcase
        syn = t.synonyms.map(&:downcase)
        if label == down then 0
        elsif syn.include?(down) then 1
        elsif label.start_with?(down) then 2
        elsif syn.any? { |s| s.start_with?(down) } then 3
        elsif label.include?(down) then 4
        elsif syn.any? { |s| s.include?(down) } then 5
        else 6
        end
      end
      rows.sort_by { |t| [rank.call(t), t.label.length, t.label.downcase] }.first(limit)
    end

    def entry(term, relation, scope, path)
      has_children = OntologyEdge.where(parent: term.curie, relation: scope[:relations]).where('child LIKE ?', "#{scope[:prefix]}:%").exists?
      { curie: term.curie, label: term.label, relation: relation, has_children: has_children, path: path }
    end

    # Labels from the scope's root down to the term's parent along the first parent (is_a preferred), at most 12 levels.
    def path_labels(term, scope)
      labels = []
      seen = [term.curie]
      current = term.curie
      12.times do
        break if scope[:roots].include?(current)

        parents = OntologyEdge.where(child: current, relation: scope[:relations]).where('parent LIKE ?', "#{scope[:prefix]}:%")
                              .pluck(:parent, :relation)
        parent = parents.min_by { |p, rel| [rel == 'is_a' ? 0 : 1, p] }&.first
        break if parent.nil? || seen.include?(parent)

        seen << parent
        label = OntologyTerm.where(curie: parent).pick(:label)
        break unless label

        labels.unshift(label)
        current = parent
      end
      labels
    end

    # ---- name -> ID (import) -----------------------------------------------------------------------------------------------------

    # Resolve a name for a column: [term, how] with how in :label, :synonym, :similar, or [nil, :unknown] / [nil, :ambiguous, candidates].
    def match_name(scope, name)
      n = name.to_s.squish
      return [nil, :unknown] if n.empty?

      base = OntologyTerm.live.where(prefix: scope[:prefix])
      exact = base.where('LOWER(label) = ?', n.downcase).to_a
      return [exact.first, :label] if exact.size == 1
      return [nil, :ambiguous, exact] if exact.size > 1

      syn = base.where('EXISTS (SELECT 1 FROM jsonb_array_elements_text(synonyms) s WHERE LOWER(s) = ?)', n.downcase).to_a
      return [syn.first, :synonym] if syn.size == 1
      return [nil, :ambiguous, syn] if syn.size > 1
      return [nil, :unknown] if n.length < 4

      scored = base.where('similarity(label, ?) > 0.45', n)
                   .select(Arel.sql(ActiveRecord::Base.sanitize_sql_array(['obt_ontology_terms.*, similarity(label, ?) AS score', n])))
                   .order(Arel.sql('score DESC')).limit(3).to_a
      return [nil, :ambiguous, scored.first(2)] if scored.size > 1 && (scored[0].score - scored[1].score) < 0.1
      return [scored.first, :similar] if scored.any?

      near = near_misses(base, n)
      return [nil, :unknown] if near.empty?
      return [nil, :ambiguous, near.first(2).map(&:first)] if near.size > 1 && near[0][1] == near[1][1]

      [near.first.first, :similar]
    end

    # Short typos trigrams miss ("hart" -> heart): labels and synonyms within 1 edit (words up to 6 letters) or 2 edits (longer),
    # transpositions counting as one. [[term, distance]] sorted, one entry per term.
    def near_misses(base, name)
      down = name.downcase
      max = down.length <= 6 ? 1 : 2
      lengths = (down.length - max)..(down.length + max)
      found = {}
      base.where('char_length(label) BETWEEN ? AND ? OR jsonb_array_length(synonyms) > 0', lengths.first, lengths.last)
          .pluck(:curie, :label, :synonyms).each do |curie, label, synonyms|
        ([label] + synonyms).each do |text|
          t = text.downcase
          next unless lengths.cover?(t.length)

          d = edit_distance(down, t, max)
          found[curie] = d if d <= max && (found[curie].nil? || d < found[curie])
        end
      end
      terms = OntologyTerm.where(curie: found.keys).index_by(&:curie)
      found.sort_by { |curie, d| [d, curie] }.filter_map { |curie, d| terms[curie] && [terms[curie], d] }
    end

    # Optimal string alignment distance (Levenshtein + adjacent transposition), giving up early past `max`.
    def edit_distance(a, b, max)
      return max + 1 if (a.length - b.length).abs > max

      prev2 = nil
      prev = (0..b.length).to_a
      a.each_char.with_index(1) do |ca, i|
        cur = [i]
        b.each_char.with_index(1) do |cb, j|
          cost = ca == cb ? 0 : 1
          v = [prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost].min
          v = [v, prev2[j - 2] + 1].min if prev2 && i > 1 && j > 1 && ca == b[j - 2] && a[i - 2] == cb
          cur << v
        end
        return max + 1 if cur.min > max

        prev2 = prev
        prev = cur
      end
      prev.last
    end

    # ---- options of a bound column -----------------------------------------------------------------------------------------------

    def option_class(column) = column.repository_checklist_value? ? ::RepositoryChecklistItem : ::RepositoryListItem

    def option_cap(column)
      column.repository_checklist_value? ? Constants::REPOSITORY_CHECKLIST_ITEMS_PER_COLUMN : Constants::REPOSITORY_LIST_ITEMS_PER_COLUMN
    end

    # The option for a term in a column, created with its CURIE if missing: [option, created]. Raises ArgumentError when the column is
    # full or the term is not in the column's scope. Call inside a transaction holding the column lock.
    def option_for!(column, term, user)
      scope = scope_of(column)
      raise ArgumentError, 'this column is not linked to an ontology' unless scope
      raise ArgumentError, "#{term&.curie} is not a #{scope[:prefix]} term" unless in_scope?(term, scope)

      klass = option_class(column)
      mapped = OptionTerm.where(option_type: klass.name, curie: term.curie).pluck(:option_id)
      existing = klass.find_by(repository_column_id: column.id, id: mapped)
      return [existing, false] if existing

      options = klass.where(repository_column_id: column.id).to_a
      same = options.detect { |o| o.data.to_s.squish.casecmp?(term.label) }
      if same && !OptionTerm.exists?(option_type: klass.name, option_id: same.id)
        OptionTerm.create!(option_type: klass.name, option_id: same.id, curie: term.curie) # an unmapped option with that label: adopt it
        return [same, false]
      end
      raise ArgumentError, 'this column has the maximum number of options' if options.size >= option_cap(column)

      label = same ? "#{term.label} (#{term.curie})" : term.label # a label never maps to two IDs
      option = klass.create!(repository_column: column, data: label, created_by: user, last_modified_by: user)
      OptionTerm.create!(option_type: klass.name, option_id: option.id, curie: term.curie)
      [option, true]
    end

    # ---- loading a release -------------------------------------------------------------------------------------------------------

    # Parse an OBO file: yields one hash per [Term] stanza (id, name, def, synonyms, alt_ids, is_a, part_of, obsolete, replaced_by).
    def parse(io)
      return enum_for(:parse, io) unless block_given?

      term = nil
      flush = -> { yield term if term && term[:id] }
      io.each_line do |raw|
        line = raw.chomp
        if line.start_with?('[')
          flush.call
          term = line == '[Term]' ? { synonyms: [], alt_ids: [], is_a: [], part_of: [] } : nil
          next
        end
        next unless term

        key, value = line.split(': ', 2)
        next if value.nil?

        value = value.sub(/\s+!\s.*\z/, '') unless key == 'def' || key == 'synonym' || key == 'name'
        case key
        when 'id' then term[:id] = value.strip
        when 'name' then term[:name] = value.strip
        when 'def' then term[:def] = value[/\A"((?:[^"\\]|\\.)*)"/, 1]
        when 'synonym'
          m = value.match(/\A"((?:[^"\\]|\\.)*)"\s+(EXACT|RELATED|NARROW|BROAD)/)
          term[:synonyms] << m[1].gsub('\\"', '"') if m && %w(EXACT RELATED).include?(m[2])
        when 'alt_id' then term[:alt_ids] << value.strip
        when 'is_a' then term[:is_a] << value.split(/\s/).first
        when 'relationship'
          rel, target = value.split(/\s+/)
          term[:part_of] << target if rel == PART_OF || rel == 'part_of'
        when 'is_obsolete' then term[:obsolete] = value.strip == 'true'
        when 'replaced_by' then term[:replaced_by] = value.strip
        end
      end
      flush.call
    end

    # Load an OBO release: checksum checked, UBERON + CL kept, swapped in one transaction (the old release stays until it succeeds),
    # option labels refreshed. Returns the stats hash.
    def load!(path, sha256: RELEASE[:sha256], source_url: RELEASE[:url], version: nil)
      digest = Digest::SHA256.file(path).hexdigest
      raise ChecksumMismatch, "sha256 #{digest} does not match the pinned #{sha256}" unless digest == sha256

      started = Time.current
      version ||= File.foreach(path).first(20).join[/owl:versionInfo "([^"]+)"/, 1] || RELEASE[:version]
      terms = []
      File.open(path) { |io| parse(io) { |t| terms << t if PREFIXES.include?(t[:id].split(':').first) } }
      kept = terms.to_set { |t| t[:id] }
      live = terms.reject { |t| t[:obsolete] }.to_set { |t| t[:id] }
      edges = terms.reject { |t| t[:obsolete] }.flat_map do |t|
        t[:is_a].select { |p| live.include?(p) }.map { |p| { child: t[:id], parent: p, relation: 'is_a' } } +
          t[:part_of].select { |p| live.include?(p) }.map { |p| { child: t[:id], parent: p, relation: 'part_of' } }
      end.uniq
      stats = nil
      ActiveRecord::Base.transaction do
        release = OntologyRelease.create!(source_url: source_url, version: version, sha256: digest, terms_count: kept.size,
                                          edges_count: edges.size, current: false)
        OntologyEdge.delete_all
        OntologyTerm.delete_all
        terms.each_slice(2000) do |slice|
          OntologyTerm.insert_all!(slice.map do |t|
            { curie: t[:id], prefix: t[:id].split(':').first, label: (t[:name].presence || t[:id]), definition: t[:def],
              synonyms: t[:synonyms].uniq, alt_ids: t[:alt_ids].uniq, obsolete: t[:obsolete] ? true : false,
              replaced_by: t[:replaced_by], release_id: release.id }
          end)
        end
        edges.each_slice(5000) { |slice| OntologyEdge.insert_all!(slice) }
        OntologyRelease.where.not(id: release.id).update_all(current: false)
        release.update!(current: true)
        refreshed = refresh_labels!
        stats = { version: version, terms: kept.size, live: live.size, obsolete: kept.size - live.size, edges: edges.size,
                  uberon: terms.count { |t| t[:id].start_with?('UBERON:') }, cl: terms.count { |t| t[:id].start_with?('CL:') },
                  labels_refreshed: refreshed, seconds: (Time.current - started).round(1) }
      end
      stats
    end

    # Labels of mapped options follow their term (a new release may rename a term); the column's tree is rewritten in the same
    # transaction. Renames go through a temporary label so two options never collide mid-way. Obsolete terms are not touched (the weekly
    # check lists them). Returns the number of options renamed.
    def refresh_labels!
      renamed = 0
      OptionTerm.find_each.group_by(&:option_type).each do |type, rows|
        klass = type.constantize
        options = klass.where(id: rows.map(&:option_id)).includes(:repository_column).index_by(&:id)
        terms = OntologyTerm.live.where(curie: rows.map(&:curie)).index_by(&:curie)
        rows.group_by { |r| options[r.option_id]&.repository_column_id }.each do |column_id, column_rows|
          next unless column_id

          changes = column_rows.filter_map do |r|
            option = options[r.option_id]
            term = terms[r.curie]
            next unless option && term

            [option, term.label] if option.data != term.label # a qualified label is re-checked: the clash may be gone
          end
          next if changes.empty?

          column = ::RepositoryColumn.lock.find(column_id)
          curie_of = column_rows.to_h { |r| [r.option_id, r.curie] }
          old_labels = changes.to_h { |option, _| [option.id, option.data] }
          mapping = {}
          changes.each { |option, _| option.update_columns(data: "__obt_rename_#{option.id}") } # pass 1: out of the way
          changes.each do |option, wanted|                                                     # pass 2: final labels
            taken = klass.where(repository_column_id: column_id, data: wanted).where.not(id: option.id).exists?
            wanted = "#{wanted.sub(/ \([A-Z]+:\d+\)\z/, '')} (#{curie_of[option.id]})" if taken
            option.update_columns(data: wanted)
            next if wanted == old_labels[option.id] # still qualified for the same reason: unchanged

            mapping[old_labels[option.id]] = wanted
            renamed += 1
          end
          rewrite_tree!(column, mapping)
        end
      end
      renamed
    end

    def rewrite_tree!(column, mapping)
      return if column.tree.blank? || mapping.empty?

      walk = lambda do |groups|
        Array(groups).map do |g|
          g.merge('items' => Array(g['items']).map { |label| mapping.fetch(label, label) }).tap do |h|
            h['groups'] = walk.call(g['groups']) if g['groups']
          end
        end
      end
      metadata = column.read_attribute(:metadata).to_h
      metadata['tree'] = walk.call(column.tree)
      column.update_columns(metadata: metadata)
    end

    # Options of ontology-bound columns whose term became obsolete (or vanished): for the weekly check.
    def obsolete_options
      OptionTerm.find_each.filter_map do |row|
        term = OntologyTerm.find_by(curie: row.curie)
        next if term && !term.obsolete

        option = row.option_type.constantize.find_by(id: row.option_id)
        next unless option

        { column: option.repository_column, option: option, curie: row.curie, replaced_by: term&.replaced_by }
      end
    end

    # ---- hooks ---------------------------------------------------------------------------------------------------------------------

    # Copies (inventory copy, task snapshots) keep the CURIE of each option; a deleted option drops its row.
    module OptionCopy
      attr_accessor :obt_source_option_id

      def deep_dup
        super.tap { |copy| copy.obt_source_option_id = id }
      end
    end

    def install!
      [::RepositoryListItem, ::RepositoryChecklistItem].each do |klass|
        next if klass.instance_variable_get(:@obt_ontology)

        klass.instance_variable_set(:@obt_ontology, true)
        klass.prepend(OptionCopy)
        klass.after_create do
          source = obt_source_option_id && OptionTerm.find_by(option_type: self.class.name, option_id: obt_source_option_id)
          OptionTerm.create!(option_type: self.class.name, option_id: id, curie: source.curie) if source
        end
        klass.after_destroy { OptionTerm.where(option_type: self.class.name, option_id: id).delete_all }
      end
    end
  end
end
