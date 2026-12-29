import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/note_widget_bridge.dart';

void main() {
  group('NoteWidgetAction.fromMap', () {
    test('parses quick capture actions', () {
      final action = NoteWidgetAction.fromMap({'type': 'create'});

      expect(action?.type, NoteWidgetActionType.create);
      expect(action?.noteUuid, isNull);
      expect(action?.noteUuids, isEmpty);
    });

    test('requires a non-empty id for single note actions', () {
      expect(
        NoteWidgetAction.fromMap({'type': 'note', 'uuid': 'note-1'})?.noteUuid,
        'note-1',
      );
      expect(
        NoteWidgetAction.fromMap({'type': 'note', 'uuid': '  '}),
        isNull,
      );
    });

    test('parses collection ids and ignores malformed entries', () {
      final action = NoteWidgetAction.fromMap({
        'type': 'collection',
        'ids': '["note-1",4,"note-2"]',
      });

      expect(action?.type, NoteWidgetActionType.collection);
      expect(action?.noteUuids, ['note-1', 'note-2']);
    });

    test('rejects unknown actions and malformed collections', () {
      expect(NoteWidgetAction.fromMap({'type': 'other'}), isNull);
      expect(
        NoteWidgetAction.fromMap({'type': 'collection', 'ids': 'invalid'}),
        isNull,
      );
    });
  });
}
