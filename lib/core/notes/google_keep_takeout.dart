import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:uuid/uuid.dart';

import '../../data/models/note.dart';
import 'note_transfer.dart';

class GoogleKeepTakeoutCodec {
  static const maximumZipBytes = 200 * 1024 * 1024;
  static const maximumExpandedBytes = 512 * 1024 * 1024;

  const GoogleKeepTakeoutCodec();

  List<Note> decode(Uint8List bytes, {DateTime? importedAt}) {
    if (bytes.length > maximumZipBytes) {
      throw const GoogleKeepTakeoutException('takeout_too_large');
    }

    Archive archive;
    try {
      archive = ZipDecoder().decodeBytes(bytes);
    } catch (error) {
      throw GoogleKeepTakeoutException('invalid_zip: $error');
    }
    final files = archive.files.where((file) => file.isFile).toList();
    final expandedSize = files.fold<int>(0, (total, file) => total + file.size);
    if (expandedSize > maximumExpandedBytes) {
      throw const GoogleKeepTakeoutException('takeout_expanded_too_large');
    }
    final byPath = <String, ArchiveFile>{
      for (final file in files) _normalizePath(file.name): file,
    };
    final noteFiles = files
        .where((file) => file.name.toLowerCase().endsWith('.json'))
        .toList()
      ..sort((left, right) => left.name.compareTo(right.name));

    final notes = <Note>[];
    final importedLabels = <String>{};
    for (final file in noteFiles) {
      final List<int> content;
      try {
        content = file.content as List<int>;
      } catch (_) {
        continue;
      }
      final dynamic decoded;
      try {
        decoded = jsonDecode(utf8.decode(content));
      } catch (_) {
        continue;
      }
      if (decoded is! Map) continue;
      final item = Map<String, dynamic>.from(decoded);
      if (!_looksLikeNote(item)) continue;
      notes.add(
        _decodeNote(item, byPath, importedAt ?? DateTime.now(), importedLabels),
      );
    }
    if (notes.isEmpty) {
      throw const GoogleKeepTakeoutException('no_keep_notes_found');
    }
    return notes;
  }

  Uint8List encodeBundle(Iterable<Note> sourceNotes) {
    final archive = Archive();
    final notes = sourceNotes
        .where((note) => !note.isTemplate && note.trashedAt == null)
        .toList()
      ..sort((left, right) => left.createdAt.compareTo(right.createdAt));

    for (final note in notes) {
      final bytes = const NoteTransferCodec().encodeBytes(note);
      archive.addFile(
        ArchiveFile(
          'gitvault-notes/${note.uuid}.md',
          bytes.length,
          bytes,
        ),
      );
    }
    final encoded = ZipEncoder().encode(archive);
    return Uint8List.fromList(encoded);
  }

  Note _decodeNote(
    Map<String, dynamic> item,
    Map<String, ArchiveFile> files,
    DateTime importedAt,
    Set<String> importedLabels,
  ) {
    final createdAt = _timestamp(item['createdTimestampUsec']) ?? importedAt;
    final modifiedAt = _timestamp(item['userEditedTimestampUsec']) ?? createdAt;
    final reminder = _firstReminder(item['reminders']);
    final reminderAt = _reminderTime(reminder?['time'] ?? reminder?['date']);
    final reminderRecurrence =
        switch (_string(reminder?['recurrence'])?.toLowerCase()) {
      'daily' => 'daily',
      'weekly' => 'weekly',
      'monthly' => 'monthly',
      _ => 'none',
    };
    final title = _string(item['title'])?.trim() ?? '';
    final text = _string(item['textContent']) ?? '';
    final listItems = _listItems(item);
    final contentParts = <String>[];
    if (text.trim().isNotEmpty) contentParts.add(text.trimRight());
    if (listItems.isNotEmpty) {
      contentParts.addAll(
        listItems.map(
          (entry) =>
              '- [${entry.isChecked ? 'x' : ' '}] ${entry.text.replaceAll('\n', ' ')}',
        ),
      );
    }

    final tags = _labels(item['labels'], importedLabels);
    final mediaAttachments = <String>[];
    final mediaReferences = <String>[];
    var totalMediaBytes = 0;
    final attachments = item['attachments'];
    if (attachments is List) {
      for (final rawAttachment in attachments) {
        if (rawAttachment is! Map) continue;
        final attachment = Map<String, dynamic>.from(rawAttachment);
        final path = _string(attachment['filePath']);
        final mimeType = _string(attachment['mimetype'])?.toLowerCase();
        if (path == null ||
            mimeType == null ||
            !const {
              'image/jpeg',
              'image/png',
              'image/gif',
              'image/webp',
              'audio/mp4',
              'audio/mpeg',
              'audio/ogg',
              'audio/webm',
              'audio/wav',
              'audio/aac',
            }.contains(mimeType)) {
          continue;
        }
        final file = _findAttachment(path, files);
        if (file == null ||
            file.size > NoteTransferCodec.maximumAttachmentBytes) {
          continue;
        }
        final data = file.content as List<int>;
        totalMediaBytes += data.length;
        if (totalMediaBytes > NoteTransferCodec.maximumTotalAttachmentBytes) {
          break;
        }
        final name = path.split('/').last.trim();
        final media = NoteMediaAttachment(
          id: const Uuid().v4(),
          name: name.isEmpty
              ? (mimeType.startsWith('audio/') ? 'Voice note' : 'Image')
              : name,
          mimeType: mimeType,
          kind: mimeType.startsWith('audio/') ? 'voice' : 'image',
          createdAt: createdAt,
          base64Data: base64Encode(data),
        );
        mediaAttachments.add(media.encode());
        mediaReferences
            .add('![${media.name}](gitvault-attachment://${media.id})');
      }
    }
    if (mediaReferences.isNotEmpty) contentParts.addAll(mediaReferences);

    final isTrashed = item['isTrashed'] == true;
    return Note(
      uuid: const Uuid().v4(),
      title: title.length <= 500 ? title : title.substring(0, 500),
      content: contentParts.join('\n\n'),
      formatVersion: 2,
      color: _color(item['color']),
      isPinned: item['isPinned'] == true,
      tags: tags,
      isArchived: item['isArchived'] == true,
      trashedAt: isTrashed ? importedAt.toUtc() : null,
      mediaAttachments: mediaAttachments,
      reminderAt: reminderAt,
      reminderRecurrence: reminderRecurrence,
      createdAt: createdAt,
      modifiedAt: modifiedAt,
    );
  }

  bool _looksLikeNote(Map<String, dynamic> item) =>
      item.containsKey('textContent') ||
      item.containsKey('listContent') ||
      item.containsKey('attachments') ||
      item.containsKey('userEditedTimestampUsec');

  List<_TakeoutListItem> _listItems(Map<String, dynamic> item) {
    dynamic raw = item['listContent'] ?? item['list'] ?? item['items'];
    final annotations = item['annotations'];
    if (raw == null && annotations is Map) raw = annotations['list'];
    if (raw == null && annotations is List) {
      for (final annotation in annotations) {
        if (annotation is Map && annotation['list'] != null) {
          raw = annotation['list'];
          break;
        }
      }
    }
    if (raw is Map) {
      raw = raw['listContent'] ?? raw['listItems'] ?? raw['items'];
    }
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((item) => _TakeoutListItem(
              text: _string(item['text']) ?? '',
              isChecked: item['isChecked'] == true || item['checked'] == true,
            ))
        .where((item) => item.text.trim().isNotEmpty)
        .toList();
  }

  List<String> _labels(dynamic value, Set<String> importedLabels) {
    if (value is! List) return const [];
    final result = <String>[];
    for (final entry in value) {
      final label = entry is Map ? _string(entry['name'])?.trim() : null;
      if (label == null || label.isEmpty || label.length > 80) continue;
      String? existing;
      for (final knownLabel in importedLabels) {
        if (knownLabel.toLowerCase() == label.toLowerCase()) {
          existing = knownLabel;
          break;
        }
      }
      if (existing != null) {
        result.add(existing);
      } else if (importedLabels.length < 50) {
        importedLabels.add(label);
        result.add(label);
      }
    }
    return result.toSet().toList();
  }

  NoteColor _color(dynamic value) {
    final name = _string(value)?.toLowerCase();
    return switch (name) {
      'red' => NoteColor.red,
      'orange' => NoteColor.orange,
      'yellow' => NoteColor.yellow,
      'green' => NoteColor.green,
      'teal' => NoteColor.teal,
      'blue' => NoteColor.blue,
      'dark_blue' || 'darkblue' => NoteColor.darkBlue,
      'purple' => NoteColor.purple,
      'pink' => NoteColor.pink,
      'brown' => NoteColor.brown,
      'gray' || 'grey' => NoteColor.gray,
      _ => NoteColor.white,
    };
  }

  DateTime? _timestamp(dynamic value) {
    final microseconds =
        value is num ? value.toInt() : int.tryParse(value?.toString() ?? '');
    if (microseconds == null || microseconds <= 0) return null;
    try {
      return DateTime.fromMicrosecondsSinceEpoch(microseconds, isUtc: true);
    } on RangeError {
      return null;
    }
  }

  Map? _firstReminder(dynamic value) {
    if (value is List) {
      for (final item in value) {
        if (item is Map) return item;
      }
    }
    if (value is Map) return value;
    return null;
  }

  DateTime? _reminderTime(dynamic value) {
    if (value is Map) {
      final seconds = value['seconds'];
      if (seconds is num) {
        return DateTime.fromMillisecondsSinceEpoch(
          seconds.toInt() * 1000,
          isUtc: true,
        );
      }
      value = value['timestampUsec'] ?? value['dateTime'] ?? value['value'];
    }
    if (value is num) {
      final integer = value.toInt();
      if (integer > 0 && integer < 100000000000000) {
        return DateTime.fromMillisecondsSinceEpoch(integer, isUtc: true);
      }
      return _timestamp(integer);
    }
    if (value is String) {
      return DateTime.tryParse(value) ?? _timestamp(value);
    }
    return null;
  }

  ArchiveFile? _findAttachment(String path, Map<String, ArchiveFile> files) {
    final normalized = _normalizePath(path);
    final direct = files[normalized];
    if (direct != null) return direct;
    final basename = normalized.split('/').last;
    for (final entry in files.entries) {
      if (entry.key.split('/').last == basename) return entry.value;
    }
    return null;
  }

  String _normalizePath(String value) => value
      .replaceAll('\\', '/')
      .split('/')
      .where((part) => part.isNotEmpty && part != '.')
      .join('/');

  String? _string(dynamic value) => value is String ? value : null;
}

class _TakeoutListItem {
  final String text;
  final bool isChecked;

  const _TakeoutListItem({required this.text, required this.isChecked});
}

class GoogleKeepTakeoutException implements Exception {
  final String code;

  const GoogleKeepTakeoutException(this.code);

  @override
  String toString() => 'GoogleKeepTakeoutException($code)';
}
