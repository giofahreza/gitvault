import 'package:flutter/foundation.dart';
import 'package:image_picker/image_picker.dart';

/// An image returned by a camera capture before the note editor validates and
/// persists it as an encrypted attachment.
class NoteCapturedImage {
  final Uint8List bytes;
  final String name;
  final String extension;

  const NoteCapturedImage({
    required this.bytes,
    required this.name,
    required this.extension,
  });
}

enum NoteImageValidationFailure {
  empty,
  tooLarge,
  unsupportedFormat,
  noteMediaLimit,
}

class NoteImageValidation {
  final String? mimeType;
  final NoteImageValidationFailure? failure;

  const NoteImageValidation._({this.mimeType, this.failure});

  bool get isValid => failure == null;
}

/// Keeps camera and picked-file images on the same validation path before OCR
/// or encrypted persistence begins.
NoteImageValidation validateNoteImage({
  required Uint8List? bytes,
  required String? extension,
  required int availableMediaBytes,
  int maximumImageBytes = 12 * 1024 * 1024,
}) {
  if (bytes == null || bytes.isEmpty) {
    return const NoteImageValidation._(
      failure: NoteImageValidationFailure.empty,
    );
  }
  if (bytes.length > maximumImageBytes) {
    return const NoteImageValidation._(
      failure: NoteImageValidationFailure.tooLarge,
    );
  }
  final mimeType = noteImageMimeType(extension);
  if (mimeType == null) {
    return const NoteImageValidation._(
      failure: NoteImageValidationFailure.unsupportedFormat,
    );
  }
  if (bytes.length > availableMediaBytes) {
    return const NoteImageValidation._(
      failure: NoteImageValidationFailure.noteMediaLimit,
    );
  }
  return NoteImageValidation._(mimeType: mimeType);
}

String? noteImageMimeType(String? extension) {
  switch (extension?.toLowerCase()) {
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'png':
      return 'image/png';
    case 'gif':
      return 'image/gif';
    case 'webp':
      return 'image/webp';
    default:
      return null;
  }
}

/// Makes camera capture replaceable in tests without exposing plugin details
/// to the note editor.
abstract interface class NoteCameraPicker {
  Future<NoteCapturedImage?> capture();
}

class NoteImageCapture {
  final NoteCameraPicker _picker;

  const NoteImageCapture(this._picker);

  /// The product scope currently offers camera capture on Android only.
  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static Future<NoteCapturedImage?> captureFromCamera() {
    if (!isSupported) return Future<NoteCapturedImage?>.value();
    return const NoteImageCapture(_ImagePickerCameraPicker()).capture();
  }

  Future<NoteCapturedImage?> capture() => _picker.capture();
}

class _ImagePickerCameraPicker implements NoteCameraPicker {
  const _ImagePickerCameraPicker();

  @override
  Future<NoteCapturedImage?> capture() async {
    final file = await ImagePicker().pickImage(source: ImageSource.camera);
    if (file == null) return null;

    final name = file.name.trim().isEmpty ? 'Camera photo.jpg' : file.name;
    return NoteCapturedImage(
      bytes: await file.readAsBytes(),
      name: name,
      extension: _extensionOf(name),
    );
  }
}

String _extensionOf(String name) {
  final separator = name.lastIndexOf('.');
  if (separator < 0 || separator == name.length - 1) return '';
  return name.substring(separator + 1).toLowerCase();
}
