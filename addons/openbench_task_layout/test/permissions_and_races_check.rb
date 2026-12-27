# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Permission matrix of the add-on's inventory endpoints and the core item actions it wraps, plus the races not covered elsewhere
# (bug-test plan v2, Tier 1). Lab rule: everyone in the team works in what is shared with the team; so the refusals that matter are
# for people outside the team, read-only shares and archived inventories. Notes / mentions / sync authorization: mention_contract_check.rb.
# Run only through .trial/bin/guards.sh (disposable copy). Any failed assertion => exit 1.
load File.expand_path('inventory_helpers.rb', __dir__)

OK = %w(200 201 204).freeze
def ok?(res) = OK.include?(res.code)
def denied?(res) = %w(302 401 403 404).include?(res.code) || (res.code == '422' && json(res)['obt_message'].present?)
def sign(user) = Client.new.sign_in(user.email, PASSWORD)
def b62(row) = row.id.base62_encode

member_u = member('QA Member')
other_team = Team.create!(name: uniq('Other team'), created_by: U)
outsider_u = User.create!(full_name: uniq('QA Outsider'), initials: 'QO', email: "qa-o-#{SecureRandom.hex(5)}@example.org", password: PASSWORD,
                          confirmed_at: Time.current, current_team_id: other_team.id)
UserAssignment.create!(assignable: other_team, user: outsider_u, user_role: UserRole.find_predefined_owner_role, assigned: :manually, assigned_by: U)
readonly_u = member('QA Read-only')
MEMBER, OUTSIDER, READONLY = sign(member_u), sign(outsider_u), sign(readonly_u)

shared = inventory                                       # open to the whole team as User (the lab's rule)
list_column(shared, 'In use since', 'RepositoryDateValue')
s_item = item(shared, 5)
private_repo = Repository.create!(name: uniq('Private inventory'), team: TEAM, created_by: U)   # no team share: read-only for one person
UserAssignment.create!(assignable: private_repo, user: readonly_u, user_role: UserRole.find_predefined_viewer_role, assigned: :manually, assigned_by: U)
p_col = RepositoryColumn.create!(repository: private_repo, name: 'Stock', data_type: 'RepositoryStockValue', created_by: U, metadata: { decimals: '0' })
p_unit = RepositoryStockUnitItem.create!(repository_column: p_col, data: 'vial', created_by: U, last_modified_by: U)
RepositoryColumn.create!(repository: private_repo, name: 'In use since', data_type: 'RepositoryDateValue', created_by: U)
p_item = RepositoryRow.create!(repository: private_repo, name: uniq('Private item'), created_by: U, last_modified_by: U)
RepositoryStockValue.create!(amount: 3, repository_stock_unit_item: p_unit, created_by: U, last_modified_by: U, repository_cell_attributes: { repository_row: p_item, repository_column: p_col })

# ---- expected outcomes (written first): actor => :ok / :denied, per action
MATRIX = {
  'read: item panel (where used)'  => { admin: :ok, member: :ok, outsider: :denied, readonly: :ok },
  'read: in-use card'              => { admin: :ok, member: :ok, outsider: :denied, readonly: :ok },
  'read: recall report'            => { admin: :ok, member: :ok, outsider: :denied, readonly: :ok },
  'write: Monitor stock switch'    => { admin: :ok, member: :ok, outsider: :denied, readonly: :ok },   # README: anyone in the team may change it
  'write: mark in use'             => { admin: :ok, member: :ok, outsider: :denied, readonly: :denied },
  'write: new item (core)'         => { admin: :ok, member: :ok, outsider: :denied, readonly: :denied },
  'write: duplicate (core)'        => { admin: :ok, member: :ok, outsider: :denied, readonly: :denied },
}.freeze
CLIENTS = { admin: WEB, member: MEMBER, outsider: OUTSIDER, readonly: READONLY }.freeze
# the read-only person is tested on the private inventory (their only access), the others on the shared one
target = ->(actor) { actor == :readonly ? [private_repo, p_item] : [shared.repo, s_item] }
ACTIONS = {
  'read: item panel (where used)' => ->(c, _repo, row) { c.call(:get, "/obt/items/#{row.id}/where_used") },
  'read: in-use card'             => ->(c, _repo, row) { c.call(:get, "/obt/items/#{row.id}/in_use") },
  'read: recall report'           => ->(c, _repo, row) { c.call(:get, "/obt/items/#{row.id}/recall", form: true) },   # an HTML page (as JSON: 500, see section 4)
  'write: Monitor stock switch'   => ->(c, _repo, row) { c.call(:patch, "/obt/items/#{row.id}/monitoring", { monitored: true }) },
  'write: mark in use'            => lambda { |c, _repo, row|
    r = c.call(:post, "/obt/items/#{row.id}/in_use", { act: 'mark' })
    RepositoryCell.joins(:repository_column).where(repository_row_id: row.id, repository_columns: { name: 'In use since' }).destroy_all if ok?(r)   # next actor starts unmarked
    r
  },
  'write: new item (core)'        => ->(c, repo, _row) { c.call(:post, "/repositories/#{repo.id}/repository_rows", { repository_row: { name: uniq('Matrix item') } }) },
  'write: duplicate (core)'       => ->(c, repo, row) { c.call(:post, "/repositories/#{repo.id}/copy_records", { selected_rows: [row.id] }) },
}.freeze

section '1. Permission matrix' do
  MATRIX.each do |action, expected|
    expected.each do |actor, want|
      repo, row = target.(actor)
      before = RepositoryRow.where(repository_id: repo.id).count
      res = ACTIONS.fetch(action).call(CLIENTS.fetch(actor), repo, row)
      got = ok?(res) ? :ok : (denied?(res) ? :denied : :unexpected)
      grew = RepositoryRow.where(repository_id: repo.id).count > before
      check "#{action} / #{actor}: #{want}", got == want && (want == :ok || !grew), [res.code, res.body.to_s[0, 120], ("rows added" if grew && want == :denied)].compact
    end
  end
  # the read-only person's other writes on the private inventory
  res = READONLY.call(:post, "/repositories/#{private_repo.id}/archive_records", { selected_rows: [p_item.id] })
  check 'read-only: archive refused, item not archived', !ok?(res) && !RepositoryRow.find(p_item.id).archived, res.code
  res = READONLY.call(:post, "/repositories/#{private_repo.id}/delete_records", { selected_rows: [p_item.id] })
  check 'read-only: delete refused, item still there', !ok?(res) && RepositoryRow.exists?(p_item.id), res.code
  # someone outside the team cannot even learn the item exists through the add-on's lookups
  res = OUTSIDER.call(:get, "/obt/vials?id=#{s_item.id}")
  check 'outsider: vials lookup refused', denied?(res), res.code
end

section '2. Archived inventory: writes refused' do
  arch = inventory
  list_column(arch, 'In use since', 'RepositoryDateValue')
  row = item(arch, 4)
  Repository.find(arch.repo.id).update_columns(archived: true, archived_on: Time.current, archived_by_id: U.id)
  res = WEB.call(:post, "/obt/items/#{row.id}/in_use", { act: 'mark' })
  check 'mark in use on an archived inventory: refused', !ok?(res), [res.code, res.body.to_s[0, 120]]
  tsk = task; assign(tsk, row)
  res = WEB.call(:post, "/obt/tasks/#{tsk.id}/uses", { uuid: SecureRandom.uuid, item: b62(row), amount: '1', outside: 1 })
  check 'record a use from an archived inventory: refused, stock unchanged', !ok?(res) && amount(row) == 4, [res.code, amount(row)]
  res = WEB.call(:post, "/repositories/#{arch.repo.id}/repository_rows", { repository_row: { name: uniq('Into archived') } })
  check 'new item in an archived inventory: refused', !ok?(res), res.code
end

section '3. Races not covered elsewhere' do
  # two people with the same name duplicate at the same instant in an inventory with an Owner column: one Owner option, both copies owned
  inv = inventory; owner_col = list_column(inv, 'Owner')
  twin_name = uniq('QA Same Name')
  a = member(twin_name, exact: true); b = member(twin_name, exact: true)
  ca, cb = sign(a), sign(b)
  ra, rb = item(inv, 1, name: uniq('Race src A')), item(inv, 1, name: uniq('Race src B'))
  res = pair(-> { ca.call(:post, "/repositories/#{inv.repo.id}/copy_records", { selected_rows: [ra.id] }) },
             -> { cb.call(:post, "/repositories/#{inv.repo.id}/copy_records", { selected_rows: [rb.id] }) })
  check 'both duplicates answered', res.all? { |r| r.respond_to?(:code) && r.code == '200' }, res.map { |r| r.respond_to?(:code) ? r.code : r.class }
  opts = RepositoryListItem.where(repository_column_id: owner_col.id).pluck(:data)
  check 'one Owner option for the shared name', opts.count(twin_name) == 1, opts
  copies = RepositoryRow.where(repository_id: inv.repo.id).where('name LIKE ?', '% (1)')
  owned = copies.map { |r| RepositoryCell.find_by(repository_row_id: r.id, repository_column_id: owner_col.id)&.value&.repository_list_item&.data }
  check 'both copies have the shared name as Owner', copies.size == 2 && owned.all?(twin_name), owned

  # an item archived while someone's record-use form is open: the save is refused and nothing changes
  inv2 = inventory; row = item(inv2, 3); tsk = task; assign(tsk, row)
  form = json(WEB.call(:get, "/obt/tasks/#{tsk.id}/uses/form?item=#{b62(row)}"))
  check 'form opened', form.present?, form.to_s[0, 120]
  RepositoryRow.find(row.id).update!(archived: true, archived_on: Time.current, archived_by: U)
  res = WEB.call(:post, "/obt/tasks/#{tsk.id}/uses", { uuid: SecureRandom.uuid, item: b62(row), amount: '1', outside: 1 })
  check 'use saved after the item was archived: refused, stock unchanged', !ok?(res) && amount(row) == 3, [res.code, amount(row), res.body.to_s[0, 120]]
end

section '4. Wrong format' do
  res = WEB.call(:get, "/obt/items/#{s_item.id}/recall")   # Accept: JSON on an HTML-only report
  check 'recall report asked as JSON: a client error, not a server error', res.code.to_i.between?(400, 499), res.code
end

finish!
