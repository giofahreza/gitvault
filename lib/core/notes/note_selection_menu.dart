import 'note_selection_menu_stub.dart'
    if (dart.library.html) 'note_selection_menu_web.dart' as platform;

void acquireNoteSelectionMenuSuppression() =>
    platform.acquireNoteSelectionMenuSuppression();

void releaseNoteSelectionMenuSuppression() =>
    platform.releaseNoteSelectionMenuSuppression();
