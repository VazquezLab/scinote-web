# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# Failure injection (bug-test plan v2, Tier 2): a crashing job must leave a visible failure, never a state that waits for ever.
# Report jobs crashed with "stack level too deep" (SystemStackError, not a StandardError) left the report "Generating" (seen in the trial).
# Run through .trial/bin/guards.sh (disposable copy). Any failed assertion => exit 1.
load File.expand_path('inventory_helpers.rb', __dir__)

def crash_in(job_class, method)
  job_class.prepend(Module.new { define_method(method) { |*| raise SystemStackError, 'stack level too deep (injected)' } })
end

# (first: the crash sections below patch the DOCX writer for the rest of this script)
section 'DOCX report: "completed" is sent only once the report is ready' do
  report = Report.create!(name: uniq('Ready DOCX'), project: project, user: U, team: TEAM, last_modified_by: U, settings: Report::DEFAULT_SETTINGS,
                          docx_file_status: :docx_processing)
  seen = []
  DeliveryNotification.singleton_class.prepend(Module.new do
    define_method(:send_notifications) do |params, **kw|
      seen << Report.find_by(id: params[:subject_id])&.docx_file_status if params[:subject_class] == 'Report'
      super(params, **kw)
    end
  end)
  Reports::DocxJob.perform_now(report.id, user_id: U.id, root_url: 'https://example.invalid')
  check 'the report was ready when "completed" went out', seen == ['docx_ready'], seen
  check 'and it ends ready', report.reload.docx_ready?, report.docx_file_status
end

section 'report jobs crashing with a stack overflow are marked failed' do
  proj = project
  pdf = Report.create!(name: uniq('Crash PDF'), project: proj, user: U, team: TEAM, last_modified_by: U, settings: Report::DEFAULT_SETTINGS, pdf_file_status: :pdf_processing)
  crash_in(Reports::PdfJob, :initialize_template)
  begin
    Reports::PdfJob.perform_now(pdf.id, user_id: U.id)
  rescue SystemStackError
    nil   # re-raised after marking (delayed_job records the failure)
  end
  check 'PDF report: pdf_error, not left "Generating"', pdf.reload.pdf_error?, pdf.pdf_file_status

  docx = Report.create!(name: uniq('Crash DOCX'), project: proj, user: U, team: TEAM, last_modified_by: U, settings: Report::DEFAULT_SETTINGS, docx_file_status: :docx_processing)
  hook = Reports::DocxJob.private_method_defined?(:generate_docx_file) ? :generate_docx_file : nil
  if hook
    crash_in(Reports::DocxJob, hook)
  else
    Reports::Docx.prepend(Module.new { def draw = raise(SystemStackError, 'stack level too deep (injected)') }) if defined?(Reports::Docx)
  end
  begin
    Reports::DocxJob.perform_now(docx.id, user_id: U.id, root_url: 'https://example.invalid')
  rescue SystemStackError, ArgumentError
    nil
  end
  check 'DOCX report: docx_error, not left "Generating"', docx.reload.docx_error?, docx.docx_file_status
end

finish!
