import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:integration_test/integration_test.dart';
import 'package:gitvault/core/services/note_reminder_service.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'R-07 requests permission, delivers, and removes an Android reminder',
    (tester) async {
      await Hive.initFlutter();
      final service = NoteReminderService.instance;
      final permissionGranted = await service.requestPermission();
      expect(permissionGranted, isTrue);

      final now = DateTime.now();
      final note = Note(
        uuid: 'android-reminder-${now.microsecondsSinceEpoch}',
        title: 'Android reminder integration test',
        content: '',
        reminderAt: now.add(const Duration(seconds: 15)),
        reminderRecurrence: 'none',
        createdAt: now,
        modifiedAt: now,
      );
      final notificationId = service.notificationIdFor(note.uuid);
      final plugin = FlutterLocalNotificationsPlugin();

      try {
        await service.reconcile([note]);
        final scheduled = await plugin.pendingNotificationRequests();
        expect(
          scheduled.any((request) => request.id == notificationId),
          isTrue,
        );

        final delivered = await tester.runAsync<bool>(() async {
          final deadline = DateTime.now().add(const Duration(minutes: 2));
          while (DateTime.now().isBefore(deadline)) {
            final active = await plugin.getActiveNotifications();
            if (active
                .any((notification) => notification.id == notificationId)) {
              return true;
            }
            await Future<void>.delayed(const Duration(seconds: 5));
          }
          return false;
        });
        expect(delivered, isTrue);

        await service.reconcile([]);
        final afterRemoval = await plugin.pendingNotificationRequests();
        expect(
          afterRemoval.any((request) => request.id == notificationId),
          isFalse,
        );
      } finally {
        await service.reconcile([]);
        await Hive.close();
      }
    },
  );
}
