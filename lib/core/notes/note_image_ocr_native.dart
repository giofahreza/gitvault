import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_ocr_native/flutter_ocr_native.dart';

const _androidChannel = MethodChannel('com.giofahreza.gitvault/notes_ocr');
final _desktopReader = OcrReader();

bool get isSupported => switch (defaultTargetPlatform) {
      TargetPlatform.android ||
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows =>
        true,
      _ => false,
    };

Future<String?> recognize(Uint8List imageBytes) async {
  if (!isSupported || imageBytes.isEmpty) return null;

  try {
    final text = switch (defaultTargetPlatform) {
      TargetPlatform.android => await _androidChannel.invokeMethod<String>(
          'recognizeImage',
          {'bytes': imageBytes},
        ),
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows =>
        (await _desktopReader.readFromBytes(imageBytes)).text,
      _ => null,
    };
    if (text == null) return null;
    return text.length <= 50000 ? text : text.substring(0, 50000);
  } catch (_) {
    return null;
  }
}
