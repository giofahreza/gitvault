import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/note_capture_types.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  group('R-11 browser Docs and Slides note handoff', () {
    test('opens Notes for the extension Notes route', () {
      final uri =
          Uri.parse('https://vault.example.test/?gitvault_open_notes=1');

      expect(BrowserNoteWorkspaceRequest.shouldOpenNotes(uri), isTrue);
      expect(BrowserNoteWorkspaceRequest.requestIdFrom(uri), isNull);
    });

    test('opens Notes for a valid return request ID', () {
      final uri = Uri.parse(
        'https://vault.example.test/?gitvault_workspace_request=550e8400-e29b-41d4-a716-446655440000',
      );

      expect(BrowserNoteWorkspaceRequest.shouldOpenNotes(uri), isTrue);
      expect(
        BrowserNoteWorkspaceRequest.requestIdFrom(uri),
        '550e8400-e29b-41d4-a716-446655440000',
      );
    });

    test('ignores malformed request IDs and unrelated URLs', () {
      final malformed = Uri.parse(
        'https://vault.example.test/?gitvault_workspace_request=bad%20id',
      );
      final unrelated = Uri.parse('https://vault.example.test/');

      expect(BrowserNoteWorkspaceRequest.shouldOpenNotes(malformed), isFalse);
      expect(BrowserNoteWorkspaceRequest.requestIdFrom(malformed), isNull);
      expect(BrowserNoteWorkspaceRequest.shouldOpenNotes(unrelated), isFalse);
    });
  });

  group('R-12 Chrome capture payloads', () {
    test('turns captured image bytes into a note media attachment', () {
      final capture = BrowserNoteCapture.fromBridgePayload({
        'id': 'browser-image-1',
        'title': 'Trail map',
        'sourceUrl': 'https://example.test/article',
        'content': 'A useful map',
        'image': {
          'name': 'trail-map.png',
          'mimeType': 'image/png',
          'base64Data': base64Encode([137, 80, 78, 71, 13, 10, 26, 10]),
          'sourceUrl': 'https://cdn.example.test/trail-map.png',
        },
      });

      expect(capture, isNotNull);
      final data = capture!.toNoteData(
        attachmentId: 'captured-image',
        now: DateTime.utc(2026, 12, 29),
      );

      expect(data.title, 'Trail map');
      expect(data.content, contains('gitvault-attachment://captured-image'));
      expect(data.content, contains('Source: [Open page]'));
      expect(data.content, contains('Image source: [Open image]'));
      expect(data.mediaAttachments, hasLength(1));
      final attachment =
          NoteMediaAttachment.tryDecode(data.mediaAttachments.single);
      expect(attachment, isNotNull);
      expect(attachment!.kind, 'image');
      expect(attachment.mimeType, 'image/png');
      expect(attachment.name, 'trail-map.png');
      expect(attachment.bytes, [137, 80, 78, 71, 13, 10, 26, 10]);
    });

    test('rejects invalid extension image data before note creation', () {
      final invalid = BrowserNoteCapture.fromBridgePayload({
        'id': 'browser-image-invalid',
        'title': 'Unsafe',
        'sourceUrl': 'https://example.test/',
        'content': '',
        'image': {
          'name': 'unsafe.svg',
          'mimeType': 'image/svg+xml',
          'base64Data': base64Encode([1, 2, 3]),
        },
      });

      expect(invalid, isNull);
    });

    test('opens the editor for a blank-note extension action', () {
      final capture = BrowserNoteCapture.fromBridgePayload({
        'id': 'browser-blank-1',
        'title': '',
        'sourceUrl': '',
        'content': '',
        'action': 'blank',
      });

      expect(capture, isNotNull);
      final data = capture!.toNoteData();
      expect(data.opensBlankEditor, isTrue);
      expect(data.mediaAttachments, isEmpty);
      expect(data.content, isEmpty);
    });
  });
}
