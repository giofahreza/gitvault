import 'dart:html' as html;

import 'package:gitvault/core/notes/note_selection_menu.dart';

List<bool> contextMenuResults() {
  final noteField = html.TextAreaElement()
    ..setAttribute('aria-label', 'Write Markdown');
  final otherField = html.TextAreaElement()
    ..setAttribute('aria-label', 'Search');
  html.document.body!.append(noteField);
  html.document.body!.append(otherField);

  acquireNoteSelectionMenuSuppression();
  final noteContextMenu = html.MouseEvent(
    'contextmenu',
    canBubble: true,
    cancelable: true,
  );
  noteField.dispatchEvent(noteContextMenu);
  final otherContextMenu = html.MouseEvent(
    'contextmenu',
    canBubble: true,
    cancelable: true,
  );
  otherField.dispatchEvent(otherContextMenu);
  releaseNoteSelectionMenuSuppression();

  final afterRelease = html.MouseEvent(
    'contextmenu',
    canBubble: true,
    cancelable: true,
  );
  noteField.dispatchEvent(afterRelease);
  noteField.remove();
  otherField.remove();

  return [
    noteContextMenu.defaultPrevented,
    otherContextMenu.defaultPrevented,
    afterRelease.defaultPrevented,
  ];
}
