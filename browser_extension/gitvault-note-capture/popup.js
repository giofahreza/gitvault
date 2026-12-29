const status = document.querySelector('#status');
const selectionButton = document.querySelector('#save-selection');
const pageButton = document.querySelector('#save-page');
const blankNoteButton = document.querySelector('#new-blank-note');
const notesButton = document.querySelector('#open-notes');
const settingsButton = document.querySelector('#open-settings');

selectionButton.addEventListener('click', () => saveCapture('selection'));
pageButton.addEventListener('click', () => saveCapture('page'));
blankNoteButton.addEventListener('click', newBlankNote);
notesButton.addEventListener('click', openNotes);
settingsButton.addEventListener('click', () => chrome.runtime.openOptionsPage());

async function openNotes() {
  status.textContent = 'Opening GitVault Notes…';
  notesButton.disabled = true;
  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    const response = await chrome.runtime.sendMessage({
      type: 'open-notes',
      tabId: tab?.id,
    });
    if (!response?.ok) {
      throw new Error(response?.error || 'Could not open GitVault Notes.');
    }
    status.textContent = response.workspace
      ? 'GitVault Notes opened. Copy a note to return to this document, then paste.'
      : 'GitVault Notes opened in a new tab.';
  } catch (error) {
    status.textContent = error.message || String(error);
  } finally {
    notesButton.disabled = false;
  }
}

async function saveCapture(kind) {
  status.textContent = 'Reading page…';
  setCaptureButtonsDisabled(true);
  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab?.id) throw new Error('No active page is available.');
    const [page] = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: GitVaultCapture.readPageCapture,
      args: [kind],
    });
    const capture = page?.result;
    if (!capture || (kind === 'selection' && !capture.content)) {
      throw new Error('Select some text first, or choose Save full page.');
    }
    const response = await chrome.runtime.sendMessage({
      type: 'capture',
      capture: { ...capture, id: crypto.randomUUID() },
    });
    if (!response?.ok) throw new Error(response?.error || 'Could not open GitVault.');
    status.textContent = 'Opened GitVault. Unlock it if asked to finish saving.';
  } catch (error) {
    status.textContent = error.message || String(error);
  } finally {
    setCaptureButtonsDisabled(false);
  }
}

async function newBlankNote() {
  status.textContent = 'Opening a blank note…';
  setCaptureButtonsDisabled(true);
  try {
    const response = await chrome.runtime.sendMessage({
      type: 'capture',
      capture: {
        id: crypto.randomUUID(),
        title: '',
        sourceUrl: '',
        content: '',
        action: 'blank',
      },
    });
    if (!response?.ok) {
      throw new Error(response?.error || 'Could not open GitVault.');
    }
    status.textContent = 'Opened GitVault. Unlock it to start your note.';
  } catch (error) {
    status.textContent = error.message || String(error);
  } finally {
    setCaptureButtonsDisabled(false);
  }
}

function setCaptureButtonsDisabled(disabled) {
  selectionButton.disabled = disabled;
  pageButton.disabled = disabled;
  blankNoteButton.disabled = disabled;
}
