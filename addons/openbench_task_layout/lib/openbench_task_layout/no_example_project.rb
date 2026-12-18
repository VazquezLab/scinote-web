# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Clean installs (OBT_EXAMPLE_PROJECT=false): no "SciNote Examples" project, in any team, ever. Core builds it in
  # TemplatesService#update_team, reached from Team after_create (generate_template_project enqueues it via .delay, so that hook is
  # stopped before anything is queued), from sign-in (schedule_creation_for_user), from the scheduler and from the rake task
  # data:update_all_templates (both loop over update_team, which then reports nothing updated). update_team itself is also a no-op, so a
  # job queued before this was enabled finishes without creating a project or being retried. Unset keeps core's behaviour.
  # Restart-only: the flag is read on every call, but set it for web AND worker processes alike.
  # Installed from the engine's to_prepare block (re-applied after every code reload). CHECK ON EVERY SCINOTE UPGRADE: these are the
  # only callers of TemplatesService#update_team (grep TemplatesService).
  module NoExampleProject
    def self.active? = ENV['OBT_EXAMPLE_PROJECT'] == 'false'

    def self.install!
      ::Team.prepend(TeamHook) unless ::Team < TeamHook
      ::TemplatesService.prepend(ServiceHook) unless ::TemplatesService < ServiceHook
    end

    module TeamHook
      private

      def generate_template_project
        return if NoExampleProject.active?

        super
      end
    end

    module ServiceHook
      def update_team(team)
        return false if NoExampleProject.active?

        super
      end

      def schedule_creation_for_user(user)
        return if NoExampleProject.active?

        super
      end
    end
  end
end
