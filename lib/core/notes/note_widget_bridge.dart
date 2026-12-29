import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../data/models/note.dart';

enum NoteWidgetActionType { create, note, collection }

/// A validated action passed from an Android home-screen widget.
class NoteWidgetAction {
  final NoteWidgetActionType type;
  final String? noteUuid;
  final List<String> noteUuids;

  const NoteWidgetAction._({
    required this.type,
    this.noteUuid,
    this.noteUuids = const [],
  });

  static NoteWidgetAction? fromMap(Map<Object?, Object?> values) {
    switch (values['type']) {
      case 'create':
        return const NoteWidgetAction._(type: NoteWidgetActionType.create);
      case 'note':
        final uuid = values['uuid'];
        if (uuid is! String || uuid.trim().isEmpty) return null;
        return NoteWidgetAction._(
          type: NoteWidgetActionType.note,
          noteUuid: uuid,
        );
      case 'collection':
        final encodedIds = values['ids'];
        if (encodedIds is! String) return null;
        try {
          final decoded = jsonDecode(encodedIds);
          if (decoded is! List) return null;
          return NoteWidgetAction._(
            type: NoteWidgetActionType.collection,
            noteUuids: decoded.whereType<String>().toList(growable: false),
          );
        } on FormatException {
          return null;
        }
      default:
        return null;
    }
  }
}

/// Bridges note and collection widgets to Android's AppWidget providers.
class NoteWidgetBridge {
  NoteWidgetBridge._();

  static const _channel = MethodChannel('com.giofahreza.gitvault/notes_widget');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<bool> pinSingleNote(Note note) => _pin(
        'single',
        title: note.title,
        notes: [_widgetNote(note)],
      );

  static Future<bool> pinCollection(
    String title,
    Iterable<Note> notes,
  ) {
    final selected = notes.take(4).map(_widgetNote).toList();
    if (selected.isEmpty) return Future.value(false);
    return _pin('collection', title: title, notes: selected);
  }

  static Future<void> updateNote(Note note, {bool available = true}) async {
    if (!isSupported) return;
    await _channel.invokeMethod<void>('updateNote', {
      ..._widgetNote(note),
      'available': available,
    });
  }

  static Future<NoteWidgetAction?> consumeAction() async {
    if (!isSupported) return null;
    final values = await _channel.invokeMapMethod<Object?, Object?>(
      'consumeWidgetAction',
    );
    return values == null ? null : NoteWidgetAction.fromMap(values);
  }

  static void setActionReceivedHandler(Future<void> Function()? handler) {
    if (!isSupported) return;
    if (handler == null) {
      _channel.setMethodCallHandler(null);
      return;
    }
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'widgetActionReceived') {
        throw MissingPluginException('Unknown notes widget callback');
      }
      await handler();
    });
  }

  static Future<bool> _pin(
    String kind, {
    required String title,
    required List<Map<String, Object?>> notes,
  }) async {
    if (!isSupported) return false;
    return await _channel.invokeMethod<bool>('pinWidget', {
          'kind': kind,
          'payload': jsonEncode({
            'kind': kind,
            'title': title,
            'notes': notes,
          }),
        }) ??
        false;
  }

  static Map<String, Object?> _widgetNote(Note note) {
    final preview = note.markdownContent
        .replaceAll(RegExp(r'!\[[^\]]*\]\([^)]*\)'), '')
        .replaceAll(RegExp(r'\[[^\]]*\]\([^)]*\)'), '')
        .replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '')
        .replaceAll(RegExp(r'[`*_~]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return {
      'uuid': note.uuid,
      'title': note.title.trim(),
      'preview':
          preview.length > 420 ? '${preview.substring(0, 420)}…' : preview,
      'color': note.color.colorValue.toSigned(32),
    };
  }
}
