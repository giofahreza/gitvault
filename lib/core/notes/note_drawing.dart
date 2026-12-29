import 'dart:convert';

/// The versioned vector data saved alongside a flattened drawing preview.
///
/// Points are normalized to the drawing canvas, so reopening a drawing on a
/// differently sized screen preserves its proportions. The flattened PNG is
/// still kept in the media attachment for Markdown previews and exports.
class NoteDrawingDocument {
  static const currentVersion = 1;

  final int version;
  final String? backgroundAttachmentId;
  final List<NoteDrawingStroke> strokes;

  const NoteDrawingDocument({
    this.version = currentVersion,
    this.backgroundAttachmentId,
    this.strokes = const [],
  });

  NoteDrawingDocument copyWith({
    int? version,
    String? backgroundAttachmentId,
    bool clearBackgroundAttachmentId = false,
    List<NoteDrawingStroke>? strokes,
  }) =>
      NoteDrawingDocument(
        version: version ?? this.version,
        backgroundAttachmentId: clearBackgroundAttachmentId
            ? null
            : backgroundAttachmentId ?? this.backgroundAttachmentId,
        strokes: strokes ?? this.strokes,
      );

  Map<String, Object?> toJson() => {
        'version': version,
        if (backgroundAttachmentId != null)
          'backgroundAttachmentId': backgroundAttachmentId,
        'strokes': strokes.map((stroke) => stroke.toJson()).toList(),
      };

  String encode() => jsonEncode(toJson());

  static NoteDrawingDocument? tryDecode(String? encoded) {
    if (encoded == null || encoded.isEmpty) return null;
    try {
      final decoded = jsonDecode(encoded);
      if (decoded is! Map) return null;
      final version = decoded['version'];
      final backgroundAttachmentId = decoded['backgroundAttachmentId'];
      final strokeValues = decoded['strokes'];
      if (version is! int ||
          version != currentVersion ||
          (backgroundAttachmentId != null &&
              (backgroundAttachmentId is! String ||
                  backgroundAttachmentId.isEmpty)) ||
          strokeValues is! List) {
        return null;
      }

      final strokes = <NoteDrawingStroke>[];
      for (final value in strokeValues) {
        if (value is! Map) return null;
        final stroke = NoteDrawingStroke.tryDecode(value);
        if (stroke == null) return null;
        strokes.add(stroke);
      }
      return NoteDrawingDocument(
        version: version,
        backgroundAttachmentId: backgroundAttachmentId as String?,
        strokes: List.unmodifiable(strokes),
      );
    } catch (_) {
      return null;
    }
  }
}

enum NoteDrawingTool { pen, marker, highlighter, eraser }

extension NoteDrawingToolStyle on NoteDrawingTool {
  /// Multiplies the width chosen in the editor for this tool.
  double get widthMultiplier {
    switch (this) {
      case NoteDrawingTool.pen:
        return 1;
      case NoteDrawingTool.marker:
        return 1.65;
      case NoteDrawingTool.highlighter:
        return 2.4;
      case NoteDrawingTool.eraser:
        return 1.8;
    }
  }

  /// Opacity used while rendering the colored tools.
  int get opacity {
    switch (this) {
      case NoteDrawingTool.pen:
        return 255;
      case NoteDrawingTool.marker:
        return 205;
      case NoteDrawingTool.highlighter:
        return 96;
      case NoteDrawingTool.eraser:
        return 255;
    }
  }

  bool get erases => this == NoteDrawingTool.eraser;
}

class NoteDrawingPoint {
  final double x;
  final double y;

  const NoteDrawingPoint({required this.x, required this.y});

  bool get isNormalized =>
      x.isFinite && y.isFinite && x >= 0 && x <= 1 && y >= 0 && y <= 1;

  Map<String, double> toJson() => {'x': x, 'y': y};

  static NoteDrawingPoint? tryDecode(Object? value) {
    if (value is! Map) return null;
    final x = value['x'];
    final y = value['y'];
    if (x is! num || y is! num) return null;
    final point = NoteDrawingPoint(x: x.toDouble(), y: y.toDouble());
    return point.isNormalized ? point : null;
  }
}

class NoteDrawingStroke {
  final NoteDrawingTool tool;
  final int colorValue;
  final double width;
  final List<NoteDrawingPoint> points;

  const NoteDrawingStroke({
    required this.tool,
    required this.colorValue,
    required this.width,
    required this.points,
  });

  bool get isValid =>
      width.isFinite &&
      width > 0 &&
      width <= 200 &&
      colorValue >= 0 &&
      colorValue <= 0xffffffff &&
      points.isNotEmpty &&
      points.every((point) => point.isNormalized);

  Map<String, Object> toJson() => {
        'tool': tool.name,
        'colorValue': colorValue,
        'width': width,
        'points': points.map((point) => point.toJson()).toList(),
      };

  static NoteDrawingStroke? tryDecode(Map value) {
    final toolValue = value['tool'];
    final colorValue = value['colorValue'];
    final width = value['width'];
    final pointValues = value['points'];
    if (toolValue is! String ||
        colorValue is! int ||
        width is! num ||
        pointValues is! List) {
      return null;
    }
    final tool = NoteDrawingTool.values.where((item) => item.name == toolValue);
    if (tool.isEmpty) return null;

    final points = <NoteDrawingPoint>[];
    for (final pointValue in pointValues) {
      final point = NoteDrawingPoint.tryDecode(pointValue);
      if (point == null) return null;
      points.add(point);
    }
    final stroke = NoteDrawingStroke(
      tool: tool.first,
      colorValue: colorValue,
      width: width.toDouble(),
      points: List.unmodifiable(points),
    );
    return stroke.isValid ? stroke : null;
  }
}
