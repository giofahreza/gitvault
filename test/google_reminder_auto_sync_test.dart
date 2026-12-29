import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/services/google_reminder_auto_sync.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  final note = Note(
    uuid: 'note-1',
    title: 'Original title',
    content: 'Original body',
    reminderAt: DateTime.utc(2027, 1, 3, 1, 30),
    createdAt: DateTime.utc(2026, 12, 1),
    modifiedAt: DateTime.utc(2026, 12, 1),
  );

  test('AC-008 signature changes when reminder title or body changes', () {
    final sync = GoogleReminderAutoSync();
    final original = sync.signatureFor([note]);

    expect(
      sync.signatureFor([note.copyWith(title: 'Changed title')]),
      isNot(original),
    );
    expect(
      sync.signatureFor([note.copyWith(content: 'Changed body')]),
      isNot(original),
    );
  });

  test('AC-008 a failed publish can retry the same reminder change', () async {
    final sync = GoogleReminderAutoSync();
    var attempts = 0;

    await expectLater(
      sync.synchronize([note], () async {
        attempts++;
        throw StateError('temporary failure');
      }),
      throwsStateError,
    );

    expect(
      await sync.synchronize([note], () async {
        attempts++;
        return true;
      }),
      isTrue,
    );
    expect(
      await sync.synchronize([note], () async {
        attempts++;
        return true;
      }),
      isFalse,
    );
    expect(attempts, 2);
  });

  test('AC-008 duplicate concurrent notifications start only one publish',
      () async {
    final sync = GoogleReminderAutoSync();
    final releasePublish = Completer<bool>();
    var attempts = 0;

    final first = sync.synchronize([note], () {
      attempts++;
      return releasePublish.future;
    });
    await Future<void>.delayed(Duration.zero);

    final duplicate = await sync.synchronize([note], () async {
      attempts++;
      return true;
    });

    expect(duplicate, isFalse);
    expect(attempts, 1);
    releasePublish.complete(true);
    expect(await first, isTrue);
  });
}
