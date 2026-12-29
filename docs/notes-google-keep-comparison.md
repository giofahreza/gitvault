Source: discussion conclusion

# GitVault Notes Google Keep Parity Requirements

## Goal

Bring GitVault Notes to functional and layout parity with the stable Google Keep features captured in this comparison. Keep sharing, collaboration, and experimental or time-sensitive AI features out of scope, and retain GitVault's existing Markdown, knowledge-note, and encrypted-storage capabilities.

## Requirements and decisions

- [x] **R-01 — Keep-like feed and capture.** On supported GitVault targets, present a Keep-like Notes feed with quick text-note and checklist capture, search, pinned and unpinned cards, grid and list layouts, and direct navigation to Labels, Reminders, and Archive. Keep the layout usable across supported screen widths and touch or pointer input.
- [x] **R-02 — Text editing and formatting.** Let users edit ordinary text notes with direct text selection and formatting for bold, italic, underline, H1, and H2. Preserve existing Markdown notes and GitVault's Markdown import/export behavior when notes are edited and reopened.
- [x] **R-03 — Checklists.** Let users create a checklist directly or convert a text note to a checklist. Let users toggle checklist items from the note card, reorder and indent items, and configure whether new items go to the top or bottom and whether checked items move to the bottom.
- [x] **R-04 — Pinning, position, and backgrounds.** Preserve pin/unpin and note positioning. Provide a Keep-like palette of note colors and backgrounds, and allow color changes on individual notes and through bulk actions.
- [x] **R-05 — Labels and bulk actions.** Provide a global label manager with create, rename, delete, and label filtering. Support up to 50 labels. Let users select multiple notes and apply labels, colors, archive, or delete actions to the selection.
- [x] **R-06 — Search and filters.** Search note titles and content, then refine results by note type, label, recognized category (including the documented books, music, and travel categories), color, reminder status, and URL presence. Search for English text contained in attached photos using OCR.
- [x] **R-07 — Reminders.** Let users add a date, time, and recurrence to a note. Provide a Reminders view and scheduled notifications. Integrate reminders with Google Tasks and Calendar where the supported APIs and account authorization permit it.
- [x] **R-08 — Images, drawings, and recordings.** Let users create image notes, attach images to text notes, create drawing notes, draw over attached images, and record voice notes. Store and sync note media under the same encryption guarantees as note content.
- [x] **R-09 — Archive, Trash, and history.** Keep archive and restore behavior. Add a Trash view where deleted notes can be restored for seven days. Provide editor Undo/Redo and user-accessible downloadable text version history; text history does not need to include image changes.
- [x] **R-10 — Import and export.** Provide a downloadable export of notes and their media, and an importer for Google Takeout Keep exports so users can migrate existing Keep notes into GitVault.
- [x] **R-11 — Google Docs and Slides.** Let users access GitVault notes from supported Google Docs and Slides workflows and copy a note into Google Docs.
- [x] **R-12 — Browser capture.** Provide a Chrome extension that can save selected page content or a full web page into a GitVault note.
- [x] **R-13 — Android widgets.** Provide Android home-screen widgets for a single note, a note collection, and quick note capture.
- [x] **R-14 — Keyboard workflows.** Provide a visible keyboard-shortcuts help surface and shortcuts for note navigation, creating notes and lists, search, archive, Trash, pinning, and checklist editing.
- [x] **R-15 — Text selection popup.** Keep text selection available in the note title and body editor without showing a floating selection/context menu when text is selected. The empty `contextMenuBuilder` in `lib/features/notes/note_editor_screen.dart` suppresses Flutter's selection toolbar, but Flutter web delegates native context menus to the browser. The browser's `contextmenu` event can reach its DOM-backed text fields outside Flutter's toolbar handling, so the web implementation now prevents that event only on the active editor's title, template-name, and Markdown-body fields. It installs the document listener while an editor is open and removes it when the last editor closes. Shift+Arrow selection remains available. Widget and web tests cover selection, field targeting, and listener cleanup; live Chrome and Android 15 emulator checks confirmed selection and popup suppression in the title and body.
- [x] **R-16 — Preserve GitVault capabilities and security.** Keep templates, daily notes, aliases, backlinks, the knowledge graph, Markdown import/export, and encrypted note persistence working as the Keep-like UI and data model expand. New note fields and attachments must remain backward-compatible with existing notes and participate in encrypted sync.

## Current implementation status

The checked requirements have implementation coverage. Focused tests cover checklist interactions, search and filters, bulk label/color/archive/Trash actions, label manager create/rename/delete/filter, the 50-label limit, Trash/history, encrypted media, drawing over attached images, archive restore, keyboard shortcuts, and Android reminder scheduling arguments. The latest full Flutter suite passed 186 tests. Focused analysis of the changed reminder, widget, and sync test files reports no issues. Release builds for web and Android passed after the Notes screen focus update. R-06 OCR runs on-device through ML Kit on Android, Windows OCR on Windows, Apple Vision on macOS, and Tesseract on Linux. Web OCR uses Tesseract.js in the browser; it loads the OCR engine and English model from CDNs on first use, while image bytes stay in the browser. Linux installations need Tesseract and its English language data. The following requirements remain partial because external setup or live-device verification is still needed:

| Requirement | Current coverage | Remaining work |
| --- | --- | --- |
| R-08 — Images, drawings, and recordings | `test/device_recovery_approval_test.dart` pushes a note with image, drawing, and voice attachments through `SyncEngine`, checks that the remote note bytes do not contain the title, OCR text, or attachment base64, then restores it into a second device-local store and verifies media bytes and the drawing's source image reference. | Manually verify the same encrypted sync workflow on two supported devices with configured GitHub Sync. |
| R-07 — Reminders | Note reminders, recurrence, the Reminders view, and local scheduled notifications are implemented. `test/note_reminder_service_test.dart` covers recurrence calculations, permission grant/denial, active reminder scheduling, timezone and recurrence metadata, and stale reminder cleanup. `integration_test/note_reminder_delivery_test.dart` verifies Android 15 permission, timed delivery, and cancellation through the native notification plugin. `test/google_reminder_sync_service_test.dart` covers Google Tasks and Calendar reconciliation, time zones, recurrence, stale-record cleanup, and payload limits. `test/google_reminder_auto_sync_test.dart` covers title/body edits, retry, and duplicate notifications. | Configure a Google Cloud OAuth client and verify sign-in plus a real Tasks/Calendar sync on an authorized account. |
| R-11 — Google Docs and Slides | The Chrome extension can open the GitVault Notes feed from a Docs or Slides tab. After the user unlocks GitVault and copies a note, the extension returns focus to the originating document for paste. A short-lived request ID and tab ID cross the extension bridge; note text stays in GitVault until GitVault copies it to the system clipboard. Automated bridge tests cover the handoff. On 2026-12-28, the local web release UI copied a note's title and body through both Google Docs and Google Slides actions. | Run the extension workflow in signed-in Chrome with real Docs and Slides documents. Confirm both destinations, paste, and return focus. |
| R-13 — Android widgets | Quick capture, single-note, and selected-note collection widgets are implemented. Their note snapshots are AES-GCM encrypted with an AndroidKeyStore key, and saved-note edits/trash update widget data. Single-note and collection pinning carry the snapshot and assigned widget ID through Android's pin-success callback to an internal receiver, which stores the snapshot and renders the widget. On the Android 15 Google/Nexus Launcher AVD, collection and single-note widgets rendered their selected note and opened its editor when tapped; quick capture rendered and opened note creation. | No remaining Android 15 launcher check. Programmatic pinning uses Android 8.0+ (`requestPinAppWidget`); Android 6–7.1 show an unsupported-version message. |

GitVault's Notes feed and editor were manually exercised in a local web release session on 2026-12-28. A side-by-side comparison against current Google Keep references in signed-in web and Android sessions remains outstanding. Widget tests and the Android 15 launcher check cover interactions, but they do not establish pixel-level parity.

### Google reminder sync setup and limits

Google reminder sync is one-way from active GitVault reminders. Changes made in Google do not update encrypted GitVault notes. The remote task/event IDs are stored locally in encrypted KeyStorage so GitVault only updates or removes records it created. Because these IDs are device-local, connect and sync from one device to avoid duplicate remote records from multiple devices.

Before enabling the integration for a build:

1. In a Google Cloud project, enable the Google Tasks API and Google Calendar API and configure the OAuth consent screen.
2. Allow the requested scopes: `email`, `https://www.googleapis.com/auth/tasks`, `https://www.googleapis.com/auth/calendar.events`, and `https://www.googleapis.com/auth/calendar.settings.readonly`.
3. For Android, register an OAuth Android client for the application ID and the signing certificate used by the build.
4. For web, register a web OAuth client with the deployed app origin and pass its client ID as `--dart-define=GOOGLE_OAUTH_WEB_CLIENT_ID=<client-id>` when building. Without this define, the app explains that web Google publishing is not configured. `GOOGLE_OAUTH_SERVER_CLIENT_ID` is only used by non-web Google Sign-In builds when a server client ID is needed.

GitVault sends reminder titles and full note text to the connected Google account as plain text; the Reminders screen discloses this before connection and while connected. Google Tasks only supports a date-only due value, so the exact reminder time and recurrence are written in the task notes and Calendar event. Calendar uses the account's valid IANA time zone when its settings are readable. One-time events retain their RFC3339 offset if that setting is unavailable. The Calendar API requires an IANA zone for recurring events, so recurring events use UTC as a fallback in that case. Real-account OAuth and API behavior remain unverified in this workspace.

R-06 validation in this work: repository search finds OCR text saved with an encrypted note, OCR failures remain retryable, and a Chromium check recognized generated English text. Android and web release builds passed. Linux desktop compilation was not available locally because Tesseract and Leptonica development packages are absent; Windows and macOS builds were not run here.

## QA test cases

No linked QA test-case source was supplied or found in the repository. The verification checklist below is derived from these requirements and records which implementation checks have passed and which manual workflows remain.

## Implementation steps

- [x] **I-01 — Map persistence and sync contracts for R-02–R-10 and R-16.** Use `lib/data/models/note.dart` and `lib/data/repositories/notes_repository.dart` as the confirmed model and repository entry points. Locate and document the existing encrypted serialization, sync, and migration paths before adding rich text, reminders, media, Trash state, or history fields.
- [x] **I-02 — Add backward-compatible note data and focused model/repository tests for R-02–R-10 and R-16.** Reuse the current `Note` serialization and `NotesRepository` write queue. Keep existing Markdown notes readable and ensure new fields/media remain encrypted through persistence and sync.
- [x] **I-03 — Rework the feed, navigation, and quick capture for R-01 and R-04.** Extend `lib/features/notes/notes_screen.dart`, preserving the existing pinned/unpinned feed, grid/list state, archive route, and note-card actions while adding Keep-like capture and navigation.
- [x] **I-04 — Implement Keep-like text and checklist editing for R-02 and R-03.** Extend `lib/features/notes/note_editor_screen.dart` and `lib/features/notes/knowledge_markdown_view.dart`; reuse the existing Markdown parser, preview, and task-list representation while adding direct formatting and interactive list operations.
- [x] **I-05 — Add label management, bulk actions, backgrounds, and filtered search for R-04–R-06.** Reuse `Note.tags`, current note colors, and repository search as a starting point. Add persistent label management and query/filter behavior without removing aliases or current search coverage. OCR is available on Android, web, Windows, macOS, and Linux, with Linux system dependencies documented.
- [x] **I-06 — Add reminders and scheduling for R-07.** Extend the note model/repository and Notes navigation, then wire scheduled notifications and supported Google Tasks/Calendar APIs through platform services. Real-account OAuth/API verification remains in the verification checklist.
- [x] **I-07 — Add encrypted media support for R-08.** Define attachment metadata and encrypted file storage, then connect image, drawing, image-markup, and audio capture flows to note persistence and sync.
- [x] **I-08 — Add recoverable deletion and history for R-09.** Extend deletion state and repository queries to support a seven-day Trash lifecycle, restore, editor Undo/Redo, and downloadable text revisions while preserving sync tombstones and archive behavior.
- [x] **I-09 — Add migration and productivity integrations for R-10–R-14.** Takeout import/export, Chrome capture, shortcut help, the Docs/Slides extension handoff, Google reminder sync, and Android widgets are implemented. Live Google-account verification for reminders and Docs/Slides remains in the verification checklist.
- [x] **I-10 — Preserve and verify R-15 and R-16.** Keep the hidden selection popup in the title and body editor and run regression checks for Markdown, templates, daily notes, aliases, backlinks, graph navigation, encryption, and sync.

## Verification

- [x] Run the repository's full `flutter test` suite after each related implementation phase; add focused widget, model, repository, parser, and sync tests for the new behaviors.
- [x] Build supported app targets using the commands documented in `README.md`: `flutter build web --release` and `flutter build apk --release`.
- [x] Verify recognized photo text participates in repository search, failed OCR stays retryable, and the browser Tesseract engine recognizes generated English text.
- [x] Run focused Chrome extension bridge tests for opening Notes from Docs/Slides, returning focus after copy, and keeping note content out of the extension message with `node --test browser_extension/gitvault-note-capture/test/workspace_bridge.test.js`.
- [x] Test GitVault's Notes deep-link parser for the extension launch request and malformed request IDs with `flutter test test/note_capture_bridge_test.dart`.
- [ ] Manually compare the Notes feed and editor against current Google Keep references on web and Android, including quick capture, navigation, cards, grid/list behavior, and responsive layout.
- [x] Verify Notes grid/list switching and one-, two-, and three-column responsive breakpoints with widget tests.
- [x] Verify checklist creation/conversion, tap-to-toggle, reorder, indentation, and both checklist placement settings with the widget and parser tests.
- [x] Verify label manager create/rename/delete/filter, the 50-label limit, and multi-select label/color/archive/Trash actions with widget and repository tests.
- [x] Manually verify label creation/rename/delete, filtering, the 50-label limit, multi-select, and batch label/color/archive/Trash actions in the local web release UI on 2026-12-28. The manager reached 50 of 50 labels and disabled Create label; two selected notes were archived together and two others were moved to Trash together.
- [x] Verify search across note titles and content, note types, labels, Books/Music/Travel categories, colors, reminders, URLs, and OCR-recognized English photo text with widget and repository tests.
- [x] Verify one-time, daily, weekly, and monthly reminder date calculations with `flutter test test/note_reminder_service_test.dart`.
- [x] Verify Android notification permission, timed reminder delivery, native cancellation, recurrence metadata, and timezone on an Android 15 emulator with `env JAVA_HOME=/usr/lib/jvm/java-17-openjdk /tmp/flutter/bin/flutter drive -d emulator-5554 --driver=test_driver/integration_test.dart --target=integration_test/note_reminder_delivery_test.dart`.
- [x] Verify fake-service Google Tasks/Calendar publishing, recurring event time zones, one-time recurrence clearing, Tasks-list recovery, serialized connection operations, and Unicode payload bounds with `flutter test test/google_reminder_sync_service_test.dart`.
- [x] Verify automatic reminder publishing observes title/body edits, retries failures, and suppresses duplicate concurrent notifications with `flutter test test/google_reminder_auto_sync_test.dart`.
- [ ] Verify Google sign-in and Google Tasks/Calendar synchronization with an authorized account and configured API credentials. Setup and the web `GOOGLE_OAUTH_WEB_CLIENT_ID` build define are documented above.
- [x] Verify image, drawing, and voice attachments survive encrypted repository reopen and remain encrypted at rest with repository tests.
- [x] Verify drawing over an attached image preserves the source image, stores editable strokes, and replaces the note's displayed attachment using `flutter test test/widget_test.dart --plain-name 'R-08 drawing over an image preserves its source attachment'`.
- [x] Verify image, drawing, and voice media sync through the encrypted GitHub Sync engine between independent device stores with `flutter test test/device_recovery_approval_test.dart --plain-name 'encrypted media sync restores a note on a second device'`.
- [ ] Manually verify encrypted media sync on two supported devices with configured GitHub Sync.
- [x] Verify editor Undo/Redo and revision viewing with widget tests, and Trash restore/expiry boundaries with repository tests.
- [x] Verify archive restore and Trash restore from their screens with the R-09 widget test.
- [x] Manually verify downloaded text history in the local web release UI on 2026-12-28. After editing a test note, Text version history showed Version 1 and downloaded `History-manual-test-history.md`.
- [x] Verify Android single-note, note-collection, and quick-capture widgets pin, render, and open their expected Notes destinations on an Android 15 Google/Nexus Launcher.
- [x] Verify keyboard shortcut help and note/checklist/search/pin/archive/Trash/navigation shortcuts with widget tests.
- [x] Manually verify a synthetic Google Keep Takeout ZIP imports a note with its text, pin, and label state in the local web release UI on 2026-12-28. The same session downloaded the notes/media export as `gitvault-notes.zip`, containing Markdown files for the local notes.
- [x] Manually verify the note editor's Copy to Google Docs and Copy to Google Slides actions put the note title and body on the clipboard in the local web release UI on 2026-12-28.
- [ ] Verify signed-in Docs/Slides extension workflows and Chrome capture on their supported platforms. These still need signed-in Chrome and real destination documents.
- [x] Verify selecting text on a phone and selecting text with keyboard input on desktop keeps selection available and does not show the floating selection menu.
- [x] Verify existing Markdown import/export, templates, daily notes, aliases, backlinks, graph navigation, and encrypted sync continue to work.

## Out of scope

- [x] Sharing notes with other users and collaboration features.
- [x] Gemini list-generation and voice-based AI note-generation features, which are experimental or time-sensitive in the comparison.

## Source references

This plan is based on the GitVault source evidence in the original comparison and Google Keep Help pages for [note editing](https://support.google.com/keep/answer/2888246?hl=en), [lists](https://support.google.com/keep/answer/6395451?hl=en), [organization](https://support.google.com/keep/answer/6191044?hl=en), [search](https://support.google.com/keep/answer/2888263?hl=en), [reminders](https://support.google.com/keep/answer/3187168?hl=en), [image notes](https://support.google.com/keep/answer/6395566?hl=en), [drawings](https://support.google.com/keep/answer/6395656?hl=en), [archive](https://support.google.com/keep/answer/6262765?hl=en), [version history](https://support.google.com/keep/answer/13820887?hl=en), [Docs and Slides](https://support.google.com/keep/answer/7298487?hl=en), [browser capture](https://support.google.com/keep/answer/3003125?hl=en), [Android widgets](https://support.google.com/keep/answer/13302793?hl=en), and [keyboard shortcuts](https://support.google.com/keep/answer/12862970?hl=en).
