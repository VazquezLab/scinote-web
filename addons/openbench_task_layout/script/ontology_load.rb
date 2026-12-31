# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Loads the pinned UBERON + CL release into the add-on's ontology tables (ontology.rb). Run by deploy/bin/ontology.sh, or on dev:
#   .trial/bin/app.sh bin/rails runner addons/openbench_task_layout/script/ontology_load.rb .trial/data/ontology/composite-vertebrate.obo
# Refuses a file whose sha256 is not the pinned one. Prints the release statistics.
ActiveRecord::Base.logger = nil
require_relative '../lib/openbench_task_layout/ontology'

path = ARGV.first.to_s
abort "usage: ontology_load.rb <composite-vertebrate.obo>" unless File.file?(path)
begin
  stats = OpenbenchTaskLayout::Ontology.load!(path)
  puts "ONTOLOGY LOADED #{stats.map { |k, v| "#{k}=#{v}" }.join(' ')}"
rescue OpenbenchTaskLayout::Ontology::ChecksumMismatch => e
  warn "ONTOLOGY REFUSED: #{e.message}"
  exit 30
end
