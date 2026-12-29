import 'dart:typed_data';

import 'note_image_ocr_stub.dart'
    if (dart.library.io) 'note_image_ocr_native.dart'
    if (dart.library.js_interop) 'note_image_ocr_web.dart' as implementation;

/// Runs private, on-device OCR for note images on supported platforms.
class NoteImageOcr {
  NoteImageOcr._();

  static bool get isSupported => implementation.isSupported;

  /// Returns `null` when OCR could not run, and an empty string when it ran
  /// successfully but found no text.
  static Future<String?> recognize(Uint8List imageBytes) {
    return implementation.recognize(imageBytes);
  }
}
