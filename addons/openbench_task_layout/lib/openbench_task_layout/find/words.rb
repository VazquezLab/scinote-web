# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require 'yaml'

module OpenbenchTaskLayout
  module ItemSearch
    # The ONE normaliser and word comparison of the item search, applied to the query and to every searched field.
    # No stemming: two words are the same if equal or differing only by a plural ending (+s, +es, y <-> ies).
    module Words
      SYNONYMS = File.expand_path('../../../config/find_synonyms.yml', __dir__)
      # "96well" -> "96 well", "50ml" -> "50 ml" (only before these words and units; "HEK293T" stays one word)
      NUMBER_UNIT = /(?<=\d)(wells?|ml|ul|mm|cm|um|mg|ug|kg)(?![\p{L}])/
      ANNOTATION = /\[[#@][^\[\]]*~[^\[\]]*\]/

      module_function

      # Stored text (HTML, smart-annotation tokens) -> plain text.
      def plain(text)
        string = text.to_s.gsub(ANNOTATION, ' ')
        return string unless string.include?('<') || string.include?('&')

        Nokogiri::HTML::DocumentFragment.parse(string.gsub(/<[^>]*>/, ' \0 ')).text
      end

      def split(string)
        text = string.to_s
        text = text.scrub(' ').unicode_normalize(:nfkd).gsub(/\p{Mn}/, '') unless text.ascii_only?
        text = text.downcase
        text = text.tr('μ', 'u') unless text.ascii_only? # micro sign (NFKD turns it into the Greek mu)
        text = text.gsub(NUMBER_UNIT, ' \1') if text.match?(/\d/)
        text.scan(/[\p{L}\p{N}]+/)
      end

      def same?(one, other)
        return true if one == other

        short, long = one.length <= other.length ? [one, other] : [other, one]
        return long == "#{short}s" || long == "#{short}es" if long.start_with?(short)

        short.end_with?('y') && long == "#{short[0...-1]}ies"
      end

      # [[phrase words, replacement words]], longest phrases first; indexed by nothing: the list is short.
      def rules
        @rules ||= YAML.safe_load_file(SYNONYMS).flat_map do |canonical, phrases|
          phrases.map { |phrase| [split(phrase).freeze, split(canonical).freeze] }
        end.sort_by { |phrase, _| -phrase.size }.freeze
      end

      def rewrite(words)
        list = rules
        return words unless words.any? { |w| list.any? { |phrase, _| same?(phrase.first, w) } }

        out = []
        i = 0
        while i < words.size
          phrase, replacement = list.find do |ph, _|
            i + ph.size <= words.size && ph.each_with_index.all? { |w, j| same?(w, words[i + j]) }
          end
          if phrase
            out.concat(replacement)
            i += phrase.size
          else
            out << words[i]
            i += 1
          end
        end
        out
      end

      def tokens(string) = rewrite(split(string))

      def number?(word) = word.match?(/\A\p{N}+\z/)

      # Does the query term match this word of a field? Prefix only for terms of 4+ letters; numbers exact.
      def match?(term, word, fuzzy: false)
        return term == word if number?(term)
        return true if same?(term, word)
        return true if term.length >= 4 && term.count('0-9') <= term.length - 4 && word.start_with?(term)

        fuzzy && term.length >= 3 && word.length >= 4 && !number?(word) && one_edit?(term, word)
      end

      # One insertion, deletion, substitution or swap of neighbours.
      def one_edit?(one, other)
        a, b = one.length <= other.length ? [one, other] : [other, one]
        return false if b.length - a.length > 1

        i = 0
        i += 1 while i < a.length && a[i] == b[i]
        return a[i..] == b[(i + 1)..] if b.length > a.length

        a[(i + 1)..] == b[(i + 1)..] || (a[i] == b[i + 1] && a[i + 1] == b[i] && a[(i + 2)..] == b[(i + 2)..])
      end
    end
  end
end
