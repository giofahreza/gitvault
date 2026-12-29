import 'dart:async';
import 'dart:convert';
import 'dart:html' as html;

import 'note_capture_types.dart';

const _queueKey = 'gitvault_note_capture_queue_v1';

bool notifyWorkspaceContentCopied() {
  final requestId = BrowserNoteWorkspaceRequest.requestIdFrom(Uri.base);
  if (requestId == null) return false;
  html.window.postMessage(
    jsonEncode({
      'source': 'gitvault-app',
      'type': 'workspaceCopied',
      'requestId': requestId,
    }),
    html.window.location.origin,
  );
  return true;
}

void Function() listen(BrowserNoteCaptureHandler handler) {
  final inFlight = <String, Future<void>>{};

  Future<void> deliver(BrowserNoteCapture capture) async {
    final existing = inFlight[capture.id];
    if (existing != null) {
      try {
        await existing;
        _acknowledge(capture.id);
      } catch (_) {
        // Keep the queued capture so the next app launch can retry it.
      }
      return;
    }

    final operation = handler(capture);
    inFlight[capture.id] = operation;
    try {
      await operation;
      _removeQueuedCapture(capture.id);
      _acknowledge(capture.id);
    } catch (_) {
      // Keep the queued capture so the next app launch can retry it.
    } finally {
      inFlight.remove(capture.id);
    }
  }

  void processQueue() {
    try {
      final raw = html.window.sessionStorage[_queueKey];
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      for (final item in decoded) {
        final capture = _decodeCapture(item);
        if (capture != null) unawaited(deliver(capture));
      }
    } catch (_) {
      // Storage can be unavailable in private browsing contexts.
    }
  }

  final subscription = html.window.onMessage.listen((event) {
    if (event.source != html.window || event.data is! String) {
      return;
    }
    try {
      final decoded = jsonDecode(event.data as String);
      if (decoded is! Map ||
          decoded['source'] != 'gitvault-chrome-extension' ||
          decoded['type'] != 'capture') {
        return;
      }
      final capture = _decodeCapture(decoded['capture']);
      if (capture != null) unawaited(deliver(capture));
    } catch (_) {
      // Ignore messages that do not match the capture protocol.
    }
  });

  processQueue();
  return () => unawaited(subscription.cancel());
}

BrowserNoteCapture? _decodeCapture(dynamic value) {
  return BrowserNoteCapture.fromBridgePayload(value);
}

void _removeQueuedCapture(String id) {
  try {
    final raw = html.window.sessionStorage[_queueKey];
    if (raw == null || raw.isEmpty) return;
    final decoded = jsonDecode(raw);
    if (decoded is! List) return;
    final remaining = decoded
        .whereType<Map>()
        .where((capture) => capture['id'] != id)
        .toList();
    if (remaining.isEmpty) {
      html.window.sessionStorage.remove(_queueKey);
    } else {
      html.window.sessionStorage[_queueKey] = jsonEncode(remaining);
    }
  } catch (_) {
    // The incoming message can still be acknowledged if session storage fails.
  }
}

void _acknowledge(String id) {
  html.window.postMessage(
    jsonEncode({
      'source': 'gitvault-app',
      'type': 'captureAck',
      'id': id,
    }),
    html.window.location.origin,
  );
}
