import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter/services.dart';
import 'package:timezone/data/latest.dart' as timezone_data;
import 'package:timezone/timezone.dart' as timezone;

import '../../data/models/note.dart';
import 'persistent_ssh_service.dart';

class NoteReminderService {
  NoteReminderService._();

  static final NoteReminderService instance = NoteReminderService._();
  static const _firstNotificationId = 1000000000;
  static const _notificationIdRange = 900000000;
  static const _timezoneChannel =
      MethodChannel('com.giofahreza.gitvault/notes_reminder');

  bool _timezoneLoaded = false;

  bool get isSupportedOnCurrentPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  Future<bool> requestPermission() async {
    if (!isSupportedOnCurrentPlatform) return false;
    return PersistentSshService().requestNoteReminderPermission();
  }

  Future<void> reconcile(List<Note> notes) async {
    if (!isSupportedOnCurrentPlatform) return;
    await _ensureTimezone();

    final service = PersistentSshService();
    final now = DateTime.now();
    final reminders = notes.where((note) {
      final reminderAt = note.reminderAt;
      return !note.isTemplate &&
          note.trashedAt == null &&
          reminderAt != null &&
          (note.reminderRecurrence != 'none' || reminderAt.isAfter(now));
    }).toList();
    final desiredIds =
        reminders.map((note) => notificationIdFor(note.uuid)).toSet();
    final pending = await service.pendingNotificationRequests();
    for (final request in pending) {
      if (_isNoteReminderId(request.id) && !desiredIds.contains(request.id)) {
        await service.cancelNoteReminder(request.id);
      }
    }

    for (final note in reminders) {
      final reminderAt = note.reminderAt!;
      final scheduledAt = _nextOccurrence(reminderAt, note.reminderRecurrence);
      await service.scheduleNoteReminder(
        notificationId: notificationIdFor(note.uuid),
        scheduledAt: timezone.TZDateTime.from(scheduledAt, timezone.local),
        repeatAt: _repeatComponents(note.reminderRecurrence),
      );
    }
  }

  int notificationIdFor(String uuid) {
    final digest = sha256.convert(utf8.encode(uuid)).bytes;
    final value =
        digest.take(4).fold<int>(0, (current, byte) => (current << 8) | byte);
    return _firstNotificationId + value % _notificationIdRange;
  }

  DateTime nextOccurrence(
    DateTime reminderAt,
    String recurrence,
  ) =>
      _nextOccurrence(reminderAt, recurrence);

  /// Calculates a recurrence from an explicit reference time. Google Calendar
  /// publishing uses this so its event starts at the same next occurrence as
  /// the local notification scheduler.
  DateTime nextOccurrenceAt(
    DateTime reminderAt,
    String recurrence, {
    required DateTime now,
  }) =>
      _nextOccurrence(reminderAt, recurrence, now: now);

  bool _isNoteReminderId(int id) =>
      id >= _firstNotificationId &&
      id < _firstNotificationId + _notificationIdRange;

  Future<void> _ensureTimezone() async {
    if (_timezoneLoaded) return;
    timezone_data.initializeTimeZones();
    try {
      final locationId =
          await _timezoneChannel.invokeMethod<String>('getLocalTimeZone');
      if (locationId != null && locationId.isNotEmpty) {
        timezone.setLocalLocation(timezone.getLocation(locationId));
      }
    } on PlatformException {
      // The timezone database's UTC default remains available as a fallback.
    } on MissingPluginException {
      // Non-Android targets do not expose this channel.
    } catch (_) {
      // Fall back to UTC if the device reports an unknown timezone identifier.
    }
    _timezoneLoaded = true;
  }

  DateTime _nextOccurrence(
    DateTime reminderAt,
    String recurrence, {
    DateTime? now,
  }) {
    final localReminder = reminderAt.toLocal();
    final currentTime = now ?? DateTime.now();
    if (localReminder.isAfter(currentTime) || recurrence == 'none') {
      return localReminder;
    }

    if (recurrence == 'daily') {
      var next = DateTime(
        currentTime.year,
        currentTime.month,
        currentTime.day,
        localReminder.hour,
        localReminder.minute,
      );
      if (!next.isAfter(currentTime)) next = next.add(const Duration(days: 1));
      return next;
    }

    if (recurrence == 'weekly') {
      var daysUntil = (localReminder.weekday - currentTime.weekday + 7) % 7;
      var next = DateTime(
        currentTime.year,
        currentTime.month,
        currentTime.day + daysUntil,
        localReminder.hour,
        localReminder.minute,
      );
      if (!next.isAfter(currentTime)) next = next.add(const Duration(days: 7));
      return next;
    }

    if (recurrence == 'monthly') {
      var year = currentTime.year;
      var month = currentTime.month;
      var next = _monthlyDate(
        year,
        month,
        localReminder.day,
        localReminder.hour,
        localReminder.minute,
      );
      if (!next.isAfter(currentTime)) {
        month++;
        if (month > 12) {
          month = 1;
          year++;
        }
        next = _monthlyDate(
          year,
          month,
          localReminder.day,
          localReminder.hour,
          localReminder.minute,
        );
      }
      return next;
    }

    return localReminder;
  }

  DateTime _monthlyDate(int year, int month, int day, int hour, int minute) {
    final lastDay = DateTime(year, month + 1, 0).day;
    return DateTime(year, month, day > lastDay ? lastDay : day, hour, minute);
  }

  DateTimeComponents? _repeatComponents(String recurrence) {
    switch (recurrence) {
      case 'daily':
        return DateTimeComponents.time;
      case 'weekly':
        return DateTimeComponents.dayOfWeekAndTime;
      case 'monthly':
        return DateTimeComponents.dayOfMonthAndTime;
      default:
        return null;
    }
  }
}
