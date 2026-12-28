# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # The gate: ONE transaction-level advisory lock taken before every stock write, item assignment / unassignment, protocol
  # "replace" and protected deletion, so these run one after another and every check made under it still holds at commit.
  # (Row locks alone leave gaps: assignments have no foreign key to lock on, and deletions touch many tables.)
  #
  # StockGate.request wraps a controller action: one transaction, gate first, everything rolled back on an exception or an error
  # status (core rescues errors inside its actions, which would otherwise commit half a change). A Refused raised anywhere below
  # is answered with its own message, also when core rescued it and rendered a generic one.
  # Files purged by core inside the wrapper lose their stored bytes only after the commit.
  #
  # CHECK ON EVERY SCINOTE UPGRADE: README "Upstream dependencies", inventory guards.
  module StockGate
    KEY = 0x0B7D << 48 # task_copy.rb uses namespace 0x0B7C
    BUSY = 'Someone else changed this at the same time. Nothing was saved. Try again.'

    # Per request / job; every setter below restores the previous value.
    class Context < ActiveSupport::CurrentAttributes
      attribute :refusals, :defer_purges, :controller, :job_user_id
    end

    # A RecordInvalid, so core's existing rescues handle it as a validation error.
    class Refused < ActiveRecord::RecordInvalid
      def initialize(message)
        record = ::RepositoryRow.new
        record.errors.add(:base, message)
        super(record)
        @text = message
        Context.refusals&.push(self)
      end

      def message = @text
      def to_s = @text
      def http_status = :unprocessable_content
    end

    # The stock (or the thing being changed) is not what the form was opened with.
    class StaleStock < Refused
      def http_status = :conflict
    end

    # Refused until the person answers a question; `extra` tells the page what to ask.
    class Question < Refused
      attr_reader :extra

      def initialize(message, extra)
        super(message)
        @extra = extra
      end
    end

    module_function

    # Re-entrant; released at commit or rollback. Must run inside a transaction.
    def take!
      connection = ActiveRecord::Base.lease_connection
      raise 'openbench_task_layout: the stock gate needs an open transaction' unless connection.transaction_open?

      connection.execute("SELECT pg_advisory_xact_lock(#{KEY})")
      connection.clear_query_cache # rows cached before the wait may be outdated
    end

    def transaction
      ActiveRecord::Base.transaction(requires_new: true) do
        take!
        yield
      end
    end

    # A core service that reports failure with succeed? instead of raising: undo everything it did.
    def service(object)
      transaction do
        yield
        raise ActiveRecord::Rollback unless object.succeed?
      end
      object
    end

    # Refusals raised inside the block, also those core rescued.
    def collect
      before = Context.refusals
      Context.refusals = seen = []
      yield seen
    ensure
      Context.refusals = before
    end

    def defer_purges
      before = Context.defer_purges
      Context.defer_purges = true
      yield
    ensure
      Context.defer_purges = before
    end

    def as_job(user_id)
      before = Context.job_user_id
      Context.job_user_id = user_id
      yield
    ensure
      Context.job_user_id = before
    end

    def request(controller)
      collect do |seen|
        refusal = nil
        begin
          defer_purges do
            transaction do
              yield
              if controller.response.status >= 400
                refusal = seen.last
                raise ActiveRecord::Rollback
              end
            end
          end
        rescue Refused => e
          refusal = e
        rescue ActiveRecord::Deadlocked
          refusal = StaleStock.new(BUSY)
        end
        respond(controller, refusal) if refusal
      end
    end

    # obt_message is plain text (the page script escapes it); the fields core's pages insert as HTML are escaped here.
    def respond(controller, refusal)
      # Drop what core rendered. Rails 8.1: assigning nil empties the response but leaves the "already rendered" mark.
      controller.response_body = nil
      controller.instance_variable_set(:@_response_body, nil)
      text = refusal.message
      if controller.is_a?(::Api::ApiController)
        controller.render json: { errors: [{ id: controller.request.uuid, status: Rack::Utils.status_code(refusal.http_status),
                                             title: 'Refused by the inventory guards', detail: text }],
                                  obt_stock_conflict: true, obt_message: text }.merge(refusal.try(:extra) || {}), status: refusal.http_status
      elsif controller.is_a?(::Users::Settings::TeamsController)
        controller.flash[:error] = text
        controller.redirect_to controller.main_app.teams_path
      else
        html = ERB::Util.html_escape(text).to_str
        controller.render json: { obt_stock_conflict: true, obt_message: text, message: html, flash: html, error: html,
                                  errors: [html] }.merge(refusal.try(:extra) || {}), status: refusal.http_status
      end
    end

    # Wraps public actions of a controller in StockGate.request. Once per class load. only: evaluated in the controller; false = core
    # as it is (answers rendered inside the transaction show updated_at before core's touches at commit).
    def wrap(controller, *actions, only: nil)
      return if controller.instance_variable_defined?(:@obt_stock_gate)

      controller.instance_variable_set(:@obt_stock_gate, true)
      controller.prepend(Module.new do
        actions.each do |action|
          define_method(action) { only.nil? || instance_exec(&only) ? StockGate.request(self) { super() } : super() }
        end
      end)
    end

    # Who removes a link (link_history.rb): the controller is remembered, its user read only when needed (REST authenticates later).
    module RememberController
      def process_action(...)
        before = Context.controller
        Context.controller = self
        super
      ensure
        Context.controller = before
      end
    end

    # [user, source]
    def actor
      return [::User.find_by(id: Context.job_user_id), 'job'] if Context.job_user_id

      controller = Context.controller
      return [nil, 'unknown'] unless controller

      user = controller.send(:current_user) if controller.respond_to?(:current_user, true)
      [user, controller.is_a?(::Api::ApiController) ? 'rest' : 'web']
    end

    # Attachment#purge deletes the stored file at once, which a rollback cannot undo: inside the wrapper drop the attachment now
    # and purge the blob after the outermost commit.
    module DeferredPurge
      def purge
        return super unless Context.defer_purges

        stored = blob
        transaction do
          delete
          record.touch if record&.persisted?
        end
        ActiveRecord.after_all_transactions_commit { stored&.purge }
      end
    end

    def install!
      [::ApplicationController, ::Api::ApiController].each do |base|
        base.prepend(RememberController) unless base < RememberController
      end
      ::ActiveStorage::Attachment.prepend(DeferredPurge) unless ::ActiveStorage::Attachment < DeferredPurge
    end
  end
end
