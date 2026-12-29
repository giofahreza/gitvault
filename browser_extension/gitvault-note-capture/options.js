const urlInput = document.querySelector('#gitvault-url');
const saveButton = document.querySelector('#save-settings');
const status = document.querySelector('#status');

chrome.storage.sync.get({ gitvaultUrl: '' }).then(({ gitvaultUrl }) => {
  urlInput.value = gitvaultUrl;
});

saveButton.addEventListener('click', async () => {
  status.textContent = '';
  let target;
  try {
    target = new URL(urlInput.value.trim());
  } catch (_) {
    status.textContent = 'Enter a complete GitVault web app URL.';
    return;
  }
  if (!['http:', 'https:'].includes(target.protocol)) {
    status.textContent = 'The GitVault URL must use HTTP or HTTPS.';
    return;
  }

  const originPattern = `${target.protocol}//${target.hostname}/*`;
  try {
    const granted = await chrome.permissions.request({
      origins: [originPattern],
    });
    if (!granted) {
      status.textContent = 'Site access was not granted.';
      return;
    }
    await chrome.storage.sync.set({ gitvaultUrl: target.href });
    status.textContent = `Ready to capture to ${target.origin}.`;
  } catch (error) {
    status.textContent = `Could not save settings: ${error.message || error}`;
  }
});
