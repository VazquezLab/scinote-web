# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

require_relative 'item_owner'
require_relative 'in_use'

module OpenbenchTaskLayout
  # The mail-in (holding) box timer (owner 2026-12-29; plan .trial/plans/holding-box/plan-v3.md, Codex r1 adopted). Plasmids that arrive by
  # mail wait in ONE box (OBT_HOLDING_BOX = its SciNote code, e.g. SL123) and must be banked and discarded within 7 days.
  # - Each item placed in the box starts its own clock (the placement's date in the lab time zone; an item replaced in place in its
  #   placement starts again, holding_clocks). Taking it out (unassign, move) or archiving it stops the clock; restoring an archived item
  #   resumes at its original age.
  # - Days 1, 3, 5, 6 and 7: a reminder (in the app and by e-mail, group "repository_holding_box") to whoever placed it and to the item's
  #   Owner (if that names a member who can read it); if neither qualifies, the lab manager's account. A run sends at most the latest
  #   reminder that is due and never an older one (missed days are not replayed).
  # - From day 8: ONE summary e-mail a day to the lab manager (OBT_LAB_MANAGER_EMAIL, required: without it the run logs an error and the
  #   weekly check says so) listing every overdue item, until each is taken out of the box.
  # Reads only: no stock, status or placement is changed. Each send is claimed (obt_holding_notices, unique key) in the same transaction
  # as its queued delivery, so a re-run or a second worker never sends twice. Limit: a mail accepted by the server just before a worker
  # crash can be sent once more. By hand: bin/rails runner 'OpenbenchTaskLayout::HoldingBox.run'
  module HoldingBox
    MILESTONES = [1, 3, 5, 6, 7].freeze
    LIMIT = 7

    module Hooks
      extend ActiveSupport::Concern

      included do
        # The update action allows changing a placement's item in place: the new item starts its own clock.
        after_update_commit do
          if saved_change_to_repository_row_id? && discarded_at.nil?
            HoldingClock.upsert({ placement_id: id, repository_row_id: repository_row_id, started_on: HoldingBox.zone.today, created_at: Time.current },
                                unique_by: :placement_id, update_only: %i(repository_row_id started_on))
          end
        end
      end
    end

    module_function

    def install!
      ::StorageLocationRepositoryRow.include(Hooks) unless ::StorageLocationRepositoryRow < Hooks
    end

    def zone = Minus80.zone

    # :ok, :not_configured (no OBT_HOLDING_BOX) or :not_found (no kept box with that code).
    def status
      return :not_configured if ENV['OBT_HOLDING_BOX'].to_s.strip.empty?

      box ? :ok : :not_found
    end

    def box
      id = ENV['OBT_HOLDING_BOX'].to_s.strip[/\ASL(\d+)\z/i, 1]
      id && ::StorageLocation.kept.find_by(id: id.to_i)
    end

    def start_date(placement)
      HoldingClock.where(placement_id: placement.id, repository_row_id: placement.repository_row_id).pick(:started_on) ||
        placement.created_at.in_time_zone(zone).to_date
    end

    # [[placement, age in days], ...] of the items in the box that count: kept placements directly in the box, of an item that is not
    # archived, in a live inventory of the box's own team (a shared box's items from other teams are not this lab's).
    def counted(box, today)
      ::StorageLocationRepositoryRow.kept.where(storage_location_id: box.id)
                                    .joins(repository_row: :repository)
                                    .where(repository_rows: { archived: false }, repositories: { archived: false, discarded_at: nil, team_id: box.team_id })
                                    .includes(:created_by, repository_row: :repository).order(:id)
                                    .map { |placement| [placement, (today - start_date(placement)).to_i] }
    end

    def overdue(box, today) = counted(box, today).select { |_, age| age > LIMIT }

    def run(today: zone.today)
      unless status == :ok
        Rails.logger.warn("[obt] mail-in box: OBT_HOLDING_BOX #{status == :not_configured ? 'is not set' : "#{ENV.fetch('OBT_HOLDING_BOX', nil).inspect} matches no box"}")
        return { status: status, reminders: 0, summary: false }
      end

      the_box = box
      rows = counted(the_box, today)
      sent = rows.sum { |placement, age| remind(the_box, placement, age, today) }
      { status: :ok, reminders: sent, summary: summary(the_box, rows, today) }
    end

    # The latest reminder due today for this placement, to each recipient who has not had it (or a later one).
    def remind(the_box, placement, age, today)
      due = MILESTONES.select { |day| day <= age }.max
      return 0 if due.nil? || age > LIMIT

      recipients(placement).count do |user|
        next false if HoldingNotice.where(kind: 'milestone', placement_id: placement.id, user_id: user.id).where('milestone >= ?', due).exists?

        claim("m:#{placement.id}:#{due}:#{user.id}", kind: 'milestone', placement_id: placement.id, user_id: user.id, milestone: due, sent_on: today) do
          item = placement.repository_row
          name = ERB::Util.html_escape(item.name)
          url = Rails.application.routes.url_helpers.repository_path(item.repository_id, landing_page: true, row_id: item.id)
          last = start_date(placement) + LIMIT
          HoldingBoxNotification.with(title: "Mail-in box: #{name}, day #{age}",
                                      message: "<a href=\"#{url}\">#{name}</a> has been in #{ERB::Util.html_escape(the_box.name)} for #{age} #{'day'.pluralize(age)}. " \
                                               "Bank it (glycerol stock / plasmid prep in SciNote) and discard it #{age >= LIMIT ? 'today' : "by #{last.iso8601}"}.")
                                .deliver_later(user)
        end
      end
    end

    # One summary a day to the lab manager while anything is overdue.
    def summary(the_box, rows, today)
      return false if rows.none? { |_, age| age > LIMIT }

      address = ENV['OBT_LAB_MANAGER_EMAIL'].to_s.strip.downcase
      if address.empty?
        Rails.logger.error('[obt] mail-in box: items are overdue but OBT_LAB_MANAGER_EMAIL is not set; nobody gets the daily summary')
        return false
      end

      claim("d:#{address}:#{today.iso8601}", kind: 'digest', sent_on: today) do
        HoldingBoxMailer.overdue_summary(address, today.iso8601, the_box.id).deliver_later
      end
    end

    # The claim and the queued delivery commit together (Delayed Job is in the same database) or not at all.
    def claim(key, **attrs)
      ::ActiveRecord::Base.transaction(requires_new: true) do
        HoldingNotice.create!(key: key, created_at: Time.current, **attrs)
        yield
      end
      true
    rescue ::ActiveRecord::RecordNotUnique
      false
    end

    # Whoever placed it and the item's Owner, if each is a member of the box's team who can read the item; else the lab manager.
    def recipients(placement)
      item = placement.repository_row
      team = item.repository.team
      owner = InUse.member_named(team, InUse.person(item, ItemOwner.column(item.repository)))
      people = [placement.created_by, owner].compact.uniq.select { |user| eligible?(user, item, team) }
      people.presence || [InUse.lab_manager(team)].compact
    end

    def eligible?(user, item, team)
      ::UserAssignment.exists?(assignable: team, user: user) &&
        item.repository.permission_granted?(user, ::PermissionExtends::RepositoryPermissions::READ, team)
    end

    def absolute(path)
      base = ENV['WEB_SERVER_URL'].to_s.chomp('/')
      base.empty? ? path : "#{base}#{path}"
    end

    def schedule(scheduler)
      scheduler.cron("0 6 * * * #{zone.tzinfo.name}", tag: 'obt_holding_box') do
        ActiveRecord::Base.connection_pool.with_connection { Rails.logger.info("[obt] mail-in box: #{run}") }
      end
    end
  end
end
