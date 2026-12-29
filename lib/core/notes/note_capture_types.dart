import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../data/models/note.dart';

/// Maximum binary image size accepted from the Chrome extension.
///
/// The bridge temporarily holds the payload in both Chrome session storage and
/// the GitVault tab's session storage. Keeping this below 3 MiB leaves room
/// for base64 expansion and browser storage overhead while remaining useful
/// for ordinary web images.
const browserCaptureMaximumImageBytes = 3 * 1024 * 1024;
const browserCaptureMaximumImageBase64Length =
    browserCaptureMaximumImageBytes * 4 ~/ 3;

const _supportedBrowserCaptureImageMimeTypes = <String>{
  'image/gif',
  'image/jpeg',
  'image/png',
  'image/webp',
};

enum BrowserNoteCaptureAction { save, blank }

/// Image bytes supplied by the Chrome extension for an image capture.
///
/// [base64Data] deliberately contains bytes rather than a remote image URL.
/// It is transformed into [NoteMediaAttachment] before the note reaches the
/// repository, where the existing encrypted note persistence protects it.
class BrowserNoteCaptureImage {
  final String name;
  final String mimeType;
  final String base64Data;
  final String? sourceUrl;

  const BrowserNoteCaptureImage({
    required this.name,
    required this.mimeType,
    required this.base64Data,
    this.sourceUrl,
  });

  static BrowserNoteCaptureImage? fromBridgePayload(Object? value) {
    if (value is! Map) return null;
    final name = value['name'];
    final mimeType = value['mimeType'];
    final base64Data = value['base64Data'];
    final sourceUrl = value['sourceUrl'];
    if (name is! String ||
        name.trim().isEmpty ||
        name.length > 255 ||
        mimeType is! String ||
        !_supportedBrowserCaptureImageMimeTypes.contains(mimeType) ||
        base64Data is! String ||
        base64Data.isEmpty ||
        base64Data.length > browserCaptureMaximumImageBase64Length ||
        base64Data.length % 4 != 0 ||
        !RegExp(r'^[A-Za-z0-9+/]*={0,2}$').hasMatch(base64Data) ||
        (sourceUrl != null &&
            (sourceUrl is! String || sourceUrl.length > 4096))) {
      return null;
    }

    try {
      final bytes = base64Decode(base64Data);
      if (bytes.length > browserCaptureMaximumImageBytes ||
          !_matchesImageMimeType(bytes, mimeType)) {
        return null;
      }
    } on FormatException {
      return null;
    }

    return BrowserNoteCaptureImage(
      name: name,
      mimeType: mimeType,
      base64Data: base64Data,
      sourceUrl: sourceUrl as String?,
    );
  }
}

/// Values ready for [NotesRepository.createNote].
///
/// This keeps untrusted extension payload handling out of the app shell and
/// makes the encrypted attachment path independently testable.
class BrowserNoteCaptureNoteData {
  final String title;
  final String content;
  final List<String> mediaAttachments;
  final bool opensBlankEditor;

  const BrowserNoteCaptureNoteData({
    required this.title,
    required this.content,
    required this.mediaAttachments,
    this.opensBlankEditor = false,
  });
}

class BrowserNoteCapture {
  final String id;
  final String title;
  final String sourceUrl;
  final String content;
  final BrowserNoteCaptureAction action;
  final BrowserNoteCaptureImage? image;

  const BrowserNoteCapture({
    required this.id,
    required this.title,
    required this.sourceUrl,
    required this.content,
    this.action = BrowserNoteCaptureAction.save,
    this.image,
  });

  /// Decode and validate the extension's window-message payload.
  ///
  /// Older versions sent only the four text fields, which continue to decode
  /// as a normal saved note.
  static BrowserNoteCapture? fromBridgePayload(Object? value) {
    if (value is! Map) return null;
    final id = value['id'];
    final title = value['title'];
    final sourceUrl = value['sourceUrl'];
    final content = value['content'];
    final actionValue = value['action'];
    final action = switch (actionValue) {
      null || 'save' => BrowserNoteCaptureAction.save,
      'blank' => BrowserNoteCaptureAction.blank,
      _ => null,
    };
    if (id is! String ||
        id.isEmpty ||
        id.length > 100 ||
        title is! String ||
        sourceUrl is! String ||
        content is! String ||
        title.length > 500 ||
        sourceUrl.length > 4096 ||
        content.length > 256 * 1024 ||
        action == null) {
      return null;
    }

    final rawImage = value['image'];
    final image = rawImage == null
        ? null
        : BrowserNoteCaptureImage.fromBridgePayload(rawImage);
    if (rawImage != null && image == null) return null;
    if (action == BrowserNoteCaptureAction.blank && image != null) {
      return null;
    }

    return BrowserNoteCapture(
      id: id,
      title: title,
      sourceUrl: sourceUrl,
      content: content,
      action: action,
      image: image,
    );
  }

  BrowserNoteCaptureNoteData toNoteData({
    DateTime? now,
    String? attachmentId,
  }) {
    if (action == BrowserNoteCaptureAction.blank) {
      return const BrowserNoteCaptureNoteData(
        title: '',
        content: '',
        mediaAttachments: [],
        opensBlankEditor: true,
      );
    }

    final source = _safeHttpUrl(sourceUrl);
    final imageSource = _safeHttpUrl(image?.sourceUrl ?? '');
    final contentParts = <String>[];
    final attachments = <String>[];

    if (image != null) {
      final id = attachmentId ?? const Uuid().v4();
      final name = _safeAttachmentName(image!.name, image!.mimeType);
      final attachment = NoteMediaAttachment(
        id: id,
        name: name,
        mimeType: image!.mimeType,
        kind: 'image',
        createdAt: now ?? DateTime.now(),
        base64Data: image!.base64Data,
      );
      attachments.add(attachment.encode());
      contentParts
          .add('![${_markdownAltText(name)}](gitvault-attachment://$id)');
    }

    final body = content.trim();
    if (body.isNotEmpty) contentParts.add(body);
    if (source != null) contentParts.add('Source: [Open page]($source)');
    if (imageSource != null && imageSource != source) {
      contentParts.add('Image source: [Open image]($imageSource)');
    }

    final capturedTitle = title.trim();
    return BrowserNoteCaptureNoteData(
      title: capturedTitle.isEmpty
          ? image == null
              ? 'Saved from Chrome'
              : 'Saved image from Chrome'
          : capturedTitle.length > 500
              ? capturedTitle.substring(0, 500)
              : capturedTitle,
      content: contentParts.join('\n\n'),
      mediaAttachments: attachments,
    );
  }
}

String? _safeHttpUrl(String value) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      (uri.scheme != 'http' && uri.scheme != 'https') ||
      uri.host.isEmpty) {
    return null;
  }
  return uri.toString().replaceAll('(', '%28').replaceAll(')', '%29');
}

String _safeAttachmentName(String name, String mimeType) {
  final cleaned = name
      .replaceAll(RegExp(r'[\x00-\x1f<>:"/\\|?*]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  if (cleaned.isNotEmpty) {
    return cleaned.length <= 255 ? cleaned : cleaned.substring(0, 255);
  }
  final extension = switch (mimeType) {
    'image/jpeg' => 'jpg',
    'image/png' => 'png',
    'image/gif' => 'gif',
    'image/webp' => 'webp',
    _ => 'image',
  };
  return 'Saved image.$extension';
}

String _markdownAltText(String value) =>
    value.replaceAll(RegExp(r'[\[\]\r\n]'), ' ').trim();

bool _matchesImageMimeType(List<int> bytes, String mimeType) {
  if (mimeType == 'image/png') {
    return bytes.length >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4e &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0d &&
        bytes[5] == 0x0a &&
        bytes[6] == 0x1a &&
        bytes[7] == 0x0a;
  }
  if (mimeType == 'image/jpeg') {
    return bytes.length >= 3 &&
        bytes[0] == 0xff &&
        bytes[1] == 0xd8 &&
        bytes[2] == 0xff;
  }
  if (mimeType == 'image/gif') {
    return bytes.length >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        (bytes[3] == 0x38) &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61;
  }
  if (mimeType == 'image/webp') {
    return bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50;
  }
  return false;
}

typedef BrowserNoteCaptureHandler = Future<void> Function(
  BrowserNoteCapture capture,
);

class BrowserNoteWorkspaceRequest {
  static const _openNotesQuery = 'gitvault_open_notes';
  static const _requestIdQuery = 'gitvault_workspace_request';
  static final _requestIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,100}$');

  static bool shouldOpenNotes(Uri uri) =>
      uri.queryParameters[_openNotesQuery] == '1' || requestIdFrom(uri) != null;

  static String? requestIdFrom(Uri uri) {
    final value = uri.queryParameters[_requestIdQuery];
    return value != null && _requestIdPattern.hasMatch(value) ? value : null;
  }
}
