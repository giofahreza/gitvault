import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:timezone/data/latest.dart' as timezone_data;
import 'package:timezone/timezone.dart' as timezone;

import '../../data/models/note.dart';
import '../crypto/key_storage.dart';
import 'note_reminder_service.dart';

/// OAuth scopes used only while publishing reminders to the user's account.
///
/// The access token is acquired from the platform Google Sign-In implementation
/// for each request and is deliberately never written into GitVault storage.
const googleReminderScopes = <String>[
  'email',
  'https://www.googleapis.com/auth/tasks',
  'https://www.googleapis.com/auth/calendar.events',
  'https://www.googleapis.com/auth/calendar.settings.readonly',
];

/// A short-lived authorized Google API session.
class GoogleReminderSession {
  final String email;
  final String accessToken;

  const GoogleReminderSession({required this.email, required this.accessToken});
}

/// Separates OAuth from API reconciliation so the sync contract is testable and
/// alternative platform sign-in implementations can be supplied later.
abstract class GoogleReminderAuth {
  bool get isSupported;
  String? get unavailableReason;

  /// Returns a non-interactive existing authorization, if one is available.
  Future<GoogleReminderSession?> currentSession();

  /// Starts a user-driven authorization flow.
  Future<GoogleReminderSession?> connect();

  /// Revokes the locally cached sign-in authorization where the platform allows.
  Future<void> disconnect();
}

/// Google Sign-In adapter for Android, iOS, and web.
///
/// Android uses the OAuth configuration registered for the app package and
/// signing certificate. Web builds must supply
/// `GOOGLE_OAUTH_WEB_CLIENT_ID` with `--dart-define`. Desktop targets expose a
/// clear unavailable state until a native PKCE adapter is added.
class GoogleSignInReminderAuth implements GoogleReminderAuth {
  GoogleSignInReminderAuth({GoogleSignIn? signIn}) : _providedSignIn = signIn;

  static const _webClientId = String.fromEnvironment(
    'GOOGLE_OAUTH_WEB_CLIENT_ID',
  );
  static const _serverClientId = String.fromEnvironment(
    'GOOGLE_OAUTH_SERVER_CLIENT_ID',
  );

  final GoogleSignIn? _providedSignIn;
  GoogleSignIn? _signIn;

  @override
  bool get isSupported {
    if (kIsWeb) return _webClientId.isNotEmpty;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS;
  }

  @override
  String? get unavailableReason {
    if (kIsWeb && _webClientId.isEmpty) {
      return 'This web build needs GOOGLE_OAUTH_WEB_CLIENT_ID before it can connect to Google.';
    }
    if (!kIsWeb && !isSupported) {
      return 'Google reminder publishing is currently available on Android, iOS, and configured web builds.';
    }
    return null;
  }

  GoogleSignIn get _client => _signIn ??= _providedSignIn ??
      GoogleSignIn(
        scopes: googleReminderScopes,
        clientId: kIsWeb && _webClientId.isNotEmpty ? _webClientId : null,
        serverClientId:
            kIsWeb || _serverClientId.isEmpty ? null : _serverClientId,
      );

  @override
  Future<GoogleReminderSession?> currentSession() async {
    if (!isSupported) return null;
    try {
      return _sessionFor(await _client.signInSilently());
    } catch (_) {
      // Sync must not surface a platform sign-in failure as a token value.
      return null;
    }
  }

  @override
  Future<GoogleReminderSession?> connect() async {
    if (!isSupported) {
      throw GoogleReminderAuthException(
        unavailableReason ?? 'Google sign-in is unavailable on this platform.',
      );
    }
    try {
      return _sessionFor(await _client.signIn());
    } catch (error) {
      throw GoogleReminderAuthException('Google sign-in failed: $error');
    }
  }

  @override
  Future<void> disconnect() async {
    if (!isSupported) return;
    try {
      await _client.disconnect();
    } catch (_) {
      // Some providers only support local sign-out. Either way no token is
      // persisted by this adapter, and the local mapping is cleared by service.
      await _client.signOut();
    }
  }

  Future<GoogleReminderSession?> _sessionFor(
    GoogleSignInAccount? account,
  ) async {
    if (account == null) return null;
    final token = (await account.authentication).accessToken;
    if (token == null || token.isEmpty) return null;
    return GoogleReminderSession(email: account.email, accessToken: token);
  }
}

class GoogleReminderAuthException implements Exception {
  final String message;

  const GoogleReminderAuthException(this.message);

  @override
  String toString() => message;
}

/// A locally stored link to records that GitVault created remotely.
///
/// This data is intentionally device-local. It contains no OAuth credentials
/// and keeps GitVault from ever changing arbitrary Google Tasks or Calendar
/// records that happen to resemble a reminder.
class GoogleReminderRemoteLink {
  final String? taskId;
  final String? calendarEventId;

  const GoogleReminderRemoteLink({this.taskId, this.calendarEventId});

  bool get isEmpty => taskId == null && calendarEventId == null;

  GoogleReminderRemoteLink copyWith({
    String? taskId,
    bool clearTaskId = false,
    String? calendarEventId,
    bool clearCalendarEventId = false,
  }) =>
      GoogleReminderRemoteLink(
        taskId: clearTaskId ? null : taskId ?? this.taskId,
        calendarEventId: clearCalendarEventId
            ? null
            : calendarEventId ?? this.calendarEventId,
      );

  Map<String, dynamic> toJson() => {
        if (taskId != null) 'taskId': taskId,
        if (calendarEventId != null) 'calendarEventId': calendarEventId,
      };

  static GoogleReminderRemoteLink? tryParse(Object? value) {
    if (value is! Map) return null;
    final taskId = value['taskId'];
    final calendarEventId = value['calendarEventId'];
    if (taskId != null && taskId is! String) return null;
    if (calendarEventId != null && calendarEventId is! String) return null;
    return GoogleReminderRemoteLink(
      taskId: taskId as String?,
      calendarEventId: calendarEventId as String?,
    );
  }
}

/// Device-local state for the optional one-way Google reminder publisher.
class GoogleReminderSyncState {
  final String? accountEmail;
  final String? tasksListId;
  final Map<String, GoogleReminderRemoteLink> links;

  GoogleReminderSyncState({
    this.accountEmail,
    this.tasksListId,
    Map<String, GoogleReminderRemoteLink> links = const {},
  }) : links = Map.unmodifiable(links);

  factory GoogleReminderSyncState.empty() => GoogleReminderSyncState();

  GoogleReminderSyncState copyWith({
    String? accountEmail,
    bool clearAccountEmail = false,
    String? tasksListId,
    bool clearTasksListId = false,
    Map<String, GoogleReminderRemoteLink>? links,
  }) =>
      GoogleReminderSyncState(
        accountEmail:
            clearAccountEmail ? null : accountEmail ?? this.accountEmail,
        tasksListId: clearTasksListId ? null : tasksListId ?? this.tasksListId,
        links: links ?? this.links,
      );

  Map<String, dynamic> toJson() => {
        if (accountEmail != null) 'accountEmail': accountEmail,
        if (tasksListId != null) 'tasksListId': tasksListId,
        'links': links.map((noteId, link) => MapEntry(noteId, link.toJson())),
      };

  static GoogleReminderSyncState fromJsonString(String? value) {
    if (value == null || value.isEmpty) return GoogleReminderSyncState.empty();
    try {
      final decoded = jsonDecode(value);
      if (decoded is! Map) return GoogleReminderSyncState.empty();
      final email = decoded['accountEmail'];
      final listId = decoded['tasksListId'];
      final links = <String, GoogleReminderRemoteLink>{};
      final rawLinks = decoded['links'];
      if (rawLinks is Map) {
        for (final entry in rawLinks.entries) {
          if (entry.key is! String) continue;
          final link = GoogleReminderRemoteLink.tryParse(entry.value);
          if (link != null && !link.isEmpty) links[entry.key as String] = link;
        }
      }
      return GoogleReminderSyncState(
        accountEmail: email is String && email.isNotEmpty ? email : null,
        tasksListId: listId is String && listId.isNotEmpty ? listId : null,
        links: links,
      );
    } catch (_) {
      return GoogleReminderSyncState.empty();
    }
  }
}

abstract class GoogleReminderSyncStateStore {
  Future<GoogleReminderSyncState> read();
  Future<void> write(GoogleReminderSyncState state);
  Future<void> clear();
}

class KeyStorageGoogleReminderSyncStateStore
    implements GoogleReminderSyncStateStore {
  final KeyStorage _keyStorage;

  KeyStorageGoogleReminderSyncStateStore(this._keyStorage);

  @override
  Future<void> clear() async {
    await _keyStorage.initialize();
    await _keyStorage.clearGoogleReminderSyncState();
  }

  @override
  Future<GoogleReminderSyncState> read() async {
    await _keyStorage.initialize();
    return GoogleReminderSyncState.fromJsonString(
      await _keyStorage.getGoogleReminderSyncState(),
    );
  }

  @override
  Future<void> write(GoogleReminderSyncState state) async {
    await _keyStorage.initialize();
    await _keyStorage.storeGoogleReminderSyncState(jsonEncode(state.toJson()));
  }
}

/// Result counters allow the UI to report exactly what an explicit sync did.
class GoogleReminderSyncResult {
  int createdTasks = 0;
  int updatedTasks = 0;
  int recreatedTasks = 0;
  int deletedTasks = 0;
  int createdCalendarEvents = 0;
  int updatedCalendarEvents = 0;
  int recreatedCalendarEvents = 0;
  int deletedCalendarEvents = 0;

  int get published =>
      createdTasks +
      updatedTasks +
      recreatedTasks +
      createdCalendarEvents +
      updatedCalendarEvents +
      recreatedCalendarEvents;
}

/// Token-free connection information suitable for rendering in the UI.
class GoogleReminderConnectionState {
  final bool isSupported;
  final String? unavailableReason;
  final String? accountEmail;

  const GoogleReminderConnectionState({
    required this.isSupported,
    this.unavailableReason,
    this.accountEmail,
  });

  bool get isConnected => accountEmail != null;
}

/// One-way publisher from active GitVault reminders to Google services.
///
/// Calendar is the faithful representation: it preserves local time and
/// recurrence. Google Tasks only supports a date-only due field, so it gets a
/// date-only mirror with the actual reminder time and recurrence in its notes.
class GoogleReminderSyncService {
  static const _tasksListTitle = 'GitVault Reminders';
  static bool _timeZoneDatabaseLoaded = false;

  final GoogleReminderAuth _auth;
  final GoogleReminderSyncStateStore _stateStore;
  final http.Client _httpClient;
  final DateTime Function() _now;
  Future<void> _operationQueue = Future<void>.value();

  GoogleReminderSyncService({
    required GoogleReminderAuth auth,
    required GoogleReminderSyncStateStore stateStore,
    http.Client? httpClient,
    DateTime Function()? now,
  })  : _auth = auth,
        _stateStore = stateStore,
        _httpClient = httpClient ?? http.Client(),
        _now = now ?? DateTime.now;

  bool get isSupported => _auth.isSupported;
  String? get unavailableReason => _auth.unavailableReason;

  Future<GoogleReminderSyncState> state() => _stateStore.read();

  Future<GoogleReminderSession?> currentSession() => _auth.currentSession();

  Future<GoogleReminderConnectionState> connectionState() async {
    if (!_auth.isSupported) {
      return GoogleReminderConnectionState(
        isSupported: false,
        unavailableReason: _auth.unavailableReason,
      );
    }
    final session = await _auth.currentSession();
    return GoogleReminderConnectionState(
      isSupported: true,
      accountEmail: session?.email,
    );
  }

  Future<GoogleReminderSession?> connect() =>
      _runSerialized<GoogleReminderSession?>(() async {
        final session = await _auth.connect();
        if (session == null) return null;
        var state = await _stateStore.read();
        if (state.accountEmail != session.email) {
          state = GoogleReminderSyncState(accountEmail: session.email);
        }
        await _stateStore.write(state);
        return session;
      });

  /// Removes local links and asks the platform provider to revoke its session.
  /// Existing Google records remain in the account, because once a user
  /// disconnects GitVault must no longer mutate them.
  Future<void> disconnect() => _runSerialized<void>(() async {
        await _auth.disconnect();
        await _stateStore.clear();
      });

  /// Publishes active reminders and removes only records identified by the
  /// locally stored GitVault links.
  Future<GoogleReminderSyncResult> synchronize(List<Note> notes) =>
      _runSerialized<GoogleReminderSyncResult>(() => _synchronize(notes));

  Future<GoogleReminderSyncResult> _synchronize(List<Note> notes) async {
    if (!_auth.isSupported) {
      throw GoogleReminderAuthException(
        _auth.unavailableReason ?? 'Google reminder sync is unavailable.',
      );
    }
    final session = await _auth.currentSession();
    if (session == null) {
      throw const GoogleReminderAuthException(
        'Connect a Google account before synchronizing reminders.',
      );
    }

    var syncState = await _stateStore.read();
    if (syncState.accountEmail != session.email) {
      syncState = GoogleReminderSyncState(accountEmail: session.email);
      await _stateStore.write(syncState);
    }

    final tasksListId = await _ensureTasksList(session, syncState.tasksListId);
    if (syncState.tasksListId != tasksListId) {
      syncState = syncState.copyWith(tasksListId: tasksListId);
      await _stateStore.write(syncState);
    }
    final calendarTimeZone = await _calendarTimeZone(session);
    final now = _now();
    final activeNotes = notes.where((note) => _isActiveReminder(note, now));
    final activeIds = activeNotes.map((note) => note.uuid).toSet();
    final result = GoogleReminderSyncResult();

    for (final note in activeNotes) {
      var link = syncState.links[note.uuid] ?? const GoogleReminderRemoteLink();
      final task = await _upsertTask(
        session,
        tasksListId,
        link.taskId,
        note,
        calendarTimeZone,
        result,
      );
      link = link.copyWith(taskId: task);
      syncState = _replaceLink(syncState, note.uuid, link);
      await _stateStore.write(syncState);

      final event = await _upsertCalendarEvent(
        session,
        link.calendarEventId,
        note,
        calendarTimeZone,
        now,
        result,
      );
      link = link.copyWith(calendarEventId: event);
      syncState = _replaceLink(syncState, note.uuid, link);
      await _stateStore.write(syncState);
    }

    for (final entry in List<MapEntry<String, GoogleReminderRemoteLink>>.from(
      syncState.links.entries,
    )) {
      if (activeIds.contains(entry.key)) continue;
      var link = entry.value;
      if (link.taskId != null) {
        await _deleteTask(session, tasksListId, link.taskId!);
        link = link.copyWith(clearTaskId: true);
        result.deletedTasks++;
        syncState = _replaceLink(syncState, entry.key, link);
        await _stateStore.write(syncState);
      }
      if (link.calendarEventId != null) {
        await _deleteCalendarEvent(session, link.calendarEventId!);
        link = link.copyWith(clearCalendarEventId: true);
        result.deletedCalendarEvents++;
        syncState = _replaceLink(syncState, entry.key, link);
        await _stateStore.write(syncState);
      }
    }
    return result;
  }

  Future<T> _runSerialized<T>(Future<T> Function() operation) {
    final result = _operationQueue.then<T>((_) => operation());
    _operationQueue = result.then<void>(
      (_) {},
      onError: (Object _, StackTrace __) {},
    );
    return result;
  }

  GoogleReminderSyncState _replaceLink(
    GoogleReminderSyncState state,
    String noteId,
    GoogleReminderRemoteLink link,
  ) {
    final links = Map<String, GoogleReminderRemoteLink>.from(state.links);
    if (link.isEmpty) {
      links.remove(noteId);
    } else {
      links[noteId] = link;
    }
    return state.copyWith(links: links);
  }

  bool _isActiveReminder(Note note, DateTime now) {
    final reminderAt = note.reminderAt;
    return !note.isTemplate &&
        note.trashedAt == null &&
        reminderAt != null &&
        (note.reminderRecurrence != 'none' || reminderAt.isAfter(now));
  }

  Future<String> _ensureTasksList(
    GoogleReminderSession session,
    String? knownListId,
  ) async {
    if (knownListId != null && knownListId.isNotEmpty) {
      try {
        await _request(session, 'GET', _taskListUri(knownListId));
        return knownListId;
      } on GoogleReminderApiException catch (error) {
        if (error.statusCode != 404) rethrow;
      }
    }
    String? pageToken;
    do {
      final query = <String, String>{'maxResults': '100'};
      if (pageToken != null) query['pageToken'] = pageToken;
      final response = await _request(
        session,
        'GET',
        Uri.https('tasks.googleapis.com', '/tasks/v1/users/@me/lists', query),
      );
      final data = _object(response, 'read Google Tasks lists');
      final items = data['items'];
      if (items is List) {
        for (final item in items) {
          if (item is Map &&
              item['title'] == _tasksListTitle &&
              item['id'] is String) {
            return item['id'] as String;
          }
        }
      }
      pageToken = data['nextPageToken'] as String?;
    } while (pageToken != null && pageToken.isNotEmpty);

    final response = await _request(
      session,
      'POST',
      Uri.https('tasks.googleapis.com', '/tasks/v1/users/@me/lists'),
      body: {'title': _tasksListTitle},
    );
    return _requiredId(response, 'create GitVault Tasks list');
  }

  Future<String?> _calendarTimeZone(GoogleReminderSession session) async {
    try {
      final response = await _request(
        session,
        'GET',
        Uri.https(
          'www.googleapis.com',
          '/calendar/v3/users/me/settings/timezone',
        ),
      );
      final value = _object(response, 'read Google Calendar timezone')['value'];
      if (value is String && value.isNotEmpty) {
        _ensureTimeZoneDatabase();
        try {
          timezone.getLocation(value);
          return value;
        } catch (_) {
          // Fall back to the reminder's RFC3339 offset if this timezone is
          // unavailable in the local timezone database.
        }
      }
    } catch (_) {
      // The note's DateTime still carries its local offset when account
      // settings cannot be read.
    }
    return null;
  }

  Future<String> _upsertTask(
    GoogleReminderSession session,
    String tasksListId,
    String? taskId,
    Note note,
    String? timeZoneId,
    GoogleReminderSyncResult result,
  ) async {
    final payload = _taskPayload(note, timeZoneId);
    if (taskId != null) {
      try {
        await _request(
          session,
          'PATCH',
          _taskUri(tasksListId, taskId),
          body: payload,
        );
        result.updatedTasks++;
        return taskId;
      } on GoogleReminderApiException catch (error) {
        if (error.statusCode != 404) rethrow;
      }
      final response = await _request(
        session,
        'POST',
        _taskUri(tasksListId),
        body: payload,
      );
      result.recreatedTasks++;
      return _requiredId(response, 'recreate Google Task');
    }
    final response = await _request(
      session,
      'POST',
      _taskUri(tasksListId),
      body: payload,
    );
    result.createdTasks++;
    return _requiredId(response, 'create Google Task');
  }

  Future<String> _upsertCalendarEvent(
    GoogleReminderSession session,
    String? eventId,
    Note note,
    String? timeZoneId,
    DateTime now,
    GoogleReminderSyncResult result,
  ) async {
    final payload = _calendarPayload(note, timeZoneId, now);
    if (eventId != null) {
      final updatePayload = payload.containsKey('recurrence')
          ? payload
          : <String, dynamic>{...payload, 'recurrence': <String>[]};
      try {
        await _request(
          session,
          'PATCH',
          _calendarEventUri(eventId),
          body: updatePayload,
        );
        result.updatedCalendarEvents++;
        return eventId;
      } on GoogleReminderApiException catch (error) {
        if (error.statusCode != 404) rethrow;
      }
      final response = await _request(
        session,
        'POST',
        _calendarEventUri(),
        body: payload,
      );
      result.recreatedCalendarEvents++;
      return _requiredId(response, 'recreate Google Calendar event');
    }
    final response = await _request(
      session,
      'POST',
      _calendarEventUri(),
      body: payload,
    );
    result.createdCalendarEvents++;
    return _requiredId(response, 'create Google Calendar event');
  }

  Future<void> _deleteTask(
    GoogleReminderSession session,
    String tasksListId,
    String taskId,
  ) async {
    try {
      await _request(session, 'DELETE', _taskUri(tasksListId, taskId));
    } on GoogleReminderApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
  }

  Future<void> _deleteCalendarEvent(
    GoogleReminderSession session,
    String eventId,
  ) async {
    try {
      await _request(session, 'DELETE', _calendarEventUri(eventId));
    } on GoogleReminderApiException catch (error) {
      if (error.statusCode != 404) rethrow;
    }
  }

  Map<String, dynamic> _taskPayload(Note note, String? timeZoneId) {
    final occurrence = _nextOccurrence(note, _now());
    final at = _inTimeZone(occurrence, timeZoneId);
    final recurrence = _recurrenceDescription(note.reminderRecurrence);
    return {
      'title': _displayTitle(note),
      'notes': _truncate(
        [
          'GitVault reminder at ${_formatTaskTime(at)}.',
          if (recurrence != null) recurrence,
          if (note.markdownContent.trim().isNotEmpty)
            note.markdownContent.trim(),
        ].join('\n\n'),
        8192,
      ),
      // Google Tasks intentionally discards a due time. Calendar below holds
      // the canonical time and recurrence.
      'due': '${_datePart(at)}T00:00:00.000Z',
    };
  }

  Map<String, dynamic> _calendarPayload(
    Note note,
    String? timeZoneId,
    DateTime now,
  ) {
    final rrule = _rrule(note.reminderRecurrence);
    // Google requires an IANA timezone for recurring events. For one-time
    // events, RFC3339's explicit offset is sufficient and preserves the
    // reminder time when Calendar settings cannot be read.
    final eventTimeZoneId =
        timeZoneId ?? (rrule == null ? null : 'UTC');
    final at = _inTimeZone(_nextOccurrence(note, now), eventTimeZoneId);
    final end = at.add(const Duration(minutes: 1));
    final payload = <String, dynamic>{
      'summary': _displayTitle(note),
      'description': _calendarDescription(note),
      'start': {
        'dateTime': _rfc3339(at),
        if (eventTimeZoneId != null) 'timeZone': eventTimeZoneId,
      },
      'end': {
        'dateTime': _rfc3339(end),
        if (eventTimeZoneId != null) 'timeZone': eventTimeZoneId,
      },
      'reminders': {
        'useDefault': false,
        'overrides': [
          {'method': 'popup', 'minutes': 0},
        ],
      },
      // Calendar PATCH preserves omitted fields. An empty recurrence list
      // clears an existing repeating event when the note becomes one-time.
      if (rrule != null) 'recurrence': [rrule],
      'extendedProperties': {
        'private': {
          'gitvaultNoteId': note.uuid,
          'gitvaultSource': 'reminder',
        },
      },
    };
    return payload;
  }

  DateTime _nextOccurrence(Note note, DateTime now) =>
      NoteReminderService.instance.nextOccurrenceAt(
        note.reminderAt!,
        note.reminderRecurrence,
        now: now,
      );

  DateTime _inTimeZone(DateTime value, String? timeZoneId) {
    if (timeZoneId == null || timeZoneId.isEmpty) return value;
    try {
      _ensureTimeZoneDatabase();
      return timezone.TZDateTime.from(value, timezone.getLocation(timeZoneId));
    } catch (_) {
      return value.toUtc();
    }
  }

  void _ensureTimeZoneDatabase() {
    if (_timeZoneDatabaseLoaded) return;
    timezone_data.initializeTimeZones();
    _timeZoneDatabaseLoaded = true;
  }

  String _displayTitle(Note note) {
    final title = note.title.trim();
    return _truncate(title.isEmpty ? 'GitVault reminder' : title, 1024);
  }

  String _calendarDescription(Note note) => _truncate(
        [
          'Created by GitVault. Changes in Google do not modify this encrypted note.',
          if (note.markdownContent.trim().isNotEmpty)
            note.markdownContent.trim(),
        ].join('\n\n'),
        8192,
      );

  String _truncate(String value, int maximumCharacters) {
    if (maximumCharacters <= 0) return '';
    if (value.runes.length <= maximumCharacters) return value;
    if (maximumCharacters == 1) return '…';
    return '${String.fromCharCodes(value.runes.take(maximumCharacters - 1))}…';
  }

  String? _recurrenceDescription(String recurrence) => switch (recurrence) {
        'daily' => 'Repeats daily.',
        'weekly' => 'Repeats weekly.',
        'monthly' => 'Repeats monthly.',
        _ => null,
      };

  String? _rrule(String recurrence) => switch (recurrence) {
        'daily' => 'RRULE:FREQ=DAILY',
        'weekly' => 'RRULE:FREQ=WEEKLY',
        'monthly' => 'RRULE:FREQ=MONTHLY',
        _ => null,
      };

  String _datePart(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-${value.month.toString().padLeft(2, '0')}-${value.day.toString().padLeft(2, '0')}';

  String _formatTaskTime(DateTime value) =>
      '${_datePart(value)} ${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}';

  String _rfc3339(DateTime value) {
    final date = _datePart(value);
    final time =
        '${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}:${value.second.toString().padLeft(2, '0')}.${value.millisecond.toString().padLeft(3, '0')}';
    final offset = value.timeZoneOffset;
    if (offset == Duration.zero) return '${date}T${time}Z';
    final totalMinutes = offset.inMinutes.abs();
    final sign = offset.isNegative ? '-' : '+';
    return '${date}T$time$sign${(totalMinutes ~/ 60).toString().padLeft(2, '0')}:${(totalMinutes % 60).toString().padLeft(2, '0')}';
  }

  Uri _taskUri(String listId, [String? taskId]) => Uri.https(
        'tasks.googleapis.com',
        '/tasks/v1/lists/${Uri.encodeComponent(listId)}/tasks${taskId == null ? '' : '/${Uri.encodeComponent(taskId)}'}',
      );

  Uri _taskListUri(String listId) => Uri.https(
        'tasks.googleapis.com',
        '/tasks/v1/users/@me/lists/${Uri.encodeComponent(listId)}',
      );

  Uri _calendarEventUri([String? eventId]) => Uri.https(
        'www.googleapis.com',
        '/calendar/v3/calendars/primary/events${eventId == null ? '' : '/${Uri.encodeComponent(eventId)}'}',
      );

  Future<http.Response> _request(
    GoogleReminderSession session,
    String method,
    Uri uri, {
    Map<String, dynamic>? body,
  }) async {
    final request = http.Request(method, uri)
      ..headers['authorization'] = 'Bearer ${session.accessToken}'
      ..headers['accept'] = 'application/json';
    if (body != null) {
      request.headers['content-type'] = 'application/json; charset=utf-8';
      request.body = jsonEncode(body);
    }
    final response =
        await http.Response.fromStream(await _httpClient.send(request));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw GoogleReminderApiException(response.statusCode, response.body);
    }
    return response;
  }

  Map<String, dynamic> _object(http.Response response, String action) {
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Fall through to the useful API error below.
    }
    throw GoogleReminderApiException(
      response.statusCode,
      '$action returned an invalid response.',
    );
  }

  String _requiredId(http.Response response, String action) {
    final id = _object(response, action)['id'];
    if (id is String && id.isNotEmpty) return id;
    throw GoogleReminderApiException(
      response.statusCode,
      '$action did not return an ID.',
    );
  }
}

class GoogleReminderApiException implements Exception {
  final int statusCode;
  final String message;

  const GoogleReminderApiException(this.statusCode, this.message);

  @override
  String toString() =>
      'Google reminder API request failed ($statusCode): $message';
}
