import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';

import 'package:gitvault/core/auth/pin_auth.dart';
import 'package:gitvault/core/crypto/crypto_manager.dart';
import 'package:gitvault/core/crypto/key_storage.dart';
import 'package:gitvault/core/notes/knowledge_index.dart';
import 'package:gitvault/core/notes/note_drawing.dart';
import 'package:gitvault/core/providers/providers.dart';
import 'package:gitvault/core/services/note_ui_settings_store.dart';
import 'package:gitvault/data/models/note.dart';
import 'package:gitvault/data/models/vault_entry.dart';
import 'package:gitvault/data/repositories/notes_repository.dart';
import 'package:gitvault/features/notes/knowledge_graph_screen.dart';
import 'package:gitvault/features/notes/note_editor_screen.dart';
import 'package:gitvault/features/notes/note_labels_screen.dart';
import 'package:gitvault/features/notes/notes_screen.dart';
import 'package:gitvault/features/onboarding/onboarding_screen.dart';
import 'package:gitvault/features/settings/settings_screen.dart';
import 'package:gitvault/features/ssh/ssh_screen.dart';
import 'package:gitvault/features/totp/totp_codes_page.dart';
import 'package:gitvault/features/vault/vault_screen.dart';
import 'package:gitvault/main.dart' show MainScreen;
import 'package:gitvault/utils/auto_bullet.dart';
import 'package:gitvault/utils/recovery_phrase_grid.dart';

void main() {
  late Directory hiveDirectory;

  setUpAll(() async {
    hiveDirectory = Directory.systemTemp.createTempSync('gitvault-widget-');
    Hive.init(hiveDirectory.path);
  });

  tearDownAll(() async {
    final binding = TestWidgetsFlutterBinding.ensureInitialized();
    await binding.runAsync(Hive.close);
    hiveDirectory.deleteSync(recursive: true);
  });

  test('GitHub credential revision survives provider container disposal', () {
    final sourceRevision = KeyStorage.githubCredentialsRevision;
    final originalRevision = sourceRevision.value;
    final firstContainer = ProviderContainer();

    try {
      final firstRevision =
          firstContainer.read(githubCredentialsRevisionProvider);
      expect(firstRevision.value, originalRevision);

      sourceRevision.value = originalRevision + 1;
      expect(firstRevision.value, originalRevision + 1);

      firstContainer.dispose();
      sourceRevision.value = originalRevision + 2;

      final secondContainer = ProviderContainer();
      try {
        final secondRevision =
            secondContainer.read(githubCredentialsRevisionProvider);
        expect(secondRevision.value, originalRevision + 2);

        sourceRevision.value = originalRevision + 3;
        expect(secondRevision.value, originalRevision + 3);
      } finally {
        secondContainer.dispose();
      }
    } finally {
      sourceRevision.value = originalRevision;
    }
  });

  testWidgets(
    'note editor autosaves shortly after an immediate edit',
    (WidgetTester tester) async {
      final repository = _RecordingNotesRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NoteEditorDialog()),
        ),
      );

      final fields = find.byType(TextField);
      expect(fields, findsNWidgets(2));
      expect(find.text('Not saved yet'), findsOneWidget);

      await tester.enterText(fields.at(1), 'Saved without waiting');
      await tester.pump();
      expect(find.text('Not saved yet · Save now'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();

      expect(repository.savedNote?.content, 'Saved without waiting');
      expect(find.text('Saved'), findsOneWidget);
      final backlinks = tester.widget<IconButton>(
        find.byWidgetPredicate(
          (widget) => widget is IconButton && widget.tooltip == 'Backlinks',
        ),
      );
      expect(backlinks.onPressed, isNotNull);
    },
  );

  testWidgets('note title and body hide the floating selection menu',
      (WidgetTester tester) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(
              _RecordingNotesRepository(),
            ),
          ],
          child: const MaterialApp(home: NoteEditorDialog()),
        ),
      );

      final fields =
          tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields, hasLength(2));
      expect(fields.every((field) => field.contextMenuBuilder != null), isTrue);
      for (var index = 0; index < fields.length; index++) {
        final fieldFinder = find.byType(TextField).at(index);
        final controller = fields[index].controller!;
        controller.text = 'Select this text';
        await tester.showKeyboard(fieldFinder);
        controller.selection =
            TextSelection.collapsed(offset: controller.text.length);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.pump();
        expect(controller.selection.isCollapsed, isFalse);
        expect(controller.selection.extentOffset, controller.text.length - 1);

        final editableFinder = find.descendant(
          of: fieldFinder,
          matching: find.byType(EditableText),
        );
        final editable = tester.state<EditableTextState>(editableFinder);
        final menu = fields[index].contextMenuBuilder!(
          tester.element(fieldFinder),
          editable,
        );
        expect(menu, isA<SizedBox>());
        final emptyMenu = menu as SizedBox;
        expect(emptyMenu.width, 0);
        expect(emptyMenu.height, 0);
        expect(editable.showToolbar(), isTrue);
        await tester.pump();
        expect(find.text('Copy'), findsNothing);
      }
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });

  testWidgets(
      'R-03 checklist preview reorders, indents, and applies placement settings',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final note = Note(
      uuid: 'editor-tasks',
      title: 'Packing list',
      content: '- [ ] First task\n- [ ] Second task',
      formatVersion: 2,
      createdAt: now,
      modifiedAt: now,
    );
    final repository = _RecordingNotesRepository([note]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(home: NoteEditorDialog(note: note)),
      ),
    );
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Move item down').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Indent item').first);
    await tester.pumpAndSettle();
    expect(
      repository.savedNote?.content,
      '  - [ ] Second task\n- [ ] First task',
    );

    await tester.tap(find.widgetWithText(ListTile, 'Checklist settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).at(0));
    await tester.tap(find.byType(Switch).at(1));
    await tester.tap(find.text('Done'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Unsaved changes · Save now'));
    await tester.pumpAndSettle();

    expect(
      repository.savedNote?.content,
      '  - [ ] Second task\n- [ ] First task',
    );
    expect(repository.savedNote?.checklistNewItemsAtTop, isTrue);
    expect(repository.savedNote?.moveCheckedItemsToBottom, isTrue);

    await tester.tap(find.byTooltip('Add checklist item'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(
      repository.savedNote?.content,
      '- [ ] \n  - [ ] Second task\n- [ ] First task',
    );
  });

  testWidgets('R-03 converts an ordinary note into an interactive checklist',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final note = Note(
      uuid: 'convert-checklist',
      title: 'Packing list',
      content: 'Passport\nPhone charger\n- Travel adapter',
      formatVersion: 2,
      createdAt: now,
      modifiedAt: now,
    );
    final repository = _RecordingNotesRepository([note]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(home: NoteEditorDialog(note: note)),
      ),
    );

    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Convert to checklist'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();

    expect(find.byType(Checkbox), findsNWidgets(3));
    expect(find.text('Passport'), findsOneWidget);
    expect(find.text('Phone charger'), findsOneWidget);
    expect(find.text('Travel adapter'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(
      repository.savedNote?.content,
      '- [ ] Passport\n- [ ] Phone charger\n- [ ] Travel adapter',
    );
  });

  testWidgets('R-05 label manager creates a label from the empty state',
      (WidgetTester tester) async {
    final repository = _RecordingNotesRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NoteLabelsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Create label'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Work');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('Work'), findsOneWidget);
    expect(find.text('1 of 50 labels'), findsOneWidget);
    expect(repository.labels, contains('Work'));
  });

  testWidgets('R-05 label manager filters, renames, and deletes a label',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final note = _note('label-ui', 'Planning note', now).copyWith(
      tags: const ['Work'],
    );
    final repository = _RecordingNotesRepository([note]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NoteLabelsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('1 note'), findsOneWidget);
    await tester.tap(find.text('Work'));
    await tester.pumpAndSettle();
    expect(find.text('Planning note'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Label actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Rename label'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Projects');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Projects'), findsOneWidget);
    expect(repository.notes['label-ui']?.tags, ['Projects']);

    await tester.tap(find.byTooltip('Label actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete label'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete').last);
    await tester.pumpAndSettle();
    expect(find.text('Projects'), findsNothing);
    expect(repository.notes['label-ui']?.tags, isEmpty);
  });

  testWidgets('R-05 bulk archive applies to every selected note',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final repository = _RecordingNotesRepository([
      _note('bulk-archive-first', 'First note', now),
      _note('bulk-archive-second', 'Second note', now),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('First note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second note'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Archive selected notes'));
    await tester.pumpAndSettle();
    expect(repository.notes['bulk-archive-first']?.isArchived, isTrue);
    expect(repository.notes['bulk-archive-second']?.isArchived, isTrue);
  });

  testWidgets('R-05 bulk delete moves every selected note to Trash',
      (WidgetTester tester) async {
    const widgetChannel = MethodChannel('com.giofahreza.gitvault/notes_widget');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      widgetChannel,
      (_) async => null,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(widgetChannel, null);
    });
    final now = DateTime.utc(2026, 8, 9);
    final repository = _RecordingNotesRepository([
      _note('bulk-trash-first', 'First note', now),
      _note('bulk-trash-second', 'Second note', now),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('First note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second note'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Move selected notes to Trash'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to Trash').last);
    await tester.pumpAndSettle();
    expect(repository.trashedUuids, ['bulk-trash-first', 'bulk-trash-second']);
    expect(repository.notes['bulk-trash-first']?.trashedAt, isNotNull);
    expect(repository.notes['bulk-trash-second']?.trashedAt, isNotNull);
  });

  testWidgets('R-09 editor undo and redo restore text edits',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final note = _note('history-editor', 'History', now).copyWith(
      content: 'Before edit',
      formatVersion: 2,
    );
    final repository = _RecordingNotesRepository([note]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(home: NoteEditorDialog(note: note)),
      ),
    );
    await tester.pumpAndSettle();

    final bodyField = find.byType(TextField).at(1);
    await tester.enterText(bodyField, 'After edit');
    await tester.pump();
    expect(tester.widget<TextField>(bodyField).controller?.text, 'After edit');

    await tester.tap(find.byTooltip('Undo'));
    await tester.pump();
    expect(tester.widget<TextField>(bodyField).controller?.text, 'Before edit');

    await tester.tap(find.byTooltip('Redo'));
    await tester.pump();
    expect(tester.widget<TextField>(bodyField).controller?.text, 'After edit');
  });

  testWidgets('R-09 text version history shows saved revisions and download',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final now = DateTime.utc(2026, 8, 9);
    final note = _note('history-view', 'History', now).copyWith(
      content: 'Current body',
      textHistory: [
        NoteTextRevision(
          savedAt: now.subtract(const Duration(days: 1)),
          content: 'Earlier body',
        ).encode(),
      ],
    );
    final repository = _RecordingNotesRepository([note]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(home: NoteEditorDialog(note: note)),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Text version history'));
    await tester.pumpAndSettle();
    expect(find.text('Text version history'), findsOneWidget);
    expect(find.text('Version 1'), findsOneWidget);
    expect(find.text('Download history'), findsOneWidget);

    await tester.tap(find.text('Version 1'));
    await tester.pumpAndSettle();
    expect(find.text('Earlier body'), findsOneWidget);
  });

  testWidgets('R-09 archive restore and Trash restore work from their screens',
      (WidgetTester tester) async {
    final now = DateTime.now();
    final archived = _note('archive-restore', 'Archived note', now).copyWith(
      isArchived: true,
    );
    final trashed = _note('trash-restore', 'Trashed note', now).copyWith(
      trashedAt: now,
    );
    final repository = _RecordingNotesRepository([archived, trashed]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Archived notes'));
    await tester.pumpAndSettle();
    expect(find.text('Archived Notes'), findsOneWidget);
    expect(find.text('Archived note'), findsOneWidget);
    await tester.tap(find.byTooltip('Unarchive'));
    await tester.pumpAndSettle();
    expect(repository.notes['archive-restore']?.isArchived, isFalse);

    Navigator.of(tester.element(find.text('Archived Notes'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();
    expect(find.text('Trashed note'), findsOneWidget);
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect(repository.notes['trash-restore']?.trashedAt, isNull);
  });

  testWidgets(
    'note editor supports an immediate manual save',
    (WidgetTester tester) async {
      final repository = _RecordingNotesRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NoteEditorDialog()),
        ),
      );

      await tester.enterText(
        find.byType(TextField).at(1),
        'Manually saved immediately',
      );
      await tester.pump();
      await tester.tap(find.text('Not saved yet · Save now'));
      await tester.pump();
      await tester.pump();

      expect(repository.savedNote?.content, 'Manually saved immediately');
      expect(find.text('Saved'), findsOneWidget);
    },
  );

  test('task list auto bullet continues as an unchecked task', () {
    expect(AutoBullet.detectBulletPrefix('- [ ] Open item'), '- [ ] ');
    expect(AutoBullet.getNextBullet('- [x] '), '- [ ] ');
    expect(AutoBullet.getNextBullet('  * [X] '), '  * [ ] ');
    expect(AutoBullet.isEmptyBullet('- [ ] '), isTrue);
  });

  testWidgets(
    'template picker opens a seeded Markdown draft and preserves metadata',
    (WidgetTester tester) async {
      final repository = _RecordingNotesRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NotesScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Add note'));
      await tester.pumpAndSettle();
      expect(find.text('Create note'), findsOneWidget);
      expect(find.text('Meeting'), findsOneWidget);

      await tester.tap(find.text('Meeting'));
      await tester.pumpAndSettle();

      final fields = tester.widgetList<TextField>(find.byType(TextField));
      expect(fields.first.controller?.text, startsWith('Meeting - '));
      expect(fields.last.controller?.text, contains('## Decisions'));

      await tester.pump(const Duration(milliseconds: 700));
      await tester.pump();
      expect(repository.savedNote?.tags, contains('meeting'));
      expect(repository.savedNote?.content, contains('## Actions'));
      expect(repository.savedNote?.formatVersion, 2);
    },
  );

  testWidgets(
    'populated note fields keep stable accessibility labels',
    (WidgetTester tester) async {
      final now = DateTime.utc(2026, 8, 11);
      final note = Note(
        uuid: 'accessible-note',
        title: 'Accessible title',
        content: '# Accessible body',
        formatVersion: 2,
        createdAt: now,
        modifiedAt: now,
      );
      final repository = _RecordingNotesRepository([note]);
      final semantics = tester.ensureSemantics();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(home: NoteEditorDialog(note: note)),
        ),
      );
      await tester.pump();

      expect(_semanticsWidgetWithLabel('Title'), findsOneWidget);
      expect(_semanticsWidgetWithLabel('Write Markdown'), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, 'A title');
      await tester.enterText(find.byType(TextField).last, 'A body');
      await tester.pump();

      expect(find.text('Title'), findsNothing);
      expect(find.text('Write Markdown...'), findsNothing);
      semantics.dispose();
    },
  );

  testWidgets(
    'empty note fields do not duplicate their accessibility labels',
    (WidgetTester tester) async {
      final repository = _RecordingNotesRepository();
      final semantics = tester.ensureSemantics();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NoteEditorDialog()),
        ),
      );
      await tester.pump();

      expect(_semanticsWidgetWithLabel('Title'), findsOneWidget);
      expect(_semanticsWidgetWithLabel('Write Markdown'), findsOneWidget);
      semantics.dispose();
    },
  );

  testWidgets(
    'adding a note tag waits for the dialog exit animation',
    (WidgetTester tester) async {
      final now = DateTime.utc(2026, 8, 11);
      final note = Note(
        uuid: 'tagged-note',
        title: 'Incident review',
        content: '# Incident review',
        formatVersion: 2,
        createdAt: now,
        modifiedAt: now,
      );
      final repository = _RecordingNotesRepository([note]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(home: NoteEditorDialog(note: note)),
        ),
      );
      await tester.pump();

      await tester.tap(find.byTooltip('Add tag'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Tag name'), 'Ops');
      await tester.tap(find.widgetWithText(FilledButton, 'Add'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();

      expect(find.text('Ops'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Markdown toolbar inserts syntax and preview renders headings',
    (WidgetTester tester) async {
      final repository = _RecordingNotesRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(
            home: NoteEditorDialog(initialContent: '# Heading\n\nBody'),
          ),
        ),
      );

      await tester.tap(find.text('Preview'));
      await tester.pumpAndSettle();
      expect(find.text('Heading'), findsOneWidget);
      expect(find.text('Body'), findsOneWidget);
      expect(find.byType(SelectableText), findsNothing);

      await tester.tap(find.text('Edit'));
      await tester.pump();
      await tester.enterText(find.byType(TextField).last, '');
      await tester.tap(find.byTooltip('Bold'));
      await tester.pump();

      final content = tester.widget<TextField>(find.byType(TextField).last);
      expect(content.controller?.text, '**bold text**');
    },
  );

  testWidgets(
    'AC-004 drawing editor exposes tools, colors, width, and editing actions',
    (WidgetTester tester) async {
      final repository = _RecordingNotesRepository();
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NoteEditorDialog()),
        ),
      );

      await tester.tap(find.byTooltip('Create drawing'));
      await tester.pumpAndSettle();

      expect(find.text('Pen'), findsOneWidget);
      expect(find.text('Marker'), findsOneWidget);
      expect(find.text('Highlighter'), findsOneWidget);
      expect(find.text('Eraser'), findsOneWidget);
      expect(find.bySemanticsLabel('Red drawing color'), findsOneWidget);
      expect(find.text('Width'), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byTooltip('Undo stroke'), findsOneWidget);
      expect(find.byTooltip('Clear drawing'), findsOneWidget);

      await tester.tap(find.text('Eraser'));
      await tester.pump();
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Eraser'))
            .selected,
        isTrue,
      );
    },
  );

  testWidgets('R-08 drawing over an image preserves its source attachment',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    final now = DateTime.utc(2026, 12, 29);
    final image = NoteMediaAttachment(
      id: 'drawing-source-image',
      name: 'Photo.png',
      mimeType: 'image/png',
      kind: 'image',
      createdAt: now,
      base64Data: base64Encode(File('web/favicon.png').readAsBytesSync()),
    );
    final repository = _RecordingNotesRepository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(
          home: NoteEditorDialog(
            initialTitle: 'Photo note',
            initialContent: '![Photo](gitvault-attachment://${image.id})',
            initialMediaAttachments: [image.encode()],
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('Draw on image'));
    await tester.pumpAndSettle();
    expect(find.text('Draw on an image'), findsOneWidget);

    await tester.tap(find.text('Photo.png').last);
    await tester.pumpAndSettle();
    expect(find.text('Draw on image'), findsOneWidget);
    expect(find.byType(Image), findsWidgets);

    final canvas = find.descendant(
      of: find.byType(Dialog).last,
      matching: find.byWidgetPredicate(
        (widget) => widget is GestureDetector && widget.onPanStart != null,
      ),
    );
    await tester.drag(canvas, const Offset(90, 45));
    await tester.tap(find.text('Save drawing'));
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(find.text('Draw on image'), findsNothing);

    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();

    final saved = repository.savedNote;
    expect(saved, isNotNull);
    final drawing = saved!.decodedMediaAttachments.singleWhere(
      (attachment) => attachment.kind == 'drawing',
    );
    final drawingDocument = NoteDrawingDocument.tryDecode(drawing.drawingData);
    expect(drawingDocument?.backgroundAttachmentId, image.id);
    expect(drawingDocument?.strokes, isNotEmpty);
    expect(saved.markdownContent, contains(drawing.id));
    expect(saved.markdownContent, isNot(contains(image.id)));
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('AC-001 Android note editor exposes Take photo',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final repository = _RecordingNotesRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NoteEditorDialog()),
        ),
      );

      expect(find.byTooltip('Take photo'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('AC-005 editable drawing attachments reopen stored strokes',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 12, 29);
    final drawing = NoteMediaAttachment(
      id: 'editable-drawing',
      name: 'Drawing.png',
      mimeType: 'image/png',
      kind: 'drawing',
      createdAt: now,
      base64Data: base64Encode([1, 2, 3]),
      drawingData: const NoteDrawingDocument(
        strokes: [
          NoteDrawingStroke(
            tool: NoteDrawingTool.pen,
            colorValue: 0xFF000000,
            width: 4,
            points: [NoteDrawingPoint(x: 0.25, y: 0.75)],
          ),
        ],
      ).encode(),
    );
    final note = _note('editable-drawing', 'Editable drawing', now).copyWith(
      mediaAttachments: [drawing.encode()],
    );
    final repository = _RecordingNotesRepository([note]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: MaterialApp(home: NoteEditorDialog(note: note)),
      ),
    );

    await tester.tap(find.text('Drawing.png'));
    await tester.pumpAndSettle();

    expect(find.text('Drawing'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.ancestor(
              of: find.descendant(
                of: find.byType(Dialog),
                matching: find.byIcon(Icons.undo),
              ),
              matching: find.byType(IconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
  });

  testWidgets(
    'editing a legacy checklist persists canonical Markdown',
    (WidgetTester tester) async {
      final now = DateTime.utc(2026, 8, 1);
      final legacy = Note(
        uuid: 'legacy-note',
        title: 'Legacy tasks',
        content: '',
        isChecklist: true,
        checklistItems: const [
          ChecklistItem(text: 'Open task'),
          ChecklistItem(text: 'Completed task', isChecked: true),
        ],
        createdAt: now,
        modifiedAt: now,
      );
      final repository = _RecordingNotesRepository([legacy]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(home: NoteEditorDialog(note: legacy)),
        ),
      );

      final contentField = find.byType(TextField).last;
      expect(
        tester.widget<TextField>(contentField).controller?.text,
        '- [ ] Open task\n- [x] Completed task',
      );
      await tester.enterText(
        contentField,
        '- [x] Open task\n- [x] Completed task',
      );
      await tester.pump();
      await tester.tap(find.text('Unsaved changes · Save now'));
      await tester.pumpAndSettle();

      expect(repository.savedNote?.formatVersion, 2);
      expect(repository.savedNote?.isChecklist, isFalse);
      expect(repository.savedNote?.checklistItems, isEmpty);
      expect(repository.savedNote?.content, startsWith('- [x] Open task'));
    },
  );

  testWidgets(
    'opening a heading link positions the editor at that heading',
    (WidgetTester tester) async {
      const content = '# First\nOne\n\n# Second\nTwo\n';
      final now = DateTime.utc(2026, 8, 1);
      final note = Note(
        uuid: 'linked-note',
        title: 'Linked note',
        content: content,
        formatVersion: 2,
        createdAt: now,
        modifiedAt: now,
      );
      final repository = _RecordingNotesRepository([note]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(
            home: NoteEditorDialog(note: note, initialHeading: 'Second'),
          ),
        ),
      );
      await tester.pump();

      final field = tester.widget<TextField>(find.byType(TextField).last);
      expect(
        field.controller?.selection.baseOffset,
        content.indexOf('# Second'),
      );
    },
  );

  testWidgets('search exposes and focuses an editable text field',
      (WidgetTester tester) async {
    final repository = _RecordingNotesRepository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode?.hasFocus, isTrue);
    expect(find.bySemanticsLabel(RegExp('Search notes')), findsOneWidget);
  });

  testWidgets('2FA delete from edit waits for the edit dialog to close',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final entry = VaultEntry(
      uuid: 'totp-entry',
      title: 'GitHub',
      username: 'alice@example.com',
      password: '',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      createdAt: now,
      modifiedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => [entry]),
        ],
        child: const MaterialApp(home: TotpCodesPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit 2FA'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete 2FA'));
    await tester.pumpAndSettle();

    expect(find.text('Delete 2FA Code'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('2FA edit validation clears after correcting the secret',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final entry = VaultEntry(
      uuid: 'totp-validation-entry',
      title: 'GitHub',
      username: 'alice@example.com',
      password: '',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      createdAt: now,
      modifiedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => [entry]),
        ],
        child: const MaterialApp(home: TotpCodesPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit 2FA'));
    await tester.pumpAndSettle();
    await tester.enterText(_formField('Secret Key'), 'not@base32');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('Enter a valid Base32 secret'), findsOneWidget);

    await tester.enterText(_formField('Secret Key'), 'JBSWY3DPEHPK3PXP');
    await tester.pump();
    expect(find.text('Enter a valid Base32 secret'), findsNothing);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('2FA edit requires auth before revealing the secret',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final entry = VaultEntry(
      uuid: 'totp-secret-entry',
      title: 'GitHub',
      username: 'alice@example.com',
      password: '',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      createdAt: now,
      modifiedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => [entry]),
          biometricEnabledProvider.overrideWith((ref) => false),
          pinEnabledProvider.overrideWith((ref) async => false),
        ],
        child: const MaterialApp(home: TotpCodesPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Edit 2FA'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Show secret key'), findsOneWidget);
    expect(find.byTooltip('Hide secret key'), findsNothing);

    await tester.tap(find.byTooltip('Show secret key'));
    await tester.pumpAndSettle();

    expect(find.text('Set Up PIN'), findsWidgets);
    expect(
      find.text(
        'Authenticate to view 2FA secret. Set up a PIN now to continue on this device.',
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Hide secret key'), findsNothing);

    await tester.tap(find.text('Not Now'));
    await tester.pumpAndSettle();

    expect(find.text('Edit 2FA Code'), findsOneWidget);
    expect(find.byTooltip('Show secret key'), findsOneWidget);
    expect(find.byTooltip('Hide secret key'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('password validation clears as required fields are corrected',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: VaultScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add password'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pump();

    expect(find.text('Title is required'), findsOneWidget);
    expect(find.text('Username or email is required'), findsOneWidget);
    expect(find.text('Password is required'), findsOneWidget);

    await tester.enterText(_formField('Title'), 'Example');
    await tester.enterText(_formField('Username/Email'), 'user@example.com');
    await tester.enterText(_formField('Password'), 'correct horse');
    await tester.pump();

    expect(find.text('Title is required'), findsNothing);
    expect(find.text('Username or email is required'), findsNothing);
    expect(find.text('Password is required'), findsNothing);
  });

  testWidgets('password search matches visible entry notes',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 12);
    final entry = VaultEntry(
      uuid: 'password-notes-search',
      title: 'Primary email',
      username: 'alice@example.com',
      password: 'secret',
      notes: 'Recovery contact is the blue mailbox',
      createdAt: now,
      modifiedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => [entry]),
        ],
        child: const MaterialApp(home: VaultScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final semantics = tester.ensureSemantics();

    await tester.tap(find.byTooltip('Search'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.enterText(find.byType(TextField), 'blue mailbox');
    await tester.pump();

    expect(find.text('Primary email'), findsOneWidget);
    expect(find.text('No matching entries'), findsNothing);
    expect(
      find.bySemanticsLabel(RegExp(r'^Search passwords')),
      findsOneWidget,
    );
    semantics.dispose();
  });

  testWidgets('2FA validation clears as required fields are corrected',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: TotpCodesPage()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add 2FA code'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add 2FA Code'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pump();

    expect(find.text('Service name is required'), findsOneWidget);
    expect(find.text('Secret key is required'), findsOneWidget);

    await tester.enterText(_formField('Service Name'), 'GitHub');
    await tester.enterText(_formField('Secret Key'), 'JBSWY3DPEHPK3PXP');
    await tester.pump();

    expect(find.text('Service name is required'), findsNothing);
    expect(find.text('Secret key is required'), findsNothing);
  });

  testWidgets('SSH validation clears as required fields are corrected',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sshCredentialsProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: SshScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add SSH credential'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pump();

    expect(find.text('Label is required'), findsOneWidget);
    expect(find.text('Host is required'), findsOneWidget);
    expect(find.text('Username is required'), findsOneWidget);
    expect(find.text('Password is required'), findsOneWidget);

    await tester.enterText(_formField('Label'), 'Test server');
    await tester.enterText(_formField('Host'), 'example.com');
    await tester.enterText(_formField('Username'), 'alice');
    await tester.enterText(_formField('Password'), 'secret');
    await tester.pump();

    expect(find.text('Label is required'), findsNothing);
    expect(find.text('Host is required'), findsNothing);
    expect(find.text('Username is required'), findsNothing);
    expect(find.text('Password is required'), findsNothing);
  });

  testWidgets('switching SSH authentication clears password validation state',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sshCredentialsProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: SshScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add SSH credential'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(find.text('Password is required'), findsOneWidget);

    await tester.tap(find.text('Key'));
    await tester.pump();

    expect(find.text('Passphrase'), findsOneWidget);
    expect(find.text('Password is required'), findsNothing);
  });

  testWidgets('compact SSH key picker stacks status above its action',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sshCredentialsProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: SshScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Add SSH credential'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Key'));
    await tester.pump();

    final statusRect = tester.getRect(find.text('No private key loaded'));
    final pickerRect = tester.getRect(find.text('Pick File'));
    expect(pickerRect.top, greaterThan(statusRect.bottom));
    expect(find.text('Password'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact 2FA cards separate identity from row actions',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final semantics = tester.ensureSemantics();
    final now = DateTime.utc(2026, 8, 9);
    final entry = VaultEntry(
      uuid: 'compact-totp',
      title: 'GitHub Prod',
      username: 'alice@example.com',
      password: '',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      tags: const ['Work'],
      createdAt: now,
      modifiedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => [entry]),
        ],
        child: const MaterialApp(home: TotpCodesPage()),
      ),
    );
    await tester.pumpAndSettle();

    final accountRect = tester.getRect(find.text('alice@example.com'));
    final copyRect = tester.getRect(find.text('Copy'));
    expect(copyRect.top, greaterThanOrEqualTo(accountRect.bottom));
    expect(
      find.bySemanticsLabel(RegExp('Copy 2FA code')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('GitHub Prod.*Copy 2FA code')),
      findsNothing,
    );
    expect(tester.widget<Card>(find.byType(Card)).semanticContainer, isFalse);
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('compact navigation only labels the selected destination',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => []),
          notesRepositoryProvider.overrideWithValue(
            _RecordingNotesRepository(),
          ),
          sshCredentialsProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: MainScreen()),
      ),
    );
    await tester.pump();

    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).labelBehavior,
      NavigationDestinationLabelBehavior.onlyShowSelected,
    );

    tester.view.physicalSize = const Size(420, 800);
    await tester.pump();

    expect(
      tester.widget<NavigationBar>(find.byType(NavigationBar)).labelBehavior,
      NavigationDestinationLabelBehavior.alwaysShow,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('primary actions expose one semantic target',
      (WidgetTester tester) async {
    final semantics = tester.ensureSemantics();
    final now = DateTime.utc(2026, 8, 9);
    final password = VaultEntry(
      uuid: 'semantic-password',
      title: 'Email Primary',
      username: 'alice@example.com',
      password: 'secret',
      createdAt: now,
      modifiedAt: now,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => [password]),
        ],
        child: const MaterialApp(home: VaultScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Add password'), findsOneWidget);
    expect(
      find.bySemanticsLabel(RegExp('Email Primary.*alice@example.com')),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          vaultEntriesProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: TotpCodesPage()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Add 2FA code'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(
            _RecordingNotesRepository(),
          ),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Add note'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sshCredentialsProvider.overrideWith((ref) async => []),
        ],
        child: const MaterialApp(home: SshScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.bySemanticsLabel('Add SSH credential'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('note reorder handles remain accessible after reordering',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final repository = _RecordingNotesRepository([
      _note('alpha', 'Alpha', now),
      _note('beta', 'Beta', now),
      _note('gamma', 'Gamma', now),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final listViewButton = find.byTooltip('List view');
    if (listViewButton.evaluate().isNotEmpty) {
      await tester.tap(listViewButton);
      await tester.pumpAndSettle();
    }

    final handles = find.bySemanticsLabel('Reorder note');
    expect(handles, findsNWidgets(3));

    await tester.drag(handles.first, const Offset(0, 150));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(repository.reorderedUuids, isNotNull);
    expect(find.bySemanticsLabel('Reorder note'), findsNWidgets(3));
  });

  testWidgets('tapping a checklist item on a note card updates Markdown',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final note = Note(
      uuid: 'tasks',
      title: 'Tasks',
      content: '- [ ] First task\n- [x] Completed task',
      formatVersion: 2,
      createdAt: now,
      modifiedAt: now,
    );
    final repository = _RecordingNotesRepository([note]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.widget<Checkbox>(find.byType(Checkbox).first).value, isFalse);
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();

    expect(repository.savedNote?.content, contains('- [x] First task'));
    expect(repository.savedNote?.content, contains('- [x] Completed task'));
    expect(repository.savedNote?.isChecklist, isFalse);
  });

  testWidgets('notes quick capture starts a new checklist directly',
      (WidgetTester tester) async {
    final repository = _RecordingNotesRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Take a note...'), findsOneWidget);
    await tester.tap(find.byTooltip('New checklist'));
    await tester.pumpAndSettle();

    final fields =
        tester.widgetList<TextField>(find.byType(TextField)).toList();
    expect(fields.last.controller?.text, '- [ ] ');
  });

  testWidgets('R-01 Notes feed switches grid/list with responsive columns',
      (WidgetTester tester) async {
    final previousPlatform = debugDefaultTargetPlatformOverride;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.binding.setSurfaceSize(const Size(360, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    try {
      final now = DateTime.utc(2026, 8, 9);
      final repository = _RecordingNotesRepository([
        _note('layout-first', 'First note', now),
        _note('layout-second', 'Second note', now),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: const MaterialApp(home: NotesScreen()),
        ),
      );
      await tester.pumpAndSettle();

      var grid = tester.widget<MasonryGridView>(find.byType(MasonryGridView));
      expect(
        (grid.gridDelegate as SliverSimpleGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        1,
      );
      await tester.tap(find.byTooltip('List view'));
      await tester.pumpAndSettle();
      expect(find.byType(ReorderableListView), findsOneWidget);

      await tester.binding.setSurfaceSize(const Size(600, 800));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Grid view'));
      await tester.pumpAndSettle();
      grid = tester.widget<MasonryGridView>(find.byType(MasonryGridView));
      expect(
        (grid.gridDelegate as SliverSimpleGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        2,
      );

      await tester.tap(find.byTooltip('List view'));
      await tester.pumpAndSettle();
      await tester.binding.setSurfaceSize(const Size(960, 800));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Grid view'));
      await tester.pumpAndSettle();
      grid = tester.widget<MasonryGridView>(find.byType(MasonryGridView));
      expect(
        (grid.gridDelegate as SliverSimpleGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount,
        3,
      );
      expect(find.text('First note'), findsOneWidget);
      expect(find.text('Second note'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = previousPlatform;
    }
  });

  testWidgets('R-06 note filters refine results by category and URL presence',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final repository = _RecordingNotesRepository([
      Note(
        uuid: 'reading',
        title: 'Reading list',
        content: 'A novel to read https://books.example.test',
        formatVersion: 2,
        createdAt: now,
        modifiedAt: now,
      ),
      Note(
        uuid: 'travel',
        title: 'Trip ideas',
        content: 'Hotel and flight planning',
        formatVersion: 2,
        createdAt: now,
        modifiedAt: now,
      ),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Filter notes'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Books').last);
    await tester.ensureVisible(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('Reading list'), findsOneWidget);
    expect(find.text('Trip ideas'), findsNothing);

    await tester.tap(find.byTooltip('Filter notes'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButtonFormField<String>).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Any category').last);
    final linkFilter = find.byType(DropdownButtonFormField<String>).at(3);
    await tester.ensureVisible(linkFilter);
    await tester.pumpAndSettle();
    await tester.tap(linkFilter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Notes with a URL').last);
    await tester.ensureVisible(find.text('Apply'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply'));
    await tester.pumpAndSettle();

    expect(find.text('Reading list'), findsOneWidget);
    expect(find.text('Trip ideas'), findsNothing);
  });

  testWidgets(
      'R-06 note filters cover type, music, travel, color, reminders, and content search',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final reading = _note('reading-filter', 'Reading list', now).copyWith(
      content: 'A novel to read https://books.example.test',
      color: NoteColor.yellow,
    );
    final travel = _note('travel-filter', 'Trip ideas', now).copyWith(
      content: 'Hotel and flight planning',
    );
    final music = _note('music-filter', 'Music notes', now).copyWith(
      content: 'Listen to this album again',
      color: NoteColor.blue,
      reminderAt: now.add(const Duration(days: 1)),
    );
    final checklist = _note('checklist-filter', 'Packing list', now).copyWith(
      formatVersion: 2,
      isChecklist: true,
      checklistItems: const [ChecklistItem(text: 'Passport')],
    );
    final ocrAttachment = NoteMediaAttachment(
      id: 'ocr-filter',
      name: 'photo.png',
      mimeType: 'image/png',
      kind: 'image',
      createdAt: now,
      base64Data: base64Encode(File('web/favicon.png').readAsBytesSync()),
      recognizedText: 'Quartz Orchard Market',
      ocrProcessed: true,
    );
    final photo = _note('ocr-filter', 'Photo note', now).copyWith(
      mediaAttachments: [ocrAttachment.encode()],
    );
    final repository = _RecordingNotesRepository(
      [reading, travel, music, checklist, photo],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await _selectNoteFilter(tester, 0, 'Checklists');
    expect(find.text('Packing list'), findsOneWidget);
    expect(find.text('Reading list'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 0, 'Text notes');
    expect(find.text('Reading list'), findsOneWidget);
    expect(find.text('Trip ideas'), findsOneWidget);
    expect(find.text('Music notes'), findsOneWidget);
    expect(find.text('Packing list'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 1, 'Music');
    expect(find.text('Music notes'), findsOneWidget);
    expect(find.text('Trip ideas'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 1, 'Travel');
    expect(find.text('Trip ideas'), findsOneWidget);
    expect(find.text('Music notes'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 2, 'Yellow');
    expect(find.text('Reading list'), findsOneWidget);
    expect(find.text('Music notes'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 4, 'Has a reminder');
    expect(find.text('Music notes'), findsOneWidget);
    expect(find.text('Reading list'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 4, 'No reminder');
    expect(find.text('Reading list'), findsOneWidget);
    expect(find.text('Trip ideas'), findsOneWidget);
    expect(find.text('Music notes'), findsNothing);

    await _resetNoteFilters(tester);
    await tester.tap(find.byTooltip('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'album');
    await tester.pumpAndSettle();
    expect(find.text('Music notes'), findsOneWidget);
    expect(find.text('Reading list'), findsNothing);

    await tester.enterText(find.byType(TextField).first, 'Reading list');
    await tester.pumpAndSettle();
    expect(_noteTitle('Reading list'), findsOneWidget);
    expect(_noteTitle('Music notes'), findsNothing);

    await tester.enterText(find.byType(TextField).first, 'orchard');
    await tester.pumpAndSettle();
    expect(find.text('Photo note'), findsOneWidget);
    expect(find.text('Reading list'), findsNothing);
  });

  testWidgets('R-06 note filters refine results by label and attached media',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final imageData = base64Encode(File('web/favicon.png').readAsBytesSync());
    NoteMediaAttachment attachment({
      required String id,
      required String kind,
      required String mimeType,
    }) =>
        NoteMediaAttachment(
          id: id,
          name: '$kind-$id',
          mimeType: mimeType,
          kind: kind,
          createdAt: now,
          base64Data: mimeType.startsWith('image/') ? imageData : 'AQID',
        );

    final repository = _RecordingNotesRepository([
      _note('image-filter', 'Project photo', now).copyWith(
        tags: const ['Work'],
        mediaAttachments: [
          attachment(id: 'image', kind: 'image', mimeType: 'image/png')
              .encode(),
        ],
      ),
      _note('drawing-filter', 'Sketch', now).copyWith(
        tags: const ['Home'],
        mediaAttachments: [
          attachment(
            id: 'drawing',
            kind: 'drawing',
            mimeType: 'image/png',
          ).encode(),
        ],
      ),
      _note('recording-filter', 'Meeting recording', now).copyWith(
        tags: const ['Work'],
        mediaAttachments: [
          attachment(
            id: 'recording',
            kind: 'voice',
            mimeType: 'audio/webm',
          ).encode(),
        ],
      ),
      _note('plain-filter', 'Plain note', now),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await _selectNoteFilter(tester, 5, 'Work');
    expect(find.text('Project photo'), findsOneWidget);
    expect(find.text('Meeting recording'), findsOneWidget);
    expect(find.text('Sketch'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 6, 'Images');
    expect(find.text('Project photo'), findsOneWidget);
    expect(find.text('Sketch'), findsNothing);
    expect(find.text('Meeting recording'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 6, 'Drawings');
    expect(find.text('Sketch'), findsOneWidget);
    expect(find.text('Project photo'), findsNothing);

    await _resetNoteFilters(tester);
    await _selectNoteFilter(tester, 6, 'Recordings');
    expect(find.text('Meeting recording'), findsOneWidget);
    expect(find.text('Project photo'), findsNothing);
  });

  testWidgets(
      'Notes sort by custom order, created date, modified date, and persists reverse order',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(600, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = _MemoryNoteUiSettingsStore({
      'notes_grid_view': 'false',
    });
    const sortKey = 'notes_sort_mode';
    const reverseKey = 'notes_sort_reverse';
    final first = _note(
      'custom-first',
      'Custom first',
      DateTime.utc(2026, 1, 1),
    ).copyWith(sortOrder: 0);
    final createdLatest = _note(
      'created-latest',
      'Created latest',
      DateTime.utc(2026, 1, 3),
    ).copyWith(sortOrder: 1, modifiedAt: DateTime.utc(2026, 1, 2));
    final modifiedLatest = _note(
      'modified-latest',
      'Modified latest',
      DateTime.utc(2026, 1, 2),
    ).copyWith(sortOrder: 2, modifiedAt: DateTime.utc(2026, 1, 4));
    final repository = _RecordingNotesRepository([
      first,
      createdLatest,
      modifiedLatest,
    ]);

    Future<void> pumpNotes() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notesRepositoryProvider.overrideWithValue(repository),
          ],
          child: MaterialApp(home: NotesScreen(uiSettingsStore: settings)),
        ),
      );
      await tester.pumpAndSettle();
    }

    await pumpNotes();
    expect(find.byType(ReorderableListView), findsOneWidget);
    expect(
      _noteTitlesInVisualOrder(
        tester,
        const ['Custom first', 'Created latest', 'Modified latest'],
      ),
      const ['Custom first', 'Created latest', 'Modified latest'],
    );

    await _selectNoteSort(tester, 'Date created');
    expect(
      _noteTitlesInVisualOrder(
        tester,
        const ['Custom first', 'Created latest', 'Modified latest'],
      ),
      const ['Created latest', 'Modified latest', 'Custom first'],
    );
    expect(find.bySemanticsLabel('Reorder note'), findsNothing);

    await _selectNoteSort(tester, 'Date modified');
    expect(
      _noteTitlesInVisualOrder(
        tester,
        const ['Custom first', 'Created latest', 'Modified latest'],
      ),
      const ['Modified latest', 'Created latest', 'Custom first'],
    );

    await _openNoteSort(tester);
    await tester.tap(find.widgetWithText(SwitchListTile, 'Reverse order'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply').last);
    await tester.pumpAndSettle();
    expect(settings.values[sortKey], 'modified');
    expect(settings.values[reverseKey], 'true');
    expect(
      _noteTitlesInVisualOrder(
        tester,
        const ['Custom first', 'Created latest', 'Modified latest'],
      ),
      const ['Custom first', 'Created latest', 'Modified latest'],
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await pumpNotes();
    expect(
      _noteTitlesInVisualOrder(
        tester,
        const ['Custom first', 'Created latest', 'Modified latest'],
      ),
      const ['Custom first', 'Created latest', 'Modified latest'],
    );
  });

  testWidgets('R-04/R-05 bulk label and color actions update the selection',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final first = _note('bulk-first', 'First note', now).copyWith(
      tags: const ['Work'],
    );
    final second = _note('bulk-second', 'Second note', now);
    final repository = _RecordingNotesRepository([first, second]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('First note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second note'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.byTooltip('Apply label'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Work').last);
    await tester.pumpAndSettle();
    expect(repository.notes['bulk-first']?.tags, ['Work']);
    expect(repository.notes['bulk-second']?.tags, ['Work']);

    await tester.longPress(find.text('First note'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second note'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Change color'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('yellow'));
    await tester.pumpAndSettle();

    expect(repository.notes['bulk-first']?.color, NoteColor.yellow);
    expect(repository.notes['bulk-second']?.color, NoteColor.yellow);
  });

  testWidgets('R-14 keyboard shortcut help lists note and checklist actions',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(
            _RecordingNotesRepository(),
          ),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keyboard shortcuts'));
    await tester.pumpAndSettle();

    expect(find.text('Create a text note'), findsOneWidget);
    expect(find.text('Create a checklist'), findsOneWidget);
    expect(find.text('Move checklist item up or down'), findsOneWidget);
    expect(find.text('Open Trash'), findsOneWidget);
  });

  testWidgets('R-14 shortcuts create notes, create checklists, and search',
      (WidgetTester tester) async {
    final repository = _RecordingNotesRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Create note'), findsOneWidget);
    await tester.tap(find.text('Blank note'));
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorDialog), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(NoteEditorDialog), findsOneWidget);
    expect(
      tester
          .widgetList<TextField>(find.byType(TextField))
          .last
          .controller
          ?.text,
      '- [ ] ',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byTooltip('Close search'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('R-14 shortcuts pin, archive, trash, and open destinations',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(600, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const widgetChannel = MethodChannel('com.giofahreza.gitvault/notes_widget');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      widgetChannel,
      (_) async => null,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(widgetChannel, null);
    });
    final now = DateTime.utc(2026, 8, 9);
    final repository = _RecordingNotesRepository([
      _note('shortcut-pin', 'Pin note', now),
      _note('shortcut-archive', 'Archive note', now),
      _note('shortcut-trash', 'Trash note', now),
    ]);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Pin note'));
    await _sendNotesShortcut(
      tester,
      LogicalKeyboardKey.keyP,
      shift: true,
    );
    expect(repository.notes['shortcut-pin']?.isPinned, isTrue);

    await tester.longPress(find.text('Archive note'));
    await _sendNotesShortcut(
      tester,
      LogicalKeyboardKey.keyA,
      shift: true,
    );
    expect(repository.notes['shortcut-archive']?.isArchived, isTrue);

    await tester.longPress(find.text('Trash note'));
    await _sendNotesShortcut(
      tester,
      LogicalKeyboardKey.delete,
      shift: true,
    );
    await tester.tap(find.text('Move to Trash').last);
    await tester.pumpAndSettle();
    expect(repository.notes['shortcut-trash']?.trashedAt, isNotNull);

    await _sendNotesShortcut(
      tester,
      LogicalKeyboardKey.keyA,
      alt: true,
    );
    expect(find.text('Archived Notes'), findsOneWidget);
    Navigator.of(tester.element(find.text('Archived Notes'))).pop();
    await tester.pumpAndSettle();

    await _sendNotesShortcut(
      tester,
      LogicalKeyboardKey.keyT,
      alt: true,
    );
    expect(find.text('Trash'), findsOneWidget);
  });

  testWidgets('archiving a list note removes the dismissed row immediately',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 9);
    final repository = _RecordingNotesRepository([
      _note('alpha', 'Alpha', now),
      _note('beta', 'Beta', now),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final listViewButton = find.byTooltip('List view');
    if (listViewButton.evaluate().isNotEmpty) {
      await tester.tap(listViewButton);
      await tester.pumpAndSettle();
    }

    await tester.drag(find.text('Alpha'), const Offset(-420, 0));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));

    expect(find.text('Alpha'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.pumpAndSettle();
    expect(repository.notes['alpha']?.isArchived, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'desktop list swipe right does not pin a note',
    (WidgetTester tester) async {
      final now = DateTime.utc(2026, 8, 9);
      final repository = _RecordingNotesRepository([
        _note('alpha', 'Alpha', now),
        _note('beta', 'Beta', now),
      ]);

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              notesRepositoryProvider.overrideWithValue(repository),
            ],
            child: const MaterialApp(home: NotesScreen()),
          ),
        );
        await tester.pumpAndSettle();

        final listViewButton = find.byTooltip('List view');
        if (listViewButton.evaluate().isNotEmpty) {
          await tester.tap(listViewButton);
          await tester.pumpAndSettle();
        }

        await tester.drag(find.text('Alpha'), const Offset(320, 0));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));

        expect(repository.notes['alpha']?.isPinned, isFalse);
        expect(repository.notes['alpha']?.isArchived, isFalse);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'desktop list uses drag handle for reorder and does not trigger swipe when tapped',
    (WidgetTester tester) async {
      final now = DateTime.utc(2026, 8, 9);
      final repository = _RecordingNotesRepository([
        _note('alpha', 'Alpha', now),
        _note('beta', 'Beta', now),
        _note('gamma', 'Gamma', now),
      ]);

      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      await tester.binding.setSurfaceSize(const Size(1200, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      try {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              notesRepositoryProvider.overrideWithValue(repository),
            ],
            child: const MaterialApp(home: NotesScreen()),
          ),
        );
        await tester.pumpAndSettle();

        final listViewButton = find.byTooltip('List view');
        if (listViewButton.evaluate().isNotEmpty) {
          await tester.tap(listViewButton);
          await tester.pumpAndSettle();
        }

        final handle = find.bySemanticsLabel('Reorder note').first;
        expect(handle, findsOneWidget);

        final rect = tester.getRect(handle);
        await tester.tapAt(rect.center);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(repository.notes['alpha']?.isPinned, isFalse);
        expect(repository.notes['alpha']?.isArchived, isFalse);
        expect(repository.reorderedUuids, isNull);
        expect(tester.takeException(), isNull);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
      'templates never appear in regular notes and are listed separately',
      (WidgetTester tester) async {
    final now = DateTime.utc(2026, 8, 12);
    final repository = _RecordingNotesRepository([
      _note('regular', 'Regular note', now),
      _note('template', 'Saved template', now).copyWith(isTemplate: true),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
        ],
        child: const MaterialApp(home: NotesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Regular note'), findsOneWidget);
    expect(find.text('Saved template'), findsNothing);

    await tester.tap(find.byTooltip('More note actions'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Templates'));
    await tester.pumpAndSettle();

    expect(find.text('Saved template'), findsOneWidget);
    expect(find.text('Regular note'), findsNothing);
  });

  testWidgets('recovery phrase grid lays out inside an alert dialog',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final words = List<String>.generate(24, (index) => 'word${index + 1}');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: AlertDialog(
            title: const Text('Your Recovery Phrase'),
            content: SingleChildScrollView(
              child: RecoveryPhraseGrid(words: words),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('word24'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact knowledge graph keeps its title and expands search',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _RecordingNotesRepository([
      _note('graph-note', 'Graph note', DateTime.utc(2026, 8, 9)),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
          knowledgeIndexProvider.overrideWith(
            (ref) async => KnowledgeIndex.build(repository.notes.values),
          ),
        ],
        child: const MaterialApp(home: KnowledgeGraphScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Knowledge graph'), findsOneWidget);
    expect(find.byTooltip('Find note'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Find note'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byType(TextField), findsOneWidget);
    expect(find.byTooltip('Close search'), findsOneWidget);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.focusNode?.hasFocus, isTrue);
    expect(tester.testTextInput.hasAnyClients, isTrue);

    await tester.enterText(find.byType(TextField), 'Graph');
    await tester.pump();
    expect(find.bySemanticsLabel(RegExp(r'^Find note')), findsOneWidget);
    expect(find.text('Graph note'), findsOneWidget);
  });

  testWidgets('compact knowledge graph starts with every node in view',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final timestamp = DateTime.utc(2026, 8, 11);
    final repository = _RecordingNotesRepository([
      _note('alpha', 'Alpha', timestamp),
      _note('beta', 'Beta', timestamp),
      _note('gamma', 'Gamma', timestamp),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
          knowledgeIndexProvider.overrideWith(
            (ref) async => KnowledgeIndex.build(repository.notes.values),
          ),
        ],
        child: const MaterialApp(home: KnowledgeGraphScreen()),
      ),
    );
    await tester.pumpAndSettle();

    for (final title in const ['Alpha', 'Beta', 'Gamma']) {
      final button = find.ancestor(
        of: find.text(title),
        matching: find.byWidgetPredicate((widget) => widget is OutlinedButton),
      );
      expect(button, findsOneWidget);
      final rect = tester.getRect(button);
      expect(rect.left, greaterThanOrEqualTo(0));
      expect(rect.right, lessThanOrEqualTo(390));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('active graph filter stays visible after compact resize',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final repository = _RecordingNotesRepository([
      _note('graph-note', 'Graph note', DateTime.utc(2026, 8, 9)),
    ]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          notesRepositoryProvider.overrideWithValue(repository),
          knowledgeIndexProvider.overrideWith(
            (ref) async => KnowledgeIndex.build(repository.notes.values),
          ),
        ],
        child: const MaterialApp(home: KnowledgeGraphScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pump();
    expect(find.text('No matching notes'), findsOneWidget);

    tester.view.physicalSize = const Size(420, 800);
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, 'missing');
    expect(find.byTooltip('Close search'), findsOneWidget);

    await tester.tap(find.byTooltip('Close search'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('Graph note'), findsOneWidget);
  });

  testWidgets('canceling duress setup waits for dialog teardown',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final keyStorage = _FakeKeyStorage();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyStorageProvider.overrideWithValue(keyStorage),
          pinEnabledProvider.overrideWith((ref) async => false),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Duress Mode'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.enterText(
      find.widgetWithText(TextField, 'Panic PIN'),
      '123456',
    );
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(tester.testTextInput.editingState?['text'], isEmpty);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Duress Mode'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('PIN setup fields disable browser autofill and learning',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final keyStorage = _FakeKeyStorage();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyStorageProvider.overrideWithValue(keyStorage),
          pinEnabledProvider.overrideWith((ref) async => false),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text('PIN Lock'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Set Up PIN'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    for (final label in ['Enter PIN (4-6 digits)', 'Confirm PIN']) {
      final field = tester.widget<TextField>(
        find.widgetWithText(TextField, label),
      );
      expect(field.autofillHints, isNull);
      expect(field.autocorrect, isFalse);
      expect(field.enableSuggestions, isFalse);
      expect(field.enableIMEPersonalizedLearning, isFalse);
    }
  });

  testWidgets('settings exposes AI Apps on desktop platforms only',
      (WidgetTester tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final keyStorage = _FakeKeyStorage();

    try {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            keyStorageProvider.overrideWithValue(keyStorage),
            pinEnabledProvider.overrideWith((ref) async => false),
          ],
          child: const MaterialApp(home: SettingsScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.text('AI Apps'), findsWidgets);
      expect(
        find.text('Connect MCP-compatible apps to your notes'),
        findsOneWidget,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }

    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyStorageProvider.overrideWithValue(keyStorage),
          pinEnabledProvider.overrideWith((ref) async => false),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('AI Apps'), findsNothing);
    expect(
      find.text('Connect MCP-compatible apps to your notes'),
      findsNothing,
    );

    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('failed PIN removal clears browser text input before exit',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final keyStorage = _FakeKeyStorage();
    final pinAuth = _RejectingPinAuth(keyStorage);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          keyStorageProvider.overrideWithValue(keyStorage),
          pinAuthProvider.overrideWithValue(pinAuth),
          pinEnabledProvider.overrideWith((ref) async => true),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.text('PIN Lock'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Remove PIN'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final pinFieldFinder = find.widgetWithText(TextField, 'Current PIN');
    final pinField = tester.widget<TextField>(pinFieldFinder);
    expect(pinField.autofillHints, isNull);

    await tester.enterText(pinFieldFinder, '1111');
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Incorrect PIN'), findsOneWidget);
    expect(pinField.controller?.text, isEmpty);
    expect(tester.testTextInput.editingState?['text'], isEmpty);

    await tester.tap(find.text('Cancel'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Remove PIN'), findsNothing);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(tester.testTextInput.editingState?['text'], isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('existing recovery phrase validates before the final step',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: OnboardingScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final continueFinder = find.widgetWithText(FilledButton, 'Continue');
    tester.widgetList<FilledButton>(continueFinder).first.onPressed!();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Use Existing'));
    await tester.pump();
    await tester.enterText(
      find.widgetWithText(TextField, 'Recovery Phrase'),
      'one two three',
    );

    tester.widgetList<FilledButton>(continueFinder).first.onPressed!();
    await tester.pump();

    expect(
      find.text(
        'Invalid recovery phrase. Please check your words and try again.',
      ),
      findsOneWidget,
    );
    expect(find.text('You\'re ready to go!'), findsNothing);
  });

  testWidgets('new-vault onboarding requires recovery phrase acknowledgement',
      (WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(home: OnboardingScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Link from Trusted Device'), findsOneWidget);
    expect(find.bySemanticsLabel('Continue'), findsOneWidget);

    final continueFinder = find.widgetWithText(FilledButton, 'Continue');
    tester.widgetList<FilledButton>(continueFinder).first.onPressed!();
    await tester.pumpAndSettle();

    expect(find.text('I saved this recovery phrase'), findsOneWidget);
    expect(find.bySemanticsLabel('Continue'), findsOneWidget);
    var continueButtons = tester
        .widgetList<FilledButton>(
          find.widgetWithText(FilledButton, 'Continue'),
        )
        .toList();
    expect(continueButtons, isNotEmpty);
    expect(continueButtons.every((button) => button.onPressed == null), isTrue);

    final acknowledgement =
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
    acknowledgement.onChanged!(true);
    await tester.pump();

    continueButtons = tester
        .widgetList<FilledButton>(
          find.widgetWithText(FilledButton, 'Continue'),
        )
        .toList();
    expect(continueButtons, isNotEmpty);
    expect(continueButtons.every((button) => button.onPressed != null), isTrue);

    continueButtons.first.onPressed!();
    await tester.pumpAndSettle();

    expect(find.text('IMPORTANT: Save your recovery kit!'), findsNothing);
    final completionHeading = find.text('You\'re ready to go!');
    expect(completionHeading, findsOneWidget);
    expect(tester.getTopLeft(completionHeading).dy, lessThan(420));
    semantics.dispose();
  });
}

Finder _formField(String label) {
  return find.widgetWithText(TextFormField, label).first;
}

Finder _semanticsWidgetWithLabel(String label) {
  return find.byWidgetPredicate(
    (widget) => widget is Semantics && widget.properties.label == label,
  );
}

Finder _noteTitle(String title) => find.byWidgetPredicate(
      (widget) => widget is Text && widget.data == title,
      description: 'note title "$title"',
    );

Future<void> _selectNoteFilter(
  WidgetTester tester,
  int fieldIndex,
  String option,
) async {
  await tester.tap(find.byTooltip('Filter notes'));
  await tester.pumpAndSettle();
  final filter = find.byType(DropdownButtonFormField<String>).at(fieldIndex);
  await tester.ensureVisible(filter);
  await tester.pumpAndSettle();
  await tester.tap(filter);
  await tester.pumpAndSettle();
  await tester.tap(find.text(option).last);
  await tester.ensureVisible(find.text('Apply'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Apply'));
  await tester.pumpAndSettle();
}

Future<void> _resetNoteFilters(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Filter notes'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Reset'));
  await tester.pumpAndSettle();
}

Future<void> _selectNoteSort(WidgetTester tester, String option) async {
  await _openNoteSort(tester);
  await tester.tap(find.text(option).last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Apply').last);
  await tester.pumpAndSettle();
}

Future<void> _openNoteSort(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More note actions'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Sort notes').last);
  await tester.pumpAndSettle();
}

List<String> _noteTitlesInVisualOrder(
  WidgetTester tester,
  List<String> titles,
) {
  final order = [...titles];
  order.sort(
    (left, right) => tester
        .getTopLeft(_noteTitle(left))
        .dy
        .compareTo(tester.getTopLeft(_noteTitle(right)).dy),
  );
  return order;
}

Future<void> _sendNotesShortcut(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
  bool alt = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyEvent(key);
  if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pumpAndSettle();
}

Note _note(String uuid, String title, DateTime timestamp) {
  return Note(
    uuid: uuid,
    title: title,
    content: '$title content',
    createdAt: timestamp,
    modifiedAt: timestamp,
  );
}

class _MemoryNoteUiSettingsStore implements NoteUiSettingsStore {
  final Map<String, String> values;

  _MemoryNoteUiSettingsStore([Map<String, String>? initialValues])
      : values = Map<String, String>.from(initialValues ?? const {});

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> writeAll(Map<String, String> updates) async {
    values.addAll(updates);
  }
}

class _RecordingNotesRepository extends NotesRepository {
  Note? savedNote;
  List<String>? reorderedUuids;
  final List<String> trashedUuids = [];
  final Map<String, Note> notes;
  final Set<String> labels = {};

  _RecordingNotesRepository([Iterable<Note> initialNotes = const []])
      : notes = {for (final note in initialNotes) note.uuid: note},
        super(
          cryptoManager: CryptoManager(),
          keyStorage: KeyStorage(),
        ) {
    for (final note in notes.values) {
      labels.addAll(note.tags);
    }
  }

  @override
  Future<void> initialize() async {}

  @override
  Future<List<Note>> getAllNotes() async => notes.values
      .where(
        (note) =>
            !note.isArchived && !note.isTemplate && note.trashedAt == null,
      )
      .toList();

  @override
  Future<List<Note>> getAllStoredNotes() async => notes.values.toList();

  @override
  Future<List<Note>> getTemplates() async =>
      notes.values.where((note) => note.isTemplate).toList();

  @override
  Future<List<Note>> getArchivedNotes() async => notes.values
      .where(
        (note) => note.isArchived && !note.isTemplate && note.trashedAt == null,
      )
      .toList();

  @override
  Future<List<Note>> getTrashNotes() async => notes.values
      .where((note) => note.trashedAt != null && !note.isTemplate)
      .toList();

  @override
  Future<Note?> restoreFromTrash(String uuid) async {
    final note = notes[uuid];
    if (note == null) return null;
    final restored = note.copyWith(trashedAt: null);
    notes[uuid] = restored;
    return restored;
  }

  @override
  Future<List<String>> getLabels() async => labels.toList()
    ..sort((left, right) => left.toLowerCase().compareTo(right.toLowerCase()));

  @override
  Future<List<String>> createLabel(String value) async {
    if (labels.length >= NotesRepository.maximumLabelCount) {
      throw StateError('label_limit_reached');
    }
    if (labels.any((label) => label.toLowerCase() == value.toLowerCase())) {
      throw StateError('label_already_exists');
    }
    labels.add(value);
    return getLabels();
  }

  @override
  Future<List<String>> renameLabel(String oldValue, String newValue) async {
    final existing = labels.firstWhere(
      (label) => label.toLowerCase() == oldValue.toLowerCase(),
    );
    if (labels.any(
      (label) =>
          label.toLowerCase() == newValue.toLowerCase() &&
          label.toLowerCase() != existing.toLowerCase(),
    )) {
      throw StateError('label_already_exists');
    }
    labels.remove(existing);
    labels.add(newValue);
    for (final note in notes.values.toList()) {
      final tags = note.tags
          .map(
            (tag) =>
                tag.toLowerCase() == existing.toLowerCase() ? newValue : tag,
          )
          .toList();
      if (tags.join('\u0000') != note.tags.join('\u0000')) {
        await updateNote(note.copyWith(tags: tags));
      }
    }
    return getLabels();
  }

  @override
  Future<List<String>> deleteLabel(String value) async {
    labels.removeWhere((label) => label.toLowerCase() == value.toLowerCase());
    for (final note in notes.values.toList()) {
      final tags = note.tags
          .where((tag) => tag.toLowerCase() != value.toLowerCase())
          .toList();
      if (tags.length != note.tags.length) {
        await updateNote(note.copyWith(tags: tags));
      }
    }
    return getLabels();
  }

  @override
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
    bool isTemplate = false,
    void Function()? beforeCommit,
    DateTime? reminderAt,
    String reminderRecurrence = 'none',
    List<String> mediaAttachments = const [],
    bool isArchived = false,
    DateTime? createdAt,
    DateTime? modifiedAt,
    int? sortOrder,
  }) async {
    final now = DateTime.now();
    final note = Note(
      uuid: 'test-note',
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
      journalDate: journalDate,
      reminderAt: reminderAt,
      reminderRecurrence: reminderRecurrence,
      mediaAttachments: mediaAttachments,
      isTemplate: isTemplate,
      isArchived: isArchived,
      sortOrder: sortOrder ?? 0,
      createdAt: createdAt ?? now,
      modifiedAt: modifiedAt ?? createdAt ?? now,
    );
    beforeCommit?.call();
    savedNote = note;
    notes[note.uuid] = note;
    return note;
  }

  @override
  Future<Note> updateNote(Note note) async {
    savedNote = note;
    notes[note.uuid] = note;
    return note;
  }

  @override
  Future<Note?> updateNoteIfUnchanged(
    Note note, {
    required DateTime expectedModifiedAt,
    void Function()? beforeCommit,
  }) async {
    final current = notes[note.uuid];
    if (current == null ||
        !current.modifiedAt.isAtSameMomentAs(expectedModifiedAt)) return null;
    beforeCommit?.call();
    if (note.trashedAt != null && current.trashedAt == null) {
      trashedUuids.add(note.uuid);
    }
    final updated = note.copyWith(modifiedAt: DateTime.now());
    savedNote = updated;
    notes[updated.uuid] = updated;
    return updated;
  }

  @override
  Future<Note?> trashNote(String uuid, {DateTime? trashedAt}) async {
    trashedUuids.add(uuid);
    final note = notes[uuid];
    if (note == null) return null;
    final trashed = note.copyWith(
      trashedAt: (trashedAt ?? DateTime.now()).toUtc(),
    );
    notes[uuid] = trashed;
    return trashed;
  }

  @override
  Future<void> reorderNotes(List<String> orderedUuids) async {
    reorderedUuids = List<String>.from(orderedUuids);
    final existing = Map<String, Note>.from(notes);
    notes
      ..clear()
      ..addEntries(
        orderedUuids
            .where(existing.containsKey)
            .map((uuid) => MapEntry(uuid, existing.remove(uuid)!)),
      )
      ..addAll(existing);
  }
}

class _FakeKeyStorage extends KeyStorage {
  String? _deviceId;
  String? _deviceName;

  @override
  Future<void> initialize() async {}

  @override
  Future<bool> hasDuressKey() async => false;

  @override
  Future<bool> hasGitHubCredentials() async => false;

  @override
  Future<String?> getDeviceId() async => _deviceId;

  @override
  Future<void> storeDeviceId(String deviceId) async {
    _deviceId = deviceId;
  }

  @override
  Future<String?> getLocalDeviceName() async => _deviceName;

  @override
  Future<void> storeLocalDeviceName(String name) async {
    _deviceName = name;
  }

  @override
  Future<String?> getGitHubToken() async => null;

  @override
  Future<String?> getRepoOwner() async => null;

  @override
  Future<String?> getRepoName() async => null;

  @override
  Future<String?> getDeviceRegistrationMethod() async => null;

  @override
  Future<String?> getDismissedUnverifiedDeviceIds() async => null;

  @override
  Future<String?> getDeviceRegistry() async => null;
}

class _RejectingPinAuth extends PinAuth {
  _RejectingPinAuth(KeyStorage keyStorage) : super(keyStorage: keyStorage);

  @override
  Future<bool> verifyPin(String pin) async => false;
}
