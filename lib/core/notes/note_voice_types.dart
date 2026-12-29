import 'dart:typed_data';

class NoteVoiceRecording {
  final Uint8List bytes;
  final String mimeType;

  const NoteVoiceRecording({required this.bytes, required this.mimeType});
}
