import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/note_drawing.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  test('AC-003 drawing document encodes editable normalized strokes', () {
    final document = NoteDrawingDocument(
      backgroundAttachmentId: 'source-image-id',
      strokes: const [
        NoteDrawingStroke(
          tool: NoteDrawingTool.highlighter,
          colorValue: 0xFF1A73E8,
          width: 7,
          points: [
            NoteDrawingPoint(x: 0.125, y: 0.25),
            NoteDrawingPoint(x: 0.875, y: 0.75),
          ],
        ),
        NoteDrawingStroke(
          tool: NoteDrawingTool.eraser,
          colorValue: 0xFF000000,
          width: 5,
          points: [NoteDrawingPoint(x: 0.5, y: 0.5)],
        ),
      ],
    );

    final restored = NoteDrawingDocument.tryDecode(document.encode());

    expect(restored, isNotNull);
    expect(restored!.version, NoteDrawingDocument.currentVersion);
    expect(restored.backgroundAttachmentId, 'source-image-id');
    expect(restored.strokes, hasLength(2));
    expect(restored.strokes.first.tool, NoteDrawingTool.highlighter);
    expect(restored.strokes.first.colorValue, 0xFF1A73E8);
    expect(restored.strokes.first.width, 7);
    expect(restored.strokes.first.points.last.x, 0.875);
    expect(restored.strokes.last.tool.erases, isTrue);
  });

  test('AC-003 drawing document rejects unsupported or unnormalized data', () {
    expect(
      NoteDrawingDocument.tryDecode(jsonEncode({
        'version': 99,
        'strokes': const [],
      })),
      isNull,
    );
    expect(
      NoteDrawingDocument.tryDecode(jsonEncode({
        'version': NoteDrawingDocument.currentVersion,
        'strokes': [
          {
            'tool': 'pen',
            'colorValue': 0xFF000000,
            'width': 4,
            'points': [
              {'x': 1.1, 'y': 0.5},
            ],
          },
        ],
      })),
      isNull,
    );
  });

  test('AC-003 old flattened drawings remain readable without vector data', () {
    final attachment = NoteMediaAttachment.tryDecode(jsonEncode({
      'id': 'old-drawing',
      'name': 'Drawing.png',
      'mimeType': 'image/png',
      'kind': 'drawing',
      'createdAt': DateTime.utc(2026, 12, 29).toIso8601String(),
      'base64Data': base64Encode([1, 2, 3]),
      'recognizedText': '',
      'ocrProcessed': false,
    }));

    expect(attachment, isNotNull);
    expect(attachment?.drawingData, isNull);
    expect(attachment?.bytes, [1, 2, 3]);
  });

  test('AC-004 drawing tools preserve distinct marker and eraser semantics',
      () {
    expect(NoteDrawingTool.pen.opacity, 255);
    expect(NoteDrawingTool.marker.widthMultiplier,
        greaterThan(NoteDrawingTool.pen.widthMultiplier));
    expect(
      NoteDrawingTool.highlighter.opacity,
      lessThan(NoteDrawingTool.marker.opacity),
    );
    expect(NoteDrawingTool.highlighter.widthMultiplier,
        greaterThan(NoteDrawingTool.marker.widthMultiplier));
    expect(NoteDrawingTool.eraser.erases, isTrue);
    expect(NoteDrawingTool.pen.erases, isFalse);
  });

  test('AC-005 drawing source references survive a reopenable document', () {
    final original = NoteDrawingDocument(
      backgroundAttachmentId: 'camera-photo',
      strokes: const [
        NoteDrawingStroke(
          tool: NoteDrawingTool.pen,
          colorValue: 0xFFD93025,
          width: 3,
          points: [NoteDrawingPoint(x: 0.2, y: 0.3)],
        ),
      ],
    );

    final reopened = NoteDrawingDocument.tryDecode(original.encode());
    final edited = reopened!.copyWith(strokes: [
      ...reopened.strokes,
      const NoteDrawingStroke(
        tool: NoteDrawingTool.marker,
        colorValue: 0xFF188038,
        width: 4,
        points: [NoteDrawingPoint(x: 0.8, y: 0.7)],
      ),
    ]);

    expect(edited.backgroundAttachmentId, 'camera-photo');
    expect(edited.strokes, hasLength(2));
  });
}
