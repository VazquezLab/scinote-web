# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Order of the Home and Lab blocks per user (home_layout.rb, home_layout_controller.rb, the dashboard override). .trial/bin/guards.sh <this file>
# Requests run in this process, against the same disposable database.
require_relative 'inventory_helpers'

L = OpenbenchTaskLayout::HomeLayout
Warden.test_mode!
ENV.delete('OBT_LAB_MANAGER_EMAIL')
ENV.delete('OBT_PI_USER_IDS')

class Visitor
  include Warden::Test::Helpers
  attr_reader :session

  def initialize(user)
    @user = user
    @session = ActionDispatch::Integration::Session.new(Rails.application)
    @session.host!('localhost')
  end

  def call(verb, path, params = nil, json: false, headers: {})
    login_as(User.find(@user.id), scope: :user)
    options = { headers: { 'Accept' => json ? 'application/json' : 'text/html' }.merge(headers) }
    options[:params] = json && params && verb != :get ? params.to_json : params
    options[:headers]['Content-Type'] = 'application/json' if json && verb != :get
    # its own thread: a request resets the per-request state of the thread it runs on, which here would be this script's
    Thread.new { @session.process(verb, path, **options.compact) }.join
    @session.response
  end

  # an already signed-in session (no login_as: Warden's test login is queued globally, so concurrent logins could land on the
  # wrong session); used for interleaved renders
  def signed_in_home_ids
    session.get('/?home=all', headers: { 'Accept' => 'text/html' })
    JSON.parse(Nokogiri::HTML(session.response.body).at_css('script[data-obt-layout-ids]')&.text || '[]').map { |w| w['id'] }
  end

  def patch(tab, body, headers: {}) = call(:patch, "/obt/home/layout/#{tab}", body, json: true, headers: headers)
  def page(path = '/?home=all') = call(:get, path)
  def home_ids = JSON.parse(Nokogiri::HTML(page.body).at_css('script[data-obt-layout-ids]')&.text || '[]').map { |w| w['id'] }
  def lab_ids = Nokogiri::HTML(page('/obt/home/lab').body).css('[data-obt-layout-container] > [data-obt-layout-id]').map { |s| s['data-obt-layout-id'] }
end

def stored(user, tab) = UserSetting.where(user_id: user.id, key: L::KEYS[tab]).order(:id).to_a
def with_equipment(enabled)
  original = Repository.method(:equipment_booking_enabled?)
  Repository.define_singleton_method(:equipment_booking_enabled?) { enabled }
  yield
ensure
  Repository.define_singleton_method(:equipment_booking_enabled?, original)
end

A = member('Layout A')
B = member('Layout B')
OTHER_TEAM = Team.create!(name: uniq('Team'), created_by: U)
STRANGER = member('Layout stranger', team: OTHER_TEAM)
VA = Visitor.new(A)
VB = Visitor.new(B)
HOME = L.default_ids('home')
ActionController::Base.allow_forgery_protection = false

section 'normalize' do
  check 'Home default order is core order + heatmap', HOME == %w(current_tasks calendar recent_work activity_heatmap), HOME
  check 'unknown and duplicate ids dropped, missing appended in default order',
        L.normalize('lab', { 'order' => %w(dates bogus dates quick) }) == %w(dates quick needs_action low_stock used equipment)
  [nil, 'x', 42, { 'order' => 'quick' }, { 'order' => [1, 2] }, { 'order' => nil }, []].each do |bad|
    check "malformed stored value #{bad.inspect} gives the default", L.normalize('lab', bad) == L::LAB_IDS
  end
end

section 'merge keeps absent blocks in their slots' do
  check 'plan example', L.merge(%w(a equipment b c), %w(c a b), %w(a b c)) == %w(c equipment a b)
  with_equipment(false) do
    stored_full = %w(quick needs_action equipment low_stock used dates)
    UserSetting.create!(user: A, key: L::KEYS['lab'], value: { 'v' => 1, 'order' => stored_full })
    check 'Lab hides Equipment while bookings are off', VA.lab_ids == %w(quick needs_action low_stock used dates), VA.lab_ids
    # move Used across Equipment's slot
    res = VA.patch('lab', { order: %w(used quick needs_action low_stock dates) })
    check 'save while bookings are off: 204', res.status == 204, res.status
    check 'Equipment kept its slot', L.stored_order(A, 'lab') == %w(used quick equipment needs_action low_stock dates), L.stored_order(A, 'lab')
    res = VA.patch('lab', { order: %w(used quick needs_action low_stock dates equipment) })
    check 'a list with Equipment while bookings are off: 422', res.status == 422, res.status
  end
  with_equipment(true) do
    check 'bookings on: Equipment back in its slot', VA.lab_ids == %w(used quick equipment needs_action low_stock dates), VA.lab_ids
  end
  stored(A, 'lab').each(&:destroy)
end

section 'endpoint' do
  with_equipment(true) do
    order = %w(activity_heatmap recent_work current_tasks calendar)
    res = VA.patch('home', { order: order })
    check 'save: 204, no body', res.status == 204 && res.body.blank?, [res.status, res.body]
    check 'saved per user', L.stored_order(A, 'home') == order && stored(B, 'home').empty?
    check 'other user unaffected (default order)', VB.home_ids == HOME, VB.home_ids
    check 'per tab: Lab still default', L.stored_order(A, 'lab') == L::LAB_IDS
    check 'Home renders the saved order', VA.home_ids == order, VA.home_ids
    get = JSON.parse(VA.call(:get, '/obt/home/layout/home', json: true).body)
    check 'GET answers the order', get['order'] == order, get
    bad = {
      'not an array' => { order: 'calendar' }, 'numbers' => { order: [1, 2, 3, 4] }, 'empty' => { order: [] },
      'duplicate' => { order: %w(calendar calendar recent_work current_tasks) }, 'unknown' => { order: %w(calendar recent_work current_tasks bogus) },
      'incomplete' => { order: %w(calendar recent_work current_tasks) }, 'too many' => { order: Array.new(21) { |i| "x#{i}" } },
      'long entry' => { order: ['x' * 41, 'calendar', 'recent_work', 'current_tasks'] }
    }
    bad.each do |label, body|
      res = VA.patch('home', body)
      check "422: #{label}, setting unchanged", res.status == 422 && L.stored_order(A, 'home') == order, res.status
    end
    check 'unknown tab: 404', VA.patch('pi', { order: [] }).status == 404
    # duplicates left by an outside writer: a write leaves one row, a reset deletes all
    UserSetting.create!(user: A, key: L::KEYS['home'], value: { 'v' => 1, 'order' => HOME.reverse })
    check 'two rows exist', stored(A, 'home').size == 2
    VA.patch('home', { order: order })
    check 'a write leaves one row', stored(A, 'home').size == 1 && L.stored_order(A, 'home') == order
    UserSetting.create!(user: A, key: L::KEYS['home'], value: { 'v' => 1, 'order' => HOME.reverse })
    ['no', 'false', '0', 1, false].each do |bad|
      res = VA.patch('home', { reset: bad })
      check "reset #{bad.inspect}: 422, nothing deleted", res.status == 422 && stored(A, 'home').size == 2, res.status
    end
    res = VA.patch('home', { reset: true })
    check 'reset with two rows deletes both', res.status == 204 && stored(A, 'home').empty?, res.status
    check 'after reset: default order', VA.home_ids == HOME
    UserSetting.create!(user: A, key: L::KEYS['home'], value: 'garbage')
    check 'a malformed stored value renders the default', VA.home_ids == HOME
    stored(A, 'home').each(&:destroy)
    # its selected team is one it cannot read (the base controller's team check)
    User.find(STRANGER.id).update_column(:current_team_id, TEAM.id)
    res = Visitor.new(STRANGER).patch('home', { order: HOME })
    check 'a user whose selected team it cannot read: refused, nothing stored', res.status != 204 && stored(STRANGER, 'home').empty?, res.status
    signed_out = ActionDispatch::Integration::Session.new(Rails.application).tap { |s| s.host!('localhost') }
    Thread.new { signed_out.process(:patch, '/obt/home/layout/home', params: { order: HOME }.to_json, headers: { 'Content-Type' => 'application/json' }) }.join
    check 'signed out: refused, nothing stored', [302, 401].include?(signed_out.response.status) && stored(A, 'home').empty?, signed_out.response.status
  end
end

section 'CSRF' do
  ActionController::Base.allow_forgery_protection = true
  token = Nokogiri::HTML(VA.page.body).at_css('meta[name="csrf-token"]')&.[]('content')
  check 'the page carries a CSRF token', token.present?
  res = VA.patch('home', { order: HOME.reverse })
  check 'missing token: refused, setting unchanged', res.status != 204 && stored(A, 'home').empty?, res.status
  res = VA.patch('home', { order: HOME.reverse }, headers: { 'X-CSRF-Token' => 'forged' })
  check 'invalid token: refused, setting unchanged', res.status != 204 && stored(A, 'home').empty?, res.status
  token = Nokogiri::HTML(VA.page.body).at_css('meta[name="csrf-token"]')&.[]('content')
  res = VA.patch('home', { order: HOME.reverse }, headers: { 'X-CSRF-Token' => token })
  check 'valid token: 204', res.status == 204 && L.stored_order(A, 'home') == HOME.reverse, res.status
ensure
  ActionController::Base.allow_forgery_protection = false
  stored(A, 'home').each(&:destroy)
end

section 'concurrency: two first saves leave one row' do
  C = member('Layout C')
  threads = 2.times.map do |i|
    Thread.new do
      ActiveRecord::Base.connection_pool.with_connection { L.save!(User.find(C.id), 'lab', i.zero? ? L::LAB_IDS : L::LAB_IDS.reverse) }
    end
  end
  threads.each(&:join)
  check 'one row', stored(C, 'lab').size == 1, stored(C, 'lab').size
end

section 'rendering never changes the shared widget list' do
  before = Extends::DEFAULT_DASHBOARD_CONFIGURATION.map { |w| [w.object_id, w[:position], w.dup] }
  VA.patch('home', { order: HOME.reverse })
  VB.patch('home', { order: %w(calendar current_tasks activity_heatmap recent_work) })
  results = Queue.new
  VA.home_ids
  VB.home_ids # both sessions signed in, one after the other
  # interleaved renders on two signed-in sessions (each session in its own thread, three renders each, started together)
  [[:a, VA], [:b, VB]].map { |who, v| Thread.new { 3.times { results << [who, v.signed_in_home_ids] } } }.each(&:join)
  seen = []
  seen << results.pop until results.empty?
  check 'each user gets their own order', seen.all? { |who, ids| ids == (who == :a ? HOME.reverse : %w(calendar current_tasks activity_heatmap recent_work)) }, seen
  after = Extends::DEFAULT_DASHBOARD_CONFIGURATION.map { |w| [w.object_id, w[:position], w.dup] }
  check 'DEFAULT_DASHBOARD_CONFIGURATION unchanged (same objects, same positions)', before == after
  copies = L.widgets(A)
  check 'widgets returns copies in the user order', copies.map { |w| w[:obt_id] } == HOME.reverse && copies.none? { |w| Extends::DEFAULT_DASHBOARD_CONFIGURATION.any? { |o| o.equal?(w) } }
  html = Nokogiri::HTML(VA.page.body)
  check 'the Home tab strip is still there', html.at_css('nav.obt-home-tabs').present?
  check 'the controls and the pack are on Home', html.at_css('[data-obt-layout-controls][data-tab="home"]').present? && html.to_s.include?('obt_home_layout')
  check 'Home asks Turbolinks not to cache it', html.at_css('meta[name="turbolinks-cache-control"][content="no-cache"]').present?
  stored(A, 'home').each(&:destroy)
  stored(B, 'home').each(&:destroy)
end

finish!
