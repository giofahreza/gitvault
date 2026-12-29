import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gitvault/core/providers/providers.dart';
import 'package:gitvault/core/services/google_reminder_sync_service.dart';
import 'package:gitvault/data/models/note.dart';
import 'package:gitvault/features/notes/note_reminders_screen.dart';

void main() {
  testWidgets('shows Google connect control without exposing credentials',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          noteRemindersProvider.overrideWith((_) => const <Note>[]),
          googleReminderConnectionProvider.overrideWith(
            (_) => const GoogleReminderConnectionState(isSupported: true),
          ),
        ],
        child: const MaterialApp(home: NoteRemindersScreen()),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('connect-google-reminders')), findsOneWidget);
    expect(find.text('Publish reminders to Google'), findsOneWidget);
    expect(find.textContaining('access-token'), findsNothing);
  });

  testWidgets('shows sync and disconnect controls for a connected account',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          noteRemindersProvider.overrideWith((_) => const <Note>[]),
          googleReminderConnectionProvider.overrideWith(
            (_) => const GoogleReminderConnectionState(
              isSupported: true,
              accountEmail: 'person@example.com',
            ),
          ),
        ],
        child: const MaterialApp(home: NoteRemindersScreen()),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('sync-google-reminders')), findsOneWidget);
    expect(
      find.byKey(const Key('disconnect-google-reminders')),
      findsOneWidget,
    );
    expect(find.textContaining('person@example.com'), findsOneWidget);
  });

  testWidgets('explains unavailable Google publishing on unsupported targets',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          noteRemindersProvider.overrideWith((_) => const <Note>[]),
          googleReminderConnectionProvider.overrideWith(
            (_) => const GoogleReminderConnectionState(
              isSupported: false,
              unavailableReason: 'Desktop sign-in is not configured.',
            ),
          ),
        ],
        child: const MaterialApp(home: NoteRemindersScreen()),
      ),
    );
    await tester.pump();

    expect(find.text('Google reminder publishing unavailable'), findsOneWidget);
    expect(find.text('Desktop sign-in is not configured.'), findsOneWidget);
    expect(find.byKey(const Key('connect-google-reminders')), findsNothing);
  });
}
