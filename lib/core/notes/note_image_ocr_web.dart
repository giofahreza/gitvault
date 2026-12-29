import 'dart:typed_data';

import 'package:ocr_flutter_web/ocr_flutter_web.dart';

final _webReader = OcrFlutterWeb();

bool get isSupported => true;

Future<String?> recognize(Uint8List imageBytes) async {
  if (imageBytes.isEmpty) return null;
  try {
    final text = await _webReader.extractText(
      imageBytes,
      filename: 'note-image.png',
      language: 'eng',
    );
    return text.length <= 50000 ? text : text.substring(0, 50000);
  } catch (_) {
    return null;
  }
}
