import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/crypto/crypto_manager.dart';
import 'package:gitvault/core/crypto/key_storage.dart';
import 'package:gitvault/core/notes/note_drawing.dart';
import 'package:gitvault/data/models/note.dart';
import 'package:gitvault/data/repositories/notes_repository.dart';
import 'package:hive/hive.dart';

void main() {
  late Directory hiveDirectory;

  setUp(() async {
    hiveDirectory = await Directory.systemTemp.createTemp(
      'gitvault-notes-repository-test-',
    );
    Hive.init(hiveDirectory.path);
  });

  tearDown(() async {
    await Hive.close();
    if (await hiveDirectory.exists()) {
      await hiveDirectory.delete(recursive: true);
    }
  });

  test('note type queries keep archived templates in templates', () async {
    final cryptoManager = CryptoManager();
    final keyStorage = KeyStorage();
    await keyStorage.initialize();
    await keyStorage.storeRootKey(cryptoManager.generateRandomKey());

    final repository = NotesRepository(
      cryptoManager: cryptoManager,
      keyStorage: keyStorage,
    );
    await repository.initialize();

    final regular = await repository.createNote(
      title: 'Regular',
      content: 'Regular body',
    );
    final archivedRegular = await repository.createNote(
      title: 'Archived regular',
      content: 'Archived regular body',
    );
    await repository.updateNote(archivedRegular.copyWith(isArchived: true));
    final template = await repository.createNote(
      title: 'Saved template',
      content: 'Template body',
      isTemplate: true,
    );
    await repository.updateNote(template.copyWith(isArchived: true));

    final activeNotes = await repository.getAllNotes();
    final archivedNotes = await repository.getArchivedNotes();
    final templates = await repository.getTemplates();

    expect(activeNotes.map((note) => note.uuid), [regular.uuid]);
    expect(archivedNotes.map((note) => note.uuid), [archivedRegular.uuid]);
    expect(templates.map((note) => note.uuid), [template.uuid]);
  });

  test('checklist preferences survive encrypted note persistence', () async {
    final cryptoManager = CryptoManager();
    final keyStorage = KeyStorage();
    await keyStorage.initialize();
    await keyStorage.storeRootKey(cryptoManager.generateRandomKey());

    final repository = NotesRepository(
      cryptoManager: cryptoManager,
      keyStorage: keyStorage,
    );
    await repository.initialize();

    final created = await repository.createNote(
      title: 'Packing list',
      content: '- [ ] Jacket',
      background: NoteBackground.grid,
      checklistNewItemsAtTop: true,
      moveCheckedItemsToBottom: true,
    );
    final restored = await repository.getNote(created.uuid);

    expect(restored?.checklistNewItemsAtTop, isTrue);
    expect(restored?.moveCheckedItemsToBottom, isTrue);
    expect(restored?.background, NoteBackground.grid);
  });

  test('R-06 recognized photo text is searchable with the encrypted note',
      () async {
    final repository = await _createRepository();
    final attachment = NoteMediaAttachment(
      id: 'image-1',
      name: 'receipt.png',
      mimeType: 'image/png',
      kind: 'image',
      createdAt: DateTime.utc(2026, 12, 28),
      base64Data: base64Encode([1, 2, 3]),
      recognizedText: 'Quartz Orchard Market',
      ocrProcessed: true,
    );
    final note = await repository.createNote(
      title: 'Receipt photo',
      content: 'Attached receipt',
      mediaAttachments: [attachment.encode()],
    );

    final matches = await repository.searchNotes('orchard');

    expect(matches.map((match) => match.uuid), [note.uuid]);
    final encryptedRecord = Hive.box<String>('notes').get(note.uuid)!;
    expect(encryptedRecord, isNot(contains('Quartz Orchard Market')));
  });

  test('R-05 labels can be created, renamed, and removed from notes', () async {
    final repository = await _createRepository();
    final note = await repository.createNote(
      title: 'Planning',
      content: 'Plan for next week',
      tags: const ['Work'],
    );

    expect(await repository.createLabel('  #Personal  '), ['Personal', 'Work']);
    expect(await repository.renameLabel('work', 'Projects'), [
      'Personal',
      'Projects',
    ]);
    expect((await repository.getNote(note.uuid))?.tags, ['Projects']);

    expect(await repository.deleteLabel('PERSONAL'), ['Projects']);
    expect(await repository.getLabels(), ['Projects']);
    expect((await repository.getNote(note.uuid))?.tags, ['Projects']);
  });

  test('R-05 label manager enforces the 50-label limit', () async {
    final repository = await _createRepository();

    for (var index = 0; index < NotesRepository.maximumLabelCount; index++) {
      await repository.createLabel('Label $index');
    }

    await expectLater(
      repository.createLabel('One too many'),
      throwsA(
        isA<StateError>().having(
          (error) => error.message,
          'message',
          'label_limit_reached',
        ),
      ),
    );
    expect(await repository.getLabels(), hasLength(50));
  });

  test(
      'R-09 trash restore and seven-day expiry preserve the retention boundary',
      () async {
    final repository = await _createRepository();
    final now = DateTime.utc(2026, 12, 28, 12);
    final restorable = await repository.createNote(
      title: 'Recent',
      content: 'Still recoverable',
    );
    final expired = await repository.createNote(
      title: 'Expired',
      content: 'Past the retention window',
    );
    await repository.trashNote(
      restorable.uuid,
      trashedAt: now.subtract(const Duration(days: 6, hours: 23)),
    );
    await repository.trashNote(
      expired.uuid,
      trashedAt: now.subtract(const Duration(days: 7)),
    );

    expect(await repository.purgeExpiredTrash(now: now), 1);
    expect(await repository.getNote(expired.uuid), isNull);
    expect(
      (await repository.getAllStoredNotes())
          .where((note) => note.trashedAt != null)
          .map((note) => note.uuid),
      [restorable.uuid],
    );

    final restored = await repository.restoreFromTrash(restorable.uuid);
    expect(restored?.trashedAt, isNull);
    expect((await repository.getAllNotes()).map((note) => note.uuid), [
      restorable.uuid,
    ]);
  });

  test('R-09/R-16 revisions are saved and media stays encrypted at rest',
      () async {
    final repository = await _createRepository();
    final created = await repository.createNote(
      title: 'Encrypted media',
      content: 'Before edit',
    );
    final edited = await repository.updateNote(
      created.copyWith(content: 'After edit'),
    );
    expect(edited.textRevisions.map((revision) => revision.content), [
      'Before edit',
    ]);

    final attachment = NoteMediaAttachment(
      id: 'media-test',
      name: 'voice-note.bin',
      mimeType: 'audio/wav',
      kind: 'voice',
      createdAt: DateTime.utc(2026, 12, 28),
      base64Data: base64Encode(List<int>.generate(64, (index) => index)),
    );
    final withMedia = await repository.updateNote(
      edited.copyWith(mediaAttachments: [attachment.encode()]),
    );

    final restored = await repository.getNote(withMedia.uuid);
    expect(restored?.decodedMediaAttachments.single.bytes, attachment.bytes);
    final encryptedRecord = Hive.box<String>('notes').get(withMedia.uuid)!;
    expect(encryptedRecord, isNot(contains('"base64Data"')));
    expect(encryptedRecord, isNot(contains(attachment.base64Data)));
  });

  test('AC-003 R-08 image, drawing, and voice media survive encrypted reopen',
      () async {
    final cryptoManager = CryptoManager();
    final keyStorage = KeyStorage();
    await keyStorage.initialize();
    await keyStorage.storeRootKey(cryptoManager.generateRandomKey());

    final repository = NotesRepository(
      cryptoManager: cryptoManager,
      keyStorage: keyStorage,
    );
    await repository.initialize();
    final createdAt = DateTime.utc(2026, 12, 28);
    final attachments = [
      NoteMediaAttachment(
        id: 'image-attachment',
        name: 'photo.png',
        mimeType: 'image/png',
        kind: 'image',
        createdAt: createdAt,
        base64Data: base64Encode([1, 2, 3, 4]),
        recognizedText: 'Private photo text',
        ocrProcessed: true,
      ),
      NoteMediaAttachment(
        id: 'drawing-attachment',
        name: 'drawing.png',
        mimeType: 'image/png',
        kind: 'drawing',
        createdAt: createdAt,
        base64Data: base64Encode([5, 6, 7, 8]),
        drawingData: NoteDrawingDocument(
          strokes: const [
            NoteDrawingStroke(
              tool: NoteDrawingTool.marker,
              colorValue: 0xFF1A73E8,
              width: 5,
              points: [NoteDrawingPoint(x: 0.2, y: 0.8)],
            ),
          ],
        ).encode(),
      ),
      NoteMediaAttachment(
        id: 'voice-attachment',
        name: 'voice.wav',
        mimeType: 'audio/wav',
        kind: 'voice',
        createdAt: createdAt,
        base64Data: base64Encode([9, 10, 11, 12]),
      ),
    ];
    final note = await repository.createNote(
      title: 'Media note',
      content: 'Image, drawing, and voice attachments',
      mediaAttachments:
          attachments.map((attachment) => attachment.encode()).toList(),
    );
    final encryptedRecord = Hive.box<String>('notes').get(note.uuid)!;
    expect(encryptedRecord, isNot(contains('Private photo text')));
    for (final attachment in attachments) {
      expect(encryptedRecord, isNot(contains(attachment.base64Data)));
    }

    await repository.close();
    await Hive.close();
    Hive.init(hiveDirectory.path);

    final reopenedKeyStorage = KeyStorage();
    await reopenedKeyStorage.initialize();
    final reopenedRepository = NotesRepository(
      cryptoManager: CryptoManager(),
      keyStorage: reopenedKeyStorage,
    );
    await reopenedRepository.initialize();
    final restored = await reopenedRepository.getNote(note.uuid);

    expect(
      restored?.decodedMediaAttachments.map((attachment) => attachment.kind),
      ['image', 'drawing', 'voice'],
    );
    expect(
      restored?.decodedMediaAttachments.map((attachment) => attachment.bytes),
      attachments.map((attachment) => attachment.bytes),
    );
    expect(restored?.recognizedImageText, 'Private photo text');
    final restoredDrawing = restored?.decodedMediaAttachments
        .firstWhere((attachment) => attachment.kind == 'drawing');
    expect(
      NoteDrawingDocument.tryDecode(restoredDrawing?.drawingData)
          ?.strokes
          .single
          .tool,
      NoteDrawingTool.marker,
    );
  });
}

Future<NotesRepository> _createRepository() async {
  final cryptoManager = CryptoManager();
  final keyStorage = KeyStorage();
  await keyStorage.initialize();
  await keyStorage.storeRootKey(cryptoManager.generateRandomKey());

  final repository = NotesRepository(
    cryptoManager: cryptoManager,
    keyStorage: keyStorage,
  );
  await repository.initialize();
  return repository;
}
