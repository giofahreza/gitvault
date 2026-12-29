import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/notes/note_voice_service.dart';
import '../../data/models/note.dart';

class NoteVoicePlaybackControl extends StatefulWidget {
  final NoteMediaAttachment attachment;
  final bool compact;

  const NoteVoicePlaybackControl({
    super.key,
    required this.attachment,
    this.compact = false,
  });

  @override
  State<NoteVoicePlaybackControl> createState() =>
      _NoteVoicePlaybackControlState();
}

class _NoteVoicePlaybackControlState extends State<NoteVoicePlaybackControl> {
  bool _isPlaying = false;

  @override
  void dispose() {
    if (_isPlaying) unawaited(_stopSafely());
    super.dispose();
  }

  Future<void> _stopSafely() async {
    try {
      await NoteVoiceService.stopPlayback();
    } catch (_) {
      // The platform player may already have been released.
    }
  }

  Future<void> _togglePlayback() async {
    if (!NoteVoiceService.isSupported) return;
    if (_isPlaying) {
      await _stopSafely();
      if (mounted) setState(() => _isPlaying = false);
      return;
    }

    setState(() => _isPlaying = true);
    try {
      await NoteVoiceService.play(
        widget.attachment.bytes,
        widget.attachment.mimeType,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('Could not play voice note: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _isPlaying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.only(left: widget.compact ? 8 : 12, right: 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.mic_none, size: 18, color: theme.colorScheme.primary),
          if (!widget.compact) ...[
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                widget.attachment.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
          IconButton(
            tooltip: _isPlaying ? 'Stop voice note' : 'Play voice note',
            visualDensity: VisualDensity.compact,
            onPressed: NoteVoiceService.isSupported ? _togglePlayback : null,
            icon: Icon(_isPlaying ? Icons.stop : Icons.play_arrow),
          ),
        ],
      ),
    );
  }
}
