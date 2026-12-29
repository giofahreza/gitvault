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
const workspaceSource = fs.readFileSync(
  path.join(extensionRoot, 'workspace.js'),
  'utf8',
);
const captureSource = fs.readFileSync(
  path.join(extensionRoot, 'capture.js'),
  'utf8',
);
const bridgeSource = fs.readFileSync(
  path.join(extensionRoot, 'bridge.js'),
  'utf8',
);

test('R-12 page capture keeps readable text and safe link destinations', () => {
  const capture = loadCaptureApi({
    title: 'Example article',
    sourceUrl: 'https://example.test/article',
    mainText: 'Useful article text',
    description: 'A concise description',
    links: [{
      href: 'https://example.test/docs?part=1',
      text: 'Read docs',
    }],
  });

  const result = capture.readPageCapture('page');

  assert.equal(result.title, 'Example article');
  assert.equal(result.sourceUrl, 'https://example.test/article');
  assert.match(result.content, /Description: A concise description/);
  assert.match(result.content, /Useful article text/);
  assert.match(result.content, /Links:\n- \[Read docs\]\(https:\/\/example\.test\/docs\?part=1\)/);
});

test('R-12 selected-text capture remains limited to the selection', () => {
  const capture = loadCaptureApi({
    title: 'Example article',
    sourceUrl: 'https://example.test/article',
    selectedText: 'Only this selection',
    mainText: 'This must not be saved for a selection capture',
  });

  const result = capture.readPageCapture('selection');

  assert.equal(result.content, 'Only this selection');
});

test('R-12 Save image keeps image bytes in the bridge capture and requests only the image origin', async () => {
  const harness = createWorkerHarness({ imagePermissionInitiallyGranted: false });
  harness.install();

  assert.deepEqual(
    harness.menuItems.map((item) => item.id),
    [
      'gitvault-save-selection',
      'gitvault-save-page',
      'gitvault-save-image',
      'gitvault-new-blank-note',
    ],
  );

  await harness.clickContextMenu(
    {
      menuItemId: 'gitvault-save-image',
      srcUrl: 'https://images.example.test/trail-map.png',
    },
    {
      id: 17,
      title: 'Planning a hike',
      url: 'https://example.test/hike',
    },
  );

  assert.deepEqual(plain(harness.permissionRequests), [
    { origins: ['https://images.example.test/*'] },
  ]);
  const saved = onlyCapture(harness.session);
  assert.equal(saved.title, 'Planning a hike');
  assert.equal(saved.sourceUrl, 'https://example.test/hike');
  assert.equal(saved.content, '');
  assert.deepEqual(plain(saved.image), {
    name: 'trail-map.png',
    mimeType: 'image/png',
    base64Data: Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]).toString('base64'),
    sourceUrl: 'https://images.example.test/trail-map.png',
  });
  assert.equal(harness.createdUrls.length, 1);
  assert.equal(
    new URL(harness.createdUrls[0]).searchParams.has('gitvault_capture_id'),
    true,
  );
});

test('R-12 New blank note uses the bridge action without creating page content', async () => {
  const harness = createWorkerHarness();

  const response = await harness.dispatch({
    type: 'capture',
    capture: {
      id: 'blank-capture',
      title: 'Ignored',
      sourceUrl: 'https://example.test/',
      content: 'Ignored',
      action: 'blank',
    },
  });

  assert.equal(response.ok, true);
  assert.deepEqual(plain(onlyCapture(harness.session)), {
    id: 'blank-capture',
    title: '',
    sourceUrl: '',
    content: '',
    action: 'blank',
  });
});

test('R-12 bridge retries an image capture when page session storage is full', async () => {
  let messageListener;
  const posts = [];
  const timers = [];
  const capture = {
    id: 'large-image',
    title: 'Image',
    sourceUrl: 'https://example.test/',
    content: '',
    image: {
      name: 'image.png',
      mimeType: 'image/png',
      base64Data: Buffer.from([137, 80, 78, 71, 13, 10, 26, 10]).toString('base64'),
      sourceUrl: 'https://images.example.test/image.png',
    },
  };
  const window = {
    location: {
      href: 'https://vault.example.test/?gitvault_capture_id=large-image',
      origin: 'https://vault.example.test',
    },
    history: { replaceState() {} },
    addEventListener(type, listener) {
      if (type === 'message') messageListener = listener;
    },
    postMessage(value, origin) {
      posts.push({ value, origin });
    },
    setTimeout(callback, milliseconds) {
      timers.push({ callback, milliseconds });
      return timers.length;
    },
  };
  const chrome = {
    runtime: {
      sendMessage: async (message) => {
        if (message.type === 'gitvault-bridge-ready') return { capture };
        return { ok: true };
      },
    },
  };
  const sessionStorage = {
    getItem: () => null,
    setItem() {
      throw new Error('quota exceeded');
    },
  };

  vm.runInNewContext(bridgeSource, {
    window,
    chrome,
    sessionStorage,
    URL,
    JSON,
  });
  await flushMicrotasks();

  assert.equal(posts.length, 1);
  assert.equal(timers.length, 1);
  assert.equal(timers[0].milliseconds, 250);

  messageListener({
    origin: window.location.origin,
    data: JSON.stringify({
      source: 'gitvault-app',
      type: 'captureAck',
      id: capture.id,
    }),
  });
  timers[0].callback();
  await flushMicrotasks();

  assert.equal(posts.length, 1);
});

function onlyCapture(session) {
  const values = Object.entries(session)
    .filter(([key]) => key.startsWith('gitvault_capture_'))
    .map(([, value]) => value);
  assert.equal(values.length, 1);
  return values[0];
}

function plain(value) {
  return JSON.parse(JSON.stringify(value));
}

async function flushMicrotasks() {
  await new Promise((resolve) => setImmediate(resolve));
  await new Promise((resolve) => setImmediate(resolve));
}

function loadCaptureApi({
  title,
  sourceUrl,
  selectedText = '',
  mainText = '',
  description = '',
  links = [],
}) {
  const clone = {
    innerText: mainText,
    textContent: mainText,
    querySelectorAll(selector) {
      if (selector === 'a[href]') {
        return links.map((link) => ({
          href: link.href,
          innerText: link.text,
          textContent: link.text,
          getAttribute: () => link.href,
        }));
      }
      return [];
    },
  };
  const root = { cloneNode: () => clone };
  const document = {
    title,
    body: root,
    querySelector(selector) {
      if (selector === 'article, main, [role="main"]') return root;
      if (selector.includes('meta[') && description) {
        return { getAttribute: () => description };
      }
      return null;
    },
  };
  const window = {
    location: { href: sourceUrl },
    getSelection: () => ({ toString: () => selectedText }),
  };
  const context = { window, document, URL };
  vm.runInNewContext(captureSource, context);
  return context.GitVaultCapture;
}

function createWorkerHarness({ imagePermissionInitiallyGranted = true } = {}) {
  let installedListener;
  let contextMenuListener;
  let messageListener;
  const session = {};
  const menuItems = [];
  const createdUrls = [];
  const permissionRequests = [];
  const badges = [];
  let imagePermissionGranted = imagePermissionInitiallyGranted;
  const gitVaultOrigin = 'https://vault.example.test/*';
  const imageBytes = Uint8Array.from([137, 80, 78, 71, 13, 10, 26, 10]);

  const chrome = {
    runtime: {
      onInstalled: {
        addListener(listener) {
          installedListener = listener;
        },
      },
      onMessage: {
        addListener(listener) {
          messageListener = listener;
        },
      },
      openOptionsPage: async () => {},
    },
    contextMenus: {
      removeAll(callback) {
        callback?.();
      },
      create(item) {
        menuItems.push(item);
      },
      onClicked: {
        addListener(listener) {
          contextMenuListener = listener;
        },
      },
    },
    action: {
      setBadgeText: async (value) => badges.push({ type: 'text', ...value }),
      setBadgeBackgroundColor: async (value) =>
        badges.push({ type: 'color', ...value }),
    },
    permissions: {
      contains: async ({ origins }) =>
        origins[0] === gitVaultOrigin || imagePermissionGranted,
      request: async (request) => {
        permissionRequests.push(request);
        imagePermissionGranted = true;
        return true;
      },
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
    scripting: {
      unregisterContentScripts: async () => {},
      registerContentScripts: async () => {},
      executeScript: async () => [],
    },
    tabs: {
      create: async ({ url }) => {
        createdUrls.push(url);
        return { id: 77 };
      },
      get: async () => {
        throw new Error('No workspace tab in this harness');
      },
      update: async () => {},
    },
    windows: { update: async () => {} },
  };

  const context = {
    chrome,
    crypto,
    URL,
    Date,
    console,
    fetch: async () => ({
      ok: true,
      status: 200,
      headers: { get: () => 'image/png' },
      arrayBuffer: async () => imageBytes.buffer,
    }),
    btoa: (binary) => Buffer.from(binary, 'binary').toString('base64'),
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
    menuItems,
    createdUrls,
    permissionRequests,
    badges,
    install() {
      installedListener();
    },
    clickContextMenu(info, tab) {
      return contextMenuListener(info, tab);
    },
    dispatch(message, sender = {}) {
      return new Promise((resolve) => {
        const keepAlive = messageListener(message, sender, resolve);
        if (!keepAlive) resolve(undefined);
      });
    },
  };
}
