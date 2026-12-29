import 'package:flutter/material.dart';

import 'app_theme.dart';

/// Brightness-aware note colors aligned with Google Keep's note palette.
class NoteColorPalette {
  // Prevent instantiation
  NoteColorPalette._();

  /// Light theme note colors.
  static const Map<int, Color> _lightPalette = {
    0: Color(0xFFFFFFFF),
    1: Color(0xFFF28B82),
    2: Color(0xFFFBBC04),
    3: Color(0xFFFFF475),
    4: Color(0xFFCCFF90),
    5: Color(0xFFA7FFEB),
    6: Color(0xFFE8EAED),
    7: Color(0xFFCBF0F8),
    8: Color(0xFFAECBFA),
    9: Color(0xFFD7AEFB),
    10: Color(0xFFFDCFE8),
    11: Color(0xFFE6C9A8),
  };

  /// Dark theme note colors.
  static const Map<int, Color> _darkPalette = {
    0: Color(0xFF202124),
    1: Color(0xFF5C2B29),
    2: Color(0xFF614A19),
    3: Color(0xFF635D19),
    4: Color(0xFF345920),
    5: Color(0xFF16504B),
    6: Color(0xFF3C4043),
    7: Color(0xFF123F4F),
    8: Color(0xFF1E3A5F),
    9: Color(0xFF42275E),
    10: Color(0xFF5B2245),
    11: Color(0xFF442F19),
  };

  /// Get the appropriate color for the given color index and brightness
  static Color getColor(int colorIndex, Brightness brightness) {
    final palette =
        brightness == Brightness.light ? _lightPalette : _darkPalette;
    return palette[colorIndex] ?? palette[0]!;
  }

  /// Get text color that contrasts with the note background.
  static Color getTextColor(int colorIndex, Brightness brightness) {
    final background = getColor(colorIndex, brightness);
    return background.computeLuminance() > 0.18
        ? const Color(0xFF202124)
        : const Color(0xFFF8F9FA);
  }

  /// Get border color for note cards
  /// Subtle border that works in both themes
  static Color getBorderColor(int colorIndex, Brightness brightness) {
    return brightness == Brightness.light
        ? GitVaultPalette.lightInk.withOpacity(0.12)
        : GitVaultPalette.white.withOpacity(0.12);
  }

  /// Get background color for tags/chips on notes
  /// Slightly darker/lighter than note background for contrast
  static Color getTagBackgroundColor(int colorIndex, Brightness brightness) {
    return brightness == Brightness.light
        ? GitVaultPalette.lightInk.withOpacity(0.08)
        : GitVaultPalette.white.withOpacity(0.15);
  }

  /// Get icon color (pin, menu) on note cards
  /// Ensures icons are visible on all note backgrounds
  static Color getIconColor(Brightness brightness) {
    return brightness == Brightness.light
        ? GitVaultPalette.lightInk.withOpacity(0.6)
        : GitVaultPalette.white.withOpacity(0.7);
  }

  /// Get hint text color for note editor
  /// 50% opacity of main text color
  static Color getHintColor(int colorIndex, Brightness brightness) {
    return getTextColor(colorIndex, brightness).withOpacity(0.5);
  }
}

class NotePatternSurface extends StatelessWidget {
  final String pattern;
  final Color patternColor;
  final Widget child;

  const NotePatternSurface({
    super.key,
    required this.pattern,
    required this.patternColor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => CustomPaint(
        painter: _NotePatternPainter(pattern, patternColor),
        child: child,
      );
}

class _NotePatternPainter extends CustomPainter {
  final String pattern;
  final Color color;

  const _NotePatternPainter(this.pattern, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (pattern == 'none') return;
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    const spacing = 16.0;
    if (pattern == 'dots') {
      for (var y = 8.0; y < size.height; y += spacing) {
        for (var x = 8.0; x < size.width; x += spacing) {
          canvas.drawCircle(Offset(x, y), 1.2, paint);
        }
      }
      return;
    }
    if (pattern == 'lines' || pattern == 'grid') {
      for (var y = spacing; y < size.height; y += spacing) {
        canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
      }
    }
    if (pattern == 'grid') {
      for (var x = spacing; x < size.width; x += spacing) {
        canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_NotePatternPainter oldDelegate) =>
      pattern != oldDelegate.pattern || color != oldDelegate.color;
}
