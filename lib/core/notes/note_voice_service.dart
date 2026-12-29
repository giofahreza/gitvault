import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

import 'note_voice_types.dart';

export 'note_voice_types.dart';

class NoteVoiceService {
  NoteVoiceService._();

  static const _maximumRecordingBytes = 30 * 1024 * 1024;

  static final AudioRecorder _recorder = AudioRecorder();
  static final AudioPlayer _player = AudioPlayer();

  static BytesBuilder? _recordedBytes;
  static StreamSubscription<Uint8List>? _recordingSubscription;
  static Completer<void>? _recordingDone;
  static bool _recordingTooLarge = false;

  static StreamSubscription<void>? _playbackSubscription;
  static Completer<void>? _playbackDone;

  static bool get isSupported =>
      kIsWeb ||
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.linux ||
        TargetPlatform.macOS ||
        TargetPlatform.windows =>
          true,
        TargetPlatform.fuchsia => false,
      };

  static Future<void> startRecording() async {
    if (!isSupported) {
      throw UnsupportedError('Voice recording is unavailable');
    }
    if (_recordedBytes != null) {
      throw StateError('A voice note is already recording');
    }
    if (!await _recorder.hasPermission()) {
      throw StateError('Microphone access was not granted');
    }

    final bytes = BytesBuilder(copy: false);
    final done = Completer<void>();
    final stream = await _recorder.startStream(
      const RecordConfig(
        encoder: AudioEncoder.wav,
        sampleRate: 16000,
        numChannels: 1,
      ),
    );
    _recordedBytes = bytes;
    _recordingDone = done;
    _recordingTooLarge = false;
    _recordingSubscription = stream.listen(
      (chunk) {
        if (_recordingTooLarge) return;
        if (bytes.length + chunk.length > _maximumRecordingBytes) {
          _recordingTooLarge = true;
          unawaited(_stopRecordingAtLimit());
          return;
        }
        bytes.add(chunk);
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!done.isCompleted) done.completeError(error, stackTrace);
      },
      onDone: () {
        if (!done.isCompleted) done.complete();
      },
      cancelOnError: true,
    );
  }

  static Future<NoteVoiceRecording?> stopRecording() async {
    final bytes = _recordedBytes;
    if (bytes == null) return null;

    try {
      if (await _recorder.isRecording()) await _recorder.stop();
      await _recordingDone?.future.timeout(const Duration(seconds: 15));
      if (_recordingTooLarge) {
        throw StateError('Voice recordings are limited to 30 MB');
      }
      final data = bytes.takeBytes();
      if (data.isEmpty) return null;
      return NoteVoiceRecording(bytes: data, mimeType: 'audio/wav');
    } finally {
      await _clearRecording();
    }
  }

  static Future<void> cancelRecording() async {
    if (_recordedBytes == null) return;
    try {
      if (await _recorder.isRecording()) await _recorder.cancel();
    } finally {
      await _clearRecording();
    }
  }

  static Future<void> play(Uint8List bytes, String mimeType) async {
    if (!isSupported) {
      throw UnsupportedError('Audio playback is unavailable');
    }
    await stopPlayback();
    final done = Completer<void>();
    _playbackDone = done;
    _playbackSubscription = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await _player.play(BytesSource(bytes, mimeType: mimeType));
      await done.future;
    } finally {
      if (identical(_playbackDone, done)) {
        _playbackDone = null;
        await _playbackSubscription?.cancel();
        _playbackSubscription = null;
      }
    }
  }

  static Future<void> stopPlayback() async {
    final done = _playbackDone;
    try {
      await _player.stop();
    } finally {
      if (done != null && !done.isCompleted) done.complete();
      _playbackDone = null;
      await _playbackSubscription?.cancel();
      _playbackSubscription = null;
    }
  }

  static Future<void> _stopRecordingAtLimit() async {
    try {
      if (await _recorder.isRecording()) await _recorder.stop();
    } catch (_) {
      // The user can still discard the recording from the editor.
    }
  }

  static Future<void> _clearRecording() async {
    await _recordingSubscription?.cancel();
    _recordingSubscription = null;
    _recordedBytes = null;
    _recordingDone = null;
    _recordingTooLarge = false;
  }
}
