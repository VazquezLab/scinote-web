# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'words'

module OpenbenchTaskLayout
  module ItemSearch
    # What one item is searched by. path: its category labels (group(s), option); words: every word of every searched field.
    Document = Struct.new(:id, :name, :code, :path, :name_words, :path_words, :label_words, :words, keyword_init: true) do
      # Normalising is the slow part of a search, so each process keeps the documents it built. An entry is reused only while
      # everything it was built from is unchanged, so it cannot be stale. It holds no permissions: callers choose the items.
      CACHE_MAX = 50_000
      @cache = {}
      @lock = Mutex.new

      def self.cached(id:, name:, code:, path:, texts:)
        source = [name, path, texts]
        found = @lock.synchronize { @cache[id] }
        return found.last if found && found.first == source

        document = build(id: id, name: name, code: code, path: path, texts: texts)
        @lock.synchronize do
          @cache.clear if @cache.size >= CACHE_MAX
          @cache[id] = [source, document]
        end
        document
      end

      def self.build(id:, name:, code:, path: [], texts: [])
        name_words = Words.tokens(Words.plain(name))
        label_words = path.map { |label| Words.tokens(label) }
        path_words = label_words.flatten(1)
        words = name_words + path_words + [code.to_s.downcase]
        texts.each { |text| words.concat(Words.tokens(Words.plain(text))) }
        new(id: id, name: name, code: code, path: path, name_words: name_words, path_words: path_words,
            label_words: label_words, words: words.uniq.map { |w| -w })
      end
    end

    Result = Struct.new(:main, :other, :approximate, :tiered, keyword_init: true)

    # Every query term must match a word of some field. If all the non-numeric terms are in an item's category path and one
    # whole label of that path is among them, the match is categorical: then those are the main list and the rest are "other".
    module Matcher
      module_function

      def search(documents, query)
        terms = Words.tokens(query.to_s).uniq
        return Result.new(main: by_name(documents), other: [], approximate: false, tiered: false) if terms.empty?

        fuzzy = false
        found = matching(documents, terms, fuzzy)
        if found.empty?
          found = matching(documents, terms, true)
          fuzzy = found.any?
        end
        words = terms.reject { |t| Words.number?(t) }
        categorical, rest = found.partition { |doc| categorical?(doc, words, fuzzy) }
        ranked = ->(list) { rank(list, query, terms, fuzzy) }
        return Result.new(main: ranked.(rest), other: [], approximate: fuzzy, tiered: false) if categorical.empty?

        Result.new(main: ranked.(categorical), other: ranked.(rest), approximate: fuzzy, tiered: true)
      end

      def matching(documents, terms, fuzzy)
        documents.select { |doc| terms.all? { |term| doc.words.any? { |w| Words.match?(term, w, fuzzy: fuzzy) } } }
      end

      def categorical?(doc, words, fuzzy)
        return false if words.empty? || doc.path_words.empty?
        return false unless words.all? { |t| doc.path_words.any? { |w| Words.match?(t, w, fuzzy: fuzzy) } }

        doc.label_words.any? do |label|
          label.any? && label.all? { |lw| words.any? { |t| Words.same?(t, lw) || (fuzzy && Words.match?(t, lw, fuzzy: true)) } }
        end
      end

      # exact name / ID > phrase in the name > all terms in the name > category match > anywhere
      def rank(documents, query, terms, fuzzy)
        phrase = Words.tokens(query.to_s)
        id = query.to_s.strip.downcase
        documents.sort_by do |doc|
          score = if doc.code.to_s.downcase == id || doc.name_words == phrase then 0
                  elsif phrase?(doc.name_words, phrase) then 1
                  elsif terms.all? { |t| doc.name_words.any? { |w| Words.match?(t, w, fuzzy: fuzzy) } } then 2
                  elsif terms.all? { |t| doc.path_words.any? { |w| Words.match?(t, w, fuzzy: fuzzy) } } then 3
                  else 4
                  end
          [score, doc.name.to_s.downcase, doc.id]
        end
      end

      def phrase?(words, phrase)
        words.each_cons(phrase.size).any? { |slice| slice.zip(phrase).all? { |a, b| Words.same?(a, b) } }
      end

      def by_name(documents) = documents.sort_by { |d| [d.name.to_s.downcase, d.id] }
    end
  end
end
