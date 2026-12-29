import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers/providers.dart';
import '../../core/services/foreground_sync_service.dart';
import '../../data/repositories/notes_repository.dart';
import 'notes_screen.dart';

class NoteLabelsScreen extends ConsumerStatefulWidget {
  const NoteLabelsScreen({super.key});

  @override
  ConsumerState<NoteLabelsScreen> createState() => _NoteLabelsScreenState();
}

class _NoteLabelsScreenState extends ConsumerState<NoteLabelsScreen> {
  @override
  Widget build(BuildContext context) {
    final labelsAsync = ref.watch(noteLabelsProvider);
    final notesAsync = ref.watch(notesProvider);
    final counts = <String, int>{};
    notesAsync.whenData((notes) {
      for (final note in notes) {
        for (final label in note.tags) {
          counts.update(label.toLowerCase(), (count) => count + 1,
              ifAbsent: () => 1);
        }
      }
    });

    return Scaffold(
      appBar: AppBar(
        title: const Text('Labels'),
        actions: [
          labelsAsync.maybeWhen(
            data: (labels) => IconButton(
              tooltip: 'Create label',
              onPressed: labels.length >= NotesRepository.maximumLabelCount
                  ? null
                  : _createLabel,
              icon: const Icon(Icons.add),
            ),
            orElse: () => const SizedBox.shrink(),
          ),
        ],
      ),
      body: labelsAsync.when(
        data: (labels) {
          if (labels.isEmpty) {
            return _buildEmptyState(context);
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        '${labels.length} of ${NotesRepository.maximumLabelCount} labels',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
                  Expanded(
                    child: ListView.separated(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
                      itemCount: labels.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 2),
                      itemBuilder: (context, index) {
                        final label = labels[index];
                        final count = counts[label.toLowerCase()] ?? 0;
                        return ListTile(
                          leading: const Icon(Icons.label_outline),
                          title: Text(label),
                          subtitle:
                              Text('$count ${count == 1 ? 'note' : 'notes'}'),
                          onTap: () => _openLabel(label),
                          trailing: PopupMenuButton<_LabelAction>(
                            tooltip: 'Label actions',
                            onSelected: (action) {
                              switch (action) {
                                case _LabelAction.rename:
                                  _renameLabel(label);
                                case _LabelAction.delete:
                                  _deleteLabel(label);
                              }
                            },
                            itemBuilder: (_) => const [
                              PopupMenuItem(
                                value: _LabelAction.rename,
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.edit_outlined),
                                  title: Text('Rename label'),
                                ),
                              ),
                              PopupMenuItem(
                                value: _LabelAction.delete,
                                child: ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: Icon(Icons.delete_outline),
                                  title: Text('Delete label'),
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) =>
            Center(child: Text('Could not load labels: $error')),
      ),
      floatingActionButton: labelsAsync.maybeWhen(
        data: (labels) => labels.length < NotesRepository.maximumLabelCount
            ? FloatingActionButton.extended(
                onPressed: _createLabel,
                icon: const Icon(Icons.add),
                label: const Text('Create label'),
              )
            : null,
        orElse: () => null,
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.label_outline,
              size: 52,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            const Text('Keep related notes together with labels.'),
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _createLabel,
              icon: const Icon(Icons.add),
              label: const Text('Create label'),
            ),
          ],
        ),
      ),
    );
  }

  Future<String?> _showLabelNameDialog({
    required String title,
    String initialValue = '',
  }) async {
    final controller = TextEditingController(text: initialValue);
    String? error;
    final navigator = Navigator.of(context, rootNavigator: true);
    final route = DialogRoute<String>(
      context: context,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: true,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          void save() {
            final value =
                controller.text.trim().replaceFirst(RegExp(r'^#'), '');
            if (value.isEmpty || value.length > 80) {
              setDialogState(
                () => error = 'Enter a label of up to 80 characters',
              );
              return;
            }
            Navigator.pop(dialogContext, value);
          }

          return AlertDialog(
            title: Text(title),
            content: TextField(
              controller: controller,
              autofocus: true,
              maxLength: 80,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(
                labelText: 'Label name',
                prefixIcon: const Icon(Icons.label_outline),
                border: const OutlineInputBorder(),
                errorText: error,
              ),
              onSubmitted: (_) => save(),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton(onPressed: save, child: const Text('Save')),
            ],
          );
        },
      ),
    );
    try {
      final result = await navigator.push(route);
      await route.completed;
      return result;
    } finally {
      controller.dispose();
    }
  }

  Future<void> _createLabel() async {
    final value = await _showLabelNameDialog(title: 'Create label');
    if (value == null || !mounted) return;
    try {
      await ref.read(notesRepositoryProvider).createLabel(value);
      _invalidateProviders();
      _scheduleSync('note label created');
    } catch (error) {
      _showError(error.toString().contains('label_limit_reached')
          ? 'You can create up to ${NotesRepository.maximumLabelCount} labels'
          : error.toString().contains('label_already_exists')
              ? 'That label already exists'
              : 'Could not create label: $error');
    }
  }

  Future<void> _renameLabel(String oldLabel) async {
    final value = await _showLabelNameDialog(
      title: 'Rename label',
      initialValue: oldLabel,
    );
    if (value == null || !mounted) return;
    try {
      await ref.read(notesRepositoryProvider).renameLabel(oldLabel, value);
      _invalidateProviders();
      _scheduleSync('note label renamed');
    } catch (error) {
      _showError(error.toString().contains('label_already_exists')
          ? 'That label already exists'
          : 'Could not rename label: $error');
    }
  }

  Future<void> _deleteLabel(String label) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Delete label?'),
        content: Text('Remove "$label" from every note?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await ref.read(notesRepositoryProvider).deleteLabel(label);
      _invalidateProviders();
      _scheduleSync('note label deleted');
    } catch (error) {
      _showError('Could not delete label: $error');
    }
  }

  Future<void> _openLabel(String label) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NotesScreen(initialLabelFilter: label),
      ),
    );
  }

  void _invalidateProviders() {
    ref.invalidate(noteLabelsProvider);
    ref.invalidate(notesProvider);
    ref.invalidate(archivedNotesProvider);
    ref.invalidate(noteTemplatesProvider);
    ref.invalidate(knowledgeIndexProvider);
  }

  void _scheduleSync(String reason) {
    ForegroundSyncService.scheduleSync(
      reason: reason,
      debounce: const Duration(seconds: 2),
    );
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }
}

enum _LabelAction { rename, delete }
