importScripts('workspace.js', 'capture.js');

const BRIDGE_SCRIPT_ID = 'gitvault-note-capture-bridge-v1';
const MAX_IMAGE_CAPTURE_BYTES = 3 * 1024 * 1024;
const MAX_IMAGE_CAPTURE_BASE64_LENGTH = MAX_IMAGE_CAPTURE_BYTES * 4 / 3;
const SUPPORTED_IMAGE_MIME_TYPES = new Set([
  'image/gif',
  'image/jpeg',
  'image/png',
  'image/webp',
]);

chrome.runtime.onInstalled.addListener(() => {
  chrome.contextMenus.removeAll(() => {
    chrome.contextMenus.create({
      id: 'gitvault-save-selection',
      title: 'Save selection to GitVault',
      contexts: ['selection'],
    });
    chrome.contextMenus.create({
      id: 'gitvault-save-page',
      title: 'Save webpage to GitVault',
      contexts: ['page'],
    });
    chrome.contextMenus.create({
      id: 'gitvault-save-image',
      title: 'Save image to GitVault',
      contexts: ['image'],
    });
    chrome.contextMenus.create({
      id: 'gitvault-new-blank-note',
      title: 'New blank GitVault note',
      contexts: ['all'],
    });
  });
});

chrome.contextMenus.onClicked.addListener(async (info, tab) => {
  try {
    if (info.menuItemId === 'gitvault-new-blank-note') {
      await openCapture(newBlankCapture());
    } else {
      if (!tab?.id || !tab.url) return;
      if (info.menuItemId === 'gitvault-save-image') {
        await openImageCapture(info, tab);
      } else {
        await openPageCapture(info, tab);
      }
    }
    if (tab?.id) await setCaptureBadge(tab.id, '→', '#315fbd');
  } catch (error) {
    console.error('GitVault page capture failed', error);
    if (tab?.id) await setCaptureBadge(tab.id, '!', '#b3261e');
  }
});

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message?.type === 'capture') {
    openCapture(message.capture)
      .then((tabId) => sendResponse({ ok: true, tabId }))
      .catch((error) => sendResponse({ ok: false, error: String(error) }));
    return true;
  }
  if (message?.type === 'open-notes') {
    openNotes(message.tabId)
      .then((workspace) => sendResponse({ ok: true, workspace }))
      .catch((error) => sendResponse({ ok: false, error: String(error) }));
    return true;
  }
  if (message?.type === 'gitvault-bridge-ready') {
    const key = captureStorageKey(message.id);
    chrome.storage.session.get(key)
      .then((values) => sendResponse({ capture: values[key] || null }))
      .catch(() => sendResponse({ capture: null }));
    return true;
  }
  if (message?.type === 'captureQueued' && message.id) {
    // Keep the extension copy until the app confirms that the encrypted note
    // has been saved. The page queue is scoped to the tab and disappears when
    // the tab closes.
    sendResponse({ ok: true });
    return false;
  }
  if (message?.type === 'captureAck' && sender.tab?.id) {
    chrome.action.setBadgeText({ tabId: sender.tab.id, text: '✓' });
    chrome.action.setBadgeBackgroundColor({
      tabId: sender.tab.id,
      color: '#188038',
    });
    if (message.id) {
      void chrome.storage.session.remove(captureStorageKey(message.id));
    }
  }
  if (
    message?.type === 'workspaceCopied' &&
    typeof message.requestId === 'string' &&
    message.requestId
  ) {
    returnToWorkspace(message.requestId)
      .then((result) => sendResponse({
        ok: result.returned,
        inserted: result.inserted,
        fallback: result.fallback,
      }))
      .catch((error) => sendResponse({ ok: false, error: String(error) }));
    return true;
  }
  return false;
});

async function openCapture(capture) {
  if (!capture || typeof capture.content !== 'string') {
    throw new Error('No page content was supplied');
  }
  const action = capture.action == null ? 'save' : capture.action;
  if (action !== 'save' && action !== 'blank') {
    throw new Error('Unknown GitVault capture action');
  }
  const image = sanitizeImageCapture(capture.image);
  if (capture.image != null && image == null) {
    throw new Error('The image could not be prepared for GitVault');
  }
  if (action === 'blank' && image != null) {
    throw new Error('A blank note cannot include an image');
  }
  const { target, originPattern } = await getGitVaultTarget();
  await registerGitVaultBridge(originPattern);

  const captureId = String(capture.id || crypto.randomUUID());
  const sanitizedCapture = {
    id: captureId,
    title: action === 'blank'
      ? ''
      : String(capture.title || 'Saved from Chrome').slice(0, 500),
    sourceUrl: action === 'blank'
      ? ''
      : String(capture.sourceUrl || '').slice(0, 4096),
    content: action === 'blank'
      ? ''
      : String(capture.content || '').slice(0, 250000),
    action,
    ...(image ? { image } : {}),
  };
  await chrome.storage.session.set({
    [captureStorageKey(captureId)]: sanitizedCapture,
  });
  target.searchParams.set('gitvault_capture_id', captureId);
  const tab = await chrome.tabs.create({ url: target.href, active: true });
  return tab.id;
}

async function openPageCapture(info, tab) {
  let capture;
  if (info.menuItemId === 'gitvault-save-selection') {
    capture = {
      title: tab.title || 'Saved from Chrome',
      sourceUrl: tab.url,
      content: String(info.selectionText || ''),
    };
  } else if (info.menuItemId === 'gitvault-save-page') {
    capture = await readCaptureFromPage(tab.id, 'page');
  } else {
    return;
  }
  await openCapture({ ...capture, id: crypto.randomUUID() });
}

async function openImageCapture(info, tab) {
  if (!info.srcUrl) throw new Error('No image is available to save.');
  const image = await readImageCapture(info.srcUrl, tab.id);
  await openCapture({
    id: crypto.randomUUID(),
    title: tab.title || image.name || 'Saved image from Chrome',
    sourceUrl: tab.url,
    content: '',
    image,
  });
}

function newBlankCapture() {
  return {
    id: crypto.randomUUID(),
    title: '',
    sourceUrl: '',
    content: '',
    action: 'blank',
  };
}

async function readCaptureFromPage(tabId, kind) {
  const [result] = await chrome.scripting.executeScript({
    target: { tabId },
    func: GitVaultCapture.readPageCapture,
    args: [kind],
  });
  const capture = result?.result;
  if (!capture || typeof capture.content !== 'string') {
    throw new Error('Could not read the webpage.');
  }
  return capture;
}

async function readImageCapture(sourceUrl, tabId) {
  if (sourceUrl.startsWith('data:')) {
    const image = dataUrlImageCapture(sourceUrl);
    if (image == null) throw new Error('This image format is not supported.');
    return image;
  }

  let url;
  try {
    url = new URL(sourceUrl);
  } catch (_) {
    throw new Error('This image does not have a usable web address.');
  }

  if (url.protocol === 'blob:') {
    return readBlobImageCapture(tabId, sourceUrl);
  }
  if (url.protocol !== 'http:' && url.protocol !== 'https:') {
    throw new Error('Only web images can be saved to GitVault.');
  }

  await ensureImageOriginPermission(url);
  let response;
  try {
    response = await fetch(url.href, { credentials: 'omit' });
  } catch (_) {
    throw new Error('Could not download this image.');
  }
  if (!response.ok) {
    throw new Error(`Could not download this image (${response.status}).`);
  }
  const bytes = await response.arrayBuffer();
  if (!bytes.byteLength) throw new Error('This image has no data.');
  if (bytes.byteLength > MAX_IMAGE_CAPTURE_BYTES) {
    throw new Error('Images must be 3 MB or smaller to save from Chrome.');
  }
  const mimeType = normalizedImageMimeType(
    response.headers?.get?.('content-type'),
    url.pathname,
  );
  if (mimeType == null) {
    throw new Error('Only PNG, JPEG, GIF, and WebP images can be saved.');
  }
  if (!matchesImageMimeType(bytes, mimeType)) {
    throw new Error('The downloaded file is not the expected image type.');
  }
  return {
    name: imageNameForUrl(url, mimeType),
    mimeType,
    base64Data: arrayBufferToBase64(bytes),
    sourceUrl: url.href,
  };
}

async function readBlobImageCapture(tabId, sourceUrl) {
  if (!Number.isInteger(tabId)) {
    throw new Error('This image is no longer available.');
  }
  const [result] = await chrome.scripting.executeScript({
    target: { tabId },
    func: async (url) => {
      const maximumBytes = 3 * 1024 * 1024;
      const response = await fetch(url);
      const blob = await response.blob();
      if (!blob.size || blob.size > maximumBytes) {
        return { error: 'image-size' };
      }
      const base64Data = await new Promise((resolve, reject) => {
        const reader = new FileReader();
        reader.onerror = () => reject(new Error('image-read-failed'));
        reader.onload = () => {
          const value = String(reader.result || '');
          resolve(value.slice(value.indexOf(',') + 1));
        };
        reader.readAsDataURL(blob);
      });
      return { mimeType: blob.type, base64Data };
    },
    args: [sourceUrl],
  });
  const value = result?.result;
  if (value?.error === 'image-size') {
    throw new Error('Images must be 3 MB or smaller to save from Chrome.');
  }
  const mimeType = normalizedImageMimeType(value?.mimeType, '');
  if (mimeType == null || typeof value?.base64Data !== 'string') {
    throw new Error('Only PNG, JPEG, GIF, and WebP images can be saved.');
  }
  const image = {
    name: `Saved image.${imageExtension(mimeType)}`,
    mimeType,
    base64Data: value.base64Data,
    sourceUrl,
  };
  if (sanitizeImageCapture(image) == null) {
    throw new Error('The image could not be prepared for GitVault.');
  }
  return image;
}

function dataUrlImageCapture(value) {
  const match = /^data:([^;,]+);base64,([A-Za-z0-9+/]*={0,2})$/i.exec(value);
  if (!match || match[2].length > MAX_IMAGE_CAPTURE_BASE64_LENGTH) return null;
  const mimeType = normalizedImageMimeType(match[1], '');
  if (mimeType == null) return null;
  const image = {
    name: `Saved image.${imageExtension(mimeType)}`,
    mimeType,
    base64Data: match[2],
    sourceUrl: '',
  };
  return sanitizeImageCapture(image);
}

async function ensureImageOriginPermission(url) {
  const originPattern = `${url.protocol}//${url.hostname}/*`;
  const existing = await chrome.permissions.contains({ origins: [originPattern] });
  if (existing) return;
  const granted = await chrome.permissions.request({ origins: [originPattern] });
  if (!granted) {
    throw new Error(`Allow access to ${url.hostname} to save this image.`);
  }
}

function sanitizeImageCapture(value) {
  if (!value || typeof value !== 'object') return null;
  const mimeType = normalizedImageMimeType(value.mimeType, '');
  const base64Data = value.base64Data;
  const name = String(value.name || '').trim().slice(0, 255);
  const sourceUrl = String(value.sourceUrl || '').slice(0, 4096);
  if (
    mimeType == null ||
    !name ||
    typeof base64Data !== 'string' ||
    !base64Data ||
    base64Data.length > MAX_IMAGE_CAPTURE_BASE64_LENGTH ||
    base64Data.length % 4 !== 0 ||
    !/^[A-Za-z0-9+/]*={0,2}$/.test(base64Data)
  ) {
    return null;
  }
  return { name, mimeType, base64Data, sourceUrl };
}

function normalizedImageMimeType(value, pathname) {
  const mimeType = String(value || '').split(';', 1)[0].trim().toLowerCase();
  if (SUPPORTED_IMAGE_MIME_TYPES.has(mimeType)) return mimeType;
  const extension = String(pathname || '').split('.').pop().toLowerCase();
  switch (extension) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    default:
      return null;
  }
}

function imageNameForUrl(url, mimeType) {
  const filename = decodeURIComponent(url.pathname.split('/').pop() || '')
    .replace(/[\x00-\x1f<>:"/\\|?*]/g, ' ')
    .trim();
  if (filename) return filename.slice(0, 255);
  return `Saved image.${imageExtension(mimeType)}`;
}

function imageExtension(mimeType) {
  switch (mimeType) {
    case 'image/jpeg': return 'jpg';
    case 'image/png': return 'png';
    case 'image/gif': return 'gif';
    case 'image/webp': return 'webp';
    default: return 'image';
  }
}

function matchesImageMimeType(buffer, mimeType) {
  const bytes = new Uint8Array(buffer);
  if (mimeType === 'image/png') {
    return bytes.length >= 8 &&
      bytes[0] === 0x89 && bytes[1] === 0x50 &&
      bytes[2] === 0x4e && bytes[3] === 0x47 &&
      bytes[4] === 0x0d && bytes[5] === 0x0a &&
      bytes[6] === 0x1a && bytes[7] === 0x0a;
  }
  if (mimeType === 'image/jpeg') {
    return bytes.length >= 3 &&
      bytes[0] === 0xff && bytes[1] === 0xd8 && bytes[2] === 0xff;
  }
  if (mimeType === 'image/gif') {
    return bytes.length >= 6 &&
      bytes[0] === 0x47 && bytes[1] === 0x49 && bytes[2] === 0x46 &&
      bytes[3] === 0x38 && (bytes[4] === 0x37 || bytes[4] === 0x39) &&
      bytes[5] === 0x61;
  }
  if (mimeType === 'image/webp') {
    return bytes.length >= 12 &&
      bytes[0] === 0x52 && bytes[1] === 0x49 &&
      bytes[2] === 0x46 && bytes[3] === 0x46 &&
      bytes[8] === 0x57 && bytes[9] === 0x45 &&
      bytes[10] === 0x42 && bytes[11] === 0x50;
  }
  return false;
}

function arrayBufferToBase64(buffer) {
  const bytes = new Uint8Array(buffer);
  const chunkSize = 0x8000;
  let binary = '';
  for (let offset = 0; offset < bytes.length; offset += chunkSize) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + chunkSize));
  }
  return btoa(binary);
}

async function setCaptureBadge(tabId, text, color) {
  await chrome.action.setBadgeText({ tabId, text });
  await chrome.action.setBadgeBackgroundColor({ tabId, color });
}

async function openNotes(tabId) {
  const { target, originPattern } = await getGitVaultTarget();
  await registerGitVaultBridge(originPattern);

  let workspaceTab = null;
  if (Number.isInteger(tabId)) {
    try {
      const tab = await chrome.tabs.get(tabId);
      const workspace = GitVaultWorkspace.getWorkspaceDocument(tab.url || '');
      if (workspace) {
        workspaceTab = {
          id: tab.id,
          windowId: tab.windowId,
          kind: workspace.kind,
        };
      }
    } catch (_) {
      // The active page may close while the popup is open.
    }
  }

  if (workspaceTab) {
    const requestId = crypto.randomUUID();
    await chrome.storage.session.set({
      [workspaceStorageKey(requestId)]: {
        ...workspaceTab,
        createdAt: Date.now(),
      },
    });
    target.searchParams.set('gitvault_workspace_request', requestId);
  } else {
    target.searchParams.set('gitvault_open_notes', '1');
  }

  await chrome.tabs.create({ url: target.href, active: true });
  return Boolean(workspaceTab);
}

async function getGitVaultTarget() {
  const { gitvaultUrl } = await chrome.storage.sync.get({ gitvaultUrl: '' });
  if (!gitvaultUrl) {
    await chrome.runtime.openOptionsPage();
    throw new Error('Set the GitVault web app URL in extension settings');
  }

  const target = new URL(gitvaultUrl);
  if (!['http:', 'https:'].includes(target.protocol)) {
    throw new Error('GitVault URL must use HTTP or HTTPS');
  }
  const originPattern = `${target.protocol}//${target.hostname}/*`;
  const permissionGranted = await chrome.permissions.contains({
    origins: [originPattern],
  });
  if (!permissionGranted) {
    await chrome.runtime.openOptionsPage();
    throw new Error('Grant GitVault site access in extension settings first');
  }
  return { target, originPattern };
}

async function registerGitVaultBridge(originPattern) {
  try {
    await chrome.scripting.unregisterContentScripts({
      ids: [BRIDGE_SCRIPT_ID],
    });
  } catch (_) {
    // There may not be a registered script on first use.
  }
  await chrome.scripting.registerContentScripts([
    {
      id: BRIDGE_SCRIPT_ID,
      js: ['bridge.js'],
      matches: [originPattern],
      runAt: 'document_start',
      persistAcrossSessions: true,
    },
  ]);
}

async function returnToWorkspace(requestId) {
  const key = workspaceStorageKey(requestId);
  const values = await chrome.storage.session.get(key);
  const target = values[key];
  if (!target || Date.now() - target.createdAt > 30 * 60 * 1000) {
    await chrome.storage.session.remove(key);
    return workspaceReturnResult(false, false, 'workspace-unavailable');
  }

  try {
    const tab = await chrome.tabs.get(target.id);
    const workspace = GitVaultWorkspace.getWorkspaceDocument(tab.url || '');
    if (!workspace || (target.kind && target.kind !== workspace.kind)) {
      await chrome.storage.session.remove(key);
      return workspaceReturnResult(false, false, 'workspace-unavailable');
    }
    await chrome.windows.update(tab.windowId, { focused: true });
    await chrome.tabs.update(target.id, { active: true });
    const insertion = await insertClipboardTextIntoWorkspace(target.id);
    return workspaceReturnResult(
      true,
      insertion.inserted,
      insertion.inserted ? null : insertion.reason,
    );
  } catch (_) {
    // Keep the copied note available in the clipboard if the document closed.
    await chrome.storage.session.remove(key);
    return workspaceReturnResult(false, false, 'workspace-unavailable');
  }
}

async function insertClipboardTextIntoWorkspace(tabId) {
  try {
    const results = await chrome.scripting.executeScript({
      target: { tabId },
      // The function reads the clipboard inside the isolated extension world.
      // Note text therefore never traverses runtime messages or extension
      // storage. If Chrome denies clipboard access or the editor changes, the
      // existing clipboard-and-paste workflow remains available.
      func: GitVaultWorkspace.insertClipboardTextIntoWorkspace,
    });
    const result = results?.[0]?.result;
    if (result?.inserted === true) {
      return { inserted: true, method: result.method || 'inserted' };
    }
    return {
      inserted: false,
      reason: typeof result?.reason === 'string'
        ? result.reason
        : 'insertion-unavailable',
    };
  } catch (_) {
    return { inserted: false, reason: 'insertion-unavailable' };
  }
}

function workspaceReturnResult(returned, inserted, fallback) {
  return { returned, inserted, fallback };
}

function captureStorageKey(id) {
  return `gitvault_capture_${String(id || '')}`;
}

function workspaceStorageKey(id) {
  return `gitvault_workspace_${String(id || '')}`;
}
