import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:gitvault/core/services/note_reminder_service.dart';
import 'package:gitvault/data/models/note.dart';
import 'package:hive/hive.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final service = NoteReminderService.instance;
  const notificationChannel =
      MethodChannel('dexterous.com/flutter/local_notifications');
  const timezoneChannel =
      MethodChannel('com.giofahreza.gitvault/notes_reminder');
  final notificationCalls = <MethodCall>[];
  final canceledIds = <int>[];
  final scheduledCalls = <Map<Object?, Object?>>[];
  var pendingNotifications = <Map<String, Object?>>[];
  var permissionGranted = true;
  late Directory hiveDirectory;

  group('R-07 reminder recurrence', () {
    test('keeps a future one-time reminder unchanged', () {
      final now = DateTime(2026, 3, 4, 8, 30);
      final reminderAt = DateTime(2026, 3, 4, 9, 15);

      expect(
        service.nextOccurrenceAt(reminderAt, 'none', now: now),
        reminderAt,
      );
    });

    test('does not repeat a missed one-time reminder', () {
      final now = DateTime(2026, 3, 4, 8, 30);
      final reminderAt = DateTime(2026, 3, 3, 9, 15);

      expect(
        service.nextOccurrenceAt(reminderAt, 'none', now: now),
        reminderAt,
      );
    });

    test('moves a missed daily reminder to tomorrow at its local time', () {
      final now = DateTime(2026, 3, 4, 8, 30);
      final reminderAt = DateTime(2026, 3, 4, 8, 15);

      expect(
        service.nextOccurrenceAt(reminderAt, 'daily', now: now),
        DateTime(2026, 3, 5, 8, 15),
      );
    });

    test('moves a missed weekly reminder to the next matching weekday', () {
      final now = DateTime(2026, 3, 4, 10, 30);
      final reminderAt = DateTime(2026, 3, 2, 9, 15);

      expect(
        service.nextOccurrenceAt(reminderAt, 'weekly', now: now),
        DateTime(2026, 3, 9, 9, 15),
      );
    });

    test('clamps a monthly recurrence to the next month-end', () {
      final now = DateTime(2026, 2, 1, 10);
      final reminderAt = DateTime(2026, 1, 31, 9, 15);

      expect(
        service.nextOccurrenceAt(reminderAt, 'monthly', now: now),
        DateTime(2026, 2, 28, 9, 15),
      );
    });
  });

  group('R-07 Android notification scheduling', () {
    setUpAll(() async {
      hiveDirectory = await Directory.systemTemp.createTemp(
        'gitvault-note-reminder-test-',
      );
      Hive.init(hiveDirectory.path);
    });

    tearDownAll(() async {
      await Hive.close();
      if (await hiveDirectory.exists()) {
        await hiveDirectory.delete(recursive: true);
      }
    });

    setUp(() {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      notificationCalls.clear();
      canceledIds.clear();
      scheduledCalls.clear();
      pendingNotifications = [];
      permissionGranted = true;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(notificationChannel, (call) async {
        notificationCalls.add(call);
        switch (call.method) {
          case 'initialize':
          case 'createNotificationChannel':
            return true;
          case 'requestNotificationsPermission':
            return permissionGranted;
          case 'pendingNotificationRequests':
            return pendingNotifications;
          case 'cancel':
            final arguments = call.arguments;
            canceledIds.add(
              arguments is Map ? arguments['id'] as int : arguments as int,
            );
            return null;
          case 'zonedSchedule':
            scheduledCalls.add(
              Map<Object?, Object?>.from(call.arguments as Map),
            );
            return null;
          default:
            return null;
        }
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(timezoneChannel, (call) async {
        if (call.method == 'getLocalTimeZone') return 'Asia/Jakarta';
        return null;
      });
    });

    tearDown(() {
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(notificationChannel, null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(timezoneChannel, null);
    });

    test(
        'requests permission, schedules active reminders, and cancels stale ones',
        () async {
      final now = DateTime.now();
      final oneTime = _note(
        'one-time-reminder',
        reminderAt: now.add(const Duration(days: 1)),
      );
      final weekly = _note(
        'weekly-reminder',
        reminderAt: now.add(const Duration(days: 2)),
        reminderRecurrence: 'weekly',
      );
      final archived = _note(
        'archived-reminder',
        reminderAt: now.add(const Duration(days: 3)),
      ).copyWith(isArchived: true);
      final expiredOneTime = _note(
        'expired-one-time',
        reminderAt: now.subtract(const Duration(days: 1)),
      );
      final trashed = _note(
        'trashed-reminder',
        reminderAt: now.add(const Duration(days: 4)),
      ).copyWith(trashedAt: now);
      final template = _note(
        'template-reminder',
        reminderAt: now.add(const Duration(days: 5)),
      ).copyWith(isTemplate: true);
      final staleId = service.notificationIdFor('deleted-note');
      pendingNotifications = [
        {'id': staleId, 'title': 'Old reminder', 'body': '', 'payload': ''},
        {'id': 42, 'title': 'SSH session', 'body': '', 'payload': ''},
      ];

      expect(await service.requestPermission(), isTrue);
      await service.reconcile([
        oneTime,
        weekly,
        archived,
        expiredOneTime,
        trashed,
        template,
      ]);

      expect(canceledIds, [staleId]);
      expect(scheduledCalls, hasLength(3));
      expect(
        scheduledCalls.map((call) => call['id']).toSet(),
        {
          service.notificationIdFor(oneTime.uuid),
          service.notificationIdFor(weekly.uuid),
          service.notificationIdFor(archived.uuid),
        },
      );
      final weeklyCall = scheduledCalls.singleWhere(
        (call) => call['id'] == service.notificationIdFor(weekly.uuid),
      );
      expect(weeklyCall['payload'], 'note-reminder');
      expect(
        weeklyCall['matchDateTimeComponents'],
        DateTimeComponents.dayOfWeekAndTime.index,
      );
      expect(weeklyCall['timeZoneName'], 'Asia/Jakarta');
      expect(
        (weeklyCall['platformSpecifics'] as Map<Object?, Object?>)['channelId'],
        'note_reminders',
      );
      expect(
        notificationCalls
            .where((call) => call.method == 'requestNotificationsPermission'),
        hasLength(1),
      );
    });

    test('reports notification permission denial', () async {
      permissionGranted = false;

      expect(await service.requestPermission(), isFalse);
    });

    test('does not request Android permission on desktop', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;

      expect(await service.requestPermission(), isFalse);
      expect(
        notificationCalls
            .where((call) => call.method == 'requestNotificationsPermission'),
        isEmpty,
      );
    });
  });
}

Note _note(
  String uuid, {
  DateTime? reminderAt,
  String reminderRecurrence = 'none',
}) {
  final now = DateTime.now();
  return Note(
    uuid: uuid,
    title: uuid,
    content: '',
    reminderAt: reminderAt,
    reminderRecurrence: reminderRecurrence,
    createdAt: now,
    modifiedAt: now,
  );
}
