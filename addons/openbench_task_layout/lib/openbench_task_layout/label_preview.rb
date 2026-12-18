# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

module OpenbenchTaskLayout
  # Label templates are enabled (migration 20261212120000). Core's ZPL preview posts to LABEL_PREVIEW_URL when set, and otherwise
  # invokes SciNote's own AWS Lambda (BinaryKitsZplViewer) through the AWS SDK: an external service this server must not call.
  # Without LABEL_PREVIEW_URL the preview now answers with a fixed local image ("Preview and validation are unavailable on this
  # server. Test-print the label before using it on samples.") and never builds an AWS client. An image, not an error: core's editor saves
  # ZPL changes only after a successful preview (label_template/container.vue updateContent on preview:valid), so an error would
  # make every ZPL edit unsavable. Consequence: ZPL is not validated before saving (it never is server-side); a test print shows
  # mistakes. The warning is only in the image (core's <img> has no alt text; changing that needs a core edit). Installed from the engine's to_prepare block (re-applied after every reload).
  # CHECK ON EVERY SCINOTE UPGRADE: core must still define LabelTemplatesPreviewService#generate_zpl_preview_from_lambda!
  # (install! refuses to boot otherwise, so a rename cannot silently re-enable the external call).
  module LabelPreview
    METHOD = :generate_zpl_preview_from_lambda!
    # grey-on-white PNG, generated once with libvips (Vips::Image.text); served as the preview's base64 payload
    IMAGE_BASE64 = [File.binread(File.join(__dir__, 'label_preview_unavailable.png'))].pack('m0').freeze

    def self.install!
      unless ::LabelTemplatesPreviewService.private_instance_methods(false).include?(METHOD)
        raise "openbench_task_layout: LabelTemplatesPreviewService##{METHOD} is gone; review lib/openbench_task_layout/label_preview.rb"
      end
      ::LabelTemplatesPreviewService.prepend(Hook) unless ::LabelTemplatesPreviewService < Hook
    end

    module Hook
      private

      # The controller renders generate_zpl_preview!.split.last as { base64_preview: ... } when @error is blank.
      def generate_zpl_preview_from_lambda!
        @preview = LabelPreview::IMAGE_BASE64
      end
    end
  end
end
