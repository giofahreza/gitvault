import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/note_image_capture.dart';

void main() {
  test('AC-001 camera adapter returns a valid image payload unchanged',
      () async {
    final image = NoteCapturedImage(
      bytes: Uint8List.fromList([1, 2, 3]),
      name: 'Camera photo.jpeg',
      extension: 'jpeg',
    );

    final captured = await NoteImageCapture(_FakeCameraPicker(image)).capture();
    final validation = validateNoteImage(
      bytes: captured?.bytes,
      extension: captured?.extension,
      availableMediaBytes: 1024,
    );

    expect(captured?.name, 'Camera photo.jpeg');
    expect(captured?.bytes, image.bytes);
    expect(validation.isValid, isTrue);
    expect(validation.mimeType, 'image/jpeg');
  });

  test('AC-002 camera cancellation does not return an attachment payload',
      () async {
    final captured = await NoteImageCapture(_FakeCameraPicker(null)).capture();

    expect(captured, isNull);
  });

  test(
      'AC-002 shared image validation rejects empty, oversized, unsupported, '
      'and over-limit camera data', () {
    expect(
      validateNoteImage(
        bytes: null,
        extension: 'jpg',
        availableMediaBytes: 100,
      ).failure,
      NoteImageValidationFailure.empty,
    );
    expect(
      validateNoteImage(
        bytes: Uint8List.fromList([1, 2, 3]),
        extension: 'jpg',
        availableMediaBytes: 100,
        maximumImageBytes: 2,
      ).failure,
      NoteImageValidationFailure.tooLarge,
    );
    expect(
      validateNoteImage(
        bytes: Uint8List.fromList([1]),
        extension: 'heic',
        availableMediaBytes: 100,
      ).failure,
      NoteImageValidationFailure.unsupportedFormat,
    );
    expect(
      validateNoteImage(
        bytes: Uint8List.fromList([1, 2, 3]),
        extension: 'png',
        availableMediaBytes: 2,
      ).failure,
      NoteImageValidationFailure.noteMediaLimit,
    );
  });
}

class _FakeCameraPicker implements NoteCameraPicker {
  final NoteCapturedImage? result;

  const _FakeCameraPicker(this.result);

  @override
  Future<NoteCapturedImage?> capture() async => result;
}
