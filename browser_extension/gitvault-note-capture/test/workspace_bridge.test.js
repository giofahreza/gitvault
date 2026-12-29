const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const fs = require('node:fs');
const path = require('node:path');
const test = require('node:test');
const vm = require('node:vm');

const extensionRoot = path.resolve(__dirname, '..');
const workerSource = fs.readFileSync(
  path.join(extensionRoot, 'service_worker.js'),
  'utf8',
);
const bridgeSource = fs.readFileSync(
  path.join(extensionRoot, 'bridge.js'),
  'utf8',
);
const workspaceSource = fs.readFileSync(
  path.join(extensionRoot, 'workspace.js'),
  'utf8',
);
const captureSource = fs.readFileSync(
  path.join(extensionRoot, 'capture.js'),
  'utf8',
);

test('R-11 recognizes consumer and managed Docs and Slides editing URLs', () => {
  const workspace = loadWorkspaceApi();

  assert.equal(
    workspace.getWorkspaceDocument(
      'https://docs.google.com/document/d/consumer-doc/edit',
    )?.kind,
    'docs',
  );
  assert.equal(
    workspace.getWorkspaceDocument(
      'https://docs.google.com/presentation/u/2/d/consumer-slides/edit',
    )?.kind,
    'slides',
  );
  assert.equal(
    workspace.getWorkspaceDocument(
      'https://docs.google.com/a/example.com/document/u/0/d/managed-doc/edit',
    )?.kind,
    'docs',
  );
  assert.equal(
    workspace.getWorkspaceDocument(
      'https://docs.google.com/a/example.com/presentation/d/managed-slides/edit',
    )?.kind,
    'slides',
  );

  for (const url of [
    'http://docs.google.com/document/d/not-secure/edit',
    'https://docs.google.example/document/d/not-google/edit',
    'https://docs.google.com/spreadsheets/d/not-supported/edit',
    'https://docs.google.com/a/example.com/document/u/0/',
  ]) {
    assert.equal(workspace.getWorkspaceDocument(url), null, url);
  }
});

test('R-11 opens Notes from Docs and keeps only the originating tab reference', async () => {
  const harness = createWorkerHarness({
    id: 41,
    windowId: 3,
    url: 'https://docs.google.com/document/d/document-id/edit',
  });

  const response = await harness.dispatch({
    type: 'open-notes',
    tabId: 41,
  });

  assert.equal(response.ok, true);
  assert.equal(response.workspace, true);
  assert.equal(harness.createdUrls.length, 1);
  const openedUrl = new URL(harness.createdUrls[0]);
  const requestId = openedUrl.searchParams.get('gitvault_workspace_request');
  assert.match(requestId, /^[A-Za-z0-9-]{36}$/);
  assert.equal(openedUrl.searchParams.has('gitvault_open_notes'), false);

  const stored = harness.session[`gitvault_workspace_${requestId}`];
  assert.equal(stored.id, 41);
  assert.equal(stored.windowId, 3);
  assert.equal(stored.kind, 'docs');
  assert.equal(typeof stored.createdAt, 'number');
  assert.equal(Object.keys(stored).includes('content'), false);
});

test('R-11 recognizes a managed Workspace Docs URL when opening Notes', async () => {
  const harness = createWorkerHarness({
    id: 45,
    windowId: 3,
    url: 'https://docs.google.com/a/example.com/document/u/4/d/document-id/edit',
  });

  const response = await harness.dispatch({ type: 'open-notes', tabId: 45 });

  assert.equal(response.ok, true);
  assert.equal(response.workspace, true);
  const requestId = new URL(harness.createdUrls[0]).searchParams.get(
    'gitvault_workspace_request',
  );
  assert.equal(harness.session[`gitvault_workspace_${requestId}`].kind, 'docs');
});

test('R-11 returns focus to the existing Docs tab after a note is copied', async () => {
  const harness = createWorkerHarness({
    id: 52,
    windowId: 6,
    url: 'https://docs.google.com/presentation/d/slides-id/edit',
  });
  const response = await harness.dispatch({ type: 'open-notes', tabId: 52 });
  const requestId = new URL(harness.createdUrls[0]).searchParams.get(
    'gitvault_workspace_request',
  );

  const copiedResponse = await harness.dispatch({
    type: 'workspaceCopied',
    requestId,
  });

  assert.equal(response.workspace, true);
  assert.equal(copiedResponse.ok, true);
  assert.equal(copiedResponse.inserted, false);
  assert.equal(copiedResponse.fallback, 'clipboard-unavailable');
  assert.equal(harness.focusedWindowId, 6);
  assert.equal(harness.focusedTabId, 52);
  assert.ok(harness.session[`gitvault_workspace_${requestId}`]);
});

test('R-11 tries direct insertion in the verified Workspace tab without sending note text', async () => {
  const harness = createWorkerHarness(
    {
      id: 57,
      windowId: 7,
      url: 'https://docs.google.com/presentation/d/slides-id/edit',
    },
    { insertionResult: { inserted: true, method: 'insertText' } },
  );
  await harness.dispatch({ type: 'open-notes', tabId: 57 });
  const requestId = new URL(harness.createdUrls[0]).searchParams.get(
    'gitvault_workspace_request',
  );

  const copiedResponse = await harness.dispatch({
    type: 'workspaceCopied',
    requestId,
  });

  assert.equal(copiedResponse.ok, true);
  assert.equal(copiedResponse.inserted, true);
  assert.equal(copiedResponse.fallback, null);
  assert.equal(harness.insertionRequests.length, 1);
  const request = harness.insertionRequests[0];
  assert.equal(request.target.tabId, 57);
  assert.equal(typeof request.func, 'function');
  assert.equal(Object.hasOwn(request, 'args'), false);
  assert.doesNotMatch(request.func.toString(), /noteText|content\s*:/i);
});

test('R-11 insertion function reads the clipboard in the editing tab and inserts through the native editor command', async () => {
  const workspace = loadWorkspaceApi();
  const commands = [];
  let focused = false;
  const editor = {
    tagName: 'DIV',
    isContentEditable: true,
    focus() {
      focused = true;
    },
  };
  const document = {
    activeElement: editor,
    execCommand(command, showUi, value) {
      commands.push({ command, showUi, value });
      return true;
    },
  };
  editor.ownerDocument = document;

  const result = await runInsertionFunction(
    workspace.insertClipboardTextIntoWorkspace,
    {
      navigator: {
        clipboard: { readText: async () => 'Copied GitVault note' },
      },
      document,
    },
  );

  assert.equal(result.inserted, true);
  assert.equal(result.method, 'insertText');
  assert.equal(focused, true);
  assert.deepEqual(commands, [{
    command: 'insertText',
    showUi: false,
    value: 'Copied GitVault note',
  }]);
});

test('R-11 falls back to the Docs text event target when insertText is unavailable', async () => {
  const workspace = loadWorkspaceApi();
  const events = [];
  let replacement;
  const editor = {
    tagName: 'TEXTAREA',
    value: 'before-after',
    selectionStart: 7,
    selectionEnd: 7,
    focus() {},
    setRangeText(value, start, end, selectionMode) {
      replacement = { value, start, end, selectionMode };
    },
    dispatchEvent(event) {
      events.push(event);
    },
  };
  const document = {
    activeElement: editor,
    execCommand: () => false,
  };
  editor.ownerDocument = document;

  const result = await runInsertionFunction(
    workspace.insertClipboardTextIntoWorkspace,
    {
      navigator: {
        clipboard: { readText: async () => 'Copied GitVault note' },
      },
      document,
      Event: class Event {
        constructor(type, init) {
          this.type = type;
          this.bubbles = init?.bubbles;
        }
      },
    },
  );

  assert.equal(result.inserted, true);
  assert.equal(result.method, 'textarea-input');
  assert.deepEqual(replacement, {
    value: 'Copied GitVault note',
    start: 7,
    end: 7,
    selectionMode: 'end',
  });
  assert.equal(events.length, 1);
  assert.equal(events[0].type, 'input');
});

test('R-11 preserves the clipboard-and-paste fallback when clipboard access is denied', async () => {
  const workspace = loadWorkspaceApi();
  const result = await runInsertionFunction(
    workspace.insertClipboardTextIntoWorkspace,
    {
      navigator: {
        clipboard: { readText: async () => { throw new Error('denied'); } },
      },
      document: {},
    },
  );

  assert.equal(result.inserted, false);
  assert.equal(result.reason, 'clipboard-unavailable');
});

test('R-11 opens the Notes feed without a return target outside Docs and Slides', async () => {
  const harness = createWorkerHarness({
    id: 63,
    windowId: 8,
    url: 'https://example.com/article',
  });

  const response = await harness.dispatch({ type: 'open-notes', tabId: 63 });

  assert.equal(response.ok, true);
  assert.equal(response.workspace, false);
  const openedUrl = new URL(harness.createdUrls[0]);
  assert.equal(openedUrl.searchParams.get('gitvault_open_notes'), '1');
  assert.equal(openedUrl.searchParams.has('gitvault_workspace_request'), false);
});

test('R-11 forwards only the workspace request ID from the app bridge', () => {
  let messageListener;
  const sentMessages = [];
  const window = {
    location: {
      href: 'https://vault.example.test/?gitvault_workspace_request=request-1',
      origin: 'https://vault.example.test',
    },
    addEventListener(type, listener) {
      if (type === 'message') messageListener = listener;
    },
  };
  const chrome = {
    runtime: {
      sendMessage(message) {
        sentMessages.push(message);
      },
    },
  };
  vm.runInNewContext(bridgeSource, { window, chrome, URL });

  messageListener({
    origin: window.location.origin,
    data: JSON.stringify({
      source: 'gitvault-app',
      type: 'workspaceCopied',
      requestId: 'request-1',
    }),
  });

  assert.equal(sentMessages.length, 1);
  assert.equal(sentMessages[0].type, 'workspaceCopied');
  assert.equal(sentMessages[0].requestId, 'request-1');
  assert.equal(Object.hasOwn(sentMessages[0], 'content'), false);
});

function createWorkerHarness(activeTab, { insertionResult } = {}) {
  let onMessage;
  const session = {};
  const createdUrls = [];
  const insertionRequests = [];
  let focusedWindowId;
  let focusedTabId;
  const chrome = {
    runtime: {
      onInstalled: { addListener() {} },
      onMessage: {
        addListener(listener) {
          onMessage = listener;
        },
      },
      openOptionsPage: async () => {},
    },
    contextMenus: {
      onClicked: { addListener() {} },
      removeAll(callback) {
        callback?.();
      },
      create() {},
    },
    action: {
      setBadgeText: async () => {},
      setBadgeBackgroundColor: async () => {},
    },
    storage: {
      sync: {
        get: async (defaults) => ({
          ...defaults,
          gitvaultUrl: 'https://vault.example.test/',
        }),
      },
      session: {
        get: async (key) => ({ [key]: session[key] }),
        set: async (values) => Object.assign(session, values),
        remove: async (key) => delete session[key],
      },
    },
    permissions: { contains: async () => true },
    scripting: {
      unregisterContentScripts: async () => {},
      registerContentScripts: async () => {},
      executeScript: async (request) => {
        insertionRequests.push(request);
        return [{
          result: insertionResult || {
            inserted: false,
            reason: 'clipboard-unavailable',
          },
        }];
      },
    },
    tabs: {
      get: async (id) => {
        if (id !== activeTab.id) throw new Error('Missing tab');
        return activeTab;
      },
      create: async ({ url }) => {
        createdUrls.push(url);
        return { id: 99 };
      },
      update: async (id, properties) => {
        if (properties.active) focusedTabId = id;
      },
    },
    windows: {
      update: async (id, properties) => {
        if (properties.focused) focusedWindowId = id;
      },
    },
  };

  const context = {
    chrome,
    crypto,
    URL,
    Date,
    console,
    importScripts(...scripts) {
      for (const script of scripts) {
        if (script === 'workspace.js') {
          vm.runInNewContext(workspaceSource, context);
        } else if (script === 'capture.js') {
          vm.runInNewContext(captureSource, context);
        } else {
          throw new Error(`Unexpected script: ${script}`);
        }
      }
    },
  };
  vm.runInNewContext(workerSource, context);

  return {
    session,
    createdUrls,
    insertionRequests,
    get focusedWindowId() {
      return focusedWindowId;
    },
    get focusedTabId() {
      return focusedTabId;
    },
    dispatch(message, sender = {}) {
      return new Promise((resolve) => {
        const keepAlive = onMessage(message, sender, resolve);
        if (!keepAlive) resolve(undefined);
      });
    },
  };
}

function loadWorkspaceApi() {
  const context = { URL };
  vm.runInNewContext(workspaceSource, context);
  return context.GitVaultWorkspace;
}

function runInsertionFunction(insertionFunction, globals) {
  return vm.runInNewContext(
    `(${insertionFunction.toString()})()`,
    globals,
  );
}
