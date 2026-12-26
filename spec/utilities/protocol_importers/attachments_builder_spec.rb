# frozen_string_literal: true

require 'rails_helper'

RSpec.describe ProtocolImporters::AttachmentsBuilder do
  let(:step) do
    JSON.parse(file_fixture('protocol_importers/step_with_attachments.json').read).to_h.with_indifferent_access
  end
  let(:generate_json_files_from_step) { described_class.generate_json(step) }

  # Fork (addons/openbench_task_layout, ProtocolsIo::NoDownloads): the URLs come from the browser, so the server never opens them
  describe 'self.generate' do
    before { stub_request(:any, //) }

    it 'returns no assets for a step with attachments' do
      expect(step[:attachments].size).to eq 2
      expect(described_class.generate(step)).to eq []
    end

    it 'makes no request to the attachment URLs' do
      described_class.generate(step)
      expect(a_request(:any, //)).not_to have_been_made
    end
  end

  describe 'self.generate_json' do
    it 'returns JSON with 2 items (files)' do
      expect(generate_json_files_from_step.size).to be == 2
    end

    it 'returns JSON item with name and url' do
      expect(generate_json_files_from_step.first.keys).to contain_exactly(:name, :url)
    end
  end
end
