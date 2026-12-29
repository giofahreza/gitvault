import 'dart:html' as html;

int _activeNoteEditors = 0;

void acquireNoteSelectionMenuSuppression() {
  _activeNoteEditors++;
  if (_activeNoteEditors == 1) {
    html.document.addEventListener('contextmenu', _handleContextMenu, true);
  }
}

void releaseNoteSelectionMenuSuppression() {
  if (_activeNoteEditors == 0) return;
  _activeNoteEditors--;
  if (_activeNoteEditors == 0) {
    html.document.removeEventListener('contextmenu', _handleContextMenu, true);
  }
}

void _handleContextMenu(html.Event event) {
  final target = event.target;
  if (target is! html.Element) return;
  final label = target.getAttribute('aria-label');
  if (label == 'Title' ||
      label == 'Template name' ||
      label == 'Write Markdown') {
    event.preventDefault();
  }
}
