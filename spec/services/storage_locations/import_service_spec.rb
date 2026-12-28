# frozen_string_literal: true

require 'rails_helper'

describe StorageLocations::ImportService do
  let(:user) { create :user }
  let(:team) { create :team, created_by: user }
  let(:repository) { create :repository, team: team, created_by: user }
  let(:first) { create :repository_row, repository: repository, created_by: user }
  let(:second) { create :repository_row, repository: repository, created_by: user }
  let(:box) do
    StorageLocation.create!(name: 'Box', container: true, team: team, created_by: user,
                            metadata: { display_type: 'grid', dimensions: [3, 3] })
  end

  def place(row, position)
    StorageLocationRepositoryRow.create!(repository_row: row, storage_location: box, created_by: user,
                                         metadata: { position: position })
  end

  def import(lines)
    file = Tempfile.new(['box', '.csv'])
    file.write((['Box position,Item ID'] + lines).join("\n"))
    file.close
    described_class.new(box, file, user).import_items
  ensure
    file&.unlink
  end

  it 'keeps the placements a manifest lists unchanged' do
    kept = [place(first, [1, 1]), place(second, [2, 3])]

    result = import(["A1,IT#{first.id}", "B3,IT#{second.id}"])

    expect(result).to include(status: :ok, assigned_count: 0, unassigned_count: 0)
    expect(box.storage_location_repository_rows.pluck(:id)).to match_array(kept.map(&:id))
  end

  it 'reads a zero-padded id and a formatted number as the same item' do
    kept = [place(first, [1, 1]), place(second, [2, 3])]

    result = import(["A1,IT0#{first.id}", "B3, #{second.id}.0 "])

    expect(result).to include(status: :ok, assigned_count: 0, unassigned_count: 0)
    expect(box.storage_location_repository_rows.pluck(:id)).to match_array(kept.map(&:id))
  end

  it 'reads an id typed as a number in an xlsx cell' do
    kept = place(first, [1, 1])
    file = Tempfile.new(['box', '.xlsx'])
    Axlsx::Package.new.tap do |package|
      package.workbook.add_worksheet { |sheet| sheet.add_row(['Box position', 'Item ID']) && sheet.add_row(['A1', first.id]) }
      package.serialize(file.path)
    end

    result = described_class.new(box, file, user).import_items

    expect(result).to include(status: :ok, assigned_count: 0, unassigned_count: 0)
    expect(box.storage_location_repository_rows.pluck(:id)).to eq([kept.id])
  ensure
    file&.unlink
  end

  it 'refuses an id that only starts like a real one and leaves the box as it was' do
    kept = place(first, [1, 1])

    result = import(["A1,IT#{first.id}", "B2,#{second.id}x"])

    expect(result[:status]).to eq(:error)
    expect(box.storage_location_repository_rows.pluck(:id)).to eq([kept.id])
  end

  it 'discards what the manifest leaves out and adds what it brings' do
    stays = place(first, [1, 1])
    leaves = place(second, [2, 3])

    result = import(["A1,IT#{first.id}", "C2,IT#{second.id}"])

    expect(result).to include(status: :ok, assigned_count: 1, unassigned_count: 1)
    expect(StorageLocationRepositoryRow.find(stays.id)).to be_present
    expect(StorageLocationRepositoryRow.unscoped.find(leaves.id)).to be_discarded
    expect(box.storage_location_repository_rows.where(repository_row: second).pluck(:metadata)).to eq([{ 'position' => [3, 2] }])
  end

  # found by the 2026-12 whole-area review: these crashed the import (500) instead of answering an error
  it 'answers an error for an empty file' do
    file = Tempfile.new(['box', '.csv']); file.close
    result = described_class.new(box, file, user).import_items
    expect(result[:status]).to eq(:error)
  ensure
    file&.unlink
  end

  it 'answers an error for an item without a box position' do
    result = import([",IT#{first.id}"])
    expect(result[:status]).to eq(:error)
    expect(box.storage_location_repository_rows.count).to eq(0)
  end

  it 'answers an error for an item id beyond the database range (a pasted barcode)' do
    place(first, [1, 1])
    result = import(['A1,123456789012345678901234567890'])
    expect(result[:status]).to eq(:error)
    expect(box.storage_location_repository_rows.pluck(:repository_row_id)).to eq([first.id])
  end

  it 'refuses a slot outside the box grid' do
    placement = StorageLocationRepositoryRow.new(repository_row: first, storage_location: box, created_by: user, metadata: { position: [4, 1] })
    expect(placement).not_to be_valid
  end

  # review finding S1: a mistyped or stale id must not place an archived item, or one from an inventory the user cannot read
  it 'refuses an archived item and leaves the box as it was' do
    kept = place(first, [1, 1])
    second.archive!(user)

    result = import(["A1,IT#{first.id}", "B3,IT#{second.id}"])

    expect(result).to include(status: :error)
    expect(box.storage_location_repository_rows.pluck(:id)).to eq([kept.id])
  end

  it 'refuses an item from an inventory the user cannot read' do
    stranger = create :user
    hidden = create :repository, team: team, created_by: stranger
    hidden.user_assignments.where(user: user).delete_all
    secret = create :repository_row, repository: hidden, created_by: stranger
    kept = place(first, [1, 1])
    expect(Repository.readable_by_user(user, team)).not_to include(hidden)

    result = import(["A1,IT#{first.id}", "B3,IT#{secret.id}"])

    expect(result).to include(status: :error)
    expect(box.storage_location_repository_rows.pluck(:id)).to eq([kept.id])
  end
end
