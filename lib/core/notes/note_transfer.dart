import 'dart:convert';
import 'dart:typed_data';

import 'package:yaml/yaml.dart';
import 'package:uuid/uuid.dart';

import '../../data/models/note.dart';

class ImportedMarkdownNote {
  final String title;
  final String content;
  final List<String> aliases;
  final List<String> tags;
  final NoteColor color;
  final NoteBackground background;
  final bool isPinned;
  final bool isArchived;
  final DateTime? journalDate;
  final DateTime? reminderAt;
  final String reminderRecurrence;
  final DateTime? createdAt;
  final DateTime? modifiedAt;
  final int sortOrder;
  final List<String> mediaAttachments;

  const ImportedMarkdownNote({
    required this.title,
    required this.content,
    required this.aliases,
    required this.tags,
    required this.color,
    this.background = NoteBackground.none,
    required this.isPinned,
    this.isArchived = false,
    this.journalDate,
    this.reminderAt,
    this.reminderRecurrence = 'none',
    this.createdAt,
    this.modifiedAt,
    this.sortOrder = 0,
    this.mediaAttachments = const [],
  });
}

class NoteTransferCodec {
  static const maximumImportBytes = 64 * 1024 * 1024;
  static const maximumAttachmentBytes = 30 * 1024 * 1024;
  static const maximumTotalAttachmentBytes = 35 * 1024 * 1024;

  const NoteTransferCodec();

  String encode(Note note) {
    final metadata = <String, dynamic>{
      'gitvault_format': 1,
      'source_id': note.uuid,
      'title': note.title,
      'aliases': note.aliases,
      'tags': note.tags,
      'color': note.color.name,
      'background': note.background.name,
      'pinned': note.isPinned,
      'archived': note.isArchived,
      'sort_order': note.sortOrder,
      if (note.journalDate != null)
        'journal_date': note.journalDate!.toUtc().toIso8601String(),
      if (note.reminderAt != null)
        'reminder_at': note.reminderAt!.toIso8601String(),
      if (note.reminderRecurrence != 'none')
        'reminder_recurrence': note.reminderRecurrence,
      'created_at': note.createdAt.toUtc().toIso8601String(),
      'modified_at': note.modifiedAt.toUtc().toIso8601String(),
    };
    var markdown = note.markdownContent;
    final attachments = {
      for (final attachment in note.decodedMediaAttachments)
        attachment.id: attachment,
    };
    final reference = RegExp(
      r'!\[([^\]]*)\]\(gitvault-attachment://([A-Za-z0-9-]+)\)',
    );
    markdown = markdown.replaceAllMapped(reference, (match) {
      final attachment = attachments[match.group(2)];
      if (attachment == null) return match.group(0)!;
      final label = match.group(1) ?? attachment.name;
      return '![$label](data:${attachment.mimeType};base64,${attachment.base64Data})';
    });
    return '---\n${jsonEncode(metadata)}\n---\n$markdown';
  }

  Uint8List encodeBytes(Note note) =>
      Uint8List.fromList(utf8.encode(encode(note)));

  ImportedMarkdownNote decodeBytes(
    Uint8List bytes, {
    required String fallbackName,
  }) {
    if (bytes.length > maximumImportBytes) {
      throw const NoteTransferException('file_too_large');
    }
    return decode(utf8.decode(bytes), fallbackName: fallbackName);
  }

  ImportedMarkdownNote decode(
    String source, {
    required String fallbackName,
  }) {
    var content = source;
    Map<String, dynamic> metadata = const {};
    final normalized = source.replaceAll('\r\n', '\n');
    if (normalized.startsWith('---\n')) {
      final end = normalized.indexOf('\n---\n', 4);
      if (end >= 0) {
        final frontMatter = normalized.substring(4, end);
        try {
          final decoded = loadYaml(frontMatter);
          final value = _normalizeYaml(decoded);
          if (value is Map<String, dynamic>) metadata = value;
          content = normalized.substring(end + 5);
        } on YamlException {
          throw const NoteTransferException('invalid_front_matter');
        }
      }
    }

    final fallbackTitle = fallbackName
        .replaceFirst(RegExp(r'\.md$', caseSensitive: false), '')
        .trim();
    final title = _string(metadata['title'])?.trim() ?? fallbackTitle;
    if (title.length > 500 || content.length > maximumImportBytes) {
      throw const NoteTransferException('note_too_large');
    }
    final aliases = _strings(metadata['aliases']);
    final tags = _strings(metadata['tags']);
    if (aliases.length > 50 || tags.length > 50) {
      throw const NoteTransferException('too_many_metadata_values');
    }

    final colorName = _string(metadata['color'])?.toLowerCase();
    final color = NoteColor.values.firstWhere(
      (candidate) => candidate.name == colorName,
      orElse: () => NoteColor.white,
    );
    final backgroundName = _string(metadata['background']);
    final background = NoteBackground.values.firstWhere(
      (candidate) => candidate.name == backgroundName,
      orElse: () => NoteBackground.none,
    );
    final journalDate = DateTime.tryParse(
      _string(metadata['journal_date']) ?? '',
    );
    final reminderAt = DateTime.tryParse(
      _string(metadata['reminder_at']) ?? '',
    );
    final reminderRecurrence =
        switch (_string(metadata['reminder_recurrence'])) {
      'daily' => 'daily',
      'weekly' => 'weekly',
      'monthly' => 'monthly',
      _ => 'none',
    };
    final createdAt = DateTime.tryParse(_string(metadata['created_at']) ?? '');
    final modifiedAt =
        DateTime.tryParse(_string(metadata['modified_at']) ?? '');
    final sortOrder = metadata['sort_order'] is num
        ? (metadata['sort_order'] as num).toInt()
        : 0;

    var totalAttachmentBytes = 0;
    final mediaAttachments = <String>[];
    final imageReference = RegExp(
      r'!\[([^\]]*)\]\(data:((?:image/(?:jpeg|png|gif|webp))|(?:audio/(?:mp4|mpeg|ogg|webm|wav|aac)));base64,([A-Za-z0-9+/=]+)\)',
      caseSensitive: false,
    );
    content = content.replaceAllMapped(imageReference, (match) {
      final mimeType = match.group(2)!.toLowerCase();
      final bytes = base64Decode(match.group(3)!);
      if (bytes.length > maximumAttachmentBytes) {
        throw const NoteTransferException('attachment_too_large');
      }
      totalAttachmentBytes += bytes.length;
      if (totalAttachmentBytes > maximumTotalAttachmentBytes) {
        throw const NoteTransferException('attachments_too_large');
      }
      final attachment = NoteMediaAttachment(
        id: const Uuid().v4(),
        name: match.group(1)?.trim().isNotEmpty == true
            ? match.group(1)!.trim()
            : (mimeType.startsWith('audio/') ? 'Voice note' : 'Image'),
        mimeType: mimeType,
        kind: mimeType.startsWith('audio/') ? 'voice' : 'image',
        createdAt: DateTime.now(),
        base64Data: base64Encode(bytes),
      );
      mediaAttachments.add(attachment.encode());
      return '![${match.group(1)}](gitvault-attachment://${attachment.id})';
    });

    return ImportedMarkdownNote(
      title: title,
      content: content,
      aliases: aliases,
      tags: tags,
      color: color,
      background: background,
      isPinned: metadata['pinned'] == true,
      isArchived: metadata['archived'] == true,
      journalDate: journalDate,
      reminderAt: reminderAt,
      reminderRecurrence: reminderRecurrence,
      createdAt: createdAt,
      modifiedAt: modifiedAt,
      sortOrder: sortOrder,
      mediaAttachments: mediaAttachments,
    );
  }

  dynamic _normalizeYaml(dynamic value) {
    if (value is YamlMap || value is Map) {
      return <String, dynamic>{
        for (final entry in (value as Map).entries)
          entry.key.toString(): _normalizeYaml(entry.value),
      };
    }
    if (value is YamlList || value is List) {
      return (value as List).map(_normalizeYaml).toList();
    }
    return value;
  }

  String? _string(dynamic value) => value is String ? value : null;

  List<String> _strings(dynamic value) {
    if (value is! List) return const [];
    return value
        .whereType<String>()
        .map((item) => item.trim().replaceFirst(RegExp(r'^#'), ''))
        .where((item) => item.isNotEmpty && item.length <= 80)
        .toSet()
        .toList();
  }
}

class NoteTransferException implements Exception {
  final String code;

  const NoteTransferException(this.code);

  @override
  String toString() => 'NoteTransferException($code)';
}
