import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../../data/models/note.dart';

/// Deduplicates automatic publishing while allowing a failed attempt to retry.
///
/// The signature includes every field copied to Google, so title and body
/// edits publish even when the reminder schedule itself did not change.
class GoogleReminderAutoSync {
  String? _lastSuccessfulSignature;
  String? _latestSignature;
  final Set<String> _inFlightSignatures = <String>{};

  String signatureFor(List<Note> reminders) {
    final ordered = reminders.toList()
      ..sort((left, right) => left.uuid.compareTo(right.uuid));
    final payload = jsonEncode([
      for (final note in ordered)
        [
          note.uuid,
          note.title,
          note.markdownContent,
          note.reminderAt?.millisecondsSinceEpoch,
          note.reminderRecurrence,
        ],
    ]);
    return sha256.convert(utf8.encode(payload)).toString();
  }

  Future<bool> synchronize(
    List<Note> reminders,
    Future<bool> Function() publish,
  ) async {
    final signature = signatureFor(reminders);
    _latestSignature = signature;
    if (_lastSuccessfulSignature == signature ||
        !_inFlightSignatures.add(signature)) {
      return false;
    }

    try {
      final published = await publish();
      if (published && _latestSignature == signature) {
        _lastSuccessfulSignature = signature;
      }
      return published;
    } finally {
      _inFlightSignatures.remove(signature);
    }
  }
}
