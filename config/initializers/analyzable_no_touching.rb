# frozen_string_literal: true

Rails.application.config.to_prepare do
  ActiveStorage::Blob::Analyzable.module_eval do
    # to_prepare runs again on every code reload (development): wrap only once, or the second run aliases the wrapper as the
    # "original" and analyze calls itself until the stack overflows (seen as a PDF report stuck on "Generating").
    next if method_defined?(:original_analyze)

    alias_method :original_analyze, :analyze

    def analyze
      ActiveRecord::Base.no_touching do
        original_analyze
      end
    end
  end
end
