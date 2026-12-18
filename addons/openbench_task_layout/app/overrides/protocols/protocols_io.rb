# SPDX-License-Identifier: MPL-2.0
# frozen_string_literal: true

# protocols.io import (see lib/openbench_task_layout/protocols_io.rb).
# Preview iframe: core's jQuery writes the (server-cleaned) protocols.io HTML into it; the sandbox keeps the parent's same-origin
# access (needed for that) but blocks scripts, forms, popups and top-level navigation inside it.
Deface::Override.new(
  virtual_path: 'protocols/index/_protocolsio_modal_body',
  name: 'openbench_protocols_io_preview_sandbox',
  set_attributes: 'iframe.preview-iframe',
  attributes: { sandbox: 'allow-same-origin' }
)

# Import form: step files are not imported (the add-on never downloads them); always say so.
Deface::Override.new(
  virtual_path: 'protocol_importers/_import_form',
  name: 'openbench_protocols_io_files_note',
  insert_after: 'div.import-protocol-preview-description',
  partial: 'openbench_task_layout/protocols_io_files_note'
)

# Search result cards: the preview asks for the same numeric protocol id the import uses (core puts the uri there; the add-on
# builds the preview from the v4 API by id).
Deface::Override.new(
  virtual_path: 'protocol_importers/_protocol_card',
  name: 'openbench_protocols_io_card_preview_id',
  set_attributes: 'div.protocol-card',
  attributes: { 'data-show-protocol-id' => '<%= protocol[:id] %>' }
)
