const queueKey = 'gitvault_note_capture_queue_v1';
const acknowledgedCaptureIds = new Set();
const captureId = new URL(window.location.href).searchParams.get(
  'gitvault_capture_id',
);

if (captureId) {
  removeCaptureIdFromUrl();
  void retrieveAndQueueCapture(captureId);
}

window.addEventListener('message', (event) => {
  if (event.origin !== window.location.origin || typeof event.data !== 'string') {
    return;
  }
  try {
    const message = JSON.parse(event.data);
    if (
      message?.source === 'gitvault-app' &&
      message.type === 'workspaceCopied' &&
      typeof message.requestId === 'string'
    ) {
      void chrome.runtime.sendMessage({
        type: 'workspaceCopied',
        requestId: message.requestId,
      });
      return;
    }
    if (message?.source !== 'gitvault-app' || message.type !== 'captureAck') {
      return;
    }
    if (typeof message.id === 'string') acknowledgedCaptureIds.add(message.id);
    void chrome.runtime.sendMessage({
      type: 'captureAck',
      id: message.id,
    });
  } catch (_) {
    // Ignore messages that do not use the GitVault bridge format.
  }
});

async function retrieveAndQueueCapture(id) {
  const capture = await requestCapture(id);
  if (!capture || capture.id !== id) return;

  let storedInPageQueue = false;
  try {
    const queue = readQueue();
    if (!queue.some((item) => item.id === capture.id)) queue.push(capture);
    sessionStorage.setItem(queueKey, JSON.stringify(queue.slice(-5)));
    storedInPageQueue = true;
  } catch (_) {
    // Image payloads can exceed the page's sessionStorage quota. The extension
    // still owns a temporary copy, so post directly and retry while Flutter
    // starts instead of reducing the image to a URL-only note.
  }

  postCapture(capture);
  if (!storedInPageQueue) retryUnqueuedCapture(capture);
}

function postCapture(capture) {
  window.postMessage(
    JSON.stringify({
      source: 'gitvault-chrome-extension',
      type: 'capture',
      capture,
    }),
    window.location.origin,
  );
  void chrome.runtime.sendMessage({ type: 'captureQueued', id: capture.id });
}

function retryUnqueuedCapture(capture, attempt = 0) {
  if (acknowledgedCaptureIds.has(capture.id) || attempt >= 60) return;
  window.setTimeout(() => {
    if (acknowledgedCaptureIds.has(capture.id)) return;
    postCapture(capture);
    retryUnqueuedCapture(capture, attempt + 1);
  }, 250);
}

async function requestCapture(id) {
  for (let attempt = 0; attempt < 12; attempt += 1) {
    try {
      const response = await chrome.runtime.sendMessage({
        type: 'gitvault-bridge-ready',
        id,
      });
      if (response?.capture) return response.capture;
    } catch (_) {
      // The service worker may still be starting after the app tab opens.
    }
    await delay(150);
  }
  return null;
}

function removeCaptureIdFromUrl() {
  const url = new URL(window.location.href);
  url.searchParams.delete('gitvault_capture_id');
  window.history.replaceState(
    window.history.state,
    '',
    `${url.pathname}${url.search}${url.hash}`,
  );
}

function delay(milliseconds) {
  return new Promise((resolve) => window.setTimeout(resolve, milliseconds));
}

function readQueue() {
  const raw = sessionStorage.getItem(queueKey);
  if (!raw) return [];
  try {
    const value = JSON.parse(raw);
    return Array.isArray(value) ? value.filter((item) => item?.id) : [];
  } catch (_) {
    return [];
  }
}
