(function registerGitVaultWorkspace(root) {
  'use strict';

  /**
   * Recognizes document editing URLs on both consumer and managed Google
   * Workspace accounts. Managed links add `/a/<workspace-domain>` before the
   * usual document or presentation path.
   */
  function getWorkspaceDocument(urlValue) {
    let url;
    try {
      url = new URL(urlValue);
    } catch (_) {
      return null;
    }

    if (url.protocol !== 'https:' || url.hostname !== 'docs.google.com') {
      return null;
    }

    const segments = url.pathname.split('/').filter(Boolean);
    let index = 0;
    if (segments[index] === 'a') {
      // A managed Workspace account uses paths such as
      // /a/example.com/document/d/<document-id>/edit.
      if (!segments[index + 1]) return null;
      index += 2;
    }

    const route = segments[index];
    const kind = route === 'document'
      ? 'docs'
      : route === 'presentation'
        ? 'slides'
        : null;
    if (!kind) return null;
    index += 1;

    // Account switching can insert `/u/<account-index>` before `/d/<id>`.
    if (segments[index] === 'u') {
      if (!segments[index + 1]) return null;
      index += 2;
    }

    if (segments[index] !== 'd' || !segments[index + 1]) return null;
    return { kind, documentId: segments[index + 1] };
  }

  function insertClipboardTextIntoWorkspace() {
    return readAndInsertClipboardText();

    async function readAndInsertClipboardText() {
      let text;
      try {
        if (!navigator.clipboard?.readText) {
          return failed('clipboard-unavailable');
        }
        text = await navigator.clipboard.readText();
      } catch (_) {
        return failed('clipboard-unavailable');
      }

      if (typeof text !== 'string' || text.length === 0) {
        return failed('clipboard-empty');
      }

      const target = findEditingSurface(document);
      if (!target) return failed('editing-surface-unavailable');

      try {
        target.focus?.();
        const ownerDocument = target.ownerDocument || document;
        if (ownerDocument.execCommand?.('insertText', false, text)) {
          return { inserted: true, method: 'insertText' };
        }

        // Google Docs and Slides use a textarea inside a same-origin event
        // target iframe in some editor versions. This mirrors a text edit and
        // fires the input event those editors observe. It deliberately does
        // not mutate arbitrary page DOM when no editable surface is active.
        if (isTextArea(target) && typeof target.setRangeText === 'function') {
          const value = typeof target.value === 'string' ? target.value : '';
          const start = Number.isInteger(target.selectionStart)
            ? target.selectionStart
            : value.length;
          const end = Number.isInteger(target.selectionEnd)
            ? target.selectionEnd
            : start;
          target.setRangeText(text, start, end, 'end');
          dispatchInput(target, text);
          return { inserted: true, method: 'textarea-input' };
        }
      } catch (_) {
        return failed('insertion-failed');
      }

      return failed('insertion-failed');
    }

    function findEditingSurface(rootDocument) {
      const focused = findFocusedEditable(rootDocument);
      if (focused) return focused;

      const selectors = [
        'textarea.docs-texteventtarget',
        '.kix-appview-editor[contenteditable="true"]',
        '[contenteditable="true"][role="textbox"]',
        '[contenteditable="plaintext-only"][role="textbox"]',
        'iframe.docs-texteventtarget-iframe',
      ];
      for (const selector of selectors) {
        const candidates = rootDocument.querySelectorAll?.(selector) || [];
        for (const candidate of candidates) {
          if (isEditable(candidate)) return candidate;
          if (String(candidate.tagName).toLowerCase() !== 'iframe') continue;
          const nested = findKnownEditable(candidate.contentDocument);
          if (nested) return nested;
        }
      }
      return null;
    }

    function findFocusedEditable(rootDocument) {
      let currentDocument = rootDocument;
      for (let depth = 0; depth < 4; depth += 1) {
        const active = currentDocument?.activeElement;
        if (!active) return null;
        if (isEditable(active)) return active;
        if (String(active.tagName).toLowerCase() !== 'iframe') return null;
        try {
          currentDocument = active.contentDocument;
        } catch (_) {
          return null;
        }
      }
      return null;
    }

    function findKnownEditable(rootDocument) {
      if (!rootDocument) return null;
      const focused = findFocusedEditable(rootDocument);
      if (focused) return focused;
      const candidates = rootDocument.querySelectorAll?.(
        'textarea.docs-texteventtarget, textarea, [contenteditable="true"], [contenteditable="plaintext-only"]',
      ) || [];
      for (const candidate of candidates) {
        if (isEditable(candidate)) return candidate;
      }
      return null;
    }

    function isEditable(element) {
      if (!element || element.disabled || element.readOnly) return false;
      if (element.isContentEditable === true) return true;
      const contentEditable = element.getAttribute?.('contenteditable');
      if (contentEditable === 'true' || contentEditable === 'plaintext-only') {
        return true;
      }
      return isTextArea(element);
    }

    function isTextArea(element) {
      return String(element?.tagName).toLowerCase() === 'textarea';
    }

    function dispatchInput(target, text) {
      try {
        const event = typeof InputEvent === 'function'
          ? new InputEvent('input', {
            bubbles: true,
            inputType: 'insertText',
            data: text,
          })
          : new Event('input', { bubbles: true });
        target.dispatchEvent?.(event);
      } catch (_) {
        target.dispatchEvent?.(new Event('input', { bubbles: true }));
      }
    }

    function failed(reason) {
      return { inserted: false, reason };
    }
  }

  root.GitVaultWorkspace = Object.freeze({
    getWorkspaceDocument,
    insertClipboardTextIntoWorkspace,
  });
})(typeof globalThis === 'undefined' ? this : globalThis);
