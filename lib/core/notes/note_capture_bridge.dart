import 'note_capture_bridge_stub.dart'
    if (dart.library.html) 'note_capture_bridge_web.dart' as platform;
import 'note_capture_types.dart';

export 'note_capture_types.dart';

class NoteCaptureBridge {
  const NoteCaptureBridge._();

  static void Function() listen(BrowserNoteCaptureHandler handler) =>
      platform.listen(handler);

  static bool notifyWorkspaceContentCopied() =>
      platform.notifyWorkspaceContentCopied();
}
