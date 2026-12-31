// SPDX-License-Identifier: MPL-2.0
// "Import from document" page: Preview and Create draft send the still-selected files (a normal form post would lose them).
// Server: protocol_imports_controller.rb. Error texts are set as text; only the server-rendered outline is inserted as HTML.
(function () {
  if (window.obtProtocolImport) return;
  window.obtProtocolImport = true;

  function part(form, name) { return form.parentNode.querySelector('[data-obt-import="' + name + '"]'); }

  function message(response, body, type) {
    if (response.redirected) return 'Your session has expired. Reload the page and choose the files again.';
    if (response.status === 413) return 'The files are too large (document up to 10 MB, images up to 40 MB together).';
    if (type.indexOf('application/json') === 0) {
      try { var data = JSON.parse(body); if (data.error) return data.error; } catch (e) { /* not JSON */ }
    }
    return 'The request failed (HTTP ' + response.status + '). Reload the page and try again.';
  }

  function send(form, create) {
    var status = part(form, 'status'), outline = part(form, 'outline'), createButton = part(form, 'create'),
        previewButton = part(form, 'preview'), token = document.querySelector('meta[name="csrf-token"]'),
        revision = form.obtRevision || 0;
    if (!form.reportValidity()) return;
    var data = new FormData(form);
    previewButton.disabled = createButton.disabled = true;
    status.className = '';
    status.textContent = create ? 'Creating the draft...' : 'Reading the document...';

    function fail(text) {
      status.className = 'obt-import__error';
      status.textContent = text;
    }

    fetch(create ? form.getAttribute('action') : form.dataset.previewUrl, {
      method: 'POST', body: data, credentials: 'same-origin',
      headers: { 'X-CSRF-Token': token ? token.content : '', 'X-Requested-With': 'XMLHttpRequest' }
    }).then(function (response) {
      var type = response.headers.get('Content-Type') || '';
      return response.text().then(function (body) {
        if (create && response.ok && !response.redirected && type.indexOf('application/json') === 0) {
          window.location.assign(JSON.parse(body).url);
          return 'leaving';
        }
        if (!create && response.ok && !response.redirected && type.indexOf('text/html') === 0) {
          if ((form.obtRevision || 0) !== revision) return fail('The files changed: preview again.');
          outline.innerHTML = body;
          status.textContent = '';
          return 'previewed';
        }
        outline.textContent = '';
        return fail(message(response, body, type));
      });
    }).catch(function () {
      fail(create ? 'No answer from the server. Look in the templates list before trying again.' : 'No answer from the server.');
    }).then(function (result) {
      if (result === 'leaving') return;
      previewButton.disabled = false;
      createButton.disabled = result !== 'previewed';
    });
  }

  function formOf(event) { return event.target.closest && event.target.closest('#obt-import-form'); }

  document.addEventListener('submit', function (event) {
    var form = formOf(event);
    if (!form) return;
    event.preventDefault();
    event.stopPropagation();
    send(form, false);
  }, true);
  document.addEventListener('click', function (event) {
    var form = formOf(event);
    if (form && event.target.closest('[data-obt-import="create"]')) send(form, true);
  });
  // another file or rule: the outline no longer describes what would be created
  document.addEventListener('change', function (event) {
    var form = formOf(event);
    if (!form) return;
    form.obtRevision = (form.obtRevision || 0) + 1;
    part(form, 'create').disabled = true;
    part(form, 'outline').textContent = '';
    part(form, 'status').textContent = '';
  });
})();
