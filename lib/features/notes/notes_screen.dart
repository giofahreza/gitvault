import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';

import '../../core/notes/knowledge_parser.dart';
import '../../core/notes/google_keep_takeout.dart';
import '../../core/notes/note_file_service.dart';
import '../../core/notes/note_image_ocr.dart';
import '../../core/notes/note_transfer.dart';
import '../../core/notes/note_widget_bridge.dart';
import '../../core/providers/providers.dart';
import '../../core/services/google_reminder_auto_sync.dart';
import '../../core/services/foreground_sync_service.dart';
import '../../core/services/note_reminder_service.dart';
import '../../core/services/note_ui_settings_store.dart';
import '../../core/theme/note_colors.dart';
import '../../core/widgets/vault_lock_action.dart';
import '../../data/models/note.dart';
import '../../utils/pointer_focus.dart';
import 'daily_notes_screen.dart';
import 'knowledge_graph_screen.dart';
import 'note_editor_screen.dart'; // NoteEditorDialog
import 'note_labels_screen.dart';
import 'note_reminders_screen.dart';
import 'note_trash_screen.dart';
import 'note_template_picker.dart';
import 'note_templates_screen.dart';
import 'note_voice_playback_control.dart';

enum _NotesAction {
  sort,
  dailyNotes,
  knowledgeGraph,
  labels,
  reminders,
  trash,
  keyboardShortcuts,
  templates,
  importMarkdown,
  importGoogleKeep,
  exportNotes,
  addCollectionWidget,
}

enum _NotesSort { custom, created, modified }

class _CreateNoteIntent extends Intent {
  const _CreateNoteIntent();
}

class _CreateChecklistIntent extends Intent {
  const _CreateChecklistIntent();
}

class _SearchNotesIntent extends Intent {
  const _SearchNotesIntent();
}

class _ArchiveSelectionIntent extends Intent {
  const _ArchiveSelectionIntent();
}

class _TrashSelectionIntent extends Intent {
  const _TrashSelectionIntent();
}

class _PinSelectionIntent extends Intent {
  const _PinSelectionIntent();
}

class _ShowArchiveIntent extends Intent {
  const _ShowArchiveIntent();
}

class _ShowTrashIntent extends Intent {
  const _ShowTrashIntent();
}

class _ShowLabelsIntent extends Intent {
  const _ShowLabelsIntent();
}

class _ShowShortcutsIntent extends Intent {
  const _ShowShortcutsIntent();
}

const _knowledgeNoteParser = KnowledgeNoteParser();

/// Google Keep-like notes screen
class NotesScreen extends ConsumerStatefulWidget {
  final String? initialLabelFilter;
  final List<String>? initialCollectionNoteIds;
  final NoteUiSettingsStore? uiSettingsStore;

  const NotesScreen({
    super.key,
    this.initialLabelFilter,
    this.initialCollectionNoteIds,
    this.uiSettingsStore,
  });

  @override
  ConsumerState<NotesScreen> createState() => _NotesScreenState();
}

class _NotesScreenState extends ConsumerState<NotesScreen> {
  static const _gridViewKey = 'notes_grid_view';
  static const _sortModeKey = 'notes_sort_mode';
  static const _sortReverseKey = 'notes_sort_reverse';

  final _searchController = TextEditingController();
  late final FocusNode _searchFocusNode;
  bool _isSearching = false;
  String? _activeLabel;
  bool? _checklistFilter;
  String? _categoryFilter;
  NoteColor? _colorFilter;
  bool? _urlFilter;
  bool? _reminderFilter;
  String? _mediaTypeFilter;
  final Set<String> _selectedNoteIds = {};
  bool _isGridView = true;
  _NotesSort _sortMode = _NotesSort.custom;
  bool _isSortReversed = false;
  bool _isSavingReorder = false;
  bool _isIndexingNoteImages = false;
  bool _isPointerReordering = false;
  int _pointerReorderGeneration = 0;
  String? _reminderScheduleSignature;
  final _googleReminderAutoSync = GoogleReminderAutoSync();
  List<String>? _optimisticPinnedOrder;
  List<String>? _optimisticUnpinnedOrder;
  final Set<String> _optimisticallyArchivedNoteIds = {};

  @override
  void initState() {
    super.initState();
    _activeLabel = widget.initialLabelFilter;
    _searchFocusNode = FocusNode(onKeyEvent: _handleSearchKey);
    unawaited(_loadViewPreferences());
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  KeyEventResult _handleSearchKey(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _isSearching) {
      _clearSearch();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(notesProvider, (_, next) {
      next.whenData((_) => unawaited(_indexMissingNoteImageText()));
    });
    ref.listen(noteRemindersProvider, (_, next) {
      next.whenData((reminders) {
        final scheduleSignature = _reminderScheduleSignatureFor(reminders);
        if (scheduleSignature != _reminderScheduleSignature) {
          _reminderScheduleSignature = scheduleSignature;
          unawaited(NoteReminderService.instance.reconcile(reminders));
        }
        unawaited(_syncGoogleRemindersIfConnected(reminders));
      });
    });
    final notesAsync = ref.watch(notesProvider);

    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        const SingleActivator(LogicalKeyboardKey.keyN, control: true):
            const _CreateNoteIntent(),
        const SingleActivator(LogicalKeyboardKey.keyN, meta: true):
            const _CreateNoteIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          control: true,
          shift: true,
        ): const _CreateChecklistIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyN,
          meta: true,
          shift: true,
        ): const _CreateChecklistIntent(),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            const _SearchNotesIntent(),
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            const _SearchNotesIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyA,
          control: true,
          shift: true,
        ): const _ArchiveSelectionIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyA,
          meta: true,
          shift: true,
        ): const _ArchiveSelectionIntent(),
        const SingleActivator(
          LogicalKeyboardKey.delete,
          control: true,
          shift: true,
        ): const _TrashSelectionIntent(),
        const SingleActivator(
          LogicalKeyboardKey.delete,
          meta: true,
          shift: true,
        ): const _TrashSelectionIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyP,
          control: true,
          shift: true,
        ): const _PinSelectionIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyP,
          meta: true,
          shift: true,
        ): const _PinSelectionIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyA,
          control: true,
          alt: true,
        ): const _ShowArchiveIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyA,
          meta: true,
          alt: true,
        ): const _ShowArchiveIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyT,
          control: true,
          alt: true,
        ): const _ShowTrashIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyT,
          meta: true,
          alt: true,
        ): const _ShowTrashIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          control: true,
          alt: true,
        ): const _ShowLabelsIntent(),
        const SingleActivator(
          LogicalKeyboardKey.keyL,
          meta: true,
          alt: true,
        ): const _ShowLabelsIntent(),
        const SingleActivator(LogicalKeyboardKey.slash, control: true):
            const _ShowShortcutsIntent(),
        const SingleActivator(LogicalKeyboardKey.slash, meta: true):
            const _ShowShortcutsIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _CreateNoteIntent: CallbackAction<_CreateNoteIntent>(
            onInvoke: (_) {
              unawaited(_createNote());
              return null;
            },
          ),
          _CreateChecklistIntent: CallbackAction<_CreateChecklistIntent>(
            onInvoke: (_) {
              unawaited(_createChecklist());
              return null;
            },
          ),
          _SearchNotesIntent: CallbackAction<_SearchNotesIntent>(
            onInvoke: (_) {
              _startSearch();
              return null;
            },
          ),
          _ArchiveSelectionIntent: CallbackAction<_ArchiveSelectionIntent>(
            onInvoke: (_) {
              unawaited(_archiveSelection());
              return null;
            },
          ),
          _TrashSelectionIntent: CallbackAction<_TrashSelectionIntent>(
            onInvoke: (_) {
              unawaited(_deleteSelection());
              return null;
            },
          ),
          _PinSelectionIntent: CallbackAction<_PinSelectionIntent>(
            onInvoke: (_) {
              unawaited(_togglePinSelection());
              return null;
            },
          ),
          _ShowArchiveIntent: CallbackAction<_ShowArchiveIntent>(
            onInvoke: (_) {
              _showArchivedNotes();
              return null;
            },
          ),
          _ShowTrashIntent: CallbackAction<_ShowTrashIntent>(
            onInvoke: (_) {
              _showTrash();
              return null;
            },
          ),
          _ShowLabelsIntent: CallbackAction<_ShowLabelsIntent>(
            onInvoke: (_) {
              unawaited(_openNotesFeature(const NoteLabelsScreen()));
              return null;
            },
          ),
          _ShowShortcutsIntent: CallbackAction<_ShowShortcutsIntent>(
            onInvoke: (_) {
              _showKeyboardShortcuts();
              return null;
            },
          ),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            appBar: AppBar(
              excludeHeaderSemantics: _isSearching,
              title: !_isSearching
                  ? Text(
                      _selectedNoteIds.isNotEmpty
                          ? '${_selectedNoteIds.length} selected'
                          : _activeLabel == null
                              ? 'Notes'
                              : '#$_activeLabel',
                    )
                  : PointerFocus(
                      focusNode: _searchFocusNode,
                      child: Semantics(
                        label: 'Search notes',
                        child: TextField(
                          controller: _searchController,
                          focusNode: _searchFocusNode,
                          autofocus: true,
                          decoration: const InputDecoration(
                            hintText: 'Search notes...',
                            border: InputBorder.none,
                          ),
                          style: const TextStyle(fontSize: 18),
                        ),
                      ),
                    ),
              actions: [
                if (!_isSearching && _selectedNoteIds.isEmpty)
                  IconButton(
                    icon: const Icon(Icons.search),
                    tooltip: 'Search',
                    onPressed: _startSearch,
                  )
                else if (_isSearching)
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Close search',
                    onPressed: _clearSearch,
                  ),
                if (_selectedNoteIds.isEmpty)
                  IconButton(
                    icon: Icon(
                      _hasActiveFilters
                          ? Icons.filter_alt
                          : Icons.filter_alt_outlined,
                    ),
                    tooltip: 'Filter notes',
                    onPressed: _showNoteFilters,
                  ),
                if (!_isSearching && _selectedNoteIds.isNotEmpty) ...[
                  IconButton(
                    icon: const Icon(Icons.label_outline),
                    tooltip: 'Apply label',
                    onPressed: _applyLabelToSelection,
                  ),
                  IconButton(
                    icon: const Icon(Icons.palette_outlined),
                    tooltip: 'Change color',
                    onPressed: _changeSelectedColor,
                  ),
                  IconButton(
                    icon: const Icon(Icons.archive_outlined),
                    tooltip: 'Archive selected notes',
                    onPressed: _archiveSelection,
                  ),
                  IconButton(
                    icon: const Icon(Icons.delete_outline),
                    tooltip: 'Move selected notes to Trash',
                    onPressed: _deleteSelection,
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    tooltip: 'Clear selection',
                    onPressed: _clearSelection,
                  ),
                ] else if (!_isSearching) ...[
                  if (_activeLabel != null)
                    IconButton(
                      icon: const Icon(Icons.close),
                      tooltip: 'Clear label filter',
                      onPressed: () => setState(() => _activeLabel = null),
                    ),
                  IconButton(
                    icon: const Icon(Icons.archive_outlined),
                    tooltip: 'Archived notes',
                    onPressed: () => _showArchivedNotes(),
                  ),
                  IconButton(
                    icon: Icon(_isGridView ? Icons.view_list : Icons.grid_view),
                    tooltip: _isGridView ? 'List view' : 'Grid view',
                    onPressed: _toggleViewMode,
                  ),
                  PopupMenuButton<_NotesAction>(
                    tooltip: 'More note actions',
                    onSelected: _handleNotesAction,
                    itemBuilder: (_) => [
                      const PopupMenuItem(
                        value: _NotesAction.sort,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.sort),
                          title: Text('Sort notes'),
                        ),
                      ),
                      if (NoteWidgetBridge.isSupported)
                        const PopupMenuItem(
                          value: _NotesAction.addCollectionWidget,
                          child: ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.widgets_outlined),
                            title: Text('Add note collection widget'),
                          ),
                        ),
                      const PopupMenuItem(
                        value: _NotesAction.dailyNotes,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.today_outlined),
                          title: Text('Daily notes'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.knowledgeGraph,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.hub_outlined),
                          title: Text('Knowledge graph'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.labels,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.label_outline),
                          title: Text('Labels'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.reminders,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.notifications_none_outlined),
                          title: Text('Reminders'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.trash,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_outline),
                          title: Text('Trash'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.keyboardShortcuts,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.keyboard_outlined),
                          title: Text('Keyboard shortcuts'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.templates,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.description_outlined),
                          title: Text('Templates'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.importMarkdown,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.upload_file_outlined),
                          title: Text('Import Markdown'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.importGoogleKeep,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.download_for_offline_outlined),
                          title: Text('Import Google Keep Takeout'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: _NotesAction.exportNotes,
                        child: ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.archive_outlined),
                          title: Text('Export notes and media'),
                        ),
                      ),
                    ],
                  ),
                ],
                const VaultLockAction(compactOnly: true),
              ],
            ),
            body: notesAsync.when(
              data: (notes) => Column(
                children: [
                  if (!_isSearching) _buildQuickCapture(),
                  Expanded(
                    child: ValueListenableBuilder<TextEditingValue>(
                      valueListenable: _searchController,
                      builder: (context, value, _) =>
                          _buildNotesList(notes, value.text),
                    ),
                  ),
                ],
              ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('Error: $err')),
            ),
            floatingActionButton: Semantics(
              label: 'Add note',
              button: true,
              excludeSemantics: true,
              onTap: _createNote,
              child: FloatingActionButton(
                heroTag: 'notes-add-note',
                tooltip: 'Add note',
                onPressed: _createNote,
                child: const Icon(Icons.add),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _reminderScheduleSignatureFor(List<Note> reminders) {
    final ordered = reminders.toList()
      ..sort((left, right) => left.uuid.compareTo(right.uuid));
    return jsonEncode([
      for (final note in ordered)
        [
          note.uuid,
          note.reminderAt?.millisecondsSinceEpoch,
          note.reminderRecurrence,
        ],
    ]);
  }

  Future<void> _syncGoogleRemindersIfConnected(List<Note> reminders) async {
    final service = ref.read(googleReminderSyncServiceProvider);
    try {
      await _googleReminderAutoSync.synchronize(reminders, () async {
        if (!service.isSupported || await service.currentSession() == null) {
          return false;
        }
        await service.synchronize(reminders);
        if (mounted) ref.invalidate(googleReminderConnectionProvider);
        return true;
      });
    } catch (error) {
      // Local Android scheduling remains independent from optional Google
      // publishing. Failed signatures are not cached, so a later provider
      // update or explicit sync can retry them.
      debugPrint('[Notes] Could not sync Google reminders: $error');
    }
  }

  Widget _buildQuickCapture() {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Material(
        color: theme.colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                button: true,
                label: 'Take a note',
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: _createNote,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                    child: Text(
                      'Take a note...',
                      style: TextStyle(fontSize: 16),
                    ),
                  ),
                ),
              ),
            ),
            IconButton(
              tooltip: 'New checklist',
              onPressed: _createChecklist,
              icon: const Icon(Icons.check_box_outlined),
            ),
            const SizedBox(width: 8),
          ],
        ),
      ),
    );
  }

  void _startSearch() {
    setState(() {
      _isSearching = true;
      _searchController.clear();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _requestSearchFocus();
    });
  }

  void _requestSearchFocus() {
    if (mounted && _isSearching) _searchFocusNode.requestFocus();
  }

  Future<void> _loadViewPreferences() async {
    try {
      final store = widget.uiSettingsStore ?? HiveNoteUiSettingsStore();
      final storedViewMode = await store.read(_gridViewKey);
      final storedSortMode = await store.read(_sortModeKey);
      final storedReverseOrder = await store.read(_sortReverseKey);
      final sortMode = _NotesSort.values.where(
        (value) => value.name == storedSortMode,
      );
      if (!mounted) return;
      setState(() {
        if (storedViewMode != null) {
          _isGridView = storedViewMode != 'false';
        }
        if (sortMode.isNotEmpty) {
          _sortMode = sortMode.first;
        }
        _isSortReversed = storedReverseOrder == 'true';
      });
    } catch (_) {
      // Keep the default when UI preferences are unavailable.
    }
  }

  void _toggleViewMode() {
    final next = !_isGridView;
    setState(() => _isGridView = next);
    unawaited(_saveViewMode(next));
  }

  Future<void> _saveViewMode(bool isGridView) async {
    try {
      await (widget.uiSettingsStore ?? HiveNoteUiSettingsStore()).writeAll({
        _gridViewKey: isGridView.toString(),
      });
    } catch (_) {
      // The in-memory choice still applies for this session.
    }
  }

  Future<void> _saveSortPreferences(
    _NotesSort sortMode,
    bool isReversed,
  ) async {
    try {
      await (widget.uiSettingsStore ?? HiveNoteUiSettingsStore()).writeAll({
        _sortModeKey: sortMode.name,
        _sortReverseKey: isReversed.toString(),
      });
    } catch (_) {
      // The in-memory choice still applies for this session.
    }
  }

  void _clearSearch() {
    setState(() {
      _isSearching = false;
      _searchController.clear();
    });
    FocusScope.of(context).unfocus();
  }

  bool get _hasActiveFilters =>
      _activeLabel != null ||
      _checklistFilter != null ||
      _categoryFilter != null ||
      _colorFilter != null ||
      _urlFilter != null ||
      _reminderFilter != null ||
      _mediaTypeFilter != null;

  Future<void> _showNoteFilters() async {
    final labels = <String>{};
    try {
      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();
      labels.addAll(await repository.getLabels());
    } catch (error) {
      debugPrint('[Notes] Could not load labels for filters: $error');
    }
    if (!mounted) return;
    if (_activeLabel != null && _activeLabel!.trim().isNotEmpty) {
      labels.add(_activeLabel!);
    }
    final labelOptions = labels.toList()
      ..sort(
        (left, right) => left.toLowerCase().compareTo(right.toLowerCase()),
      );
    var type = _checklistFilter == null
        ? 'all'
        : _checklistFilter!
            ? 'checklists'
            : 'text';
    var category = _categoryFilter ?? '';
    var color = _colorFilter?.name ?? '';
    var url = _urlFilter == null
        ? 'any'
        : _urlFilter!
            ? 'has_url'
            : 'no_url';
    var reminder = _reminderFilter == null
        ? 'any'
        : _reminderFilter!
            ? 'has_reminder'
            : 'no_reminder';
    var label = _activeLabel ?? '';
    var mediaType = _mediaTypeFilter ?? '';

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              20,
              4,
              20,
              20 + MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Filter notes',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  value: type,
                  decoration: const InputDecoration(labelText: 'Note type'),
                  items: const [
                    DropdownMenuItem(value: 'all', child: Text('All notes')),
                    DropdownMenuItem(value: 'text', child: Text('Text notes')),
                    DropdownMenuItem(
                      value: 'checklists',
                      child: Text('Checklists'),
                    ),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => type = value ?? 'all'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: category,
                  decoration: const InputDecoration(labelText: 'Category'),
                  items: const [
                    DropdownMenuItem(value: '', child: Text('Any category')),
                    DropdownMenuItem(value: 'books', child: Text('Books')),
                    DropdownMenuItem(value: 'music', child: Text('Music')),
                    DropdownMenuItem(value: 'travel', child: Text('Travel')),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => category = value ?? ''),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: color,
                  decoration: const InputDecoration(labelText: 'Color'),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('Any color'),
                    ),
                    for (final noteColor in NoteColor.values)
                      DropdownMenuItem(
                        value: noteColor.name,
                        child: Text(_noteColorLabel(noteColor)),
                      ),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => color = value ?? ''),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: url,
                  decoration: const InputDecoration(labelText: 'Links'),
                  items: const [
                    DropdownMenuItem(value: 'any', child: Text('Any')),
                    DropdownMenuItem(
                      value: 'has_url',
                      child: Text('Notes with a URL'),
                    ),
                    DropdownMenuItem(
                      value: 'no_url',
                      child: Text('Notes without a URL'),
                    ),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => url = value ?? 'any'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: reminder,
                  decoration: const InputDecoration(labelText: 'Reminder'),
                  items: const [
                    DropdownMenuItem(value: 'any', child: Text('Any')),
                    DropdownMenuItem(
                      value: 'has_reminder',
                      child: Text('Has a reminder'),
                    ),
                    DropdownMenuItem(
                      value: 'no_reminder',
                      child: Text('No reminder'),
                    ),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => reminder = value ?? 'any'),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  key: const ValueKey('note_label_filter'),
                  value: label,
                  decoration: const InputDecoration(labelText: 'Label'),
                  items: [
                    const DropdownMenuItem(
                      value: '',
                      child: Text('Any label'),
                    ),
                    for (final option in labelOptions)
                      DropdownMenuItem(
                        value: option,
                        child: Text(option),
                      ),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => label = value ?? ''),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  key: const ValueKey('note_media_filter'),
                  value: mediaType,
                  decoration: const InputDecoration(labelText: 'Media'),
                  items: const [
                    DropdownMenuItem(
                      value: '',
                      child: Text('Any media'),
                    ),
                    DropdownMenuItem(
                      value: 'image',
                      child: Text('Images'),
                    ),
                    DropdownMenuItem(
                      value: 'drawing',
                      child: Text('Drawings'),
                    ),
                    DropdownMenuItem(
                      value: 'recording',
                      child: Text('Recordings'),
                    ),
                  ],
                  onChanged: (value) =>
                      setSheetState(() => mediaType = value ?? ''),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    TextButton(
                      onPressed: () {
                        setState(() {
                          _activeLabel = null;
                          _checklistFilter = null;
                          _categoryFilter = null;
                          _colorFilter = null;
                          _urlFilter = null;
                          _reminderFilter = null;
                          _mediaTypeFilter = null;
                        });
                        Navigator.pop(sheetContext);
                      },
                      child: const Text('Reset'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () {
                        setState(() {
                          _activeLabel = label.isEmpty ? null : label;
                          _checklistFilter = switch (type) {
                            'checklists' => true,
                            'text' => false,
                            _ => null,
                          };
                          _categoryFilter = category.isEmpty ? null : category;
                          _colorFilter = color.isEmpty
                              ? null
                              : NoteColor.values.firstWhere(
                                  (item) => item.name == color,
                                );
                          _urlFilter = switch (url) {
                            'has_url' => true,
                            'no_url' => false,
                            _ => null,
                          };
                          _reminderFilter = switch (reminder) {
                            'has_reminder' => true,
                            'no_reminder' => false,
                            _ => null,
                          };
                          _mediaTypeFilter =
                              mediaType.isEmpty ? null : mediaType;
                        });
                        Navigator.pop(sheetContext);
                      },
                      child: const Text('Apply'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showNoteSortOptions() async {
    var sortMode = _sortMode;
    var isReversed = _isSortReversed;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheetState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Sort notes',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 8),
                for (final option in _NotesSort.values)
                  RadioListTile<_NotesSort>(
                    contentPadding: EdgeInsets.zero,
                    value: option,
                    groupValue: sortMode,
                    title: Text(_notesSortLabel(option)),
                    subtitle: option == _NotesSort.custom
                        ? const Text('Use the order you arrange manually')
                        : null,
                    onChanged: (value) {
                      if (value == null) return;
                      setSheetState(() => sortMode = value);
                    },
                  ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Reverse order'),
                  value: isReversed,
                  onChanged: (value) => setSheetState(() => isReversed = value),
                ),
                if (sortMode != _NotesSort.custom || isReversed)
                  Text(
                    'Choose Custom order without reverse order to arrange notes manually.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    TextButton(
                      onPressed: () {
                        _setNoteSort(_NotesSort.custom, false);
                        Navigator.pop(sheetContext);
                      },
                      child: const Text('Reset'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: () {
                        _setNoteSort(sortMode, isReversed);
                        Navigator.pop(sheetContext);
                      },
                      child: const Text('Apply'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _notesSortLabel(_NotesSort sortMode) => switch (sortMode) {
        _NotesSort.custom => 'Custom order',
        _NotesSort.created => 'Date created',
        _NotesSort.modified => 'Date modified',
      };

  bool get _allowsManualOrdering =>
      _sortMode == _NotesSort.custom && !_isSortReversed;

  void _setNoteSort(_NotesSort sortMode, bool isReversed) {
    if (_sortMode == sortMode && _isSortReversed == isReversed) return;
    setState(() {
      _sortMode = sortMode;
      _isSortReversed = isReversed;
    });
    unawaited(_saveSortPreferences(sortMode, isReversed));
  }

  String _noteColorLabel(NoteColor color) {
    if (color == NoteColor.darkBlue) return 'Dark blue';
    return '${color.name[0].toUpperCase()}${color.name.substring(1)}';
  }

  bool _matchesFilters(Note note) {
    if (_checklistFilter != null) {
      final hasTasks = note.isChecklist ||
          _knowledgeNoteParser.parse(note.markdownContent).tasks.isNotEmpty;
      if (hasTasks != _checklistFilter) return false;
    }
    if (_colorFilter != null && note.color != _colorFilter) return false;
    if (_urlFilter != null && _noteHasUrl(note) != _urlFilter) return false;
    if (_reminderFilter != null &&
        (note.reminderAt != null) != _reminderFilter) {
      return false;
    }
    if (_categoryFilter != null &&
        !_noteMatchesCategory(note, _categoryFilter!)) {
      return false;
    }
    if (_mediaTypeFilter != null &&
        !_noteHasMediaType(note, _mediaTypeFilter!)) {
      return false;
    }
    return true;
  }

  bool _noteHasMediaType(Note note, String mediaType) {
    for (final encoded in note.mediaAttachments) {
      final attachment = NoteMediaAttachment.tryDecode(
        encoded,
        validateData: false,
      );
      if (attachment == null) continue;
      final isMatch = switch (mediaType) {
        'image' => attachment.kind == 'image' ||
            (attachment.kind.isEmpty &&
                attachment.mimeType.startsWith('image/')),
        'drawing' => attachment.kind == 'drawing',
        'recording' => attachment.kind == 'voice' ||
            attachment.kind == 'recording' ||
            attachment.mimeType.startsWith('audio/'),
        _ => false,
      };
      if (isMatch) return true;
    }
    return false;
  }

  bool _noteHasUrl(Note note) => RegExp(
        r'https?://[^\s)>]+',
        caseSensitive: false,
      ).hasMatch('${note.title}\n${note.markdownContent}');

  bool _noteMatchesCategory(Note note, String category) {
    if (note.tags.any((tag) => tag.toLowerCase() == category)) return true;
    final keywords = switch (category) {
      'books' => r'\b(book|books|novel|author|isbn|reading)\b',
      'music' => r'\b(music|song|songs|album|artist|concert)\b',
      'travel' => r'\b(travel|trip|flight|hotel|itinerary|vacation)\b',
      _ => null,
    };
    if (keywords == null) return false;
    return RegExp(keywords, caseSensitive: false)
        .hasMatch('${note.title}\n${note.markdownContent}');
  }

  Widget _buildNotesList(List<Note> notes, String searchQuery) {
    _pruneArchivedOptimism(notes);
    final query = searchQuery.trim().toLowerCase();
    final visibleNotes = notes
        .where((note) =>
            widget.initialCollectionNoteIds == null ||
            widget.initialCollectionNoteIds!.contains(note.uuid))
        .where((note) => !_optimisticallyArchivedNoteIds.contains(note.uuid))
        .where(_matchesFilters)
        .where((note) =>
            _activeLabel == null ||
            note.tags.any(
              (tag) => tag.toLowerCase() == _activeLabel!.toLowerCase(),
            ))
        .toList();
    final filtered = query.isEmpty
        ? visibleNotes
        : visibleNotes.where((note) {
            return note.title.toLowerCase().contains(query) ||
                note.markdownContent.toLowerCase().contains(query) ||
                note.tags.any((tag) => tag.toLowerCase().contains(query)) ||
                note.aliases
                    .any((alias) => alias.toLowerCase().contains(query)) ||
                note.checklistItems
                    .any((item) => item.text.toLowerCase().contains(query)) ||
                note.recognizedImageText.toLowerCase().contains(query);
          }).toList();

    if (filtered.isEmpty) {
      return SingleChildScrollView(
        key: const ValueKey('notes_results_scroll'),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
        child: SizedBox(
          height: math.max(
            0,
            MediaQuery.sizeOf(context).height -
                kToolbarHeight -
                MediaQuery.paddingOf(context).top -
                112,
          ),
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  Icons.note_outlined,
                  size: 64,
                  color: Theme.of(context).colorScheme.outline,
                ),
                const SizedBox(height: 16),
                Text(
                  query.isNotEmpty
                      ? 'No matching notes'
                      : _hasActiveFilters
                          ? 'No notes match these filters'
                          : _activeLabel != null
                              ? 'No notes with #$_activeLabel'
                              : 'No notes yet.\nTap + to create one.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 16,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
                if (_activeLabel != null) ...[
                  const SizedBox(height: 12),
                  OutlinedButton(
                    onPressed: () => setState(() => _activeLabel = null),
                    child: const Text('Show all notes'),
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    }

    // Separate pinned and unpinned notes
    final pinnedNotes = _orderNotes(
      filtered.where((note) => note.isPinned).toList(),
      isPinned: true,
    );
    final unpinnedNotes = _orderNotes(
      filtered.where((note) => !note.isPinned).toList(),
      isPinned: false,
    );

    if (_isGridView) {
      return SingleChildScrollView(
        key: const ValueKey('notes_results_scroll'),
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (pinnedNotes.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  'PINNED',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              _buildMasonryGrid(pinnedNotes),
              if (unpinnedNotes.isNotEmpty) const SizedBox(height: 16),
            ],
            if (unpinnedNotes.isNotEmpty) ...[
              if (pinnedNotes.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.all(8.0),
                  child: Text(
                    'OTHERS',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              _buildMasonryGrid(unpinnedNotes),
            ],
          ],
        ),
      );
    } else {
      return _buildReorderableListView(
        pinnedNotes,
        unpinnedNotes,
        allowReorder: query.isEmpty && _allowsManualOrdering,
      );
    }
  }

  void _pruneArchivedOptimism(List<Note> notes) {
    if (_optimisticallyArchivedNoteIds.isEmpty) return;
    final activeNoteIds = notes.map((note) => note.uuid).toSet();
    final staleIds = _optimisticallyArchivedNoteIds
        .where((uuid) => !activeNoteIds.contains(uuid))
        .toList();
    if (staleIds.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      setState(() => _optimisticallyArchivedNoteIds.removeAll(staleIds));
    });
  }

  List<Note> _orderNotes(
    List<Note> notes, {
    required bool isPinned,
  }) {
    var ordered = List<Note>.from(notes);
    switch (_sortMode) {
      case _NotesSort.custom:
        ordered = _applyOptimisticOrder(ordered, isPinned: isPinned);
        break;
      case _NotesSort.created:
        ordered.sort((left, right) => _compareNotesByDate(
              left,
              right,
              useModifiedAt: false,
            ));
        break;
      case _NotesSort.modified:
        ordered.sort((left, right) => _compareNotesByDate(
              left,
              right,
              useModifiedAt: true,
            ));
        break;
    }
    return _isSortReversed ? ordered.reversed.toList() : ordered;
  }

  int _compareNotesByDate(
    Note left,
    Note right, {
    required bool useModifiedAt,
  }) {
    final primaryComparison = (useModifiedAt
        ? right.modifiedAt.compareTo(left.modifiedAt)
        : right.createdAt.compareTo(left.createdAt));
    if (primaryComparison != 0) return primaryComparison;

    final secondaryComparison = useModifiedAt
        ? right.createdAt.compareTo(left.createdAt)
        : right.modifiedAt.compareTo(left.modifiedAt);
    if (secondaryComparison != 0) return secondaryComparison;

    final customComparison = left.sortOrder.compareTo(right.sortOrder);
    if (customComparison != 0) return customComparison;
    return left.uuid.compareTo(right.uuid);
  }

  List<Note> _applyOptimisticOrder(
    List<Note> notes, {
    required bool isPinned,
  }) {
    final order = isPinned ? _optimisticPinnedOrder : _optimisticUnpinnedOrder;
    if (order == null) return notes;

    final notesByUuid = {for (final note in notes) note.uuid: note};
    return [
      for (final uuid in order)
        if (notesByUuid.remove(uuid) case final note?) note,
      ...notes.where((note) => notesByUuid.containsKey(note.uuid)),
    ];
  }

  Widget _buildMasonryGrid(List<Note> notes) {
    // Bootstrap-style masonry grid: automatically places notes in shortest column
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isMobileApp = !kIsWeb &&
            (defaultTargetPlatform == TargetPlatform.android ||
                defaultTargetPlatform == TargetPlatform.iOS);
        final allowPinSwipe = isMobileApp;
        final crossAxisCount = isMobileApp
            ? 1
            : width >= 1200
                ? 4
                : width >= 840
                    ? 3
                    : width >= 520
                        ? 2
                        : 1;

        return MasonryGridView.count(
          crossAxisCount: crossAxisCount,
          mainAxisSpacing: 8,
          crossAxisSpacing: 8,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: notes.length,
          itemBuilder: (context, index) {
            final note = notes[index];
            return _NoteCard(
              note: note,
              onTap: () => _selectedNoteIds.isNotEmpty
                  ? _toggleSelection(note)
                  : _navigateToEditor(note),
              onLongPress: () => _toggleSelection(note),
              isSelected: _selectedNoteIds.contains(note.uuid),
              onArchive: () => _archiveNote(note),
              onTogglePin: () => _togglePin(note),
              onToggleTask: (task) => unawaited(_toggleTask(note, task)),
              allowPinSwipe: allowPinSwipe,
            );
          },
        );
      },
    );
  }

  Widget _buildReorderableListView(
    List<Note> pinnedNotes,
    List<Note> unpinnedNotes, {
    required bool allowReorder,
  }) {
    return SingleChildScrollView(
      key: const ValueKey('notes_results_scroll'),
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (pinnedNotes.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: Text(
                'PINNED',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            _buildReorderableSection(
              pinnedNotes,
              isPinned: true,
              allowReorder: allowReorder,
            ),
            if (unpinnedNotes.isNotEmpty) const SizedBox(height: 8),
          ],
          if (unpinnedNotes.isNotEmpty) ...[
            if (pinnedNotes.isNotEmpty)
              Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  'OTHERS',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            _buildReorderableSection(
              unpinnedNotes,
              isPinned: false,
              allowReorder: allowReorder,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildReorderableSection(
    List<Note> notes, {
    required bool isPinned,
    required bool allowReorder,
  }) {
    final allowPinSwipe = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
    return ExcludeSemantics(
      excluding: _isPointerReordering,
      child: ReorderableListView.builder(
        key: ValueKey(isPinned ? 'pinned-notes' : 'unpinned-notes'),
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        buildDefaultDragHandles: false,
        onReorderStart: _handlePointerReorderStart,
        onReorderEnd: _handlePointerReorderEnd,
        proxyDecorator: (child, _, __) => ExcludeSemantics(
          child: Material(
            elevation: 6,
            color: Colors.transparent,
            child: child,
          ),
        ),
        itemCount: notes.length,
        onReorder: (oldIndex, newIndex) {
          _onReorderSection(oldIndex, newIndex, notes);
        },
        itemBuilder: (context, index) {
          final note = notes[index];
          return _NoteListTile(
            key: ValueKey('reorder_${note.uuid}'),
            note: note,
            onTap: () => _selectedNoteIds.isNotEmpty
                ? _toggleSelection(note)
                : _navigateToEditor(note),
            onLongPress: () => _toggleSelection(note),
            isSelected: _selectedNoteIds.contains(note.uuid),
            onArchive: () => _archiveNote(note),
            onTogglePin: () => _togglePin(note),
            onToggleTask: (task) => unawaited(_toggleTask(note, task)),
            allowPinSwipe: allowPinSwipe,
            dragHandleIndex: allowReorder ? index : null,
            onDragCanceled: _handlePointerReorderCanceled,
          );
        },
      ),
    );
  }

  void _handlePointerReorderStart(int _) {
    _pointerReorderGeneration++;
    setState(() => _isPointerReordering = true);
  }

  void _handlePointerReorderEnd(int _) {
    _schedulePointerReorderSemanticsRestore();
  }

  void _handlePointerReorderCanceled() {
    _schedulePointerReorderSemanticsRestore();
  }

  void _schedulePointerReorderSemanticsRestore() {
    final generation = _pointerReorderGeneration;
    unawaited(_restorePointerReorderSemantics(generation));
  }

  Future<void> _restorePointerReorderSemantics(int generation) async {
    await Future<void>.delayed(const Duration(milliseconds: 350));
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || generation != _pointerReorderGeneration) return;
    setState(() => _isPointerReordering = false);
  }

  void _onReorderSection(
    int oldIndex,
    int newIndex,
    List<Note> sectionNotes,
  ) {
    if (_isSavingReorder || !_allowsManualOrdering) return;
    if (newIndex > oldIndex) newIndex--;
    if (oldIndex == newIndex) return;

    final reordered = List<Note>.from(sectionNotes);
    final note = reordered.removeAt(oldIndex);
    reordered.insert(newIndex, note);
    final orderedUuids = reordered.map((note) => note.uuid).toList();

    setState(() {
      _isSavingReorder = true;
      if (note.isPinned) {
        _optimisticPinnedOrder = orderedUuids;
      } else {
        _optimisticUnpinnedOrder = orderedUuids;
      }
    });

    unawaited(
      _persistReorderedSection(
        orderedUuids,
        isPinned: note.isPinned,
      ),
    );
  }

  Future<void> _persistReorderedSection(
    List<String> orderedUuids, {
    required bool isPinned,
  }) async {
    try {
      final repo = ref.read(notesRepositoryProvider);
      await repo.initialize();
      await repo.reorderNotes(orderedUuids);
      ForegroundSyncService.scheduleSync(
        reason: 'notes reordered',
        debounce: const Duration(seconds: 2),
      );

      // ReorderableListView removes its drag overlay immediately after
      // onReorder returns. Refreshing the provider in that same frame can
      // leave Flutter Web's accessibility tree pointing at detached nodes.
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) {
        final _ = await ref.refresh(notesProvider.future);
      }
    } catch (error) {
      _showError('Could not reorder notes', error);
    } finally {
      if (mounted) {
        setState(() {
          _isSavingReorder = false;
          if (isPinned) {
            _optimisticPinnedOrder = null;
          } else {
            _optimisticUnpinnedOrder = null;
          }
        });
      }
    }
  }

  Future<void> _createNote() async {
    try {
      final seed = await showNoteTemplatePicker(
        context,
        ref,
        date: DateTime.now(),
      );
      if (seed == null || !mounted) return;
      await _navigateToEditor(null, seed: seed);
    } catch (error) {
      _showError('Could not load note templates', error);
    }
  }

  Future<void> _createChecklist() async {
    await _navigateToEditor(
      null,
      initialContent: '- [ ] ',
      initialContentOffset: 6,
    );
  }

  Future<void> _navigateToEditor(
    Note? note, {
    NoteCreationSeed? seed,
    String initialContent = '',
    int? initialContentOffset,
  }) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NoteEditorDialog(
          note: note,
          initialTitle: seed?.title ?? '',
          initialContent: seed?.content ?? initialContent,
          initialColor: seed?.color ?? NoteColor.white,
          initialBackground: seed?.background ?? NoteBackground.none,
          initialTags: seed?.tags ?? const [],
          initialAliases: seed?.aliases ?? const [],
          initialMediaAttachments: seed?.mediaAttachments ?? const [],
          initialContentOffset: initialContentOffset,
        ),
      ),
    );
    _invalidateNoteProviders();
  }

  Future<void> _handleNotesAction(_NotesAction action) async {
    switch (action) {
      case _NotesAction.sort:
        await _showNoteSortOptions();
        return;
      case _NotesAction.dailyNotes:
        await _openNotesFeature(const DailyNotesScreen());
        return;
      case _NotesAction.knowledgeGraph:
        await _openNotesFeature(const KnowledgeGraphScreen());
        return;
      case _NotesAction.labels:
        await _openNotesFeature(const NoteLabelsScreen());
        return;
      case _NotesAction.reminders:
        await _openNotesFeature(const NoteRemindersScreen());
        return;
      case _NotesAction.trash:
        _showTrash();
        return;
      case _NotesAction.keyboardShortcuts:
        _showKeyboardShortcuts();
        return;
      case _NotesAction.templates:
        await _openNotesFeature(const NoteTemplatesScreen());
        return;
      case _NotesAction.importMarkdown:
        await _importMarkdown();
        return;
      case _NotesAction.importGoogleKeep:
        await _importGoogleKeep();
        return;
      case _NotesAction.exportNotes:
        await _exportNotesBundle();
        return;
      case _NotesAction.addCollectionWidget:
        await _addCollectionWidget();
        return;
    }
  }

  Future<void> _addCollectionWidget() async {
    try {
      final notes = await ref.read(notesProvider.future);
      if (!mounted) return;
      if (notes.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Create a note before adding a widget')),
        );
        return;
      }

      final selectedIds = await showDialog<Set<String>>(
        context: context,
        builder: (dialogContext) {
          final selected = <String>{};
          return StatefulBuilder(
            builder: (context, updateDialog) => AlertDialog(
              title: const Text('Choose notes for your widget'),
              content: SizedBox(
                width: 380,
                height: math.min(MediaQuery.sizeOf(context).height * 0.6, 420),
                child: ListView.builder(
                  itemCount: notes.length,
                  itemBuilder: (context, index) {
                    final note = notes[index];
                    final title = note.title.trim().isEmpty
                        ? 'Untitled note'
                        : note.title.trim();
                    final isSelected = selected.contains(note.uuid);
                    return CheckboxListTile(
                      value: isSelected,
                      title: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: note.markdownContent.trim().isEmpty
                          ? null
                          : Text(
                              note.markdownContent.trim(),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                      onChanged: (checked) {
                        updateDialog(() {
                          if (checked == true && selected.length < 4) {
                            selected.add(note.uuid);
                          } else {
                            selected.remove(note.uuid);
                          }
                        });
                      },
                    );
                  },
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () => Navigator.pop(dialogContext, Set.of(selected)),
                  child: const Text('Add widget'),
                ),
              ],
            ),
          );
        },
      );
      if (selectedIds == null || selectedIds.isEmpty || !mounted) return;

      final selectedNotes = notes
          .where((note) => selectedIds.contains(note.uuid))
          .toList(growable: false);
      final requested = await NoteWidgetBridge.pinCollection(
        'Notes',
        selectedNotes,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            requested
                ? 'Confirm adding this collection to your home screen'
                : 'Could not add the collection widget on this launcher',
          ),
        ),
      );
    } catch (error) {
      final message =
          error is PlatformException && error.code == 'pin_widget_unsupported'
              ? 'Note widgets require Android 8.0 or later.'
              : 'Could not add note collection widget: $error';
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
    }
  }

  Future<void> _removeNoteFromHomeWidgets(Note note) async {
    try {
      await NoteWidgetBridge.updateNote(note, available: false);
    } catch (error) {
      debugPrint('[NotesWidget] Could not remove trashed note widget: $error');
    }
  }

  Future<void> _openNotesFeature(Widget screen) async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => screen),
    );
    _invalidateNoteProviders();
  }

  Future<void> _importMarkdown() async {
    try {
      final picked = await const NoteFileService().pickMarkdown();
      if (picked == null || !mounted) return;
      final imported = const NoteTransferCodec().decodeBytes(
        picked.bytes,
        fallbackName: picked.name,
      );
      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();

      var journalDate = imported.journalDate;
      if (journalDate != null) {
        final existing = await repository.findJournalNote(journalDate);
        if (existing != null && mounted) {
          final importAsRegular = await showDialog<bool>(
            context: context,
            builder: (dialogContext) => AlertDialog(
              title: const Text('Daily note already exists'),
              content: Text(
                '"${existing.title}" already uses this date. Import the file '
                'as a regular note instead?',
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(dialogContext, true),
                  child: const Text('Import note'),
                ),
              ],
            ),
          );
          if (importAsRegular != true) return;
          journalDate = null;
        }
      }

      final note = await repository.createNote(
        title: imported.title,
        content: imported.content,
        formatVersion: 2,
        color: imported.color,
        background: imported.background,
        isPinned: imported.isPinned,
        isArchived: imported.isArchived,
        tags: imported.tags,
        aliases: imported.aliases,
        journalDate: journalDate,
        reminderAt: imported.reminderAt,
        reminderRecurrence: imported.reminderRecurrence,
        mediaAttachments: imported.mediaAttachments,
        createdAt: imported.createdAt,
        modifiedAt: imported.modifiedAt,
        sortOrder: imported.sortOrder,
      );
      final searchableNote = await _recognizeImportedImages(note);
      if (!identical(searchableNote, note)) {
        await repository.saveNote(searchableNote);
      }
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'Markdown note imported',
        debounce: const Duration(seconds: 2),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Imported ${picked.name}')),
      );
      await _navigateToEditor(searchableNote);
    } on NoteTransferException catch (error) {
      _showError('Could not import Markdown (${error.code})');
    } catch (error) {
      _showError('Could not import Markdown', error);
    }
  }

  Future<void> _importGoogleKeep() async {
    try {
      final picked = await const NoteFileService().pickGoogleKeepTakeout();
      if (picked == null || !mounted) return;
      final imported = const GoogleKeepTakeoutCodec().decode(picked.bytes);
      final includeNotes = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Import Google Keep notes?'),
          content: Text(
            'GitVault found ${imported.length} notes in ${picked.name}. '
            'Their text, lists, labels, colors, archive state, and supported '
            'media attachments will be added to this vault.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Import notes'),
            ),
          ],
        ),
      );
      if (includeNotes != true || !mounted) return;

      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();
      for (final note in imported) {
        await repository.saveNote(await _recognizeImportedImages(note));
      }
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'Google Keep Takeout imported',
        debounce: const Duration(seconds: 2),
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imported ${imported.length} Keep notes')),
        );
      }
    } on GoogleKeepTakeoutException catch (error) {
      _showError('Could not import Google Keep Takeout (${error.code})');
    } catch (error) {
      _showError('Could not import Google Keep Takeout', error);
    }
  }

  Future<Note> _recognizeImportedImages(Note note) async {
    if (!NoteImageOcr.isSupported || note.mediaAttachments.isEmpty) return note;

    var changed = false;
    final attachments = <String>[];
    for (final encoded in note.mediaAttachments) {
      final attachment = NoteMediaAttachment.tryDecode(
        encoded,
        validateData: false,
      );
      if (attachment == null ||
          !attachment.mimeType.startsWith('image/') ||
          attachment.ocrProcessed) {
        attachments.add(encoded);
        continue;
      }

      final recognizedText = await NoteImageOcr.recognize(attachment.bytes);
      if (recognizedText == null) {
        attachments.add(encoded);
        continue;
      }
      try {
        changed = true;
        attachments.add(
          NoteMediaAttachment(
            id: attachment.id,
            name: attachment.name,
            mimeType: attachment.mimeType,
            kind: attachment.kind,
            createdAt: attachment.createdAt,
            base64Data: attachment.base64Data,
            recognizedText: recognizedText,
            ocrProcessed: true,
          ).encode(),
        );
      } catch (_) {
        attachments.add(encoded);
      }
    }
    return changed ? note.copyWith(mediaAttachments: attachments) : note;
  }

  Future<void> _indexMissingNoteImageText() async {
    if (!NoteImageOcr.isSupported || _isIndexingNoteImages) return;
    _isIndexingNoteImages = true;
    var changed = false;
    try {
      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();
      for (final note in await repository.getAllStoredNotes()) {
        if (!mounted) return;
        final indexed = await _recognizeImportedImages(note);
        if (identical(indexed, note)) continue;
        changed = await repository.saveRecognizedImageText(indexed) || changed;
      }
      if (changed && mounted) {
        _invalidateNoteProviders();
        ForegroundSyncService.scheduleSync(
          reason: 'Note image text indexed',
          debounce: const Duration(seconds: 2),
        );
      }
    } catch (error) {
      debugPrint('[Notes] Could not index note images: $error');
    } finally {
      _isIndexingNoteImages = false;
    }
  }

  Future<void> _exportNotesBundle() async {
    try {
      final repository = ref.read(notesRepositoryProvider);
      await repository.initialize();
      final notes = await repository.getAllStoredNotes();
      final bytes = const GoogleKeepTakeoutCodec().encodeBundle(notes);
      final saved = await const NoteFileService().saveNoteBundle(
        suggestedName: 'gitvault-notes.zip',
        bytes: bytes,
      );
      if (saved && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Notes and media exported')),
        );
      }
    } catch (error) {
      _showError('Could not export notes and media', error);
    }
  }

  void _invalidateNoteProviders() {
    ref.invalidate(notesProvider);
    ref.invalidate(archivedNotesProvider);
    ref.invalidate(trashedNotesProvider);
    ref.invalidate(noteRemindersProvider);
    ref.invalidate(noteTemplatesProvider);
    ref.invalidate(knowledgeIndexProvider);
  }

  void _showError(String message, [Object? error]) {
    if (!mounted) return;
    final detail = error == null ? message : '$message: $error';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(detail)),
    );
  }

  Future<void> _togglePin(Note note) async {
    final repo = ref.read(notesRepositoryProvider);
    await repo.initialize();
    final updated = note.copyWith(isPinned: !note.isPinned);
    await repo.updateNote(updated);
    ref.invalidate(notesProvider);
    ForegroundSyncService.scheduleSync(
      reason: 'note pin changed',
      debounce: const Duration(seconds: 2),
    );

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(updated.isPinned ? 'Note pinned' : 'Note unpinned'),
          duration: const Duration(seconds: 1),
        ),
      );
    }
  }

  Future<void> _toggleTask(Note note, NoteTask task) async {
    final repository = ref.read(notesRepositoryProvider);
    try {
      await repository.initialize();
      var content = _knowledgeNoteParser.toggleTask(
        note.markdownContent,
        task,
      );
      if (note.moveCheckedItemsToBottom) {
        final parsed = _knowledgeNoteParser.parse(content);
        content = _knowledgeNoteParser.moveCheckedTasksToBottom(
          content,
          parsed.tasks,
        );
      }
      await repository.updateNote(
        note.copyWith(
          content: content,
          formatVersion: 2,
          isChecklist: false,
          checklistItems: const [],
        ),
      );
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'note checklist item changed',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      _showError('Could not update checklist item', error);
    }
  }

  void _toggleSelection(Note note) {
    setState(() {
      if (!_selectedNoteIds.add(note.uuid)) {
        _selectedNoteIds.remove(note.uuid);
      }
    });
  }

  void _clearSelection() {
    setState(_selectedNoteIds.clear);
  }

  Future<List<Note>> _selectedNotes() async {
    final repository = ref.read(notesRepositoryProvider);
    await repository.initialize();
    return (await repository.getAllStoredNotes())
        .where((note) => _selectedNoteIds.contains(note.uuid))
        .toList();
  }

  Future<void> _applyLabelToSelection() async {
    final repository = ref.read(notesRepositoryProvider);
    final labels = await repository.getLabels();
    if (!mounted) return;
    if (labels.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Create a label before applying one')),
      );
      return;
    }
    final selected = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            for (final label in labels)
              ListTile(
                leading: const Icon(Icons.label_outline),
                title: Text(label),
                onTap: () => Navigator.pop(sheetContext, label),
              ),
          ],
        ),
      ),
    );
    if (selected == null || !mounted) return;
    try {
      for (final note in await _selectedNotes()) {
        if (note.tags.any(
          (tag) => tag.toLowerCase() == selected.toLowerCase(),
        )) {
          continue;
        }
        await repository.updateNote(
          note.copyWith(tags: [...note.tags, selected]),
        );
      }
      _clearSelection();
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'note labels applied',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      _showError('Could not apply label', error);
    }
  }

  Future<void> _changeSelectedColor() async {
    final selectedColor = await showModalBottomSheet<NoteColor>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final color in NoteColor.values)
                Tooltip(
                  message: color.name,
                  child: InkResponse(
                    onTap: () => Navigator.pop(sheetContext, color),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: color.getColorForBrightness(
                          Theme.of(sheetContext).brightness,
                        ),
                        border: Border.all(
                          color: Theme.of(sheetContext).colorScheme.outline,
                        ),
                      ),
                      child: Center(
                        child: Text(
                          color.name == 'darkBlue' ? 'D' : color.name[0],
                          style: TextStyle(
                            color: NoteColorPalette.getTextColor(
                              color.colorIndex,
                              Theme.of(sheetContext).brightness,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    if (selectedColor == null || !mounted) return;
    final repository = ref.read(notesRepositoryProvider);
    try {
      for (final note in await _selectedNotes()) {
        await repository.updateNote(note.copyWith(color: selectedColor));
      }
      _clearSelection();
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'note colors changed',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      _showError('Could not change note color', error);
    }
  }

  Future<void> _archiveSelection() async {
    if (_selectedNoteIds.isEmpty) return;
    final repository = ref.read(notesRepositoryProvider);
    try {
      for (final note in await _selectedNotes()) {
        await repository.updateNote(note.copyWith(isArchived: true));
      }
      _clearSelection();
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'notes archived',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      _showError('Could not archive selected notes', error);
    }
  }

  Future<void> _togglePinSelection() async {
    if (_selectedNoteIds.isEmpty) return;
    final repository = ref.read(notesRepositoryProvider);
    try {
      final selected = await _selectedNotes();
      if (selected.isEmpty) return;
      final shouldPin = selected.any((note) => !note.isPinned);
      for (final note in selected) {
        await repository.updateNote(note.copyWith(isPinned: shouldPin));
      }
      _clearSelection();
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'note pins changed',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      _showError('Could not update note pins', error);
    }
  }

  Future<void> _deleteSelection() async {
    if (_selectedNoteIds.isEmpty) return;
    final count = _selectedNoteIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('Move $count ${count == 1 ? 'note' : 'notes'} to Trash?'),
        content:
            const Text('Notes stay in Trash for 7 days and can be restored.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Move to Trash'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final repository = ref.read(notesRepositoryProvider);
    try {
      for (final note in await _selectedNotes()) {
        await repository.trashNote(note.uuid);
        await _removeNoteFromHomeWidgets(note);
      }
      _clearSelection();
      _invalidateNoteProviders();
      ForegroundSyncService.scheduleSync(
        reason: 'notes moved to trash',
        debounce: const Duration(seconds: 2),
      );
    } catch (error) {
      _showError('Could not move selected notes to Trash', error);
    }
  }

  void _archiveNote(Note note) {
    setState(() => _optimisticallyArchivedNoteIds.add(note.uuid));
    unawaited(_persistArchiveNote(note));
  }

  Future<void> _persistArchiveNote(Note note) async {
    final repo = ref.read(notesRepositoryProvider);
    try {
      await repo.initialize();
      final updated = note.copyWith(isArchived: true);
      await repo.updateNote(updated);
      ref.invalidate(notesProvider);
      ref.invalidate(archivedNotesProvider);
      ForegroundSyncService.scheduleSync(
        reason: 'note archived',
        debounce: const Duration(seconds: 2),
      );

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: const Text('Note archived'),
            action: SnackBarAction(
              label: 'Undo',
              onPressed: () async {
                final undone = updated.copyWith(isArchived: false);
                await repo.updateNote(undone);
                if (mounted) {
                  setState(
                    () => _optimisticallyArchivedNoteIds.remove(note.uuid),
                  );
                }
                ref.invalidate(notesProvider);
                ref.invalidate(archivedNotesProvider);
                ForegroundSyncService.scheduleSync(
                  reason: 'note archive undone',
                  debounce: const Duration(seconds: 2),
                );
              },
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _optimisticallyArchivedNoteIds.remove(note.uuid));
        _showError('Could not archive note', error);
      }
    }
  }

  void _showArchivedNotes() {
    if (MediaQuery.sizeOf(context).width >= 720) {
      showDialog(
        context: context,
        builder: (_) => const Dialog(
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 720,
            height: 620,
            child: _ArchivedNotesScreen(embedded: true),
          ),
        ),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => const _ArchivedNotesScreen(),
      ),
    );
  }

  void _showTrash() {
    if (MediaQuery.sizeOf(context).width >= 720) {
      showDialog(
        context: context,
        builder: (_) => const Dialog(
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: 720,
            height: 620,
            child: NoteTrashScreen(embedded: true),
          ),
        ),
      );
      return;
    }

    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const NoteTrashScreen()),
    );
  }

  void _showKeyboardShortcuts() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Keyboard shortcuts'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _shortcutRow('Create a text note', 'Ctrl / ⌘ + N'),
                _shortcutRow('Create a checklist', 'Ctrl / ⌘ + Shift + N'),
                _shortcutRow('Search notes', 'Ctrl / ⌘ + F'),
                _shortcutRow('Undo text edit', 'Ctrl / ⌘ + Z'),
                _shortcutRow('Redo text edit', 'Ctrl / ⌘ + Shift + Z or Y'),
                _shortcutRow(
                    'Add checklist item in editor', 'Ctrl / ⌘ + Enter'),
                _shortcutRow(
                  'Move checklist item up or down',
                  'Ctrl / ⌘ + Shift + ↑ / ↓',
                ),
                _shortcutRow(
                  'Indent or outdent checklist item',
                  'Ctrl / ⌘ + Shift + → / ←',
                ),
                _shortcutRow(
                  'Archive selected notes',
                  'Ctrl / ⌘ + Shift + A',
                ),
                _shortcutRow(
                  'Move selected notes to Trash',
                  'Ctrl / ⌘ + Shift + Delete',
                ),
                _shortcutRow(
                  'Pin or unpin selected notes',
                  'Ctrl / ⌘ + Shift + P',
                ),
                _shortcutRow('Open Archive', 'Ctrl / ⌘ + Alt + A'),
                _shortcutRow('Open Trash', 'Ctrl / ⌘ + Alt + T'),
                _shortcutRow('Open Labels', 'Ctrl / ⌘ + Alt + L'),
                _shortcutRow('Show this help', 'Ctrl / ⌘ + /'),
                const Divider(),
                const Text(
                  'Use Tab and Shift+Tab to move between notes and actions. '
                  'Press Enter to open the focused note. Select notes first '
                  'to use archive, Trash, and pin shortcuts.',
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _shortcutRow(String label, String keys) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(child: Text(label)),
          const SizedBox(width: 16),
          Text(
            keys,
            textAlign: TextAlign.end,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }
}

/// Screen showing archived notes
class _ArchivedNotesScreen extends ConsumerWidget {
  final bool embedded;

  const _ArchivedNotesScreen({this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final archivedAsync = ref.watch(archivedNotesProvider);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Archived Notes'),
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
      body: archivedAsync.when(
        data: (notes) {
          if (notes.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    Icons.archive_outlined,
                    size: 64,
                    color: Theme.of(context).colorScheme.outline,
                  ),
                  const SizedBox(height: 16),
                  Text(
                    'No archived notes',
                    style: TextStyle(
                      fontSize: 16,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            );
          }

          return ListView.builder(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 96),
            itemCount: notes.length,
            itemBuilder: (context, index) {
              final note = notes[index];
              return _ArchivedNoteCard(
                note: note,
                onUnarchive: () async {
                  final repo = ref.read(notesRepositoryProvider);
                  await repo.initialize();
                  final updated = note.copyWith(isArchived: false);
                  await repo.updateNote(updated);
                  ref.invalidate(notesProvider);
                  ref.invalidate(archivedNotesProvider);
                  ForegroundSyncService.scheduleSync(
                    reason: 'note unarchived',
                    debounce: const Duration(seconds: 2),
                  );

                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('Note unarchived')),
                    );
                  }
                },
                onDelete: () async {
                  final confirm = await showDialog<bool>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: const Text('Move to Trash?'),
                      content: Text(
                        'Move "${note.title}" to Trash? It can be restored for 7 days.',
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx, false),
                          child: const Text('Cancel'),
                        ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            backgroundColor:
                                Theme.of(context).colorScheme.error,
                          ),
                          onPressed: () => Navigator.pop(ctx, true),
                          child: const Text('Move to Trash'),
                        ),
                      ],
                    ),
                  );

                  if (confirm == true) {
                    final repo = ref.read(notesRepositoryProvider);
                    await repo.initialize();
                    await repo.trashNote(note.uuid);
                    try {
                      await NoteWidgetBridge.updateNote(note, available: false);
                    } catch (error) {
                      debugPrint(
                        '[NotesWidget] Could not remove trashed note widget: $error',
                      );
                    }
                    ref.invalidate(notesProvider);
                    ref.invalidate(archivedNotesProvider);
                    ForegroundSyncService.scheduleSync(
                      reason: 'archived note moved to trash',
                      debounce: const Duration(seconds: 1),
                    );
                  }
                },
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
      ),
    );
  }
}

String _noteSemanticLabel(Note note) {
  final displayTitle = _noteDisplayTitle(note);
  final title = displayTitle.isEmpty ? 'Untitled' : displayTitle;
  final preview = _notePreview(note);
  if (preview.taskCount > 0) {
    return 'Note, $title, ${preview.completedTaskCount} of '
        '${preview.taskCount} tasks complete';
  }

  if (preview.voice != null && preview.text.isEmpty) {
    return 'Note, $title, voice note';
  }

  if (preview.text.isEmpty) {
    return 'Note, $title';
  }

  return 'Note, $title, ${preview.text}';
}

String _noteDisplayTitle(Note note) {
  final title = note.title.trim();
  if (title.isNotEmpty) return title;
  if (note.isChecklist) return 'Checklist';
  return '';
}

_NotePreviewData _notePreview(Note note) {
  final parsed = _knowledgeNoteParser.parse(note.markdownContent);
  var text = parsed.plainText;
  var nonTaskText = parsed.nonTaskPlainText;
  if (parsed.headings.isNotEmpty &&
      parsed.headings.first.headingStart == 0 &&
      parsed.headings.first.title.trim().toLowerCase() ==
          note.title.trim().toLowerCase()) {
    final lines = text.split('\n');
    if (lines.isNotEmpty &&
        lines.first.trim().toLowerCase() == note.title.trim().toLowerCase()) {
      text = lines.skip(1).join('\n');
    }
    final nonTaskLines = nonTaskText.split('\n');
    if (nonTaskLines.isNotEmpty &&
        nonTaskLines.first.trim().toLowerCase() ==
            note.title.trim().toLowerCase()) {
      nonTaskText = nonTaskLines.skip(1).join('\n');
    }
  }
  return _NotePreviewData(
    text: text,
    nonTaskText: nonTaskText,
    tasks: parsed.tasks,
    taskCount: parsed.taskCount,
    completedTaskCount: parsed.completedTaskCount,
    image: note.firstImageAttachment,
    voice: note.firstVoiceAttachment,
  );
}

class _NotePreviewData {
  final String text;
  final String nonTaskText;
  final List<NoteTask> tasks;
  final int taskCount;
  final int completedTaskCount;
  final NoteMediaAttachment? image;
  final NoteMediaAttachment? voice;

  const _NotePreviewData({
    required this.text,
    required this.nonTaskText,
    required this.tasks,
    required this.taskCount,
    required this.completedTaskCount,
    required this.image,
    required this.voice,
  });

  String get taskSummary => '$completedTaskCount/$taskCount tasks complete';
}

class _ArchivedNoteCard extends StatelessWidget {
  final Note note;
  final VoidCallback onUnarchive;
  final VoidCallback onDelete;

  const _ArchivedNoteCard({
    required this.note,
    required this.onUnarchive,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final backgroundColor = note.getBackgroundColor(brightness);
    final textColor = note.getTextColor(brightness);
    final displayTitle = _noteDisplayTitle(note);
    final preview = _notePreview(note);

    return Semantics(
      container: true,
      label: 'Archived ${_noteSemanticLabel(note)}',
      child: Card(
        color: backgroundColor,
        margin: const EdgeInsets.only(bottom: 8),
        child: ListTile(
          title: Text(
            displayTitle.isEmpty ? 'Untitled' : displayTitle,
            style: TextStyle(fontWeight: FontWeight.bold, color: textColor),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: preview.text.isEmpty && preview.taskCount == 0
              ? null
              : Text(
                  preview.taskCount == 0
                      ? preview.text
                      : '${preview.taskSummary} - ${preview.text}',
                  style: TextStyle(color: textColor),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              IconButton(
                icon: Icon(Icons.unarchive, color: textColor),
                tooltip: 'Unarchive',
                onPressed: onUnarchive,
              ),
              IconButton(
                icon: Icon(Icons.delete_outline, color: textColor),
                tooltip: 'Delete',
                onPressed: onDelete,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoteCard extends StatelessWidget {
  final Note note;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool isSelected;
  final VoidCallback onArchive;
  final VoidCallback onTogglePin;
  final ValueChanged<NoteTask> onToggleTask;
  final bool allowPinSwipe;

  const _NoteCard({
    required this.note,
    required this.onTap,
    required this.onLongPress,
    required this.isSelected,
    required this.onArchive,
    required this.onTogglePin,
    required this.onToggleTask,
    required this.allowPinSwipe,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final colorScheme = Theme.of(context).colorScheme;
    final backgroundColor = note.getBackgroundColor(brightness);
    final textColor = note.getTextColor(brightness);
    final borderColor = note.getBorderColor(brightness);
    final iconColor = NoteColorPalette.getIconColor(brightness);
    final tagBgColor = NoteColorPalette.getTagBackgroundColor(
      note.color.colorIndex,
      brightness,
    );
    final displayTitle = _noteDisplayTitle(note);
    final preview = _notePreview(note);
    final showTitleRow = displayTitle.isNotEmpty || note.isPinned;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      button: true,
      label: _noteSemanticLabel(note),
      onTap: onTap,
      child: Dismissible(
        key: ValueKey('note_${note.uuid}'),
        direction: allowPinSwipe
            ? DismissDirection.horizontal
            : DismissDirection.endToStart,
        confirmDismiss: (direction) async {
          if (!allowPinSwipe && direction == DismissDirection.startToEnd) {
            return false;
          }
          if (direction == DismissDirection.startToEnd) {
            // Swipe right to pin/unpin
            onTogglePin();
            return false; // Don't actually dismiss
          } else {
            // Swipe left to archive
            return true; // Allow dismiss for archive
          }
        },
        background: Container(
          alignment: Alignment.centerLeft,
          padding: const EdgeInsets.only(left: 16),
          decoration: BoxDecoration(
            color: note.isPinned
                ? colorScheme.outline.withValues(alpha: 0.3)
                : colorScheme.primary.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            note.isPinned ? Icons.push_pin_outlined : Icons.push_pin,
            color: note.isPinned ? colorScheme.outline : colorScheme.primary,
          ),
        ),
        secondaryBackground: Container(
          alignment: Alignment.centerRight,
          padding: const EdgeInsets.only(right: 16),
          decoration: BoxDecoration(
            color: colorScheme.tertiary.withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(Icons.archive, color: colorScheme.tertiary),
        ),
        onDismissed: (_) => onArchive(),
        child: Card(
          color: backgroundColor,
          elevation: 1,
          clipBehavior: Clip.antiAlias,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: isSelected ? colorScheme.primary : borderColor,
              width: isSelected ? 2 : 0.5,
            ),
          ),
          child: NotePatternSurface(
            pattern: note.background.name,
            patternColor: textColor.withValues(alpha: 0.12),
            child: InkWell(
              excludeFromSemantics: true,
              onTap: onTap,
              onLongPress: onLongPress,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (showTitleRow) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              displayTitle.isEmpty ? 'Untitled' : displayTitle,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: textColor,
                              ),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (note.isPinned)
                            Icon(Icons.push_pin, size: 16, color: iconColor),
                        ],
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (preview.image != null) ...[
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: double.infinity,
                          height: 156,
                          child: Image.memory(
                            preview.image!.bytes,
                            fit: BoxFit.cover,
                            filterQuality: FilterQuality.medium,
                            cacheWidth: 700,
                          ),
                        ),
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (preview.voice != null) ...[
                      NoteVoicePlaybackControl(
                        attachment: preview.voice!,
                        compact: true,
                      ),
                      const SizedBox(height: 8),
                    ],
                    if (preview.tasks.isNotEmpty ||
                        preview.nonTaskText.isNotEmpty)
                      _TaskPreview(
                        preview: preview,
                        textColor: textColor,
                        onToggleTask: onToggleTask,
                        maxTaskItems: 4,
                        maxTextLines: 8,
                      ),
                    if (note.tags.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 4,
                        runSpacing: 4,
                        children: note.tags.take(3).map((tag) {
                          return Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: tagBgColor,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: Text(
                              '#$tag',
                              style: TextStyle(fontSize: 10, color: textColor),
                            ),
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TaskPreview extends StatelessWidget {
  final _NotePreviewData preview;
  final Color textColor;
  final ValueChanged<NoteTask> onToggleTask;
  final int maxTaskItems;
  final int maxTextLines;

  const _TaskPreview({
    required this.preview,
    required this.textColor,
    required this.onToggleTask,
    required this.maxTaskItems,
    required this.maxTextLines,
  });

  @override
  Widget build(BuildContext context) {
    final visibleTasks = preview.tasks.take(maxTaskItems).toList();
    final remaining = preview.tasks.length - visibleTasks.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (preview.tasks.isNotEmpty) ...[
          Text(
            preview.taskSummary,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: textColor.withValues(alpha: 0.65),
            ),
          ),
          const SizedBox(height: 4),
          for (final task in visibleTasks)
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Checkbox(
                  value: task.isChecked,
                  onChanged: (_) => onToggleTask(task),
                  visualDensity: VisualDensity.compact,
                  side: BorderSide(color: textColor.withValues(alpha: 0.65)),
                ),
                Expanded(
                  child: Text(
                    task.text.isEmpty ? 'Empty item' : task.text,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.25,
                      color: textColor.withValues(
                        alpha: task.isChecked ? 0.5 : 1,
                      ),
                      decoration:
                          task.isChecked ? TextDecoration.lineThrough : null,
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          if (remaining > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 8),
              child: Text(
                '+$remaining more',
                style: TextStyle(
                  fontSize: 11,
                  color: textColor.withValues(alpha: 0.55),
                ),
              ),
            ),
          if (preview.nonTaskText.isNotEmpty) const SizedBox(height: 6),
        ],
        if (preview.nonTaskText.isNotEmpty)
          Text(
            preview.nonTaskText,
            style: TextStyle(fontSize: 14, color: textColor),
            maxLines: maxTextLines,
            overflow: TextOverflow.fade,
          ),
      ],
    );
  }
}

class _NoteListTile extends StatelessWidget {
  final Note note;
  final VoidCallback onTap;
  final VoidCallback onLongPress;
  final bool isSelected;
  final VoidCallback onArchive;
  final VoidCallback onTogglePin;
  final ValueChanged<NoteTask> onToggleTask;
  final bool allowPinSwipe;
  final int? dragHandleIndex;
  final VoidCallback? onDragCanceled;

  const _NoteListTile({
    super.key,
    required this.note,
    required this.onTap,
    required this.onLongPress,
    required this.isSelected,
    required this.onArchive,
    required this.onTogglePin,
    required this.onToggleTask,
    required this.allowPinSwipe,
    this.dragHandleIndex,
    this.onDragCanceled,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final colorScheme = Theme.of(context).colorScheme;
    final backgroundColor = note.getBackgroundColor(brightness);
    final textColor = note.getTextColor(brightness);
    final iconColor = NoteColorPalette.getIconColor(brightness);
    final displayTitle = _noteDisplayTitle(note);
    final preview = _notePreview(note);

    return Dismissible(
      key: ValueKey('note_list_${note.uuid}'),
      direction: allowPinSwipe
          ? DismissDirection.horizontal
          : DismissDirection.endToStart,
      confirmDismiss: (direction) async {
        if (!allowPinSwipe && direction == DismissDirection.startToEnd) {
          return false;
        }
        if (direction == DismissDirection.startToEnd) {
          // Swipe right to pin/unpin
          onTogglePin();
          return false; // Don't actually dismiss
        } else {
          // Swipe left to archive
          return true; // Allow dismiss for archive
        }
      },
      background: Container(
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 16),
        color: note.isPinned
            ? colorScheme.outline.withValues(alpha: 0.3)
            : colorScheme.primary.withValues(alpha: 0.3),
        child: Icon(
          note.isPinned ? Icons.push_pin_outlined : Icons.push_pin,
          color: note.isPinned ? colorScheme.outline : colorScheme.primary,
        ),
      ),
      secondaryBackground: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 16),
        color: colorScheme.tertiary.withValues(alpha: 0.3),
        child: Icon(Icons.archive, color: colorScheme.tertiary),
      ),
      onDismissed: (_) => onArchive(),
      child: Card(
        color: backgroundColor,
        margin: const EdgeInsets.only(bottom: 8),
        clipBehavior: Clip.antiAlias,
        child: NotePatternSurface(
          pattern: note.background.name,
          patternColor: textColor.withValues(alpha: 0.12),
          child: ListTile(
            selected: isSelected,
            selectedTileColor:
                colorScheme.primaryContainer.withValues(alpha: 0.4),
            leading: note.isPinned
                ? Icon(Icons.push_pin, color: iconColor)
                : preview.taskCount > 0
                    ? Icon(Icons.checklist, color: iconColor)
                    : preview.image == null
                        ? null
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: SizedBox(
                              width: 52,
                              height: 52,
                              child: Image.memory(
                                preview.image!.bytes,
                                fit: BoxFit.cover,
                                filterQuality: FilterQuality.low,
                                cacheWidth: 240,
                              ),
                            ),
                          ),
            title: Text(
              displayTitle.isEmpty ? 'Untitled' : displayTitle,
              style: TextStyle(fontWeight: FontWeight.bold, color: textColor),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            subtitle: preview.tasks.isNotEmpty
                ? _TaskPreview(
                    preview: preview,
                    textColor: textColor,
                    onToggleTask: onToggleTask,
                    maxTaskItems: 2,
                    maxTextLines: 2,
                  )
                : preview.nonTaskText.isNotEmpty
                    ? Text(
                        preview.nonTaskText,
                        style: TextStyle(color: textColor),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      )
                    : null,
            trailing: dragHandleIndex != null
                ? Listener(
                    onPointerCancel: (_) => onDragCanceled?.call(),
                    child: ReorderableDragStartListener(
                      index: dragHandleIndex!,
                      child: Semantics(
                        container: true,
                        label: 'Reorder note',
                        button: true,
                        excludeSemantics: true,
                        child: SizedBox(
                          width: 48,
                          height: 48,
                          child: Center(
                            child: Icon(Icons.drag_handle, color: iconColor),
                          ),
                        ),
                      ),
                    ),
                  )
                : null,
            onTap: onTap,
            onLongPress: onLongPress,
          ),
        ),
      ),
    );
  }
}
