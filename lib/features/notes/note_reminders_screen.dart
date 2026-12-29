import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/providers.dart';
import '../../core/services/foreground_sync_service.dart';
import '../../core/services/google_reminder_sync_service.dart';
import '../../core/services/note_reminder_service.dart';
import '../../data/models/note.dart';
import 'note_editor_screen.dart';

class NoteRemindersScreen extends ConsumerWidget {
  final bool embedded;

  const NoteRemindersScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remindersAsync = ref.watch(noteRemindersProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Reminders'),
        automaticallyImplyLeading: !embedded,
        actions: [
          if (embedded)
            IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(context).pop(),
            ),
        ],
      ),
      body: Column(
        children: [
          const _GoogleReminderConnectionCard(),
          Expanded(
            child: remindersAsync.when(
              data: (notes) => notes.isEmpty
                  ? const _EmptyReminders()
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                      itemCount: notes.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (context, index) => _ReminderNoteTile(
                        note: notes[index],
                        onOpen: () => _openNote(context, ref, notes[index]),
                        onRemove: () =>
                            _removeReminder(context, ref, notes[index]),
                      ),
                    ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) =>
                  Center(child: Text('Could not load reminders: $error')),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openNote(BuildContext context, WidgetRef ref, Note note) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => NoteEditorDialog(note: note)),
    );
    ref.invalidate(noteRemindersProvider);
    ref.invalidate(notesProvider);
  }

  Future<void> _removeReminder(
    BuildContext context,
    WidgetRef ref,
    Note note,
  ) async {
    try {
      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();
      await repository.updateNote(
        note.copyWith(reminderAt: null, reminderRecurrence: 'none'),
      );
      ref.invalidate(noteRemindersProvider);
      ref.invalidate(notesProvider);
      final googleService = ref.read(googleReminderSyncServiceProvider);
      if (googleService.isSupported &&
          await googleService.currentSession() != null) {
        try {
          await googleService.synchronize(await repository.getAllStoredNotes());
          ref.invalidate(googleReminderConnectionProvider);
        } catch (_) {
          // The local reminder was already removed. A later explicit Google
          // sync can retry a temporary network or authorization failure.
        }
      }
      ForegroundSyncService.scheduleSync(
        reason: 'note reminder removed',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not remove reminder: $error')),
      );
    }
  }
}

class _GoogleReminderConnectionCard extends ConsumerStatefulWidget {
  const _GoogleReminderConnectionCard();

  @override
  ConsumerState<_GoogleReminderConnectionCard> createState() =>
      _GoogleReminderConnectionCardState();
}

class _GoogleReminderConnectionCardState
    extends ConsumerState<_GoogleReminderConnectionCard> {
  bool _isWorking = false;

  Future<void> _connect() async {
    setState(() => _isWorking = true);
    try {
      final service = ref.read(googleReminderSyncServiceProvider);
      final session = await service.connect();
      if (session == null) {
        _showMessage('Google connection was cancelled.');
        return;
      }
      await _synchronize(service, connectedEmail: session.email);
    } catch (error) {
      _showMessage('Could not connect Google reminders: $error');
    } finally {
      if (mounted) setState(() => _isWorking = false);
      ref.invalidate(googleReminderConnectionProvider);
    }
  }

  Future<void> _sync() async {
    setState(() => _isWorking = true);
    try {
      await _synchronize(ref.read(googleReminderSyncServiceProvider));
    } catch (error) {
      _showMessage('Could not sync Google reminders: $error');
    } finally {
      if (mounted) setState(() => _isWorking = false);
      ref.invalidate(googleReminderConnectionProvider);
    }
  }

  Future<void> _synchronize(
    GoogleReminderSyncService service, {
    String? connectedEmail,
  }) async {
    final repository = ref.read(notesRepositoryProvider);
    await repository.initialize();
    final result =
        await service.synchronize(await repository.getAllStoredNotes());
    if (!mounted) return;
    final account = connectedEmail == null ? '' : ' for $connectedEmail';
    _showMessage(
      'Google reminders synced$account: ${result.published} published, '
      '${result.deletedTasks + result.deletedCalendarEvents} removed.',
    );
  }

  Future<void> _disconnect() async {
    setState(() => _isWorking = true);
    try {
      await ref.read(googleReminderSyncServiceProvider).disconnect();
      _showMessage(
        'Google reminder connection removed. Existing Google reminders were kept.',
      );
    } catch (error) {
      _showMessage('Could not disconnect Google reminders: $error');
    } finally {
      if (mounted) setState(() => _isWorking = false);
      ref.invalidate(googleReminderConnectionProvider);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final connection = ref.watch(googleReminderConnectionProvider);
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: connection.when(
          loading: () => const Row(
            children: [
              SizedBox(
                height: 18,
                width: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 12),
              Text('Checking Google reminder connection…'),
            ],
          ),
          error: (_, __) => _connectionContent(
            context,
            title: 'Google reminder connection unavailable',
            detail: 'Open this screen again to retry the connection check.',
          ),
          data: (state) {
            if (!state.isSupported) {
              return _connectionContent(
                context,
                title: 'Google reminder publishing unavailable',
                detail: state.unavailableReason ??
                    'This platform is not configured for Google sign-in.',
              );
            }
            if (!state.isConnected) {
              return _connectionContent(
                context,
                title: 'Publish reminders to Google',
                detail:
                    'Sync sends each reminder title and full note text to your Google account. Calendar keeps the time and repeat schedule; Google Tasks receives a date-only mirror.',
                action: FilledButton.icon(
                  key: const Key('connect-google-reminders'),
                  onPressed: _isWorking ? null : _connect,
                  icon: _isWorking
                      ? const SizedBox(
                          height: 16,
                          width: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.link),
                  label: const Text('Connect Google'),
                ),
              );
            }
            return _connectionContent(
              context,
              title: 'Google connected',
              detail:
                  '${state.accountEmail}\nReminder titles and full note text are sent to Google. Calendar keeps the time and repeat schedule; Google Tasks receives a date-only mirror.',
              action: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.icon(
                    key: const Key('sync-google-reminders'),
                    onPressed: _isWorking ? null : _sync,
                    icon: _isWorking
                        ? const SizedBox(
                            height: 16,
                            width: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync),
                    label: const Text('Sync Google'),
                  ),
                  OutlinedButton(
                    key: const Key('disconnect-google-reminders'),
                    onPressed: _isWorking ? null : _disconnect,
                    child: const Text('Disconnect'),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _connectionContent(
    BuildContext context, {
    required String title,
    required String detail,
    Widget? action,
  }) {
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(detail, style: textTheme.bodySmall),
        if (action != null) ...[
          const SizedBox(height: 12),
          action,
        ],
      ],
    );
  }
}

class _EmptyReminders extends StatelessWidget {
  const _EmptyReminders();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.notifications_none,
            size: 64,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(
            'No reminders',
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 4),
          Text(
            'Add a reminder from a note.',
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

class _ReminderNoteTile extends StatelessWidget {
  final Note note;
  final VoidCallback onOpen;
  final VoidCallback onRemove;

  const _ReminderNoteTile({
    required this.note,
    required this.onOpen,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final reminderAt = NoteReminderService.instance
        .nextOccurrence(note.reminderAt!, note.reminderRecurrence);
    final recurrence = switch (note.reminderRecurrence) {
      'daily' => 'Repeats daily',
      'weekly' => 'Repeats weekly',
      'monthly' => 'Repeats monthly',
      _ => null,
    };
    final dateText =
        MaterialLocalizations.of(context).formatFullDate(reminderAt);
    final timeText = MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(reminderAt),
    );
    final preview = note.markdownContent.trim().replaceAll(RegExp(r'\s+'), ' ');
    final details = [
      if (recurrence != null) recurrence,
      if (note.isArchived) 'Archived',
    ].join(' · ');

    return Card(
      color: note.getBackgroundColor(theme.brightness),
      child: ListTile(
        leading: Icon(
          reminderAt.isBefore(DateTime.now())
              ? Icons.notifications_active_outlined
              : Icons.notifications_none,
          color: note.getTextColor(theme.brightness),
        ),
        title: Text(
          note.title.trim().isEmpty ? 'Untitled' : note.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: note.getTextColor(theme.brightness)),
        ),
        subtitle: Text(
          [
            '$dateText · $timeText',
            if (details.isNotEmpty) details,
            if (preview.isNotEmpty) preview,
          ].join('\n'),
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: note.getTextColor(theme.brightness)),
        ),
        isThreeLine: true,
        onTap: onOpen,
        trailing: IconButton(
          tooltip: 'Remove reminder',
          onPressed: onRemove,
          icon: Icon(
            Icons.notifications_off_outlined,
            color: note.getTextColor(theme.brightness),
          ),
        ),
      ),
    );
  }
}
