# GitVault Note Capture for Chrome

This Manifest V3 extension saves selected text, a readable webpage capture, or
an image as a new GitVault note. It also opens a blank GitVault note from the
popup or page context menu.

## Install for development

1. Open `chrome://extensions` and enable **Developer mode**.
2. Select **Load unpacked** and choose this directory.
3. Open the extension’s settings, enter the URL of the GitVault web app, and
   allow site access for that origin.
4. On a page, select text and use the extension popup or right-click **Save
   selection to GitVault**. Use **Save webpage to GitVault** to capture the
   readable page text, description, and safe HTTP(S) links. Right-click an
   image and choose **Save image to GitVault** to save its bytes as an
   encrypted image attachment. The first image from an origin may prompt for
   access to that image host. Use **New blank note** when you want to start a
   note without a capture.
5. GitVault opens in a new tab. If the vault is locked, unlock it to finish
   saving the note.

The extension sends captures only to the GitVault origin you configured. Page
captures are limited to 250,000 characters and exclude scripts and form
controls. Image captures support PNG, JPEG, GIF, and WebP files up to 3 MB.
Image bytes travel through the temporary extension bridge and become encrypted
GitVault note attachments; the image URL is kept only as optional source
metadata.

## Use notes with Google Docs and Slides

1. While a Google Docs or Slides document is open, select the GitVault extension and choose **Browse GitVault notes**.
2. GitVault opens its Notes feed in a new tab. Unlock the vault if asked, then open the note you want.
3. Use **Copy to Google Docs** or **Copy to Google Slides** from the note menu. The extension returns focus to the original document; paste the copied text there.

The extension stores only a temporary request ID and the document tab ID for this workflow. The app reads and decrypts notes after the vault is unlocked. Note text is copied by GitVault to the system clipboard and is not sent to or stored by the extension.
