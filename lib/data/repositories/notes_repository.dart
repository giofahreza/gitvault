import 'dart:convert';
import 'dart:typed_data';
import 'package:hive/hive.dart';
import 'package:uuid/uuid.dart';

import '../../core/crypto/crypto_manager.dart';
import '../../core/crypto/key_storage.dart';
import '../models/note.dart';
import 'sync_tombstone_store.dart';

class JournalNoteResult {
  final Note note;
  final bool created;

  const JournalNoteResult({required this.note, required this.created});
}

/// Repository for managing encrypted notes (separate from vault entries)
class NotesRepository {
  static const _labelCatalogUuid = '__gitvault_label_catalog_v1__';
  static const maximumLabelCount = 50;
  static const trashRetentionPeriod = Duration(days: 7);
  // All repository instances in the foreground isolate share the same Hive
  // box. Serializing mutations prevents an older encryption/write operation
  // from finishing after a newer one and replacing it.
  static Future<void> _writeQueue = Future<void>.value();

  final CryptoManager _cryptoManager;
  final KeyStorage _keyStorage;
  final Uuid _uuid = const Uuid();

  late Box<String> _notesBox;
  bool _isInitialized = false;
  bool _hasPurgedExpiredTrash = false;
  Future<void>? _initializeFuture;

  NotesRepository({
    required CryptoManager cryptoManager,
    required KeyStorage keyStorage,
  })  : _cryptoManager = cryptoManager,
        _keyStorage = keyStorage;

  /// Initialize the notes storage
  Future<void> initialize() async {
    if (!_isInitialized) {
      _initializeFuture ??= _openNotesBox();
      try {
        await _initializeFuture;
      } catch (_) {
        _initializeFuture = null;
        rethrow;
      }
    }

    if (!_hasPurgedExpiredTrash) {
      _hasPurgedExpiredTrash = true;
      try {
        await purgeExpiredTrash();
      } catch (_) {
        _hasPurgedExpiredTrash = false;
        rethrow;
      }
    }
  }

  Future<void> _openNotesBox() async {
    _notesBox = await Hive.openBox<String>('notes');
    _isInitialized = true;
  }

  /// Create a new note
  Future<Note> createNote({
    required String title,
    required String content,
    int formatVersion = 2,
    NoteColor color = NoteColor.white,
    NoteBackground background = NoteBackground.none,
    bool isPinned = false,
    List<String> tags = const [],
    List<String> aliases = const [],
    bool isChecklist = false,
    List<ChecklistItem> checklistItems = const [],
    bool checklistNewItemsAtTop = false,
    bool moveCheckedItemsToBottom = false,
    DateTime? journalDate,
    DateTime? reminderAt,
    String reminderRecurrence = 'none',
    List<String> mediaAttachments = const [],
    bool isArchived = false,
    DateTime? createdAt,
    DateTime? modifiedAt,
    int? sortOrder,
    bool isTemplate = false,
    void Function()? beforeCommit,
  }) async {
    final now = DateTime.now();
    final nextSortOrder = sortOrder ?? await _getNextSortOrder();
    final note = Note(
      uuid: _uuid.v4(),
      title: title,
      content: content,
      formatVersion: formatVersion,
      color: color,
      background: background,
      isPinned: isPinned,
      tags: tags,
      aliases: aliases,
      isChecklist: isChecklist,
      checklistItems: checklistItems,
      checklistNewItemsAtTop: checklistNewItemsAtTop,
      moveCheckedItemsToBottom: moveCheckedItemsToBottom,
      journalDate: journalDate == null ? null : journalDay(journalDate),
      reminderAt: reminderAt,
      reminderRecurrence: reminderRecurrence,
      mediaAttachments: mediaAttachments,
      isTemplate: isTemplate,
      isArchived: isArchived,
      sortOrder: nextSortOrder,
      createdAt: createdAt ?? now,
      modifiedAt: modifiedAt ?? createdAt ?? now,
    );

    await _saveNote(note, beforeCommit: beforeCommit);
    return note;
  }

  /// Update an existing note
  Future<Note> updateNote(Note note) {
    return _enqueueWrite(() async {
      final current = await getNote(note.uuid);
      final updated = _withTextHistory(
        current,
        note.copyWith(modifiedAt: DateTime.now()),
      );
      await _writeNote(updated);
      return updated;
    });
  }

  /// Update only when the stored note still has the version the caller read.
  Future<Note?> updateNoteIfUnchanged(
    Note note, {
    required DateTime expectedModifiedAt,
    void Function()? beforeCommit,
  }) {
    return _enqueueWrite(() async {
      final current = await getNote(note.uuid);
      if (current == null ||
          !current.modifiedAt.isAtSameMomentAs(expectedModifiedAt)) {
        return null;
      }
      final updated = _withTextHistory(
        current,
        note.copyWith(modifiedAt: DateTime.now()),
      );
      await _writeNote(updated, beforeCommit: beforeCommit);
      return updated;
    });
  }

  /// Delete a note
  Future<void> deleteNote(String uuid, {DateTime? deletedAt}) async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }
    final deletionTime = deletedAt ?? DateTime.now();
    await _enqueueWrite(() async {
      await _notesBox.delete(uuid);
      await SyncTombstoneStore.recordDeletion(uuid, deletedAt: deletionTime);
    });
  }

  /// Delete only when the stored note still has the version the caller read.
  Future<bool> deleteNoteIfUnchanged(
    String uuid, {
    required DateTime expectedModifiedAt,
    DateTime? deletedAt,
    void Function()? beforeCommit,
  }) {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }
    return _enqueueWrite(() async {
      final current = await getNote(uuid);
      if (current == null ||
          !current.modifiedAt.isAtSameMomentAs(expectedModifiedAt)) {
        return false;
      }
      beforeCommit?.call();
      await _notesBox.delete(uuid);
      await SyncTombstoneStore.recordDeletion(
        uuid,
        deletedAt: deletedAt ?? DateTime.now(),
      );
      return true;
    });
  }

  /// Move a note to Trash while retaining its encrypted record for seven days.
  Future<Note?> trashNote(String uuid, {DateTime? trashedAt}) {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }
    return _enqueueWrite(() async {
      final current = await getNote(uuid);
      if (current == null || current.trashedAt != null) return current;

      final now = DateTime.now();
      final updated = current.copyWith(
        trashedAt: (trashedAt ?? now).toUtc(),
        modifiedAt: now,
      );
      await _writeNote(updated);
      return updated;
    });
  }

  /// Restore a note from Trash without changing whether it was archived.
  Future<Note?> restoreFromTrash(String uuid) {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }
    return _enqueueWrite(() async {
      final current = await getNote(uuid);
      if (current == null || current.trashedAt == null) return current;

      final updated = current.copyWith(
        trashedAt: null,
        modifiedAt: DateTime.now(),
      );
      await _writeNote(updated);
      return updated;
    });
  }

  /// Permanently remove notes whose seven-day Trash window has elapsed.
  Future<int> purgeExpiredTrash({DateTime? now}) async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }
    final cutoff = (now ?? DateTime.now()).subtract(trashRetentionPeriod);
    final expired = (await getAllStoredNotes())
        .where(
          (note) => note.trashedAt != null && !note.trashedAt!.isAfter(cutoff),
        )
        .map((note) => note.uuid)
        .toList();
    for (final uuid in expired) {
      await deleteNote(uuid, deletedAt: now);
    }
    return expired.length;
  }

  /// Save a note (for sync engine)
  Future<void> saveNote(Note note) async {
    await _saveNote(note);
  }

  /// Merge OCR metadata into the current note without replacing newer edits.
  Future<bool> saveRecognizedImageText(Note indexedNote) {
    return _enqueueWrite(() async {
      final current = await getNote(indexedNote.uuid);
      if (current == null) return false;

      final indexedAttachments = <String, NoteMediaAttachment>{};
      for (final encoded in indexedNote.mediaAttachments) {
        final attachment = NoteMediaAttachment.tryDecode(
          encoded,
          validateData: false,
        );
        if (attachment != null && attachment.ocrProcessed) {
          indexedAttachments[attachment.id] = attachment;
        }
      }
      if (indexedAttachments.isEmpty) return false;

      var changed = false;
      final mergedAttachments = current.mediaAttachments.map((encoded) {
        final attachment = NoteMediaAttachment.tryDecode(
          encoded,
          validateData: false,
        );
        if (attachment == null || attachment.ocrProcessed) return encoded;
        final indexed = indexedAttachments[attachment.id];
        if (indexed == null || indexed.base64Data != attachment.base64Data) {
          return encoded;
        }
        changed = true;
        return attachment
            .copyWith(
              recognizedText: indexed.recognizedText,
              ocrProcessed: true,
            )
            .encode();
      }).toList();
      if (!changed) return false;

      await _writeNote(
        current.copyWith(
          mediaAttachments: mergedAttachments,
          modifiedAt: DateTime.now(),
        ),
      );
      return true;
    });
  }

  /// Save a remotely synced note only if it is still newer when the write
  /// reaches the front of the local mutation queue.
  ///
  /// The sync engine may have read the note just before the editor autosaved.
  /// Re-checking here prevents that stale sync decision from overwriting the
  /// editor's newer work.
  Future<bool> saveNoteIfNewer(Note note) {
    return _enqueueWrite(() async {
      final local = await getNote(note.uuid);
      if (local != null && !note.modifiedAt.isAfter(local.modifiedAt)) {
        return false;
      }

      await _writeNote(_withTextHistory(local, note));
      return true;
    });
  }

  Note _withTextHistory(Note? current, Note next) {
    if (current == null) return next;

    final history = <String>{...current.textHistory, ...next.textHistory};
    if (current.markdownContent != next.markdownContent) {
      history.add(
        NoteTextRevision(
          savedAt: current.modifiedAt,
          content: current.markdownContent,
        ).encode(),
      );
    }
    final revisions = history.toList();
    if (revisions.length > 50) {
      revisions.removeRange(0, revisions.length - 50);
    }
    return next.copyWith(textHistory: revisions);
  }

  /// Get a single note by UUID
  Future<Note?> getNote(String uuid) async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }

    final base64Encoded = _notesBox.get(uuid);
    if (base64Encoded == null) return null;

    final rootKey = await _keyStorage.getRootKey();
    if (rootKey == null) {
      throw StateError('No root key found');
    }

    final encryptedBytes = base64Decode(base64Encoded);
    final encryptedBox = EncryptedBox.fromBytes(encryptedBytes);
    final decryptedPadded = await _cryptoManager.decryptXChaCha20(
      box: encryptedBox,
      key: rootKey,
    );
    final decryptedBytes = _cryptoManager.removeRandomPadding(decryptedPadded);
    final jsonString = utf8.decode(decryptedBytes);
    final json = jsonDecode(jsonString) as Map<String, dynamic>;

    return Note.fromJson(json);
  }

  /// Get all notes
  Future<List<Note>> getAllNotes() async {
    final notes = await getAllStoredNotes();

    // Filter out archived notes
    final activeNotes = notes
        .where((note) =>
            !note.isArchived && !note.isTemplate && note.trashedAt == null)
        .toList();

    // Sort: pinned first, then by sortOrder asc, then createdAt desc as tiebreaker
    activeNotes.sort((a, b) {
      if (a.isPinned != b.isPinned) {
        return a.isPinned ? -1 : 1;
      }
      final orderCmp = a.sortOrder.compareTo(b.sortOrder);
      if (orderCmp != 0) return orderCmp;
      return b.createdAt.compareTo(a.createdAt);
    });

    return activeNotes;
  }

  /// Get every locally stored note, including archived notes.
  ///
  /// Sync must use this method so archiving a note does not accidentally make
  /// it disappear from the remote index.
  Future<List<Note>> getAllStoredNotes() async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }

    final notes = <Note>[];
    for (final uuid in _notesBox.keys) {
      try {
        final note = await getNote(uuid as String);
        if (note != null) {
          notes.add(note);
        }
      } catch (e) {
        // Skip corrupted notes
      }
    }

    return notes;
  }

  /// Get all archived notes
  Future<List<Note>> getArchivedNotes() async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }

    final notes = <Note>[];
    for (final uuid in _notesBox.keys) {
      try {
        final note = await getNote(uuid as String);
        if (note != null &&
            note.isArchived &&
            !note.isTemplate &&
            note.trashedAt == null) {
          notes.add(note);
        }
      } catch (e) {
        // Skip corrupted notes
      }
    }

    notes.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
    return notes;
  }

  /// Get notes in Trash, ordered by most recently trashed.
  Future<List<Note>> getTrashNotes() async {
    await purgeExpiredTrash();
    final notes = (await getAllStoredNotes())
        .where((note) => note.trashedAt != null && !note.isTemplate)
        .toList();
    notes.sort((a, b) => b.trashedAt!.compareTo(a.trashedAt!));
    return notes;
  }

  /// Search notes by title or content
  Future<List<Note>> searchNotes(String query) async {
    final allNotes = await getAllNotes();
    if (query.isEmpty) return allNotes;

    final lowerQuery = query.toLowerCase();
    return allNotes.where((note) {
      return note.title.toLowerCase().contains(lowerQuery) ||
          note.content.toLowerCase().contains(lowerQuery) ||
          note.tags.any((tag) => tag.toLowerCase().contains(lowerQuery)) ||
          note.recognizedImageText.toLowerCase().contains(lowerQuery);
    }).toList();
  }

  /// Get all unique tags
  Future<List<String>> getAllTags() async {
    final allNotes = await getAllNotes();
    final tags = <String>{};
    for (final note in allNotes) {
      tags.addAll(note.tags);
    }
    return tags.toList()..sort();
  }

  Future<List<String>> getLabels() async {
    await initialize();
    final catalog = await getNote(_labelCatalogUuid);
    final labels = <String>{};
    if (catalog != null && catalog.content.isNotEmpty) {
      final decoded = jsonDecode(catalog.content);
      if (decoded is List) labels.addAll(decoded.whereType<String>());
    }
    for (final note in await getAllStoredNotes()) {
      if (note.uuid != _labelCatalogUuid) labels.addAll(note.tags);
    }
    return labels.toList()
      ..sort(
          (left, right) => left.toLowerCase().compareTo(right.toLowerCase()));
  }

  Future<List<String>> createLabel(String value) async {
    final label = _normalizeLabel(value);
    final labels = await getLabels();
    if (labels
        .any((existing) => existing.toLowerCase() == label.toLowerCase())) {
      throw StateError('label_already_exists');
    }
    if (labels.length >= maximumLabelCount) {
      throw StateError('label_limit_reached');
    }
    final updated = [...labels, label]..sort();
    await _saveLabelCatalog(updated);
    return updated;
  }

  Future<List<String>> renameLabel(String oldValue, String newValue) async {
    final oldLabel = _normalizeLabel(oldValue);
    final newLabel = _normalizeLabel(newValue);
    final labels = await getLabels();
    final oldIndex = labels.indexWhere(
      (label) => label.toLowerCase() == oldLabel.toLowerCase(),
    );
    if (oldIndex < 0) throw StateError('label_not_found');
    if (labels.any((label) =>
        label.toLowerCase() == newLabel.toLowerCase() &&
        label.toLowerCase() != oldLabel.toLowerCase())) {
      throw StateError('label_already_exists');
    }

    for (final note in await getAllStoredNotes()) {
      if (note.uuid == _labelCatalogUuid ||
          !note.tags
              .any((tag) => tag.toLowerCase() == oldLabel.toLowerCase())) {
        continue;
      }
      final tags = <String>[];
      for (final tag in note.tags) {
        final replacement =
            tag.toLowerCase() == oldLabel.toLowerCase() ? newLabel : tag;
        if (!tags.any((existing) =>
            existing.toLowerCase() == replacement.toLowerCase())) {
          tags.add(replacement);
        }
      }
      await updateNote(note.copyWith(tags: tags));
    }

    labels[oldIndex] = newLabel;
    labels.sort();
    await _saveLabelCatalog(labels);
    return labels;
  }

  Future<List<String>> deleteLabel(String value) async {
    final label = _normalizeLabel(value);
    final labels = await getLabels();
    labels.removeWhere(
        (existing) => existing.toLowerCase() == label.toLowerCase());
    for (final note in await getAllStoredNotes()) {
      if (note.uuid == _labelCatalogUuid ||
          !note.tags.any((tag) => tag.toLowerCase() == label.toLowerCase())) {
        continue;
      }
      await updateNote(
        note.copyWith(
          tags: note.tags
              .where((tag) => tag.toLowerCase() != label.toLowerCase())
              .toList(),
        ),
      );
    }
    await _saveLabelCatalog(labels);
    return labels;
  }

  String _normalizeLabel(String value) {
    final label = value.trim().replaceFirst(RegExp(r'^#'), '');
    if (label.isEmpty || label.length > 80) {
      throw ArgumentError.value(value, 'value', 'label must be 1–80 chars');
    }
    return label;
  }

  Future<void> _saveLabelCatalog(List<String> labels) async {
    if (labels.length > maximumLabelCount) {
      throw StateError('label_limit_reached');
    }
    await initialize();
    final current = await getNote(_labelCatalogUuid);
    final now = DateTime.now();
    final catalog = (current ??
            Note(
              uuid: _labelCatalogUuid,
              title: 'GitVault labels',
              content: '[]',
              formatVersion: 2,
              isTemplate: true,
              createdAt: now,
              modifiedAt: now,
            ))
        .copyWith(
      content: jsonEncode(labels),
      modifiedAt: now,
    );
    await saveNote(catalog);
  }

  /// Get reusable encrypted note templates.
  Future<List<Note>> getTemplates() async {
    final templates = (await getAllStoredNotes())
        .where((note) => note.isTemplate && note.uuid != _labelCatalogUuid)
        .toList();
    templates.sort((left, right) => left.title.compareTo(right.title));
    return templates;
  }

  Future<Note?> findJournalNote(DateTime date) async {
    final day = journalDay(date);
    for (final note in await getAllStoredNotes()) {
      final journalDate = note.journalDate;
      if (!note.isTemplate &&
          journalDate != null &&
          journalDay(journalDate) == day) {
        return note;
      }
    }
    return null;
  }

  /// Return the journal note for [date], creating it atomically when absent.
  Future<JournalNoteResult> getOrCreateJournalNote({
    required DateTime date,
    required String title,
    required String content,
    List<String> tags = const ['journal'],
    List<String> aliases = const [],
    NoteColor color = NoteColor.white,
    void Function()? beforeCommit,
  }) {
    final day = journalDay(date);
    return _enqueueWrite(() async {
      for (final key in _notesBox.keys) {
        final note = await getNote(key as String);
        final journalDate = note?.journalDate;
        if (note != null &&
            !note.isTemplate &&
            journalDate != null &&
            journalDay(journalDate) == day) {
          return JournalNoteResult(note: note, created: false);
        }
      }

      final now = DateTime.now();
      final note = Note(
        uuid: _uuid.v4(),
        title: title,
        content: content,
        formatVersion: 2,
        color: color,
        tags: tags,
        aliases: aliases,
        journalDate: day,
        sortOrder: await _getNextSortOrder(),
        createdAt: now,
        modifiedAt: now,
      );
      await _writeNote(note, beforeCommit: beforeCommit);
      return JournalNoteResult(note: note, created: true);
    });
  }

  /// Reorder notes by updating sortOrder for each UUID in the given order
  Future<void> reorderNotes(List<String> uuidOrder) async {
    for (int i = 0; i < uuidOrder.length; i++) {
      final note = await getNote(uuidOrder[i]);
      if (note != null && note.sortOrder != i) {
        final updated = note.copyWith(
          sortOrder: i,
          modifiedAt: DateTime.now(),
        );
        await _saveNote(updated);
      }
    }
  }

  /// Get the next available sortOrder value
  Future<int> _getNextSortOrder() async {
    int maxOrder = -1;
    for (final uuid in _notesBox.keys) {
      try {
        final note = await getNote(uuid as String);
        if (note != null && note.sortOrder > maxOrder) {
          maxOrder = note.sortOrder;
        }
      } catch (_) {}
    }
    return maxOrder + 1;
  }

  Future<void> _saveNote(Note note, {void Function()? beforeCommit}) async {
    await _enqueueWrite(() => _writeNote(note, beforeCommit: beforeCommit));
  }

  Future<void> _writeNote(Note note, {void Function()? beforeCommit}) async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }

    final rootKey = await _keyStorage.getRootKey();
    if (rootKey == null) {
      throw StateError('No root key found. User must set up vault first.');
    }

    final jsonString = note.toJsonString();
    final jsonBytes = utf8.encode(jsonString);
    final paddedBytes =
        _cryptoManager.addRandomPadding(Uint8List.fromList(jsonBytes));
    final encryptedBox = await _cryptoManager.encryptXChaCha20(
      data: paddedBytes,
      key: rootKey,
    );
    final encryptedBytes = encryptedBox.toBytes();
    final base64Encoded = base64Encode(encryptedBytes);

    // Encryption and queue waits are asynchronous. Revalidate access at the
    // persistence boundary, after those waits and before starting the write.
    beforeCommit?.call();
    await _notesBox.put(note.uuid, base64Encoded);
  }

  Future<T> _enqueueWrite<T>(Future<T> Function() operation) {
    final scheduled = _writeQueue.then((_) => operation());
    _writeQueue = scheduled.then<void>(
      (_) {},
      onError: (_, __) {},
    );
    return scheduled;
  }

  /// Get note count
  Future<int> getNoteCount() async {
    if (!_isInitialized) {
      throw StateError('NotesRepository not initialized');
    }
    return _notesBox.length;
  }

  /// Close the notes box
  Future<void> close() async {
    if (_isInitialized) {
      await _writeQueue;
      await _notesBox.close();
      _isInitialized = false;
      _initializeFuture = null;
    }
  }
}

DateTime journalDay(DateTime date) =>
    DateTime.utc(date.year, date.month, date.day);
