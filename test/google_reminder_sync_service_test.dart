import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'package:gitvault/core/services/google_reminder_sync_service.dart';
import 'package:gitvault/data/models/note.dart';

void main() {
  final now = DateTime.utc(2027, 1, 1, 9);

  group('GoogleReminderSyncService', () {
    test(
        'publishes only active reminders to a dedicated Tasks list and Calendar',
        () async {
      final auth = _FakeGoogleReminderAuth();
      final stateStore = _MemoryStateStore();
      var generatedTaskId = 0;
      var generatedEventId = 0;
      final client = _FakeGoogleClient((request) {
        if (request.url.path.endsWith('/users/@me/lists')) {
          if (request.method == 'GET') return _json(200, {'items': []});
          return _json(200, {'id': 'gitvault-list'});
        }
        if (request.url.path.endsWith('/settings/timezone')) {
          return _json(200, {'value': 'Asia/Jakarta'});
        }
        if (request.url.path.contains('/tasks/v1/lists/gitvault-list/tasks')) {
          return _json(200, {'id': 'task-${++generatedTaskId}'});
        }
        if (request.url.path
            .endsWith('/calendar/v3/calendars/primary/events')) {
          return _json(200, {'id': 'event-${++generatedEventId}'});
        }
        return _json(
          500,
          {'error': 'Unexpected ${request.method} ${request.url}'},
        );
      });
      final service = GoogleReminderSyncService(
        auth: auth,
        stateStore: stateStore,
        httpClient: client,
        now: () => now,
      );

      final active = _note(
        'active',
        reminderAt: DateTime.utc(2027, 1, 3, 1, 30),
        reminderRecurrence: 'daily',
      );
      final expiredOneTime = _note(
        'expired',
        reminderAt: DateTime.utc(2026, 12, 30, 1, 30),
      );
      final template = _note(
        'template',
        reminderAt: DateTime.utc(2027, 1, 4, 1, 30),
      ).copyWith(isTemplate: true);
      final trashed = _note(
        'trashed',
        reminderAt: DateTime.utc(2027, 1, 4, 1, 30),
      ).copyWith(trashedAt: now);
      final withoutReminder = _note('without-reminder');

      final result = await service.synchronize([
        active,
        expiredOneTime,
        template,
        trashed,
        withoutReminder,
      ]);

      expect(result.createdTasks, 1);
      expect(result.createdCalendarEvents, 1);
      expect(stateStore.state.tasksListId, 'gitvault-list');
      expect(stateStore.state.links.keys, unorderedEquals(['active']));

      final taskRequest = client.requests.singleWhere(
        (request) =>
            request.url.path.contains('/tasks/v1/lists/gitvault-list/tasks'),
      );
      final task = jsonDecode(taskRequest.body) as Map<String, dynamic>;
      expect(task['title'], 'active');
      expect(task['due'], '2027-01-03T00:00:00.000Z');
      expect(task['notes'], contains('Repeats daily'));

      final calendarRequest = client.requests.singleWhere(
        (request) =>
            request.url.path
                .endsWith('/calendar/v3/calendars/primary/events') &&
            request.method == 'POST',
      );
      final calendar = jsonDecode(calendarRequest.body) as Map<String, dynamic>;
      expect(
        calendar['extendedProperties']['private']['gitvaultNoteId'],
        'active',
      );
      expect(calendar['start']['timeZone'], 'Asia/Jakarta');
      expect(calendar['start']['dateTime'], '2027-01-03T08:30:00.000+07:00');
      expect(calendar['recurrence'], ['RRULE:FREQ=DAILY']);
    });

    test(
        'keeps Calendar recurrence for daily, weekly, monthly, and one-time reminders',
        () async {
      final client = _successClient();
      final stateStore = _MemoryStateStore();
      final service = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: stateStore,
        httpClient: client,
        now: () => now,
      );

      await service.synchronize([
        _note(
          'daily',
          reminderAt: DateTime.utc(2027, 1, 2, 1, 30),
          reminderRecurrence: 'daily',
        ),
        _note(
          'weekly',
          reminderAt: DateTime.utc(2027, 1, 3, 1, 30),
          reminderRecurrence: 'weekly',
        ),
        _note(
          'monthly',
          reminderAt: DateTime.utc(2027, 1, 4, 1, 30),
          reminderRecurrence: 'monthly',
        ),
        _note('once', reminderAt: DateTime.utc(2027, 1, 5, 1, 30)),
      ]);

      final payloads = client.requests
          .where(
            (request) =>
                request.method == 'POST' &&
                request.url.path
                    .endsWith('/calendar/v3/calendars/primary/events'),
          )
          .map((request) => jsonDecode(request.body) as Map<String, dynamic>)
          .toList();
      final byId = <String, Map<String, dynamic>>{
        for (final payload in payloads)
          payload['extendedProperties']['private']['gitvaultNoteId'] as String:
              payload,
      };

      expect(byId['daily']!['recurrence'], ['RRULE:FREQ=DAILY']);
      expect(byId['weekly']!['recurrence'], ['RRULE:FREQ=WEEKLY']);
      expect(byId['monthly']!['recurrence'], ['RRULE:FREQ=MONTHLY']);
      expect(byId['once']!.containsKey('recurrence'), isFalse);
      expect(
        byId['weekly']!['start']['dateTime'],
        '2027-01-03T08:30:00.000+07:00',
      );
    });

    test(
        'updates tracked records, recreates a missing event, and removes only stale links',
        () async {
      final stateStore = _MemoryStateStore(
        GoogleReminderSyncState(
          accountEmail: 'person@example.com',
          tasksListId: 'gitvault-list',
          links: const {
            'keep': GoogleReminderRemoteLink(
              taskId: 'task-keep',
              calendarEventId: 'event-keep',
            ),
            'stale': GoogleReminderRemoteLink(
              taskId: 'task-stale',
              calendarEventId: 'event-stale',
            ),
          },
        ),
      );
      final client = _FakeGoogleClient((request) {
        if (request.method == 'GET' &&
            request.url.path.endsWith('/users/@me/lists/gitvault-list')) {
          return _json(200, {'id': 'gitvault-list'});
        }
        if (request.url.path.endsWith('/users/@me/lists')) {
          return _json(200, {'items': []});
        }
        if (request.url.path.endsWith('/settings/timezone')) {
          return _json(200, {'value': 'Asia/Jakarta'});
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/task-keep')) {
          return _json(200, {'id': 'task-keep'});
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/event-keep')) {
          return _json(404, {'error': 'gone'});
        }
        if (request.method == 'POST' &&
            request.url.path
                .endsWith('/calendar/v3/calendars/primary/events')) {
          return _json(200, {'id': 'event-recreated'});
        }
        if (request.method == 'DELETE' &&
            (request.url.path.endsWith('/task-stale') ||
                request.url.path.endsWith('/event-stale'))) {
          return _json(204, null);
        }
        return _json(
          500,
          {'error': 'Unexpected ${request.method} ${request.url}'},
        );
      });
      final service = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: stateStore,
        httpClient: client,
        now: () => now,
      );

      final result = await service.synchronize([
        _note('keep', reminderAt: DateTime.utc(2027, 1, 3, 1, 30)),
      ]);

      expect(result.updatedTasks, 1);
      expect(result.recreatedCalendarEvents, 1);
      expect(result.deletedTasks, 1);
      expect(result.deletedCalendarEvents, 1);
      expect(stateStore.state.links.keys, unorderedEquals(['keep']));
      expect(stateStore.state.links['keep']!.taskId, 'task-keep');
      expect(
        stateStore.state.links['keep']!.calendarEventId,
        'event-recreated',
      );
      expect(
        client.requests
            .where((request) => request.method == 'DELETE')
            .map((request) => request.url.path),
        containsAll([
          '/tasks/v1/lists/gitvault-list/tasks/task-stale',
          '/calendar/v3/calendars/primary/events/event-stale',
        ]),
      );
    });

    test('AC-005 accepts UTC and falls back to an offset-only Calendar event',
        () async {
      expect(
        googleReminderScopes,
        contains('https://www.googleapis.com/auth/calendar.settings.readonly'),
      );

      final utcClient = _successClient(timeZone: 'UTC');
      final utcService = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: _MemoryStateStore(),
        httpClient: utcClient,
        now: () => now,
      );
      await utcService.synchronize([
        _note('utc', reminderAt: DateTime.utc(2027, 1, 3, 1, 30)),
      ]);
      final utcEvent = _calendarPosts(utcClient).single;
      expect(utcEvent['start']['timeZone'], 'UTC');
      expect(utcEvent['start']['dateTime'], '2027-01-03T01:30:00.000Z');

      final fallbackClient = _successClient(timeZoneStatus: 403);
      final fallbackService = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: _MemoryStateStore(),
        httpClient: fallbackClient,
        now: () => now,
      );
      await fallbackService.synchronize([
        _note('fallback', reminderAt: DateTime.utc(2027, 1, 3, 1, 30)),
      ]);
      final fallbackEvent = _calendarPosts(fallbackClient).single;
      expect(fallbackEvent['start'].containsKey('timeZone'), isFalse);
      expect(
        fallbackEvent['start']['dateTime'],
        matches(RegExp(r'Z$|[+-]\d{2}:\d{2}$')),
      );

      final recurringFallbackClient = _successClient(timeZoneStatus: 403);
      final recurringFallbackService = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: _MemoryStateStore(),
        httpClient: recurringFallbackClient,
        now: () => now,
      );
      await recurringFallbackService.synchronize([
        _note(
          'recurring-fallback',
          reminderAt: DateTime.utc(2027, 1, 3, 1, 30),
          reminderRecurrence: 'daily',
        ),
      ]);
      final recurringFallbackEvent =
          _calendarPosts(recurringFallbackClient).single;
      expect(recurringFallbackEvent['start']['timeZone'], 'UTC');
      expect(recurringFallbackEvent['recurrence'], ['RRULE:FREQ=DAILY']);
    });

    test('AC-006 clears a tracked Calendar recurrence for a one-time reminder',
        () async {
      final client = _FakeGoogleClient((request) {
        if (request.method == 'GET' &&
            request.url.path.endsWith('/users/@me/lists/gitvault-list')) {
          return _json(200, {'id': 'gitvault-list'});
        }
        if (request.url.path.endsWith('/settings/timezone')) {
          return _json(200, {'value': 'UTC'});
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/tasks/task-keep')) {
          return _json(200, {'id': 'task-keep'});
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/events/event-keep')) {
          return _json(200, {'id': 'event-keep'});
        }
        return _json(
          500,
          {'error': 'Unexpected ${request.method} ${request.url}'},
        );
      });
      final service = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: _MemoryStateStore(
          GoogleReminderSyncState(
            accountEmail: 'person@example.com',
            tasksListId: 'gitvault-list',
            links: {
              'keep': const GoogleReminderRemoteLink(
                taskId: 'task-keep',
                calendarEventId: 'event-keep',
              ),
            },
          ),
        ),
        httpClient: client,
        now: () => now,
      );

      await service.synchronize([
        _note('keep', reminderAt: DateTime.utc(2027, 1, 3, 1, 30)),
      ]);

      final eventPatch = client.requests.singleWhere(
        (request) =>
            request.method == 'PATCH' &&
            request.url.path.endsWith('/event-keep'),
      );
      final payload = jsonDecode(eventPatch.body) as Map<String, dynamic>;
      expect(payload['recurrence'], isEmpty);
    });

    test('AC-007 recreates a remotely deleted GitVault Tasks list', () async {
      final stateStore = _MemoryStateStore(
        GoogleReminderSyncState(
          accountEmail: 'person@example.com',
          tasksListId: 'deleted-list',
          links: {
            'keep': const GoogleReminderRemoteLink(taskId: 'old-task'),
          },
        ),
      );
      final client = _FakeGoogleClient((request) {
        if (request.method == 'GET' &&
            request.url.path.endsWith('/users/@me/lists/deleted-list')) {
          return _json(404, {'error': 'Task list was deleted'});
        }
        if (request.url.path.endsWith('/settings/timezone')) {
          return _json(200, {'value': 'UTC'});
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/deleted-list/tasks/old-task')) {
          return _json(404, {'error': 'Task list was deleted'});
        }
        if (request.method == 'POST' &&
            request.url.path.endsWith('/deleted-list/tasks')) {
          return _json(404, {'error': 'Task list was deleted'});
        }
        if (request.url.path.endsWith('/users/@me/lists')) {
          if (request.method == 'GET') return _json(200, {'items': []});
          return _json(200, {'id': 'recreated-list'});
        }
        if (request.method == 'PATCH' &&
            request.url.path.endsWith('/recreated-list/tasks/old-task')) {
          return _json(404, {'error': 'Task is not in the recreated list'});
        }
        if (request.method == 'POST' &&
            request.url.path.endsWith('/recreated-list/tasks')) {
          return _json(200, {'id': 'new-task'});
        }
        if (request.method == 'POST' &&
            request.url.path
                .endsWith('/calendar/v3/calendars/primary/events')) {
          return _json(200, {'id': 'event-keep'});
        }
        return _json(
          500,
          {'error': 'Unexpected ${request.method} ${request.url}'},
        );
      });
      final service = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: stateStore,
        httpClient: client,
        now: () => now,
      );

      final result = await service.synchronize([
        _note('keep', reminderAt: DateTime.utc(2027, 1, 3, 1, 30)),
      ]);

      expect(result.recreatedTasks, 1);
      expect(stateStore.state.tasksListId, 'recreated-list');
      expect(stateStore.state.links['keep']!.taskId, 'new-task');
    });

    test('AC-007 serializes connect, sync, and disconnect', () async {
      final auth = _BlockingGoogleReminderAuth();
      final stateStore = _MemoryStateStore();
      final service = GoogleReminderSyncService(
        auth: auth,
        stateStore: stateStore,
        httpClient: _successClient(),
        now: () => now,
      );

      final connect = service.connect();
      final sync = service.synchronize([
        _note('keep', reminderAt: DateTime.utc(2027, 1, 3, 1, 30)),
      ]);
      final disconnect = service.disconnect();

      await Future<void>.delayed(Duration.zero);
      expect(auth.events, ['connect:start']);

      auth.allowConnect.complete();
      await Future.wait<void>([connect, sync, disconnect]);

      expect(
        auth.events,
        ['connect:start', 'connect:end', 'session', 'disconnect'],
      );
      expect(stateStore.state.accountEmail, isNull);
      expect(stateStore.state.links, isEmpty);
    });

    test('AC-009 bounds Unicode title and body strings sent to Google',
        () async {
      final note = _note(
        'long',
        reminderAt: DateTime.utc(2027, 1, 3, 1, 30),
      ).copyWith(
        title: List<String>.filled(1100, '🙂').join(),
        content: List<String>.filled(9000, 'body').join(),
      );
      final client = _successClient();
      final service = GoogleReminderSyncService(
        auth: _FakeGoogleReminderAuth(),
        stateStore: _MemoryStateStore(),
        httpClient: client,
        now: () => now,
      );

      await service.synchronize([note]);

      final task = client.requests
          .where(
            (request) =>
                request.url.path.contains('/tasks/v1/lists/') &&
                request.url.path.endsWith('/tasks'),
          )
          .map((request) => jsonDecode(request.body) as Map<String, dynamic>)
          .single;
      final event = _calendarPosts(client).single;
      expect((task['title'] as String).runes.length, lessThanOrEqualTo(1024));
      expect((task['notes'] as String).runes.length, lessThanOrEqualTo(8192));
      expect(
        (event['summary'] as String).runes.length,
        lessThanOrEqualTo(1024),
      );
      expect(
        (event['description'] as String).runes.length,
        lessThanOrEqualTo(8192),
      );
      expect(task['title'], endsWith('…'));
    });
  });
}

class _FakeGoogleReminderAuth implements GoogleReminderAuth {
  @override
  bool get isSupported => true;

  @override
  String? get unavailableReason => null;

  @override
  Future<GoogleReminderSession?> currentSession() async =>
      const GoogleReminderSession(
        email: 'person@example.com',
        accessToken: 'access-token',
      );

  @override
  Future<GoogleReminderSession?> connect() => currentSession();

  @override
  Future<void> disconnect() async {}
}

class _BlockingGoogleReminderAuth extends _FakeGoogleReminderAuth {
  final allowConnect = Completer<void>();
  final events = <String>[];

  @override
  Future<GoogleReminderSession?> connect() async {
    events.add('connect:start');
    await allowConnect.future;
    events.add('connect:end');
    return const GoogleReminderSession(
      email: 'person@example.com',
      accessToken: 'access-token',
    );
  }

  @override
  Future<GoogleReminderSession?> currentSession() async {
    events.add('session');
    return const GoogleReminderSession(
      email: 'person@example.com',
      accessToken: 'access-token',
    );
  }

  @override
  Future<void> disconnect() async {
    events.add('disconnect');
  }
}

class _MemoryStateStore implements GoogleReminderSyncStateStore {
  GoogleReminderSyncState state;

  _MemoryStateStore([GoogleReminderSyncState? initial])
      : state = initial ?? GoogleReminderSyncState.empty();

  @override
  Future<void> clear() async {
    state = GoogleReminderSyncState.empty();
  }

  @override
  Future<GoogleReminderSyncState> read() async => state;

  @override
  Future<void> write(GoogleReminderSyncState next) async {
    state = next;
  }
}

class _FakeGoogleClient extends http.BaseClient {
  final http.Response Function(_RecordedRequest request) respond;
  final requests = <_RecordedRequest>[];

  _FakeGoogleClient(this.respond);

  List<_RecordedRequest> get posts =>
      requests.where((request) => request.method == 'POST').toList();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final body = request is http.Request ? request.body : '';
    final recorded = _RecordedRequest(request.method, request.url, body);
    requests.add(recorded);
    final response = respond(recorded);
    return http.StreamedResponse(
      Stream.value(utf8.encode(response.body)),
      response.statusCode,
      headers: response.headers,
      request: request,
    );
  }
}

class _RecordedRequest {
  final String method;
  final Uri url;
  final String body;

  const _RecordedRequest(this.method, this.url, this.body);
}

_FakeGoogleClient _successClient({
  String timeZone = 'Asia/Jakarta',
  int? timeZoneStatus,
}) {
  var taskId = 0;
  var eventId = 0;
  return _FakeGoogleClient((request) {
    if (request.url.path.endsWith('/users/@me/lists')) {
      if (request.method == 'GET') return _json(200, {'items': []});
      return _json(200, {'id': 'gitvault-list'});
    }
    if (request.url.path.endsWith('/settings/timezone')) {
      if (timeZoneStatus != null) {
        return _json(timeZoneStatus, {'error': 'Timezone unavailable'});
      }
      return _json(200, {'value': timeZone});
    }
    if (request.url.path.contains('/tasks/v1/lists/gitvault-list/tasks')) {
      return _json(200, {'id': 'task-${++taskId}'});
    }
    if (request.url.path.endsWith('/calendar/v3/calendars/primary/events')) {
      return _json(200, {'id': 'event-${++eventId}'});
    }
    return _json(500, {'error': 'Unexpected ${request.method} ${request.url}'});
  });
}

List<Map<String, dynamic>> _calendarPosts(_FakeGoogleClient client) =>
    client.requests
        .where(
          (request) =>
              request.method == 'POST' &&
              request.url.path
                  .endsWith('/calendar/v3/calendars/primary/events'),
        )
        .map((request) => jsonDecode(request.body) as Map<String, dynamic>)
        .toList();

http.Response _json(int status, Object? body) => http.Response(
      body == null ? '' : jsonEncode(body),
      status,
      headers: {'content-type': 'application/json'},
    );

Note _note(
  String uuid, {
  DateTime? reminderAt,
  String reminderRecurrence = 'none',
}) {
  final createdAt = DateTime.utc(2026, 12, 1);
  return Note(
    uuid: uuid,
    title: uuid,
    content: 'Body for $uuid',
    reminderAt: reminderAt,
    reminderRecurrence: reminderRecurrence,
    createdAt: createdAt,
    modifiedAt: createdAt,
  );
}
