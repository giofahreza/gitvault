import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:freezed_annotation/freezed_annotation.dart';
import '../../core/theme/note_colors.dart';

part 'note.freezed.dart';
part 'note.g.dart';

enum NoteBackground { none, dots, lines, grid }

@freezed
class ChecklistItem with _$ChecklistItem {
  const factory ChecklistItem({
    required String text,
    @Default(false) bool isChecked,
  }) = _ChecklistItem;

  factory ChecklistItem.fromJson(Map<String, dynamic> json) =>
      _$ChecklistItemFromJson(json);
}

@freezed
class Note with _$Note {
  const factory Note({
    required String uuid,
    required String title,
    required String content,
    // Version 1 is the original plain-text/separate-checklist representation.
    // Version 2 stores canonical Markdown in [content].
    @Default(1) int formatVersion,
    @Default(NoteColor.white) NoteColor color,
    @Default(NoteBackground.none) NoteBackground background,
    @Default(false) bool isPinned,
    @Default([]) List<String> tags,
    @Default([]) List<String> aliases,
    @Default(false) bool isChecklist,
    @Default([]) List<ChecklistItem> checklistItems,
    @Default(false) bool checklistNewItemsAtTop,
    @Default(false) bool moveCheckedItemsToBottom,
    DateTime? journalDate,
    @Default(false) bool isTemplate,
    @Default(false) bool isArchived,
    DateTime? trashedAt,
    @Default([]) List<String> textHistory,
    @Default([]) List<String> mediaAttachments,
    DateTime? reminderAt,
    @Default('none') String reminderRecurrence,
    @Default(0) int sortOrder,
    required DateTime createdAt,
    required DateTime modifiedAt,
  }) = _Note;

  factory Note.fromJson(Map<String, dynamic> json) => _$NoteFromJson(json);
}

enum NoteColor {
  white,
  red,
  orange,
  yellow,
  green,
  teal,
  blue,
  darkBlue,
  purple,
  pink,
  brown,
  gray;

  /// Legacy color value getter for backwards compatibility
  /// Returns light theme colors only
  int get colorValue {
    switch (this) {
      case NoteColor.white:
        return 0xFFFFFFFF;
      case NoteColor.red:
        return 0xFFF28B82;
      case NoteColor.orange:
        return 0xFFFBBC04;
      case NoteColor.yellow:
        return 0xFFFFF475;
      case NoteColor.green:
        return 0xFFCCFF90;
      case NoteColor.teal:
        return 0xFFA7FFEB;
      case NoteColor.blue:
        return 0xFFCBF0F8;
      case NoteColor.darkBlue:
        return 0xFFAECBFA;
      case NoteColor.purple:
        return 0xFFD7AEFB;
      case NoteColor.pink:
        return 0xFFFDCFE8;
      case NoteColor.brown:
        return 0xFFE6C9A8;
      case NoteColor.gray:
        return 0xFFE8EAED;
    }
  }

  /// Get color index for NoteColorPalette
  int get colorIndex {
    switch (this) {
      case NoteColor.white:
        return 0;
      case NoteColor.red:
        return 1;
      case NoteColor.orange:
        return 2;
      case NoteColor.yellow:
        return 3;
      case NoteColor.green:
        return 4;
      case NoteColor.teal:
        return 5;
      case NoteColor.gray:
        return 6;
      case NoteColor.blue:
        return 7;
      case NoteColor.darkBlue:
        return 8;
      case NoteColor.purple:
        return 9;
      case NoteColor.pink:
        return 10;
      case NoteColor.brown:
        return 11;
    }
  }

  /// Get the appropriate color for the current brightness
  Color getColorForBrightness(Brightness brightness) {
    return NoteColorPalette.getColor(colorIndex, brightness);
  }
}

class NoteTextRevision {
  final DateTime savedAt;
  final String content;

  const NoteTextRevision({required this.savedAt, required this.content});

  String encode() => jsonEncode({
        'savedAt': savedAt.toUtc().toIso8601String(),
        'content': content,
      });

  static NoteTextRevision? tryDecode(String value) {
    try {
      final json = jsonDecode(value);
      if (json is! Map<String, dynamic>) return null;
      final savedAt = DateTime.tryParse(json['savedAt'] as String? ?? '');
      final content = json['content'];
      if (savedAt == null || content is! String) return null;
      return NoteTextRevision(savedAt: savedAt, content: content);
    } catch (_) {
      return null;
    }
  }
}

/// A media payload stored inside the encrypted note record.
///
/// Keeping the encoded value as a string lets old note JSON remain readable
/// while making attachment bytes part of the repository's existing encrypted
/// persistence and sync paths.
class NoteMediaAttachment {
  final String id;
  final String name;
  final String mimeType;
  final String kind;
  final DateTime createdAt;
  final String base64Data;
  final String recognizedText;
  final bool ocrProcessed;

  /// Versioned vector data for a drawing attachment. Old flattened drawings
  /// omit this and remain readable.
  final String? drawingData;

  const NoteMediaAttachment({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.kind,
    required this.createdAt,
    required this.base64Data,
    this.recognizedText = '',
    this.ocrProcessed = false,
    this.drawingData,
  });

  Uint8List get bytes => base64Decode(base64Data);

  NoteMediaAttachment copyWith({
    String? recognizedText,
    bool? ocrProcessed,
    String? drawingData,
    bool clearDrawingData = false,
  }) =>
      NoteMediaAttachment(
        id: id,
        name: name,
        mimeType: mimeType,
        kind: kind,
        createdAt: createdAt,
        base64Data: base64Data,
        recognizedText: recognizedText ?? this.recognizedText,
        ocrProcessed: ocrProcessed ?? this.ocrProcessed,
        drawingData: clearDrawingData ? null : drawingData ?? this.drawingData,
      );

  static String readRecognizedText(String encoded) {
    const key = '"recognizedText"';
    final keyOffset = encoded.lastIndexOf(key);
    if (keyOffset < 0) return '';

    var start = keyOffset + key.length;
    while (start < encoded.length && encoded.codeUnitAt(start) <= 0x20) {
      start += 1;
    }
    if (start >= encoded.length || encoded.codeUnitAt(start) != 0x3a) return '';
    start += 1;
    while (start < encoded.length && encoded.codeUnitAt(start) <= 0x20) {
      start += 1;
    }
    if (start >= encoded.length || encoded.codeUnitAt(start) != 0x22) return '';

    var escaped = false;
    for (var end = start + 1; end < encoded.length; end += 1) {
      final codeUnit = encoded.codeUnitAt(end);
      if (escaped) {
        escaped = false;
      } else if (codeUnit == 0x5c) {
        escaped = true;
      } else if (codeUnit == 0x22) {
        try {
          return jsonDecode(encoded.substring(start, end + 1)) as String;
        } catch (_) {
          return '';
        }
      }
    }
    return '';
  }

  String encode() => jsonEncode({
        'id': id,
        'name': name,
        'mimeType': mimeType,
        'kind': kind,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'base64Data': base64Data,
        'recognizedText': recognizedText,
        'ocrProcessed': ocrProcessed,
        if (drawingData != null) 'drawingData': drawingData,
      });

  static NoteMediaAttachment? tryDecode(
    String value, {
    bool validateData = true,
  }) {
    try {
      final json = jsonDecode(value);
      if (json is! Map<String, dynamic>) return null;
      final id = json['id'];
      final name = json['name'];
      final mimeType = json['mimeType'];
      final kind = json['kind'];
      final createdAt = json['createdAt'];
      final base64Data = json['base64Data'];
      final recognizedText = json['recognizedText'];
      final ocrProcessed = json['ocrProcessed'];
      final drawingData = json['drawingData'];
      if (id is! String ||
          name is! String ||
          mimeType is! String ||
          kind is! String ||
          createdAt is! String ||
          base64Data is! String ||
          (recognizedText != null && recognizedText is! String) ||
          (ocrProcessed != null && ocrProcessed is! bool) ||
          (drawingData != null && drawingData is! String)) {
        return null;
      }
      final date = DateTime.tryParse(createdAt);
      if (date == null) return null;
      if (validateData) base64Decode(base64Data);
      return NoteMediaAttachment(
        id: id,
        name: name,
        mimeType: mimeType,
        kind: kind,
        createdAt: date,
        base64Data: base64Data,
        recognizedText: recognizedText as String? ?? '',
        ocrProcessed: ocrProcessed as bool? ?? false,
        drawingData: drawingData as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

extension NoteExtension on Note {
  String toJsonString() => jsonEncode(toJson());

  /// Markdown body used by the knowledge-note editor and MCP APIs.
  ///
  /// Legacy checklist notes are converted without mutating storage. They are
  /// persisted as format version 2 the next time the user edits them.
  String get markdownContent {
    if (!isChecklist) return content;
    return checklistItems.map((item) {
      final marker = item.isChecked ? 'x' : ' ';
      return '- [$marker] ${item.text}';
    }).join('\n');
  }

  bool get isMarkdown => formatVersion >= 2;

  List<NoteTextRevision> get textRevisions => textHistory
      .map(NoteTextRevision.tryDecode)
      .whereType<NoteTextRevision>()
      .toList();

  List<NoteMediaAttachment> get decodedMediaAttachments => mediaAttachments
      .map(NoteMediaAttachment.tryDecode)
      .whereType<NoteMediaAttachment>()
      .toList();

  String get recognizedImageText => mediaAttachments
      .map(NoteMediaAttachment.readRecognizedText)
      .where((text) => text.isNotEmpty)
      .join('\n');

  NoteMediaAttachment? get firstImageAttachment {
    for (final encoded in mediaAttachments) {
      final attachment = NoteMediaAttachment.tryDecode(encoded);
      if (attachment?.mimeType.startsWith('image/') == true) return attachment;
    }
    return null;
  }

  NoteMediaAttachment? get firstVoiceAttachment {
    for (final encoded in mediaAttachments) {
      final attachment = NoteMediaAttachment.tryDecode(encoded);
      if (attachment?.mimeType.startsWith('audio/') == true) return attachment;
    }
    return null;
  }

  /// Get background color for this note based on brightness
  Color getBackgroundColor(Brightness brightness) {
    return color.getColorForBrightness(brightness);
  }

  /// Get text color for this note based on brightness
  Color getTextColor(Brightness brightness) {
    return NoteColorPalette.getTextColor(color.colorIndex, brightness);
  }

  /// Get border color for this note based on brightness
  Color getBorderColor(Brightness brightness) {
    return NoteColorPalette.getBorderColor(color.colorIndex, brightness);
  }
}
