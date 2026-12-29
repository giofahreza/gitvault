import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:uuid/uuid.dart';

import '../../core/notes/knowledge_index.dart';
import '../../core/notes/knowledge_parser.dart';
import '../../core/notes/note_capture_bridge.dart';
import '../../core/notes/note_drawing.dart';
import '../../core/notes/note_file_service.dart';
import '../../core/notes/note_image_capture.dart';
import '../../core/notes/note_image_ocr.dart';
import '../../core/notes/note_selection_menu.dart';
import '../../core/notes/note_transfer.dart';
import '../../core/notes/note_voice_service.dart';
import '../../core/notes/note_widget_bridge.dart';
import '../../core/providers/providers.dart';
import '../../core/services/foreground_sync_service.dart';
import '../../core/services/note_reminder_service.dart';
import '../../core/theme/note_colors.dart';
import '../../data/models/note.dart';
import '../../data/repositories/notes_repository.dart';
import '../../utils/auto_bullet.dart';
import '../../utils/pointer_focus.dart';
import 'knowledge_markdown_view.dart';

enum _EditorMode { edit, preview }

enum _EditorAction {
  aliases,
  convertToChecklist,
  checklistSettings,
  saveAsTemplate,
  exportMarkdown,
  copyToGoogleDocs,
  copyToGoogleSlides,
  addToHomeScreen,
  textHistory,
  clearReminder,
  archive,
  delete,
}

Future<T?> _showDialogAndWait<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
}) async {
  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<T>(
    context: context,
    barrierDismissible: barrierDismissible,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    builder: builder,
  );
  final result = await navigator.push(route);
  await route.completed;
  FocusManager.instance.primaryFocus?.unfocus();
  TextInput.finishAutofillContext(shouldSave: false);
  return result;
}

class NoteEditorDialog extends ConsumerStatefulWidget {
  final Note? note;
  final bool templateMode;
  final String initialTitle;
  final String initialContent;
  final NoteColor initialColor;
  final NoteBackground initialBackground;
  final bool initialIsPinned;
  final List<String> initialTags;
  final List<String> initialAliases;
  final List<String> initialMediaAttachments;
  final DateTime? initialJournalDate;
  final String? initialHeading;
  final int? initialContentOffset;

  const NoteEditorDialog({
    super.key,
    this.note,
    this.templateMode = false,
    this.initialTitle = '',
    this.initialContent = '',
    this.initialColor = NoteColor.white,
    this.initialBackground = NoteBackground.none,
    this.initialIsPinned = false,
    this.initialTags = const [],
    this.initialAliases = const [],
    this.initialMediaAttachments = const [],
    this.initialJournalDate,
    this.initialHeading,
    this.initialContentOffset,
  });

  @override
  ConsumerState<NoteEditorDialog> createState() => _NoteEditorDialogState();
}

class _NoteEditorDialogState extends ConsumerState<NoteEditorDialog>
    with WidgetsBindingObserver {
  static const _autoSaveDelay = Duration(milliseconds: 600);
  static const _maximumMediaBytesPerNote = 35 * 1024 * 1024;
  static const _parser = KnowledgeNoteParser();

  late final TextEditingController _titleController;
  late final TextEditingController _contentController;
  final _titleFocus = FocusNode();
  late final FocusNode _contentFocus;
  late final NotesRepository _repository;
  late NoteColor _selectedColor;
  late NoteBackground _selectedBackground;
  late bool _isPinned;
  late bool _checklistNewItemsAtTop;
  late bool _moveCheckedItemsToBottom;
  late List<String> _tags;
  late List<String> _aliases;
  late DateTime? _journalDate;
  late DateTime? _reminderAt;
  late String _reminderRecurrence;
  late List<NoteMediaAttachment> _mediaAttachments;
  bool _isStartingVoiceRecording = false;
  bool _isRecordingVoice = false;
  String? _playingVoiceAttachmentId;
  late bool _isTemplate;
  Note? _persistedNote;
  KnowledgeIndex? _knowledgeIndex;
  Timer? _autoSaveTimer;
  Future<void> _saveQueue = Future<void>.value();
  final ValueNotifier<int> _saveStatusRevision = ValueNotifier<int>(0);
  final ValueNotifier<int> _editHistoryRevision = ValueNotifier<int>(0);
  final List<String> _undoText = [];
  final List<String> _redoText = [];
  int _changeRevision = 0;
  int _savedRevision = 0;
  int _pendingSaveCount = 0;
  int _indexRequest = 0;
  bool _hasChanges = false;
  bool _isClosing = false;
  bool _canPop = false;
  bool _discardPendingChanges = false;
  bool _isDisposed = false;
  bool _isApplyingHistory = false;
  bool _loadingIndex = false;
  Object? _lastSaveError;
  String _previousContent = '';
  _EditorMode _mode = _EditorMode.edit;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _contentFocus = FocusNode(onKeyEvent: _handleContentKey);
    _repository = ref.read(notesRepositoryProvider);
    _persistedNote = widget.note;
    _titleController = TextEditingController(
      text: widget.note?.title ?? widget.initialTitle,
    );
    _contentController = TextEditingController(
      text: widget.note?.markdownContent ?? widget.initialContent,
    );
    _selectedColor = widget.note?.color ?? widget.initialColor;
    _selectedBackground = widget.note?.background ?? widget.initialBackground;
    _isPinned = widget.note?.isPinned ?? widget.initialIsPinned;
    _checklistNewItemsAtTop = widget.note?.checklistNewItemsAtTop ?? false;
    _moveCheckedItemsToBottom = widget.note?.moveCheckedItemsToBottom ?? false;
    _tags = List.from(widget.note?.tags ?? widget.initialTags);
    _aliases = List.from(widget.note?.aliases ?? widget.initialAliases);
    _journalDate = widget.note?.journalDate ?? widget.initialJournalDate;
    _reminderAt = widget.note?.reminderAt;
    _reminderRecurrence = widget.note?.reminderRecurrence ?? 'none';
    _mediaAttachments = widget.note?.decodedMediaAttachments ??
        widget.initialMediaAttachments
            .map(NoteMediaAttachment.tryDecode)
            .whereType<NoteMediaAttachment>()
            .toList();
    _isTemplate = widget.note?.isTemplate ?? widget.templateMode;
    _previousContent = _contentController.text;
    _titleController.addListener(_markChanged);
    _contentController.addListener(_onContentChanged);
    if (widget.note == null &&
        (_titleController.text.isNotEmpty ||
            _contentController.text.trim().isNotEmpty ||
            _tags.isNotEmpty ||
            _aliases.isNotEmpty ||
            _journalDate != null ||
            _reminderAt != null ||
            _isTemplate)) {
      _changeRevision = 1;
      _hasChanges = true;
      _scheduleAutoSave();
    }
    if (widget.initialHeading != null || widget.initialContentOffset != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _jumpToContentTarget(
            heading: widget.initialHeading,
            contentOffset: widget.initialContentOffset,
          );
        }
      });
    }
    acquireNoteSelectionMenuSuppression();
  }

  @override
  void dispose() {
    releaseNoteSelectionMenuSuppression();
    WidgetsBinding.instance.removeObserver(this);
    if (_isRecordingVoice) unawaited(_cancelVoiceRecording());
    if (_playingVoiceAttachmentId != null) {
      unawaited(_stopVoicePlaybackSafely());
    }
    _autoSaveTimer?.cancel();
    _isDisposed = true;
    _titleController.removeListener(_markChanged);
    _contentController.removeListener(_onContentChanged);
    if (_hasChanges && !_discardPendingChanges) {
      unawaited(_queueLatestSave(showError: false, updateUi: false));
    }
    _titleController.clear();
    _contentController.clear();
    TextInput.finishAutofillContext(shouldSave: false);
    _saveStatusRevision.dispose();
    _editHistoryRevision.dispose();
    _titleFocus.dispose();
    _contentFocus.dispose();
    _titleController.dispose();
    _contentController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_queueLatestSave(showError: false));
      if (_isRecordingVoice) unawaited(_cancelVoiceRecording());
    }
  }

  void _markChanged() {
    if (_discardPendingChanges) return;
    _changeRevision++;
    _hasChanges = true;
    _lastSaveError = null;
    _knowledgeIndex = null;
    _notifySaveStatus();
    _scheduleAutoSave();
  }

  void _notifySaveStatus() {
    if (!_isDisposed) _saveStatusRevision.value++;
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(
      _autoSaveDelay,
      () => unawaited(_queueLatestSave(showError: false)),
    );
  }

  void _onContentChanged() {
    _markChanged();
    final text = _contentController.text;
    final previous = _previousContent;
    _previousContent = text;
    if (_isApplyingHistory) return;
    if (text != previous) {
      _undoText.add(previous);
      if (_undoText.length > 100) _undoText.removeAt(0);
      _redoText.clear();
      _editHistoryRevision.value++;
    }
    if (text.length - previous.length != 1) return;
    final cursor = _contentController.selection.baseOffset;
    if (cursor <= 0 || text[cursor - 1] != '\n') return;

    final beforeNewline = text.substring(0, cursor - 1);
    final lastNewline = beforeNewline.lastIndexOf('\n');
    final previousLine = lastNewline >= 0
        ? beforeNewline.substring(lastNewline + 1)
        : beforeNewline;
    final prefix = AutoBullet.detectBulletPrefix(previousLine);
    if (prefix == null) return;
    if (AutoBullet.isEmptyBullet(previousLine)) {
      final lineStart = lastNewline >= 0 ? lastNewline + 1 : 0;
      final updated = text.substring(0, lineStart) + text.substring(cursor);
      _setContentValue(updated, lineStart);
      return;
    }
    final next = AutoBullet.getNextBullet(prefix);
    final updated = text.substring(0, cursor) + next + text.substring(cursor);
    _setContentValue(updated, cursor + next.length);
  }

  void _setContentValue(String text, int cursor) {
    _previousContent = text;
    _contentController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: cursor),
    );
  }

  KeyEventResult _handleContentKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    final hasPrimaryModifier =
        keyboard.isControlPressed || keyboard.isMetaPressed;
    if (!hasPrimaryModifier) return KeyEventResult.ignored;

    if (event.logicalKey == LogicalKeyboardKey.keyZ &&
        keyboard.isShiftPressed) {
      _redoTextEdit();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyZ &&
        !keyboard.isShiftPressed) {
      _undoTextEdit();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.keyY) {
      _redoTextEdit();
      return KeyEventResult.handled;
    }

    if (!keyboard.isShiftPressed &&
        event.logicalKey == LogicalKeyboardKey.enter) {
      if (_parser.parse(_contentController.text).tasks.isEmpty) {
        _convertToChecklist();
      } else {
        _addChecklistItem();
      }
      return KeyEventResult.handled;
    }

    if (!keyboard.isShiftPressed) return KeyEventResult.ignored;
    final tasks = _parser.parse(_contentController.text).tasks;
    final offset = _contentController.selection.extentOffset;
    final index = tasks.indexWhere(
      (task) => offset >= task.lineStartOffset && offset <= task.lineEndOffset,
    );
    if (index < 0) return KeyEventResult.ignored;
    final task = tasks[index];

    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowUp:
        if (index > 0 && tasks[index - 1].groupIndex == task.groupIndex) {
          _reorderEditorTask(tasks, index, index - 1);
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowDown:
        if (index + 1 < tasks.length &&
            tasks[index + 1].groupIndex == task.groupIndex) {
          _reorderEditorTask(tasks, index, index + 1);
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowRight:
        _indentEditorTask(task, indent: true);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowLeft:
        if (task.indentLevel > 0) _indentEditorTask(task, indent: false);
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  void _undoTextEdit() {
    if (_undoText.isEmpty) return;
    _redoText.add(_contentController.text);
    _applyTextHistoryValue(_undoText.removeLast());
  }

  void _redoTextEdit() {
    if (_redoText.isEmpty) return;
    _undoText.add(_contentController.text);
    _applyTextHistoryValue(_redoText.removeLast());
  }

  void _applyTextHistoryValue(String text) {
    _isApplyingHistory = true;
    _contentController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _isApplyingHistory = false;
    _editHistoryRevision.value++;
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final backgroundColor = _selectedColor.getColorForBrightness(brightness);
    final textColor =
        NoteColorPalette.getTextColor(_selectedColor.colorIndex, brightness);
    final hintColor =
        NoteColorPalette.getHintColor(_selectedColor.colorIndex, brightness);
    final tagBackground = NoteColorPalette.getTagBackgroundColor(
      _selectedColor.colorIndex,
      brightness,
    );

    return PopScope(
      canPop: _canPop,
      onPopInvokedWithResult: (didPop, _) async {
        if (!didPop) await _handleBack();
      },
      child: Scaffold(
        backgroundColor: backgroundColor,
        appBar: AppBar(
          backgroundColor: backgroundColor,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          scrolledUnderElevation: 0,
          leading: IconButton(
            icon: Icon(Icons.arrow_back, color: textColor),
            tooltip: 'Back',
            onPressed: _handleBack,
          ),
          title: _isTemplate
              ? Text('Template', style: TextStyle(color: textColor))
              : _journalDate == null
                  ? null
                  : Text('Daily note', style: TextStyle(color: textColor)),
          actions: [
            ValueListenableBuilder<int>(
              valueListenable: _editHistoryRevision,
              builder: (context, _, __) => IconButton(
                tooltip: 'Undo',
                icon: Icon(Icons.undo, color: textColor),
                onPressed:
                    _undoText.isEmpty || _isClosing ? null : _undoTextEdit,
              ),
            ),
            ValueListenableBuilder<int>(
              valueListenable: _editHistoryRevision,
              builder: (context, _, __) => IconButton(
                tooltip: 'Redo',
                icon: Icon(Icons.redo, color: textColor),
                onPressed:
                    _redoText.isEmpty || _isClosing ? null : _redoTextEdit,
              ),
            ),
            if (!_isTemplate)
              IconButton(
                icon: Icon(
                  _isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                  color: textColor,
                ),
                tooltip: _isPinned ? 'Unpin' : 'Pin',
                onPressed: _isClosing
                    ? null
                    : () {
                        setState(() => _isPinned = !_isPinned);
                        _markChanged();
                      },
              ),
            if (!_isTemplate)
              IconButton(
                icon: Icon(
                  _reminderAt == null
                      ? Icons.notifications_none_outlined
                      : Icons.notifications_active_outlined,
                  color: textColor,
                ),
                tooltip: _reminderAt == null ? 'Add reminder' : 'Edit reminder',
                onPressed: _isClosing ? null : _showReminderPicker,
              ),
            IconButton(
              icon: Icon(Icons.palette_outlined, color: textColor),
              tooltip: 'Change color',
              onPressed: _isClosing ? null : _showColorPicker,
            ),
            IconButton(
              icon: Icon(Icons.wallpaper_outlined, color: textColor),
              tooltip: 'Change background',
              onPressed: _isClosing ? null : _showBackgroundPicker,
            ),
            PopupMenuButton<_EditorAction>(
              tooltip: 'More note actions',
              icon: Icon(Icons.more_vert, color: textColor),
              onSelected: _handleEditorAction,
              itemBuilder: (context) => [
                const PopupMenuItem(
                  value: _EditorAction.aliases,
                  child: ListTile(
                    leading: Icon(Icons.alternate_email),
                    title: Text('Aliases'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                const PopupMenuItem(
                  value: _EditorAction.convertToChecklist,
                  child: ListTile(
                    leading: Icon(Icons.checklist_outlined),
                    title: Text('Convert to checklist'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                const PopupMenuItem(
                  value: _EditorAction.checklistSettings,
                  child: ListTile(
                    leading: Icon(Icons.tune),
                    title: Text('Checklist settings'),
                    contentPadding: EdgeInsets.zero,
                  ),
                ),
                if (!_isTemplate)
                  const PopupMenuItem(
                    value: _EditorAction.saveAsTemplate,
                    child: ListTile(
                      leading: Icon(Icons.copy_all_outlined),
                      title: Text('Save as template'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate)
                  const PopupMenuItem(
                    value: _EditorAction.exportMarkdown,
                    child: ListTile(
                      leading: Icon(Icons.download_outlined),
                      title: Text('Export Markdown'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate)
                  const PopupMenuItem(
                    value: _EditorAction.copyToGoogleDocs,
                    child: ListTile(
                      leading: Icon(Icons.description_outlined),
                      title: Text('Copy to Google Docs'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate)
                  const PopupMenuItem(
                    value: _EditorAction.copyToGoogleSlides,
                    child: ListTile(
                      leading: Icon(Icons.slideshow_outlined),
                      title: Text('Copy to Google Slides'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate &&
                    _persistedNote != null &&
                    NoteWidgetBridge.isSupported)
                  const PopupMenuItem(
                    value: _EditorAction.addToHomeScreen,
                    child: ListTile(
                      leading: Icon(Icons.widgets_outlined),
                      title: Text('Add note widget'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate && _persistedNote != null)
                  const PopupMenuItem(
                    value: _EditorAction.textHistory,
                    child: ListTile(
                      leading: Icon(Icons.history),
                      title: Text('Text version history'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate && _reminderAt != null)
                  const PopupMenuItem(
                    value: _EditorAction.clearReminder,
                    child: ListTile(
                      leading: Icon(Icons.notifications_off_outlined),
                      title: Text('Remove reminder'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (!_isTemplate && _persistedNote != null)
                  const PopupMenuItem(
                    value: _EditorAction.archive,
                    child: ListTile(
                      leading: Icon(Icons.archive_outlined),
                      title: Text('Archive'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
                if (_persistedNote != null)
                  PopupMenuItem(
                    value: _EditorAction.delete,
                    child: ListTile(
                      leading: const Icon(Icons.delete_outline),
                      title: Text(_isTemplate ? 'Delete template' : 'Delete'),
                      contentPadding: EdgeInsets.zero,
                    ),
                  ),
              ],
            ),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(38),
            child: SizedBox(
              height: 38,
              child: Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ValueListenableBuilder<int>(
                    valueListenable: _saveStatusRevision,
                    builder: (_, __, ___) => _buildSaveStatus(textColor),
                  ),
                ),
              ),
            ),
          ),
        ),
        body: NotePatternSurface(
          pattern: _selectedBackground.name,
          patternColor: textColor.withValues(alpha: 0.12),
          child: AbsorbPointer(
            absorbing: _isClosing,
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1100),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                    child: Column(
                      children: [
                        PointerFocus(
                          focusNode: _titleFocus,
                          child: Stack(
                            alignment: Alignment.centerLeft,
                            children: [
                              ValueListenableBuilder<TextEditingValue>(
                                valueListenable: _titleController,
                                builder: (context, value, _) =>
                                    value.text.isEmpty
                                        ? ExcludeSemantics(
                                            child: IgnorePointer(
                                              child: Text(
                                                _isTemplate
                                                    ? 'Template name'
                                                    : 'Title',
                                                style: TextStyle(
                                                  fontSize: 22,
                                                  fontWeight: FontWeight.bold,
                                                  color: hintColor,
                                                ),
                                              ),
                                            ),
                                          )
                                        : const SizedBox.shrink(),
                              ),
                              Semantics(
                                label: _isTemplate ? 'Template name' : 'Title',
                                child: TextField(
                                  controller: _titleController,
                                  focusNode: _titleFocus,
                                  decoration: const InputDecoration(
                                    border: InputBorder.none,
                                  ),
                                  contextMenuBuilder:
                                      (context, editableTextState) =>
                                          const SizedBox.shrink(),
                                  style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.bold,
                                    color: textColor,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (_tags.isNotEmpty || _aliases.isNotEmpty)
                          _buildMetadataChips(
                            textColor: textColor,
                            backgroundColor: tagBackground,
                          ),
                        _buildModeBar(textColor),
                        const SizedBox(height: 6),
                        Expanded(
                          child: _mode == _EditorMode.edit
                              ? _buildMarkdownEditor(textColor, hintColor)
                              : _buildMarkdownPreview(textColor),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMetadataChips({
    required Color textColor,
    required Color backgroundColor,
  }) {
    return Align(
      alignment: Alignment.centerLeft,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final tag in _tags)
              InputChip(
                avatar: Icon(Icons.tag, size: 15, color: textColor),
                label: Text(tag, style: TextStyle(color: textColor)),
                backgroundColor: backgroundColor,
                deleteIconColor: textColor,
                onDeleted: () {
                  setState(() => _tags.remove(tag));
                  _markChanged();
                },
              ),
            for (final alias in _aliases)
              InputChip(
                avatar: Icon(Icons.alternate_email, size: 15, color: textColor),
                label: Text(alias, style: TextStyle(color: textColor)),
                backgroundColor: backgroundColor,
                deleteIconColor: textColor,
                onDeleted: () {
                  setState(() => _aliases.remove(alias));
                  _markChanged();
                },
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildModeBar(Color textColor) {
    return Row(
      children: [
        Expanded(
          child: Align(
            alignment: Alignment.centerLeft,
            child: SegmentedButton<_EditorMode>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
              segments: const [
                ButtonSegment(
                  value: _EditorMode.edit,
                  icon: Icon(Icons.edit_outlined, size: 17),
                  label: Text('Edit'),
                ),
                ButtonSegment(
                  value: _EditorMode.preview,
                  icon: Icon(Icons.visibility_outlined, size: 17),
                  label: Text('Preview'),
                ),
              ],
              selected: {_mode},
              onSelectionChanged:
                  _isClosing ? null : (selected) => _setMode(selected.single),
            ),
          ),
        ),
        IconButton(
          tooltip: 'Document outline',
          icon: Icon(Icons.format_list_bulleted, color: textColor),
          onPressed: _showOutline,
        ),
        IconButton(
          tooltip: 'Backlinks',
          icon: Icon(Icons.hub_outlined, color: textColor),
          onPressed: _persistedNote == null ? null : _showBacklinks,
        ),
        IconButton(
          tooltip: 'Add tag',
          icon: Icon(Icons.tag_outlined, color: textColor),
          onPressed: _addTag,
        ),
      ],
    );
  }

  Widget _buildMarkdownEditor(Color textColor, Color hintColor) {
    return Column(
      children: [
        _MarkdownToolbar(
          color: textColor,
          onHeadingOne: () => _prefixSelectedLines('# '),
          onHeadingTwo: () => _prefixSelectedLines('## '),
          onBold: () => _wrapSelection('**', '**', 'bold text'),
          onItalic: () => _wrapSelection('_', '_', 'italic text'),
          onUnderline: () => _wrapSelection('<u>', '</u>', 'underlined text'),
          onCode: () => _wrapSelection('`', '`', 'code'),
          onBullet: () => _prefixSelectedLines('- '),
          onNumbered: () => _prefixSelectedLines('1. '),
          onTask: () => _prefixSelectedLines('- [ ] '),
          onAddTask: _addChecklistItem,
          onAttachImage: _attachImage,
          onTakePhoto: NoteImageCapture.isSupported ? _takePhoto : null,
          onDraw: _openDrawingEditor,
          onDrawOnImage: _openDrawingOnImage,
          onRecordVoice: NoteVoiceService.isSupported
              ? () => unawaited(_toggleVoiceRecording())
              : null,
          isRecordingVoice: _isRecordingVoice,
          onQuote: () => _prefixSelectedLines('> '),
          onLink: () => _wrapSelection('[', '](https://)', 'link text'),
          onWikiLink: _insertWikiLink,
          onBlockAnchor: _insertBlockAnchor,
        ),
        if (_mediaAttachments.isNotEmpty)
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (final attachment in _visibleMediaAttachments)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: InputChip(
                      avatar: Icon(
                        attachment.kind == 'drawing'
                            ? Icons.draw_outlined
                            : attachment.kind == 'voice'
                                ? Icons.mic_none
                                : Icons.image_outlined,
                        size: 16,
                      ),
                      label: Text(
                        attachment.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      selected: _playingVoiceAttachmentId == attachment.id,
                      onPressed: attachment.mimeType.startsWith('audio/')
                          ? () => unawaited(
                                _toggleVoicePlayback(attachment),
                              )
                          : attachment.kind == 'drawing' &&
                                  NoteDrawingDocument.tryDecode(
                                        attachment.drawingData,
                                      ) !=
                                      null
                              ? () => unawaited(_editDrawing(attachment))
                              : null,
                      onDeleted: () => _removeMediaAttachment(attachment),
                    ),
                  ),
              ],
            ),
          ),
        const Divider(height: 1),
        const SizedBox(height: 6),
        Expanded(
          child: PointerFocus(
            focusNode: _contentFocus,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _contentController,
                    builder: (context, value, _) => value.text.isEmpty
                        ? ExcludeSemantics(
                            child: IgnorePointer(
                              child: Text(
                                'Write Markdown...',
                                style: TextStyle(
                                  fontSize: 15,
                                  height: 1.45,
                                  color: hintColor,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
                Positioned.fill(
                  child: Semantics(
                    label: 'Write Markdown',
                    child: TextField(
                      controller: _contentController,
                      focusNode: _contentFocus,
                      decoration: const InputDecoration(
                        border: InputBorder.none,
                      ),
                      contextMenuBuilder: (context, editableTextState) =>
                          const SizedBox.shrink(),
                      style: TextStyle(
                        fontSize: 15,
                        height: 1.45,
                        color: textColor,
                        fontFamily: 'monospace',
                      ),
                      keyboardType: TextInputType.multiline,
                      maxLines: null,
                      expands: true,
                      textAlignVertical: TextAlignVertical.top,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMarkdownPreview(Color textColor) {
    if (_loadingIndex) {
      return const Center(child: CircularProgressIndicator());
    }
    final content = _contentController.text;
    if (content.trim().isEmpty) {
      return Center(
        child: Icon(
          Icons.article_outlined,
          size: 52,
          color: textColor.withValues(alpha: 0.45),
        ),
      );
    }
    final parsed = _parser.parse(content);
    final nonTaskContent = _parser.withoutTaskLines(content, parsed.tasks);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(4, 8, 4, 48),
      child: Align(
        alignment: Alignment.topLeft,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (parsed.tasks.isNotEmpty)
              _buildChecklistEditor(parsed.tasks, textColor),
            if (nonTaskContent.trim().isNotEmpty)
              KnowledgeMarkdownView(
                data: nonTaskContent,
                attachments: {
                  for (final attachment in _mediaAttachments)
                    attachment.id: attachment,
                },
                knowledgeIndex: _knowledgeIndex,
                textColor: textColor,
                linkColor: Theme.of(context).colorScheme.primary,
                onWikiLink: _openWikiLink,
                onBlockReference: _openBlockReference,
                onExternalLink: _openExternalLink,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildChecklistEditor(List<NoteTask> tasks, Color textColor) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${tasks.where((task) => task.isChecked).length}/${tasks.length} checked',
                style: TextStyle(
                  color: textColor.withValues(alpha: 0.65),
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Add checklist item',
              onPressed: _addChecklistItem,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        for (var index = 0; index < tasks.length; index++)
          Padding(
            key: ValueKey('editor_task_${tasks[index].lineStartOffset}'),
            padding: EdgeInsets.only(left: tasks[index].indentLevel * 8),
            child: Row(
              children: [
                Checkbox(
                  value: tasks[index].isChecked,
                  onChanged: (_) => _toggleEditorTask(tasks[index]),
                  visualDensity: VisualDensity.compact,
                ),
                Expanded(
                  child: Text(
                    tasks[index].text.isEmpty
                        ? 'Empty item'
                        : tasks[index].text,
                    style: TextStyle(
                      color: tasks[index].isChecked
                          ? textColor.withValues(alpha: 0.55)
                          : textColor,
                      decoration: tasks[index].isChecked
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Move item up',
                  onPressed: index > 0 &&
                          tasks[index - 1].groupIndex == tasks[index].groupIndex
                      ? () => _reorderEditorTask(tasks, index, index - 1)
                      : null,
                  icon: const Icon(Icons.arrow_upward, size: 18),
                ),
                IconButton(
                  tooltip: 'Move item down',
                  onPressed: index + 1 < tasks.length &&
                          tasks[index + 1].groupIndex == tasks[index].groupIndex
                      ? () => _reorderEditorTask(tasks, index, index + 1)
                      : null,
                  icon: const Icon(Icons.arrow_downward, size: 18),
                ),
                IconButton(
                  tooltip: 'Indent item',
                  onPressed: () =>
                      _indentEditorTask(tasks[index], indent: true),
                  icon: const Icon(Icons.format_indent_increase, size: 18),
                ),
                IconButton(
                  tooltip: 'Outdent item',
                  onPressed: tasks[index].indentLevel > 0
                      ? () => _indentEditorTask(tasks[index], indent: false)
                      : null,
                  icon: const Icon(Icons.format_indent_decrease, size: 18),
                ),
              ],
            ),
          ),
        const Divider(),
        ListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          leading: Icon(Icons.tune, color: scheme.primary),
          title: const Text('Checklist settings'),
          subtitle: Text(
            '${_checklistNewItemsAtTop ? 'New items at top' : 'New items at bottom'} · '
            '${_moveCheckedItemsToBottom ? 'Checked items at bottom' : 'Keep checked items in place'}',
          ),
          onTap: _showChecklistSettings,
        ),
      ],
    );
  }

  void _toggleEditorTask(NoteTask task) {
    var updated = _parser.toggleTask(_contentController.text, task);
    if (_moveCheckedItemsToBottom) {
      final parsed = _parser.parse(updated);
      updated = _parser.moveCheckedTasksToBottom(updated, parsed.tasks);
    }
    _replaceContent(updated);
  }

  void _reorderEditorTask(List<NoteTask> tasks, int fromIndex, int toIndex) {
    _replaceContent(
      _parser.reorderTask(
        _contentController.text,
        tasks,
        fromIndex: fromIndex,
        toIndex: toIndex,
      ),
    );
  }

  void _indentEditorTask(NoteTask task, {required bool indent}) {
    _replaceContent(
      _parser.indentTask(_contentController.text, task, indent: indent),
    );
  }

  void _replaceContent(String content) {
    _contentController.value = TextEditingValue(
      text: content,
      selection: TextSelection.collapsed(offset: content.length),
    );
    if (mounted) setState(() {});
  }

  void _addChecklistItem() {
    final source = _contentController.text;
    final tasks = _parser.parse(source).tasks;
    final updated = _parser.insertTask(
      source,
      tasks,
      atTop: _checklistNewItemsAtTop,
    );
    final updatedTasks = _parser.parse(updated).tasks;
    final addedTask =
        updatedTasks[_checklistNewItemsAtTop ? 0 : updatedTasks.length - 1];
    _contentController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: addedTask.checkboxOffset + 3),
    );
    _contentFocus.requestFocus();
    if (_mode == _EditorMode.preview && mounted) setState(() {});
  }

  Future<void> _setMode(_EditorMode mode) async {
    if (_mode == mode) return;
    setState(() => _mode = mode);
    if (mode == _EditorMode.preview) await _loadKnowledgeIndex();
  }

  Future<void> _loadKnowledgeIndex() async {
    final request = ++_indexRequest;
    if (mounted) setState(() => _loadingIndex = true);
    try {
      await _repository.initialize();
      final notes = await _repository.getAllStoredNotes();
      notes.removeWhere((note) => note.trashedAt != null);
      final draft = _draftAsNote();
      if (draft != null) {
        notes.removeWhere((note) => note.uuid == draft.uuid);
        notes.add(draft);
      }
      final index = KnowledgeIndex.build(notes);
      if (mounted && request == _indexRequest) {
        setState(() => _knowledgeIndex = index);
      }
    } finally {
      if (mounted && request == _indexRequest) {
        setState(() => _loadingIndex = false);
      }
    }
  }

  Note? _draftAsNote() {
    final title = _titleController.text.trim();
    final content = _contentController.text;
    if (_persistedNote == null && title.isEmpty && content.trim().isEmpty) {
      return null;
    }
    final now = DateTime.now();
    return (_persistedNote ??
            Note(
              uuid: '__editor-draft__',
              title: title,
              content: content,
              createdAt: now,
              modifiedAt: now,
            ))
        .copyWith(
      title: title,
      content: content,
      formatVersion: 2,
      background: _selectedBackground,
      mediaAttachments:
          _mediaAttachments.map((attachment) => attachment.encode()).toList(),
      aliases: _aliases,
      tags: _tags,
      isChecklist: false,
      checklistItems: const [],
      checklistNewItemsAtTop: _checklistNewItemsAtTop,
      moveCheckedItemsToBottom: _moveCheckedItemsToBottom,
      isTemplate: _isTemplate,
    );
  }

  void _wrapSelection(String prefix, String suffix, String placeholder) {
    final selection = _contentController.selection;
    final start =
        selection.isValid ? selection.start : _contentController.text.length;
    final end = selection.isValid ? selection.end : start;
    final selected = start == end
        ? placeholder
        : _contentController.text.substring(start, end);
    final replacement = '$prefix$selected$suffix';
    final updated =
        _contentController.text.replaceRange(start, end, replacement);
    _contentController.value = TextEditingValue(
      text: updated,
      selection: TextSelection(
        baseOffset: start + prefix.length,
        extentOffset: start + prefix.length + selected.length,
      ),
    );
    _contentFocus.requestFocus();
  }

  Future<void> _attachImage() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: false,
        withData: true,
      );
      if (result == null || !mounted) return;
      final file = result.files.single;
      await _addImageAttachment(
        bytes: file.bytes,
        name: file.name,
        extension: file.extension,
      );
    } catch (error) {
      _showMediaError('Could not attach image: $error');
    }
  }

  Future<void> _takePhoto() async {
    try {
      final image = await NoteImageCapture.captureFromCamera();
      if (image == null || !mounted) return;
      await _addImageAttachment(
        bytes: image.bytes,
        name: image.name,
        extension: image.extension,
      );
    } catch (error) {
      _showMediaError('Could not capture photo: $error');
    }
  }

  Future<void> _addImageAttachment({
    required Uint8List? bytes,
    required String name,
    required String? extension,
  }) async {
    final validation = validateNoteImage(
      bytes: bytes,
      extension: extension,
      availableMediaBytes: _maximumMediaBytesPerNote - _currentMediaBytes,
    );
    if (!validation.isValid) {
      switch (validation.failure) {
        case NoteImageValidationFailure.empty:
          _showMediaError('Could not read the selected image');
          break;
        case NoteImageValidationFailure.tooLarge:
          _showMediaError('Images must be 12 MB or smaller');
          break;
        case NoteImageValidationFailure.unsupportedFormat:
          _showMediaError('Choose a PNG, JPEG, GIF, or WebP image');
          break;
        case NoteImageValidationFailure.noteMediaLimit:
          _showMediaError('A note can store up to 35 MB of media');
          break;
        case null:
          break;
      }
      return;
    }

    final imageBytes = bytes!;
    final recognizedText = await NoteImageOcr.recognize(imageBytes);
    if (!mounted) return;

    final attachment = NoteMediaAttachment(
      id: const Uuid().v4(),
      name: name,
      mimeType: validation.mimeType!,
      kind: 'image',
      createdAt: DateTime.now(),
      base64Data: base64Encode(imageBytes),
      recognizedText: recognizedText ?? '',
      ocrProcessed: recognizedText != null,
    );
    setState(() => _mediaAttachments.add(attachment));
    _insertAttachmentReference(attachment);
  }

  Future<void> _toggleVoiceRecording() async {
    if (_isRecordingVoice) {
      await _stopVoiceRecording();
      return;
    }
    if (!NoteVoiceService.isSupported ||
        _isClosing ||
        _isStartingVoiceRecording) {
      return;
    }

    setState(() => _isStartingVoiceRecording = true);
    try {
      await NoteVoiceService.startRecording();
      if (!mounted) {
        await NoteVoiceService.cancelRecording();
        return;
      }
      setState(() {
        _isStartingVoiceRecording = false;
        _isRecordingVoice = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _isStartingVoiceRecording = false);
      _showMediaError('Could not start voice recording: $error');
    }
  }

  Future<void> _stopVoiceRecording() async {
    if (!_isRecordingVoice) return;
    try {
      final recording = await NoteVoiceService.stopRecording();
      if (!mounted || recording == null || recording.bytes.isEmpty) return;
      if (!_hasMediaSpaceFor(recording.bytes.length)) {
        _showMediaError('This recording exceeds the note media limit');
        return;
      }

      final attachment = NoteMediaAttachment(
        id: const Uuid().v4(),
        name: 'Voice note',
        mimeType: recording.mimeType,
        kind: 'voice',
        createdAt: DateTime.now(),
        base64Data: base64Encode(recording.bytes),
      );
      setState(() => _mediaAttachments.add(attachment));
      _insertAttachmentReference(attachment);
    } catch (error) {
      if (mounted) _showMediaError('Could not save voice recording: $error');
    } finally {
      if (mounted) setState(() => _isRecordingVoice = false);
    }
  }

  Future<void> _cancelVoiceRecording() async {
    if (!_isRecordingVoice) return;
    try {
      await NoteVoiceService.cancelRecording();
    } catch (_) {
      // Recording is already stopping as the editor leaves the foreground.
    }
    if (mounted) setState(() => _isRecordingVoice = false);
  }

  Future<void> _stopVoicePlaybackSafely() async {
    try {
      await NoteVoiceService.stopPlayback();
    } catch (_) {
      // The audio platform may already have released its player.
    }
  }

  Future<void> _toggleVoicePlayback(NoteMediaAttachment attachment) async {
    if (!NoteVoiceService.isSupported) return;
    if (_playingVoiceAttachmentId == attachment.id) {
      await _stopVoicePlaybackSafely();
      if (mounted) setState(() => _playingVoiceAttachmentId = null);
      return;
    }

    setState(() => _playingVoiceAttachmentId = attachment.id);
    try {
      await NoteVoiceService.play(attachment.bytes, attachment.mimeType);
    } catch (error) {
      if (mounted) _showMediaError('Could not play voice note: $error');
    } finally {
      if (mounted && _playingVoiceAttachmentId == attachment.id) {
        setState(() => _playingVoiceAttachmentId = null);
      }
    }
  }

  String _attachmentReference(NoteMediaAttachment attachment) {
    final label = attachment.name.replaceAll(RegExp(r'[\[\]\r\n]'), ' ').trim();
    return '![$label](gitvault-attachment://${attachment.id})';
  }

  void _insertAttachmentReference(NoteMediaAttachment attachment) {
    final selection = _contentController.selection;
    final start =
        selection.isValid ? selection.start : _contentController.text.length;
    final end = selection.isValid ? selection.end : start;
    final text = _contentController.text;
    final prefix = start > 0 && text[start - 1] != '\n' ? '\n\n' : '';
    final suffix = end < text.length && text[end] != '\n' ? '\n\n' : '\n';
    final reference = '$prefix${_attachmentReference(attachment)}$suffix';
    final updated = text.replaceRange(start, end, reference);
    _contentController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + reference.length),
    );
    _contentFocus.requestFocus();
  }

  Future<void> _openDrawingOnImage() async {
    final images = _mediaAttachments
        .where(
          (attachment) =>
              attachment.kind == 'image' &&
              attachment.mimeType.startsWith('image/') &&
              !_isDrawingSource(attachment),
        )
        .toList();
    if (images.isEmpty) {
      await _openDrawingEditor();
      return;
    }
    final selectedId = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Draw on an image'),
        content: SizedBox(
          width: 420,
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final image in images)
                ListTile(
                  leading: const Icon(Icons.image_outlined),
                  title: Text(image.name),
                  onTap: () => Navigator.pop(dialogContext, image.id),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (selectedId == null || !mounted) return;
    final selected = images.where((item) => item.id == selectedId);
    if (selected.isNotEmpty) {
      await _openDrawingEditor(background: selected.first);
    }
  }

  Future<void> _editDrawing(NoteMediaAttachment attachment) async {
    final document = NoteDrawingDocument.tryDecode(attachment.drawingData);
    if (document == null) {
      _showMediaError('This older drawing cannot be edited');
      return;
    }

    final sourceId = document.backgroundAttachmentId;
    final background = sourceId == null ? null : _attachmentById(sourceId);
    if (sourceId != null && background == null) {
      _showMediaError('The source image for this drawing is unavailable');
      return;
    }
    await _openDrawingEditor(
      background: background,
      existingDrawing: attachment,
      initialDocument: document,
    );
  }

  Future<void> _openDrawingEditor({
    NoteMediaAttachment? background,
    NoteMediaAttachment? existingDrawing,
    NoteDrawingDocument? initialDocument,
  }) async {
    final result = await showDialog<_DrawingSaveResult>(
      context: context,
      builder: (_) => _NoteDrawingDialog(
        backgroundImage: background?.bytes,
        document: initialDocument,
      ),
    );
    if (result == null || !mounted) return;
    if (result.bytes.length > 12 * 1024 * 1024) {
      _showMediaError('The drawing is larger than 12 MB');
      return;
    }
    final replacedBytes =
        existingDrawing == null ? 0 : _attachmentByteLength(existingDrawing);
    if (!_hasMediaSpaceFor(
      result.bytes.length,
      replacingBytes: replacedBytes,
    )) {
      _showMediaError('A note can store up to 35 MB of media');
      return;
    }

    final recognizedText = await NoteImageOcr.recognize(result.bytes);
    if (!mounted) return;
    final drawingData = result.document
        .copyWith(
          backgroundAttachmentId: background?.id,
          clearBackgroundAttachmentId: background == null,
        )
        .encode();
    final attachment = NoteMediaAttachment(
      id: existingDrawing?.id ?? const Uuid().v4(),
      name: existingDrawing?.name ??
          (background == null ? 'Drawing.png' : 'Edited ${background.name}'),
      mimeType: 'image/png',
      kind: 'drawing',
      createdAt: existingDrawing?.createdAt ?? DateTime.now(),
      base64Data: base64Encode(result.bytes),
      recognizedText: recognizedText ?? '',
      ocrProcessed: recognizedText != null,
      drawingData: drawingData,
    );
    setState(() {
      if (existingDrawing != null) {
        final index = _mediaAttachments
            .indexWhere((item) => item.id == existingDrawing.id);
        if (index >= 0) {
          _mediaAttachments[index] = attachment;
        }
      } else {
        _mediaAttachments.add(attachment);
      }
    });

    final reference = _attachmentReference(attachment);
    if (existingDrawing != null) {
      _markChanged();
    } else if (background == null) {
      _insertAttachmentReference(attachment);
    } else {
      final content = _replaceAttachmentReference(
        _contentController.text,
        background.id,
        reference,
      );
      if (content != _contentController.text) {
        _contentController.text = content;
      } else {
        _insertAttachmentReference(attachment);
      }
    }
  }

  void _removeMediaAttachment(NoteMediaAttachment attachment) {
    if (_isDrawingSource(attachment)) {
      _showMediaError('Remove the drawing that uses this source image first');
      return;
    }
    if (_playingVoiceAttachmentId == attachment.id) {
      unawaited(_stopVoicePlaybackSafely());
      _playingVoiceAttachmentId = null;
    }
    final document = NoteDrawingDocument.tryDecode(attachment.drawingData);
    final sourceId = document?.backgroundAttachmentId;
    final source = sourceId == null ? null : _attachmentById(sourceId);
    final sourceStillUsed = sourceId != null &&
        _mediaAttachments.any((item) {
          if (item.id == attachment.id) return false;
          return NoteDrawingDocument.tryDecode(item.drawingData)
                  ?.backgroundAttachmentId ==
              sourceId;
        });
    setState(() {
      _mediaAttachments.removeWhere((item) => item.id == attachment.id);
    });
    final oldContent = _contentController.text;
    final replacement =
        source != null && !sourceStillUsed ? _attachmentReference(source) : '';
    final content =
        _replaceAttachmentReference(oldContent, attachment.id, replacement);
    if (content != oldContent) {
      _contentController.text = content;
    } else {
      _markChanged();
    }
  }

  Iterable<NoteMediaAttachment> get _visibleMediaAttachments =>
      _mediaAttachments.where((attachment) => !_isDrawingSource(attachment));

  bool _isDrawingSource(NoteMediaAttachment attachment) =>
      _mediaAttachments.any(
        (candidate) =>
            NoteDrawingDocument.tryDecode(candidate.drawingData)
                ?.backgroundAttachmentId ==
            attachment.id,
      );

  NoteMediaAttachment? _attachmentById(String id) {
    for (final attachment in _mediaAttachments) {
      if (attachment.id == id) return attachment;
    }
    return null;
  }

  int _attachmentByteLength(NoteMediaAttachment attachment) =>
      attachment.base64Data.length * 3 ~/ 4;

  String _replaceAttachmentReference(
    String content,
    String id,
    String replacement,
  ) {
    final pattern = RegExp(
      r'!\[[^\]]*\]\(gitvault-attachment://' + RegExp.escape(id) + r'\)',
    );
    return content.replaceAll(pattern, replacement);
  }

  void _showMediaError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  bool _hasMediaSpaceFor(int nextBytes, {int replacingBytes = 0}) {
    return _currentMediaBytes - replacingBytes + nextBytes <=
        _maximumMediaBytesPerNote;
  }

  int get _currentMediaBytes => _mediaAttachments.fold<int>(
        0,
        (total, attachment) => total + (attachment.base64Data.length * 3 ~/ 4),
      );

  void _prefixSelectedLines(String prefix) {
    final text = _contentController.text;
    final selection = _contentController.selection;
    final selectionStart = selection.isValid ? selection.start : text.length;
    final selectionEnd = selection.isValid ? selection.end : selectionStart;
    final lineStart = selectionStart == 0
        ? 0
        : text.lastIndexOf('\n', selectionStart - 1) + 1;
    final nextNewline = text.indexOf('\n', selectionEnd);
    final lineEnd = nextNewline < 0 ? text.length : nextNewline;
    final lines = text.substring(lineStart, lineEnd).split('\n');
    final replacement = lines.map((line) => '$prefix$line').join('\n');
    final updated = text.replaceRange(lineStart, lineEnd, replacement);
    _contentController.value = TextEditingValue(
      text: updated,
      selection: TextSelection(
        baseOffset: selectionStart + prefix.length,
        extentOffset: selectionEnd + prefix.length * lines.length,
      ),
    );
    _contentFocus.requestFocus();
  }

  Future<void> _insertWikiLink() async {
    await _repository.initialize();
    final notes = (await _repository.getAllStoredNotes())
        .where(
          (note) =>
              !note.isTemplate &&
              note.trashedAt == null &&
              note.uuid != _persistedNote?.uuid,
        )
        .toList()
      ..sort((left, right) => left.title.compareTo(right.title));
    if (!mounted) return;
    final controller = TextEditingController();
    final selected = await _showDialogAndWait<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final query = controller.text.trim().toLowerCase();
          final matches = notes
              .where((note) {
                return query.isEmpty ||
                    note.title.toLowerCase().contains(query) ||
                    note.aliases
                        .any((alias) => alias.toLowerCase().contains(query));
              })
              .take(8)
              .toList();
          return AlertDialog(
            title: const Text('Insert note link'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: controller,
                    autofocus: true,
                    decoration: const InputDecoration(
                      labelText: 'Note title or alias',
                      prefixIcon: Icon(Icons.search),
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (_) => setDialogState(() {}),
                    onSubmitted: (value) {
                      if (value.trim().isNotEmpty) {
                        Navigator.pop(dialogContext, value.trim());
                      }
                    },
                  ),
                  if (matches.isNotEmpty)
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 260),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: matches.length,
                        itemBuilder: (context, index) {
                          final note = matches[index];
                          return ListTile(
                            dense: true,
                            leading: const Icon(Icons.description_outlined),
                            title: Text(note.title),
                            subtitle: note.aliases.isEmpty
                                ? null
                                : Text(note.aliases.join(', ')),
                            onTap: () =>
                                Navigator.pop(dialogContext, note.title),
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: controller.text.trim().isEmpty
                    ? null
                    : () =>
                        Navigator.pop(dialogContext, controller.text.trim()),
                child: const Text('Insert'),
              ),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (selected == null || !mounted) return;
    _insertAtSelection('[[$selected]]');
  }

  Future<void> _insertBlockAnchor() async {
    final controller = TextEditingController(
      text: const Uuid().v4().replaceAll('-', '').substring(0, 12),
    );
    final id = await _showDialogAndWait<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Add block anchor'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            prefixText: '^',
            labelText: 'Block ID',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,99}$').hasMatch(value)) {
                Navigator.pop(dialogContext, value);
              }
            },
            child: const Text('Add'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (id == null || !mounted) return;
    final selection = _contentController.selection;
    final cursor =
        selection.isValid ? selection.end : _contentController.text.length;
    final lineEnd = _contentController.text.indexOf('\n', cursor);
    final offset = lineEnd < 0 ? _contentController.text.length : lineEnd;
    final prefix =
        offset > 0 && _contentController.text[offset - 1].trim().isEmpty
            ? ''
            : ' ';
    final updated = _contentController.text.replaceRange(
      offset,
      offset,
      '$prefix^$id',
    );
    _contentController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(
        offset: offset + prefix.length + id.length + 1,
      ),
    );
    _contentFocus.requestFocus();
  }

  void _insertAtSelection(String value) {
    final selection = _contentController.selection;
    final start =
        selection.isValid ? selection.start : _contentController.text.length;
    final end = selection.isValid ? selection.end : start;
    final updated = _contentController.text.replaceRange(start, end, value);
    _contentController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + value.length),
    );
    _contentFocus.requestFocus();
  }

  Future<void> _openWikiLink(String target, String? heading) async {
    await _loadKnowledgeIndex();
    final resolution = _knowledgeIndex?.resolveLink(target);
    if (!mounted || resolution == null) return;
    if (resolution.status == LinkResolutionStatus.resolved) {
      await _openLinkedNote(resolution.note!, heading: heading);
      return;
    }
    if (resolution.status == LinkResolutionStatus.ambiguous) {
      final selected = await showModalBottomSheet<Note>(
        context: context,
        showDragHandle: true,
        builder: (sheetContext) => SafeArea(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final note in resolution.matches)
                ListTile(
                  leading: const Icon(Icons.description_outlined),
                  title: Text(note.title),
                  subtitle: Text(note.uuid),
                  onTap: () => Navigator.pop(sheetContext, note),
                ),
            ],
          ),
        ),
      );
      if (selected != null && mounted) {
        await _openLinkedNote(selected, heading: heading);
      }
      return;
    }

    final create = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Create linked note?'),
        content: Text('No note matches "$target".'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Create'),
          ),
        ],
      ),
    );
    if (create != true || !mounted) return;
    await _repository.initialize();
    final initialContent = heading == null || heading.trim().isEmpty
        ? '# $target\n'
        : '# $target\n\n## ${heading.trim()}\n';
    final note = await _repository.createNote(
      title: target.substring(0, target.length.clamp(0, 500)),
      content: initialContent,
      formatVersion: 2,
    );
    _invalidateNoteProviders();
    ForegroundSyncService.scheduleSync(
      reason: 'linked note created',
      debounce: const Duration(seconds: 2),
    );
    if (mounted) await _openLinkedNote(note, heading: heading);
  }

  Future<void> _openBlockReference(String id) async {
    await _loadKnowledgeIndex();
    final matches = _knowledgeIndex?.resolveBlock(id) ?? const [];
    if (!mounted) return;
    if (matches.length == 1) {
      await _openLinkedNote(
        matches.single.note,
        contentOffset: matches.single.block.startOffset,
      );
      return;
    }
    final message = matches.isEmpty
        ? 'No block uses ^$id'
        : 'More than one block uses ^$id';
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _openExternalLink(String href) async {
    final uri = Uri.tryParse(href);
    if (uri == null ||
        !const {'http', 'https', 'mailto'}.contains(uri.scheme)) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Unsupported link')),
        );
      }
      return;
    }
    final launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!launched && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Could not open link')),
      );
    }
  }

  Future<void> _openLinkedNote(
    Note note, {
    String? heading,
    int? contentOffset,
  }) async {
    if (note.uuid == _persistedNote?.uuid) {
      if (heading == null && contentOffset == null) {
        await _showOutline();
      } else {
        _jumpToContentTarget(
          heading: heading,
          contentOffset: contentOffset,
        );
      }
      return;
    }
    final saved = await _queueLatestSave(showError: true);
    if (!saved || !mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => NoteEditorDialog(
          note: note,
          initialHeading: heading,
          initialContentOffset: contentOffset,
        ),
      ),
    );
    _invalidateNoteProviders();
    await _loadKnowledgeIndex();
  }

  void _jumpToContentTarget({String? heading, int? contentOffset}) {
    var offset = contentOffset;
    if (heading != null && heading.trim().isNotEmpty) {
      final value = heading.trim().replaceFirst(RegExp(r'^#'), '');
      final anchor = KnowledgeNoteParser.slugifyHeading(value);
      final matches = _parser.parse(_contentController.text).headings.where(
            (candidate) =>
                candidate.anchor.toLowerCase() == anchor ||
                candidate.title.toLowerCase() == value.toLowerCase(),
          );
      if (matches.isNotEmpty) offset = matches.first.headingStart;
    }
    if (offset == null) return;
    final bounded = offset.clamp(0, _contentController.text.length);
    if (_mode != _EditorMode.edit) setState(() => _mode = _EditorMode.edit);
    _contentController.selection = TextSelection.collapsed(offset: bounded);
    _contentFocus.requestFocus();
  }

  Future<void> _showOutline() async {
    final headings = _parser.parse(_contentController.text).headings;
    if (!mounted) return;
    if (headings.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This note has no Markdown headings')),
      );
      return;
    }
    final selected = await showModalBottomSheet<NoteHeading>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: headings.length,
          itemBuilder: (context, index) {
            final heading = headings[index];
            return ListTile(
              contentPadding: EdgeInsets.only(
                left: 16.0 + (heading.level - 1) * 16,
                right: 16,
              ),
              leading: Text('H${heading.level}'),
              title: Text(heading.title),
              subtitle: Text('#${heading.anchor}'),
              onTap: () => Navigator.pop(sheetContext, heading),
            );
          },
        ),
      ),
    );
    if (selected == null || !mounted) return;
    setState(() => _mode = _EditorMode.edit);
    _contentController.selection = TextSelection.collapsed(
      offset: selected.headingStart,
    );
    _contentFocus.requestFocus();
  }

  Future<void> _showBacklinks() async {
    final note = _persistedNote;
    if (note == null) return;
    await _loadKnowledgeIndex();
    final backlinks = _knowledgeIndex?.backlinksFor(note.uuid) ?? const [];
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.7,
          ),
          child: backlinks.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(32),
                  child: Text('No backlinks or mentions'),
                )
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: backlinks.length,
                  itemBuilder: (context, index) {
                    final backlink = backlinks[index];
                    return ListTile(
                      leading: Icon(
                        backlink.isUnlinkedMention
                            ? Icons.format_quote
                            : Icons.link,
                      ),
                      title: Text(backlink.source.title),
                      subtitle: Text(
                        backlink.isUnlinkedMention
                            ? 'Unlinked mention: ${backlink.label}'
                            : backlink.heading == null
                                ? 'Links to this note'
                                : 'Links to #${backlink.heading}',
                      ),
                      onTap: () {
                        Navigator.pop(sheetContext);
                        unawaited(_openLinkedNote(backlink.source));
                      },
                    );
                  },
                ),
        ),
      ),
    );
  }

  Future<void> _handleEditorAction(_EditorAction action) async {
    switch (action) {
      case _EditorAction.aliases:
        await _editAliases();
      case _EditorAction.convertToChecklist:
        _convertToChecklist();
      case _EditorAction.checklistSettings:
        await _showChecklistSettings();
      case _EditorAction.saveAsTemplate:
        await _saveAsTemplate();
      case _EditorAction.exportMarkdown:
        await _exportMarkdown();
      case _EditorAction.copyToGoogleDocs:
        await _copyToGoogleWorkspace(slides: false);
      case _EditorAction.copyToGoogleSlides:
        await _copyToGoogleWorkspace(slides: true);
      case _EditorAction.addToHomeScreen:
        await _addNoteToHomeScreen();
      case _EditorAction.textHistory:
        await _showTextHistory();
      case _EditorAction.clearReminder:
        _removeReminder();
      case _EditorAction.archive:
        await _archiveNote();
      case _EditorAction.delete:
        await _deleteNote();
    }
  }

  void _convertToChecklist() {
    final source = _contentController.text;
    if (_parser.parse(source).tasks.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This note already has checklist items')),
      );
      return;
    }
    final items = source
        .split('\n')
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .map(
          (line) => line.replaceFirst(RegExp(r'^(?:[-*+]\s+|\d+[.)]\s+)'), ''),
        )
        .toList();
    if (items.isEmpty) {
      _addChecklistItem();
      return;
    }
    _replaceContent(items.map((item) => '- [ ] $item').join('\n'));
  }

  Future<void> _showChecklistSettings() async {
    await _showDialogAndWait<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Checklist settings'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('New items at top'),
                value: _checklistNewItemsAtTop,
                onChanged: (value) {
                  setDialogState(() => _checklistNewItemsAtTop = value);
                  _markChanged();
                },
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Move checked items to bottom'),
                value: _moveCheckedItemsToBottom,
                onChanged: (value) {
                  setDialogState(() => _moveCheckedItemsToBottom = value);
                  _markChanged();
                },
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Done'),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _editAliases() async {
    final working = List<String>.from(_aliases);
    final controller = TextEditingController();
    final result = await _showDialogAndWait<List<String>>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          void addAlias() {
            final value = controller.text.trim();
            if (value.isEmpty ||
                working.any(
                  (alias) => alias.toLowerCase() == value.toLowerCase(),
                )) {
              return;
            }
            setDialogState(() {
              working.add(value);
              controller.clear();
            });
          }

          return AlertDialog(
            title: const Text('Note aliases'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: controller,
                    decoration: const InputDecoration(
                      labelText: 'Alias',
                      prefixIcon: Icon(Icons.alternate_email),
                      border: OutlineInputBorder(),
                    ),
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => addAlias(),
                  ),
                  if (working.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: [
                          for (final alias in working)
                            InputChip(
                              label: Text(alias),
                              onDeleted: () =>
                                  setDialogState(() => working.remove(alias)),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('Cancel'),
              ),
              TextButton(onPressed: addAlias, child: const Text('Add')),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, working),
                child: const Text('Done'),
              ),
            ],
          );
        },
      ),
    );
    controller.dispose();
    if (result == null || !mounted) return;
    setState(() => _aliases = result);
    _markChanged();
  }

  Future<void> _addTag() async {
    final controller = TextEditingController();
    String? error;
    final tag = await _showDialogAndWait<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Add tag'),
          content: TextField(
            controller: controller,
            autofocus: true,
            decoration: InputDecoration(
              labelText: 'Tag name',
              prefixIcon: const Icon(Icons.tag),
              border: const OutlineInputBorder(),
              errorText: error,
            ),
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (error != null) setDialogState(() => error = null);
            },
            onSubmitted: (value) {
              final normalized = value.trim().replaceFirst(RegExp(r'^#'), '');
              if (normalized.isEmpty || normalized.length > 80) {
                setDialogState(
                  () => error = 'Enter a tag of up to 80 characters',
                );
              } else {
                Navigator.pop(dialogContext, normalized);
              }
            },
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final value =
                    controller.text.trim().replaceFirst(RegExp(r'^#'), '');
                if (value.isEmpty || value.length > 80) {
                  setDialogState(
                    () => error = 'Enter a tag of up to 80 characters',
                  );
                } else {
                  Navigator.pop(dialogContext, value);
                }
              },
              child: const Text('Add'),
            ),
          ],
        ),
      ),
    );
    controller.dispose();
    if (tag == null ||
        _tags.any((existing) => existing.toLowerCase() == tag.toLowerCase()) ||
        !mounted) {
      return;
    }
    try {
      await _repository.initialize();
      final labels = await _repository.getLabels();
      if (!labels.any((label) => label.toLowerCase() == tag.toLowerCase())) {
        await _repository.createLabel(tag);
        ForegroundSyncService.scheduleSync(
          reason: 'note label created',
          debounce: const Duration(seconds: 2),
        );
        ref.invalidate(noteLabelsProvider);
      }
    } on StateError catch (error) {
      if (error.message == 'label_limit_reached') {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('You can create up to 50 labels')),
        );
        return;
      }
      if (error.message != 'label_already_exists') rethrow;
    }
    setState(() => _tags.add(tag));
    _markChanged();
  }

  Future<void> _saveAsTemplate() async {
    final saved = await _queueLatestSave(showError: true);
    if (!saved || !mounted) return;
    final controller = TextEditingController(
      text: _titleController.text.trim().isEmpty
          ? 'New template'
          : '${_titleController.text.trim()} template',
    );
    final name = await _showDialogAndWait<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Save as template'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Template name',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () {
              final value = controller.text.trim();
              if (value.isNotEmpty) Navigator.pop(dialogContext, value);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || !mounted) return;
    await _repository.createNote(
      title: name,
      content: _contentController.text,
      formatVersion: 2,
      color: _selectedColor,
      background: _selectedBackground,
      mediaAttachments:
          _mediaAttachments.map((attachment) => attachment.encode()).toList(),
      tags: _tags,
      aliases: _aliases,
      isTemplate: true,
    );
    ref.invalidate(noteTemplatesProvider);
    ForegroundSyncService.scheduleSync(
      reason: 'note template created',
      debounce: const Duration(seconds: 2),
    );
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Template "$name" saved')),
      );
    }
  }

  Future<void> _exportMarkdown() async {
    final saved = await _queueLatestSave(showError: true);
    final note = _persistedNote;
    if (!saved || note == null) return;
    final safeTitle = (note.title.trim().isEmpty ? 'untitled' : note.title)
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    try {
      final exported = await const NoteFileService().saveMarkdown(
        suggestedName: '${safeTitle.isEmpty ? 'note' : safeTitle}.md',
        bytes: const NoteTransferCodec().encodeBytes(note),
      );
      if (exported && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Markdown exported')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not export Markdown: $error')),
        );
      }
    }
  }

  Future<void> _copyToGoogleWorkspace({required bool slides}) async {
    final title = _titleController.text.trim();
    var body = _contentController.text;
    for (final attachment in _mediaAttachments) {
      body = _replaceAttachmentReference(
        body,
        attachment.id,
        '[${switch (attachment.kind) {
          'drawing' => 'Drawing',
          'voice' => 'Voice note',
          _ => 'Image',
        }}: ${attachment.name}]',
      );
    }
    final content = [
      if (title.isNotEmpty) title,
      if (body.trim().isNotEmpty) body.trim(),
    ].join('\n\n');
    try {
      await Clipboard.setData(ClipboardData(text: content));
      if (!mounted) return;
      final destination = slides ? 'Google Slides' : 'Google Docs';
      final returnToWorkspace =
          NoteCaptureBridge.notifyWorkspaceContentCopied();
      if (returnToWorkspace) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Note copied. Return to $destination and paste it.'),
          ),
        );
        return;
      }
      final uri = Uri.https(
        'docs.google.com',
        slides ? '/presentation/u/0/create' : '/document/u/0/create',
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Note copied. Open $destination and paste it.'),
          action: SnackBarAction(
            label: 'Open $destination',
            onPressed: () => unawaited(
              launchUrl(uri, mode: LaunchMode.externalApplication),
            ),
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not copy note: $error')),
        );
      }
    }
  }

  Future<void> _addNoteToHomeScreen() async {
    final saved = await _queueLatestSave(showError: true);
    final note = _persistedNote;
    if (!saved || note == null || !mounted) return;
    try {
      final requested = await NoteWidgetBridge.pinSingleNote(note);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            requested
                ? 'Confirm adding this note to your home screen'
                : 'Could not add the note widget on this launcher',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is PlatformException &&
                      error.code == 'pin_widget_unsupported'
                  ? 'Note widgets require Android 8.0 or later.'
                  : 'Could not add note widget: $error',
            ),
          ),
        );
      }
    }
  }

  Future<void> _showTextHistory() async {
    final saved = await _queueLatestSave(showError: true);
    final note = _persistedNote;
    if (!saved || note == null || !mounted) return;
    final revisions = note.textRevisions.reversed.toList();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final size = MediaQuery.sizeOf(dialogContext);
        final contentWidth = (size.width - 80).clamp(240.0, 560.0).toDouble();
        final contentHeight =
            (size.height - 240).clamp(180.0, 480.0).toDouble();
        return AlertDialog(
          title: const Text('Text version history'),
          content: SizedBox(
            width: contentWidth,
            height: revisions.isEmpty ? null : contentHeight,
            child: revisions.isEmpty
                ? const Text(
                    'Previous text versions will appear here after edits.',
                  )
                : ListView.builder(
                    itemCount: revisions.length,
                    itemBuilder: (context, index) {
                      final revision = revisions[index];
                      final version = revisions.length - index;
                      return ListTile(
                        leading: const Icon(Icons.history),
                        title: Text('Version $version'),
                        subtitle: Text(revision.savedAt.toLocal().toString()),
                        onTap: () => showDialog<void>(
                          context: context,
                          builder: (revisionContext) => AlertDialog(
                            title: Text('Version $version'),
                            content: ConstrainedBox(
                              constraints: const BoxConstraints(
                                maxWidth: 560,
                                maxHeight: 480,
                              ),
                              child: SingleChildScrollView(
                                child: SelectableText(revision.content),
                              ),
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(revisionContext),
                                child: const Text('Close'),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton.icon(
              onPressed: () => _downloadTextHistory(note),
              icon: const Icon(Icons.download_outlined),
              label: const Text('Download history'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _downloadTextHistory(Note note) async {
    final revisions = note.textRevisions;
    final title = note.title.trim().isEmpty ? 'Untitled' : note.title.trim();
    final output = StringBuffer('# Text version history: $title\n\n');
    for (var index = 0; index < revisions.length; index++) {
      final revision = revisions[index];
      output
        ..writeln('## Version ${index + 1}')
        ..writeln(revision.savedAt.toLocal().toIso8601String())
        ..writeln()
        ..writeln(revision.content)
        ..writeln()
        ..writeln('---')
        ..writeln();
    }
    output
      ..writeln('## Current version')
      ..writeln(note.modifiedAt.toLocal().toIso8601String())
      ..writeln()
      ..writeln(note.markdownContent);

    final safeTitle = title
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]+'), '-')
        .replaceAll(RegExp(r'-+'), '-')
        .replaceAll(RegExp(r'^-|-$'), '');
    try {
      final exported = await const NoteFileService().saveMarkdown(
        suggestedName: '${safeTitle.isEmpty ? 'note' : safeTitle}-history.md',
        bytes: Uint8List.fromList(utf8.encode(output.toString())),
      );
      if (exported && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Text history downloaded')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not download text history: $error')),
        );
      }
    }
  }

  Future<void> _showReminderPicker() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final savedReminder = _reminderAt?.toLocal();
    final initialDate = savedReminder == null || savedReminder.isBefore(today)
        ? today
        : savedReminder;
    final date = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: today,
      lastDate: DateTime(now.year + 10, now.month, now.day),
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: savedReminder == null
          ? TimeOfDay.fromDateTime(now.add(const Duration(hours: 1)))
          : TimeOfDay.fromDateTime(savedReminder),
    );
    if (time == null || !mounted) return;

    final recurrence = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Repeat reminder'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final option in const [
              ('none', 'Does not repeat'),
              ('daily', 'Daily'),
              ('weekly', 'Weekly'),
              ('monthly', 'Monthly'),
            ])
              ListTile(
                title: Text(option.$2),
                trailing: option.$1 == _reminderRecurrence
                    ? const Icon(Icons.check)
                    : null,
                onTap: () => Navigator.pop(dialogContext, option.$1),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (recurrence == null || !mounted) return;

    final reminderAt = DateTime(
      date.year,
      date.month,
      date.day,
      time.hour,
      time.minute,
    );
    if (reminderAt.isBefore(DateTime.now())) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Choose a future reminder time')),
      );
      return;
    }

    if (NoteReminderService.instance.isSupportedOnCurrentPlatform) {
      try {
        final granted = await NoteReminderService.instance.requestPermission();
        if (!granted && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Reminder saved, but notification permission is turned off.',
              ),
            ),
          );
        }
      } catch (error) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Could not request notifications: $error')),
          );
        }
      }
    } else if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Reminder saved. Scheduled notifications are currently available on Android.',
          ),
        ),
      );
    }

    setState(() {
      _reminderAt = reminderAt;
      _reminderRecurrence = recurrence;
    });
    _markChanged();
  }

  void _removeReminder() {
    setState(() {
      _reminderAt = null;
      _reminderRecurrence = 'none';
    });
    _markChanged();
  }

  void _showColorPicker() {
    final brightness = Theme.of(context).brightness;
    final picker = Wrap(
      spacing: 12,
      runSpacing: 12,
      children: NoteColor.values.map((color) {
        final selected = color == _selectedColor;
        return Tooltip(
          message: _colorName(color),
          child: InkResponse(
            radius: 30,
            onTap: () {
              setState(() => _selectedColor = color);
              _markChanged();
              Navigator.pop(context);
            },
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: color.getColorForBrightness(brightness),
                border: Border.all(
                  color: selected
                      ? Theme.of(context).colorScheme.primary
                      : NoteColorPalette.getBorderColor(
                          color.colorIndex,
                          brightness,
                        ),
                  width: selected ? 3 : 1,
                ),
              ),
              child: selected ? const Icon(Icons.check) : null,
            ),
          ),
        );
      }).toList(),
    );
    if (MediaQuery.sizeOf(context).width >= 720) {
      showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Choose color'),
          content: SizedBox(width: 360, child: picker),
        ),
      );
    } else {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (_) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
            child: picker,
          ),
        ),
      );
    }
  }

  void _showBackgroundPicker() {
    final theme = Theme.of(context);
    final choices = Wrap(
      spacing: 10,
      runSpacing: 10,
      children: NoteBackground.values.map((background) {
        final selected = background == _selectedBackground;
        return Semantics(
          button: true,
          label: '${_backgroundName(background)} background',
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () {
              setState(() => _selectedBackground = background);
              _markChanged();
              Navigator.pop(context);
            },
            child: Container(
              width: 76,
              height: 72,
              decoration: BoxDecoration(
                color: theme.colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: selected
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outlineVariant,
                  width: selected ? 2 : 1,
                ),
              ),
              child: NotePatternSurface(
                pattern: background.name,
                patternColor: theme.colorScheme.onSurface.withValues(
                  alpha: 0.2,
                ),
                child: Center(
                  child: Icon(
                    selected ? Icons.check_circle : Icons.notes_outlined,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          ),
        );
      }).toList(),
    );
    if (MediaQuery.sizeOf(context).width >= 720) {
      showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: const Text('Choose background'),
          content: SizedBox(width: 360, child: choices),
        ),
      );
    } else {
      showModalBottomSheet<void>(
        context: context,
        showDragHandle: true,
        builder: (_) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
            child: choices,
          ),
        ),
      );
    }
  }

  String _backgroundName(NoteBackground background) {
    final name = background.name;
    return '${name[0].toUpperCase()}${name.substring(1)}';
  }

  String _colorName(NoteColor color) {
    final name = color.name.replaceAllMapped(
      RegExp(r'[A-Z]'),
      (match) => ' ${match.group(0)!.toLowerCase()}',
    );
    return '${name[0].toUpperCase()}${name.substring(1)}';
  }

  Widget _buildSaveStatus(Color textColor) {
    final style = TextButton.styleFrom(
      foregroundColor: textColor,
      disabledForegroundColor: textColor.withValues(alpha: 0.7),
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
    );
    if (_pendingSaveCount > 0) {
      return TextButton.icon(
        onPressed: null,
        style: style,
        icon: SizedBox(
          width: 14,
          height: 14,
          child: CircularProgressIndicator(strokeWidth: 2, color: textColor),
        ),
        label: const Text('Saving…'),
      );
    }
    if (_lastSaveError != null) {
      return TextButton.icon(
        onPressed: _isClosing ? null : _manualSave,
        style: style,
        icon: const Icon(Icons.error_outline, size: 18),
        label: const Text('Save failed · Retry'),
      );
    }
    if (_hasChanges) {
      return TextButton.icon(
        onPressed: _isClosing ? null : _manualSave,
        style: style,
        icon: const Icon(Icons.save_outlined, size: 18),
        label: Text(
          _persistedNote == null
              ? 'Not saved yet · Save now'
              : 'Unsaved changes · Save now',
        ),
      );
    }
    return TextButton.icon(
      onPressed: null,
      style: style,
      icon: Icon(
        _persistedNote == null ? Icons.edit_note : Icons.check_circle_outline,
        size: 18,
      ),
      label: Text(_persistedNote == null ? 'Not saved yet' : 'Saved'),
    );
  }

  Future<void> _manualSave() async {
    if (_isClosing || _pendingSaveCount > 0) return;
    await _queueLatestSave(showError: true);
  }

  Future<void> _deleteNote() async {
    final note = _persistedNote;
    if (note == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_isTemplate ? 'Delete template?' : 'Delete note?'),
        content: Text(
          _isTemplate
              ? 'This cannot be undone.'
              : 'This note will stay in Trash for 7 days and can be restored.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(_isTemplate ? 'Delete' : 'Move to Trash'),
          ),
        ],
      ),
    );
    if (confirmed != true || _isClosing) return;
    setState(() => _isClosing = true);
    _autoSaveTimer?.cancel();
    _discardPendingChanges = true;
    _hasChanges = false;
    try {
      await _saveQueue;
      await _repository.initialize();
      // An already queued save may have advanced our own version while the
      // confirmation was open. Compare against that version after it settles.
      final current = _persistedNote!;
      if (_isTemplate) {
        final deleted = await _repository.deleteNoteIfUnchanged(
          current.uuid,
          expectedModifiedAt: current.modifiedAt,
        );
        if (!deleted) {
          throw StateError(
            'This note changed elsewhere. Reopen the latest note before deleting.',
          );
        }
      } else {
        final trashed = await _repository.updateNoteIfUnchanged(
          current.copyWith(trashedAt: DateTime.now().toUtc()),
          expectedModifiedAt: current.modifiedAt,
        );
        if (trashed == null) {
          throw StateError(
            'This note changed elsewhere. Reopen the latest note before deleting.',
          );
        }
        try {
          await NoteWidgetBridge.updateNote(trashed, available: false);
        } catch (error) {
          debugPrint(
            '[NotesWidget] Could not remove trashed note widget: $error',
          );
        }
      }
      ForegroundSyncService.scheduleSync(
        reason: _isTemplate ? 'note template deleted' : 'note moved to trash',
        debounce: const Duration(seconds: 1),
      );
      _invalidateNoteProviders();
      await _closeEditor();
    } catch (error) {
      _discardPendingChanges = false;
      _hasChanges = _changeRevision > _savedRevision;
      if (mounted) setState(() => _isClosing = false);
      _showSaveError(error);
    }
  }

  Future<void> _archiveNote() async {
    if (_persistedNote == null || _isClosing || _isTemplate) return;
    setState(() => _isClosing = true);
    final saved = await _queueLatestSave(showError: true);
    if (!saved) {
      if (mounted) setState(() => _isClosing = false);
      return;
    }
    try {
      final current = _persistedNote!;
      final archived = await _repository.updateNoteIfUnchanged(
        current.copyWith(isArchived: true),
        expectedModifiedAt: current.modifiedAt,
      );
      if (archived == null) {
        throw StateError(
          'This note changed elsewhere. Your draft is still in the editor. '
          'Reopen the latest note before archiving.',
        );
      }
      _persistedNote = archived;
      ForegroundSyncService.scheduleSync(
        reason: 'note archived',
        debounce: const Duration(seconds: 1),
      );
      _hasChanges = false;
      _discardPendingChanges = true;
      _invalidateNoteProviders();
      await _closeEditor();
    } catch (error) {
      if (mounted) setState(() => _isClosing = false);
      _showSaveError(error);
    }
  }

  Future<void> _handleBack() async {
    if (_isClosing) return;
    setState(() => _isClosing = true);
    final saved = await _queueLatestSave(showError: true);
    if (!saved) {
      if (mounted) setState(() => _isClosing = false);
      return;
    }
    _discardPendingChanges = true;
    _invalidateNoteProviders();
    await _closeEditor();
  }

  Future<void> _closeEditor() async {
    if (!mounted) return;
    setState(() => _canPop = true);
    await WidgetsBinding.instance.endOfFrame;
    if (mounted) Navigator.pop(context);
  }

  _NoteDraft _buildDraft() => _NoteDraft(
        title: _titleController.text.trim(),
        content: _contentController.text,
        color: _selectedColor,
        background: _selectedBackground,
        isPinned: _isPinned,
        tags: List<String>.from(_tags),
        aliases: List<String>.from(_aliases),
        checklistNewItemsAtTop: _checklistNewItemsAtTop,
        moveCheckedItemsToBottom: _moveCheckedItemsToBottom,
        journalDate: _journalDate,
        reminderAt: _reminderAt,
        reminderRecurrence: _reminderRecurrence,
        mediaAttachments:
            _mediaAttachments.map((attachment) => attachment.encode()).toList(),
        isTemplate: _isTemplate,
      );

  Future<bool> _queueLatestSave({
    required bool showError,
    bool updateUi = true,
  }) async {
    _autoSaveTimer?.cancel();
    if (!_hasChanges) {
      await _saveQueue;
      return _lastSaveError == null;
    }
    final draft = _buildDraft();
    final revision = _changeRevision;
    if (_persistedNote == null &&
        draft.title.isEmpty &&
        draft.content.trim().isEmpty &&
        draft.reminderAt == null &&
        draft.mediaAttachments.isEmpty) {
      _savedRevision = revision;
      _hasChanges = false;
      if (updateUi) _notifySaveStatus();
      return true;
    }

    _pendingSaveCount++;
    if (updateUi) _notifySaveStatus();
    var createdNote = false;
    final operation = _saveQueue.then((_) async {
      await _repository.initialize();
      final current = _persistedNote;
      if (current == null) {
        _persistedNote = await _repository.createNote(
          title: draft.title,
          content: draft.content,
          formatVersion: 2,
          color: draft.color,
          background: draft.background,
          isPinned: draft.isPinned,
          tags: draft.tags,
          aliases: draft.aliases,
          checklistNewItemsAtTop: draft.checklistNewItemsAtTop,
          moveCheckedItemsToBottom: draft.moveCheckedItemsToBottom,
          journalDate: draft.journalDate,
          reminderAt: draft.reminderAt,
          reminderRecurrence: draft.reminderRecurrence,
          mediaAttachments: draft.mediaAttachments,
          isTemplate: draft.isTemplate,
        );
        createdNote = true;
      } else {
        final updated = await _repository.updateNoteIfUnchanged(
          current.copyWith(
            title: draft.title,
            content: draft.content,
            formatVersion: 2,
            color: draft.color,
            background: draft.background,
            isPinned: draft.isPinned,
            tags: draft.tags,
            aliases: draft.aliases,
            checklistNewItemsAtTop: draft.checklistNewItemsAtTop,
            moveCheckedItemsToBottom: draft.moveCheckedItemsToBottom,
            isChecklist: false,
            checklistItems: const [],
            journalDate: draft.journalDate,
            reminderAt: draft.reminderAt,
            reminderRecurrence: draft.reminderRecurrence,
            mediaAttachments: draft.mediaAttachments,
            isTemplate: draft.isTemplate,
          ),
          expectedModifiedAt: current.modifiedAt,
        );
        if (updated == null) {
          throw StateError(
            'This note changed elsewhere. Your draft is still in the editor. '
            'Copy your changes before reopening the latest note.',
          );
        }
        _persistedNote = updated;
      }
    });
    _saveQueue = operation.catchError((_) {});
    try {
      await operation;
      final savedNote = _persistedNote;
      if (savedNote != null) {
        unawaited(_refreshHomeScreenWidget(savedNote));
      }
      ForegroundSyncService.scheduleSync(
        reason: draft.isTemplate ? 'note template saved' : 'note saved',
        debounce: const Duration(seconds: 8),
      );
      if (revision > _savedRevision) _savedRevision = revision;
      _hasChanges = _changeRevision > _savedRevision;
      _lastSaveError = null;
      _invalidateNoteProviders();
      if (createdNote && updateUi && mounted) {
        setState(() {});
      }
      return true;
    } catch (error) {
      _lastSaveError = error;
      _hasChanges = true;
      if (showError) _showSaveError(error);
      return false;
    } finally {
      _pendingSaveCount--;
      if (updateUi) _notifySaveStatus();
    }
  }

  Future<void> _refreshHomeScreenWidget(Note note) async {
    try {
      await NoteWidgetBridge.updateNote(note);
    } catch (error) {
      debugPrint('[NotesWidget] Could not refresh saved note widget: $error');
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

  void _showSaveError(Object error) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Could not save note: $error')),
    );
  }
}

class _DrawingSaveResult {
  final Uint8List bytes;
  final NoteDrawingDocument document;

  const _DrawingSaveResult({required this.bytes, required this.document});
}

class _NoteDrawingDialog extends StatefulWidget {
  final Uint8List? backgroundImage;
  final NoteDrawingDocument? document;

  const _NoteDrawingDialog({this.backgroundImage, this.document});

  @override
  State<_NoteDrawingDialog> createState() => _NoteDrawingDialogState();
}

class _NoteDrawingDialogState extends State<_NoteDrawingDialog> {
  static const _colors = <_DrawingColor>[
    _DrawingColor('Black', 0xFF000000),
    _DrawingColor('Red', 0xFFD93025),
    _DrawingColor('Blue', 0xFF1A73E8),
    _DrawingColor('Green', 0xFF188038),
    _DrawingColor('Orange', 0xFFF29900),
    _DrawingColor('Purple', 0xFF9334E6),
  ];

  final _canvasKey = GlobalKey();
  late final List<NoteDrawingStroke> _strokes;
  NoteDrawingStroke? _activeStroke;
  NoteDrawingTool _tool = NoteDrawingTool.pen;
  int _colorValue = 0xFF000000;
  double _width = 4;

  @override
  void initState() {
    super.initState();
    _strokes = List<NoteDrawingStroke>.from(widget.document?.strokes ?? []);
    if (_strokes.isNotEmpty) {
      final latest = _strokes.last;
      _tool = latest.tool;
      _colorValue = latest.colorValue;
      _width = latest.width;
    }
  }

  NoteDrawingPoint _normalizedPoint(Offset position, Size canvasSize) {
    final x = canvasSize.width <= 0
        ? 0.0
        : (position.dx / canvasSize.width).clamp(0.0, 1.0).toDouble();
    final y = canvasSize.height <= 0
        ? 0.0
        : (position.dy / canvasSize.height).clamp(0.0, 1.0).toDouble();
    return NoteDrawingPoint(x: x, y: y);
  }

  void _startStroke(DragStartDetails details, Size canvasSize) {
    setState(() {
      _activeStroke = NoteDrawingStroke(
        tool: _tool,
        colorValue: _colorValue,
        width: _width,
        points: [_normalizedPoint(details.localPosition, canvasSize)],
      );
    });
  }

  void _addStrokePoint(DragUpdateDetails details, Size canvasSize) {
    final stroke = _activeStroke;
    if (stroke == null) return;
    setState(() {
      stroke.points.add(_normalizedPoint(details.localPosition, canvasSize));
    });
  }

  void _finishStroke() {
    final stroke = _activeStroke;
    if (stroke == null) return;
    setState(() {
      _strokes.add(stroke);
      _activeStroke = null;
    });
  }

  Future<void> _saveDrawing() async {
    final renderObject = _canvasKey.currentContext?.findRenderObject();
    if (renderObject is! RenderRepaintBoundary) return;
    final image = await renderObject.toImage(pixelRatio: 2);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null || !mounted) return;
    Navigator.pop(
      context,
      _DrawingSaveResult(
        bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        document: NoteDrawingDocument(
          strokes: List<NoteDrawingStroke>.unmodifiable(_strokes),
        ),
      ),
    );
  }

  String _toolLabel(NoteDrawingTool tool) {
    switch (tool) {
      case NoteDrawingTool.pen:
        return 'Pen';
      case NoteDrawingTool.marker:
        return 'Marker';
      case NoteDrawingTool.highlighter:
        return 'Highlighter';
      case NoteDrawingTool.eraser:
        return 'Eraser';
    }
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return Dialog(
      child: SizedBox(
        width: size.width < 760 ? size.width - 24 : 720,
        height: size.height < 720 ? size.height - 32 : 640,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.backgroundImage == null
                          ? 'Drawing'
                          : 'Draw on image',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: 'Undo stroke',
                    onPressed: _strokes.isEmpty
                        ? null
                        : () => setState(() => _strokes.removeLast()),
                    icon: const Icon(Icons.undo),
                  ),
                  IconButton(
                    tooltip: 'Clear drawing',
                    onPressed: _strokes.isEmpty && _activeStroke == null
                        ? null
                        : () => setState(() {
                              _strokes.clear();
                              _activeStroke = null;
                            }),
                    icon: const Icon(Icons.delete_sweep_outlined),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  children: [
                    for (final tool in NoteDrawingTool.values)
                      ChoiceChip(
                        label: Text(_toolLabel(tool)),
                        selected: _tool == tool,
                        onSelected: (_) => setState(() => _tool = tool),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 4),
              SizedBox(
                height: 40,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  children: [
                    for (final color in _colors)
                      Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Semantics(
                          button: true,
                          label: '${color.label} drawing color',
                          selected: _colorValue == color.value,
                          child: InkResponse(
                            onTap: () =>
                                setState(() => _colorValue = color.value),
                            radius: 19,
                            child: Container(
                              width: 25,
                              height: 25,
                              decoration: BoxDecoration(
                                color: Color(color.value),
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: _colorValue == color.value
                                      ? Theme.of(context).colorScheme.primary
                                      : Theme.of(context).colorScheme.outline,
                                  width: _colorValue == color.value ? 3 : 1,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Row(
                children: [
                  const Text('Width'),
                  Expanded(
                    child: Semantics(
                      label: 'Drawing stroke width',
                      child: Slider(
                        value: _width,
                        min: 1,
                        max: 18,
                        divisions: 17,
                        label: _width.round().toString(),
                        onChanged: (value) => setState(() => _width = value),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 30,
                    child: Text(_width.round().toString()),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Expanded(
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: RepaintBoundary(
                    key: _canvasKey,
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final canvasSize = Size(
                          constraints.maxWidth,
                          constraints.maxHeight,
                        );
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            ColoredBox(
                              color: widget.backgroundImage == null
                                  ? Colors.white
                                  : const Color(0xFFE9E9E9),
                            ),
                            if (widget.backgroundImage != null)
                              Image.memory(
                                widget.backgroundImage!,
                                fit: BoxFit.contain,
                                filterQuality: FilterQuality.medium,
                                cacheWidth: 1000,
                              ),
                            Positioned.fill(
                              child: CustomPaint(
                                painter: _NoteDrawingPainter(
                                  strokes: [
                                    ..._strokes,
                                    if (_activeStroke != null) _activeStroke!,
                                  ],
                                ),
                              ),
                            ),
                            Positioned.fill(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onPanStart: (details) =>
                                    _startStroke(details, canvasSize),
                                onPanUpdate: (details) =>
                                    _addStrokePoint(details, canvasSize),
                                onPanEnd: (_) => _finishStroke(),
                                onPanCancel: _finishStroke,
                                child: const SizedBox.expand(),
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _saveDrawing,
                    icon: const Icon(Icons.check),
                    label: const Text('Save drawing'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DrawingColor {
  final String label;
  final int value;

  const _DrawingColor(this.label, this.value);
}

class _NoteDrawingPainter extends CustomPainter {
  final List<NoteDrawingStroke> strokes;

  const _NoteDrawingPainter({required this.strokes});

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    // The layer contains only the vector overlay. Clear eraser strokes remove
    // paint from that layer while preserving the white or image background.
    canvas.saveLayer(Offset.zero & size, Paint());
    for (final stroke in strokes) {
      _paintStroke(canvas, size, stroke);
    }
    canvas.restore();
  }

  void _paintStroke(
    Canvas canvas,
    Size size,
    NoteDrawingStroke stroke,
  ) {
    final paint = Paint()
      ..color = _colorFor(stroke)
      ..strokeWidth = stroke.width * stroke.tool.widthMultiplier
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    if (stroke.tool.erases) paint.blendMode = BlendMode.clear;

    final points = stroke.points
        .map((point) => Offset(point.x * size.width, point.y * size.height))
        .toList(growable: false);
    if (points.length == 1) {
      canvas.drawCircle(
        points.single,
        paint.strokeWidth / 2,
        paint..style = PaintingStyle.fill,
      );
      return;
    }
    for (var index = 1; index < points.length; index += 1) {
      canvas.drawLine(points[index - 1], points[index], paint);
    }
  }

  Color _colorFor(NoteDrawingStroke stroke) {
    final value = stroke.colorValue;
    return Color.fromARGB(
      stroke.tool.opacity,
      (value >> 16) & 0xFF,
      (value >> 8) & 0xFF,
      value & 0xFF,
    );
  }

  @override
  bool shouldRepaint(covariant _NoteDrawingPainter oldDelegate) => true;
}

class _NoteDraft {
  final String title;
  final String content;
  final NoteColor color;
  final NoteBackground background;
  final bool isPinned;
  final List<String> tags;
  final List<String> aliases;
  final bool checklistNewItemsAtTop;
  final bool moveCheckedItemsToBottom;
  final DateTime? journalDate;
  final DateTime? reminderAt;
  final String reminderRecurrence;
  final List<String> mediaAttachments;
  final bool isTemplate;

  const _NoteDraft({
    required this.title,
    required this.content,
    required this.color,
    required this.background,
    required this.isPinned,
    required this.tags,
    required this.aliases,
    required this.checklistNewItemsAtTop,
    required this.moveCheckedItemsToBottom,
    required this.journalDate,
    required this.reminderAt,
    required this.reminderRecurrence,
    required this.mediaAttachments,
    required this.isTemplate,
  });
}

class _MarkdownToolbar extends StatelessWidget {
  final Color color;
  final VoidCallback onHeadingOne;
  final VoidCallback onHeadingTwo;
  final VoidCallback onBold;
  final VoidCallback onItalic;
  final VoidCallback onUnderline;
  final VoidCallback onCode;
  final VoidCallback onBullet;
  final VoidCallback onNumbered;
  final VoidCallback onTask;
  final VoidCallback onAddTask;
  final VoidCallback onAttachImage;
  final VoidCallback? onTakePhoto;
  final VoidCallback onDraw;
  final VoidCallback onDrawOnImage;
  final VoidCallback? onRecordVoice;
  final bool isRecordingVoice;
  final VoidCallback onQuote;
  final VoidCallback onLink;
  final VoidCallback onWikiLink;
  final VoidCallback onBlockAnchor;

  const _MarkdownToolbar({
    required this.color,
    required this.onHeadingOne,
    required this.onHeadingTwo,
    required this.onBold,
    required this.onItalic,
    required this.onUnderline,
    required this.onCode,
    required this.onBullet,
    required this.onNumbered,
    required this.onTask,
    required this.onAddTask,
    required this.onAttachImage,
    required this.onTakePhoto,
    required this.onDraw,
    required this.onDrawOnImage,
    required this.onRecordVoice,
    required this.isRecordingVoice,
    required this.onQuote,
    required this.onLink,
    required this.onWikiLink,
    required this.onBlockAnchor,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          _button(Icons.title, 'Heading 1', onHeadingOne),
          _button(Icons.format_size, 'Heading 2', onHeadingTwo),
          _button(Icons.format_bold, 'Bold', onBold),
          _button(Icons.format_italic, 'Italic', onItalic),
          _button(Icons.format_underlined, 'Underline', onUnderline),
          _button(Icons.code, 'Inline code', onCode),
          const VerticalDivider(indent: 8, endIndent: 8),
          _button(Icons.format_list_bulleted, 'Bullet list', onBullet),
          _button(Icons.format_list_numbered, 'Numbered list', onNumbered),
          _button(Icons.check_box_outlined, 'Task', onTask),
          _button(Icons.add_task, 'Add checklist item', onAddTask),
          _button(Icons.image_outlined, 'Attach image', onAttachImage),
          _button(Icons.photo_camera_outlined, 'Take photo', onTakePhoto),
          _button(Icons.draw_outlined, 'Create drawing', onDraw),
          _button(Icons.edit_outlined, 'Draw on image', onDrawOnImage),
          _button(
            isRecordingVoice ? Icons.stop_circle_outlined : Icons.mic_none,
            isRecordingVoice ? 'Stop voice recording' : 'Record voice note',
            onRecordVoice,
            activeColor:
                isRecordingVoice ? Theme.of(context).colorScheme.error : null,
          ),
          _button(Icons.format_quote, 'Quote', onQuote),
          const VerticalDivider(indent: 8, endIndent: 8),
          _button(Icons.link, 'External link', onLink),
          _button(Icons.hub_outlined, 'Note link', onWikiLink),
          _button(Icons.tag, 'Block anchor', onBlockAnchor),
        ],
      ),
    );
  }

  Widget _button(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed, {
    Color? activeColor,
  }) {
    return SizedBox(
      width: 42,
      height: 42,
      child: IconButton(
        icon: Icon(icon, size: 20, color: activeColor ?? color),
        tooltip: tooltip,
        visualDensity: VisualDensity.compact,
        onPressed: onPressed,
      ),
    );
  }
}
