import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gitvault/core/notes/note_image_ocr.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.giofahreza.gitvault/notes_ocr');

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('Android OCR returns recognized text and caps stored metadata',
      () async {
    final imageBytes = Uint8List.fromList([1, 2, 3]);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'recognizeImage');
      expect(
        (call.arguments as Map<Object?, Object?>)['bytes'],
        equals(imageBytes),
      );
      return 'x' * 50001;
    });

    final recognized = await NoteImageOcr.recognize(imageBytes);

    expect(NoteImageOcr.isSupported, isTrue);
    expect(recognized, hasLength(50000));
  });

  test('a failed OCR attempt stays distinguishable from an empty result',
      () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'ocr_failed');
    });

    expect(
      await NoteImageOcr.recognize(Uint8List.fromList([1])),
      isNull,
    );
  });
}
