import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/providers.dart';
import '../../core/notes/note_widget_bridge.dart';
import '../../core/services/foreground_sync_service.dart';
import '../../data/models/note.dart';
import '../../data/repositories/notes_repository.dart';

class NoteTrashScreen extends ConsumerWidget {
  final bool embedded;

  const NoteTrashScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notesAsync = ref.watch(trashedNotesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Trash'),
        automaticallyImplyLeading: !embedded,
        actions: [
          if (embedded)
            IconButton(
              tooltip: 'Close',
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(context).pop(),
            ),
          notesAsync.maybeWhen(
            data: (notes) => notes.isEmpty
                ? const SizedBox.shrink()
                : PopupMenuButton<String>(
                    tooltip: 'Trash actions',
                    onSelected: (action) {
                      if (action == 'empty') _emptyTrash(context, ref, notes);
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(
                        value: 'empty',
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_forever_outlined),
                          title: Text('Empty Trash'),
                        ),
                      ),
                    ],
                  ),
            orElse: () => const SizedBox.shrink(),
          ),
        ],
      ),
      body: notesAsync.when(
        data: (notes) => notes.isEmpty
            ? const _EmptyTrash()
            : Column(
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Text(
                      'Notes are permanently deleted 7 days after they enter Trash.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: notes.length,
                      itemBuilder: (context, index) => _TrashNoteCard(
                        note: notes[index],
                        onRestore: () =>
                            _restoreNote(context, ref, notes[index]),
                        onDeleteForever: () =>
                            _deleteForever(context, ref, notes[index]),
                      ),
                    ),
                  ),
                ],
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            Center(child: Text('Could not load Trash: $error')),
      ),
    );
  }

  Future<void> _restoreNote(
    BuildContext context,
    WidgetRef ref,
    Note note,
  ) async {
    try {
      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();
      await repository.restoreFromTrash(note.uuid);
      _invalidateNoteViews(ref);
      ForegroundSyncService.scheduleSync(
        reason: 'note restored from trash',
        debounce: const Duration(seconds: 2),
      );
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Note restored')),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not restore note: $error')),
      );
    }
  }

  Future<void> _deleteForever(
      BuildContext context, WidgetRef ref, Note note) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete forever?'),
        content: Text(
          '"${note.title.trim().isEmpty ? 'Untitled' : note.title}" will be permanently deleted.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final repository = ref.read(notesRepositoryProvider);
      await repository.deleteNote(note.uuid);
      try {
        await NoteWidgetBridge.updateNote(note, available: false);
      } catch (error) {
        debugPrint(
            '[NotesWidget] Could not remove deleted note widget: $error');
      }
      _invalidateNoteViews(ref);
      ForegroundSyncService.scheduleSync(
        reason: 'note permanently deleted from trash',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not delete note: $error')),
      );
    }
  }

  Future<void> _emptyTrash(
    BuildContext context,
    WidgetRef ref,
    List<Note> notes,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Empty Trash?'),
        content: Text(
          'Permanently delete ${notes.length} ${notes.length == 1 ? 'note' : 'notes'}?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Empty Trash'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      final repository = ref.read(notesRepositoryProvider);
      for (final note in notes) {
        await repository.deleteNote(note.uuid);
        try {
          await NoteWidgetBridge.updateNote(note, available: false);
        } catch (error) {
          debugPrint(
              '[NotesWidget] Could not remove deleted note widget: $error');
        }
      }
      _invalidateNoteViews(ref);
      ForegroundSyncService.scheduleSync(
        reason: 'trash emptied',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not empty Trash: $error')),
      );
    }
  }

  void _invalidateNoteViews(WidgetRef ref) {
    ref.invalidate(notesProvider);
    ref.invalidate(archivedNotesProvider);
    ref.invalidate(trashedNotesProvider);
    ref.invalidate(noteRemindersProvider);
    ref.invalidate(noteTemplatesProvider);
    ref.invalidate(knowledgeIndexProvider);
  }
}

class _EmptyTrash extends StatelessWidget {
  const _EmptyTrash();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.delete_outline,
            size: 64,
            color: Theme.of(context).colorScheme.outline,
          ),
          const SizedBox(height: 12),
          Text(
            'Trash is empty',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ],
      ),
    );
  }
}

class _TrashNoteCard extends StatelessWidget {
  final Note note;
  final VoidCallback onRestore;
  final VoidCallback onDeleteForever;

  const _TrashNoteCard({
    required this.note,
    required this.onRestore,
    required this.onDeleteForever,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final remaining = note.trashedAt!
        .add(NotesRepository.trashRetentionPeriod)
        .difference(DateTime.now());
    final remainingLabel = remaining.inDays >= 1
        ? '${remaining.inDays} ${remaining.inDays == 1 ? 'day' : 'days'} left'
        : '${remaining.inHours.clamp(1, 24)} hours left';
    final body = note.markdownContent.trim().replaceAll(RegExp(r'\s+'), ' ');

    return Card(
      color: note.getBackgroundColor(theme.brightness),
      margin: const EdgeInsets.symmetric(vertical: 5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              note.title.trim().isEmpty ? 'Untitled' : note.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleSmall?.copyWith(
                color: note.getTextColor(theme.brightness),
              ),
            ),
            if (body.isNotEmpty) ...[
              const SizedBox(height: 5),
              Text(
                body,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: note.getTextColor(theme.brightness)),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              'Permanently deleted in $remainingLabel',
              style: theme.textTheme.bodySmall?.copyWith(
                color: note.getTextColor(theme.brightness).withOpacity(.72),
              ),
            ),
            Row(
              children: [
                TextButton.icon(
                  onPressed: onRestore,
                  icon: const Icon(Icons.restore_outlined, size: 18),
                  label: const Text('Restore'),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Delete forever',
                  onPressed: onDeleteForever,
                  icon: const Icon(Icons.delete_forever_outlined),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
