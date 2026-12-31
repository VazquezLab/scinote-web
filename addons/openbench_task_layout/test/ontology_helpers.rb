# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Shared by the ontology_*_check.rb guards: loads the synthetic fixture (fixtures/ontology_mini.obo) into the guards database copy and,
# at the end, puts the pinned release back when its file is on this machine (.trial/data/ontology), so later checks see the usual data.
load File.expand_path('inventory_helpers.rb', __dir__)

O = OpenbenchTaskLayout::Ontology
OT = OpenbenchTaskLayout::OptionTerm
FIXTURE = File.expand_path('fixtures/ontology_mini.obo', __dir__)
REAL_OBO = Rails.root.join('.trial/data/ontology', File.basename(O::RELEASE[:url])).to_s

def load_fixture!(path = FIXTURE)
  O.load!(path, sha256: Digest::SHA256.file(path).hexdigest, source_url: 'file://fixture', version: nil)
end

# A fixture variant written to a temp file (for release-update checks).
def fixture_variant(dir)
  text = File.read(FIXTURE)
  text = yield(text)
  path = File.join(dir, "variant-#{SecureRandom.hex(3)}.obo")
  File.write(path, text)
  path
end

def restore_release!
  return puts('  (pinned release file not on this machine: the guards copy keeps the fixture)') unless File.file?(REAL_OBO)

  stats = O.load!(REAL_OBO)
  puts "  pinned release restored: #{stats.slice(:terms, :edges, :seconds)}"
end

def bound_col(inv, scope, options = [], type: 'RepositoryListValue', **meta)
  c = RepositoryColumn.new(repository: inv.repo, name: uniq(scope == 'cell' ? 'Cell type' : 'Tissue'), data_type: type, created_by: U,
                           metadata: { delimiter: type == 'RepositoryChecklistValue' ? 'semicolon' : 'auto' }.merge(meta).merge(ontology: { scope: scope }))
  assoc = type == 'RepositoryChecklistValue' ? c.repository_checklist_items : c.repository_list_items
  options.each { |o| assoc.build(data: o, created_by: U, last_modified_by: U) }
  c.save!
  c
end

def map!(option, curie) = OT.create!(option_type: option.class.name, option_id: option.id, curie: curie)
def curie_of(option) = OT.find_by(option_type: option.class.name, option_id: option.id)&.curie
def items_of(column) = column.repository_checklist_value? ? column.repository_checklist_items.reload : column.repository_list_items.reload
