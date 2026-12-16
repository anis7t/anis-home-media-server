import 'package:flutter/material.dart';

import '../../domain/subtitle_settings.dart';

/// Deterministic Flutter subtitle renderer supporting all 5 vertical presets
/// (`lowered`, `bottom`, `raised`, `middle`, `top`), 3 horizontal alignments,
/// responsive font scaling, text color, and background opacity on both Phone
/// and 10-foot Android TV / Fire TV surfaces.
class PlayerSubtitleOverlay extends StatelessWidget {
  final List<String> lines;
  final SubtitleSettings settings;
  final bool controlsVisible;
  final bool isTv;

  const PlayerSubtitleOverlay({
    super.key,
    required this.lines,
    required this.settings,
    required this.controlsVisible,
    this.isTv = false,
  });

  /// Computes responsive font size for [surfaceHeight] scaled by [settings.fontSize].
  static double resolveFontSize(double surfaceHeight, SubtitleFontSize size) {
    final safeHeight = surfaceHeight.isFinite && surfaceHeight > 0
        ? surfaceHeight
        : 360.0;
    final baseNormal = (safeHeight * 0.052).clamp(14.0, 34.0);
    return (baseNormal * size.scale).clamp(11.0, 68.0);
  }

  /// Resolves the [Alignment] and [EdgeInsets] for the active subtitle preset.
  static ({Alignment alignment, EdgeInsets padding}) resolvePlacement({
    required double surfaceWidth,
    required double surfaceHeight,
    required SubtitleSettings settings,
    required bool controlsVisible,
    required bool isTv,
  }) {
    final w = surfaceWidth.isFinite && surfaceWidth > 0 ? surfaceWidth : 640.0;
    final h = surfaceHeight.isFinite && surfaceHeight > 0
        ? surfaceHeight
        : 360.0;

    final double alignmentY;
    double topPad = 0.0;
    double bottomPad = 0.0;

    switch (settings.verticalPosition) {
      case SubtitleVerticalPosition.top:
        alignmentY = -1.0;
        topPad = isTv
            ? (h * 0.07).clamp(24.0, 56.0)
            : (h * 0.06).clamp(12.0, 40.0);
      case SubtitleVerticalPosition.middle:
        alignmentY = 0.0;
      case SubtitleVerticalPosition.raised:
        alignmentY = 1.0;
        bottomPad = controlsVisible
            ? (h * 0.38).clamp(96.0, 210.0)
            : (h * 0.19).clamp(44.0, 128.0);
      case SubtitleVerticalPosition.bottom:
        alignmentY = 1.0;
        bottomPad = controlsVisible
            ? (h * 0.31).clamp(78.0, 170.0)
            : (h * 0.11).clamp(24.0, 76.0);
      case SubtitleVerticalPosition.lowered:
        alignmentY = 1.0;
        bottomPad = controlsVisible
            ? (h * 0.24).clamp(60.0, 136.0)
            : (h * 0.04).clamp(8.0, 32.0);
    }

    final double leftPad;
    final double rightPad;
    switch (settings.horizontalAlign) {
      case SubtitleHorizontalAlign.left:
        leftPad = (w * 0.06).clamp(14.0, 72.0);
        rightPad = (w * 0.18).clamp(32.0, 180.0);
      case SubtitleHorizontalAlign.right:
        leftPad = (w * 0.18).clamp(32.0, 180.0);
        rightPad = (w * 0.06).clamp(14.0, 72.0);
      case SubtitleHorizontalAlign.center:
        leftPad = (w * 0.05).clamp(12.0, 64.0);
        rightPad = (w * 0.05).clamp(12.0, 64.0);
    }

    return (
      alignment: Alignment(settings.horizontalAlign.alignmentX, alignmentY),
      padding: EdgeInsets.fromLTRB(leftPad, topPad, rightPad, bottomPad),
    );
  }

  @override
  Widget build(BuildContext context) {
    final nonEmpty = lines
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .toList(growable: false);
    if (nonEmpty.isEmpty) {
      return const SizedBox.shrink();
    }

    final text = nonEmpty.join('\n');

    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final placement = resolvePlacement(
            surfaceWidth: constraints.maxWidth,
            surfaceHeight: constraints.maxHeight,
            settings: settings,
            controlsVisible: controlsVisible,
            isTv: isTv,
          );
          final fontSize = resolveFontSize(
            constraints.maxHeight,
            settings.fontSize,
          );
          final bgAlpha = settings.backgroundOpacity.alpha;

          return AnimatedPadding(
            key: const Key('player_subtitle_overlay_padding'),
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOutCubic,
            padding: placement.padding,
            child: Align(
              key: const Key('player_subtitle_overlay'),
              alignment: placement.alignment,
              child: Container(
                padding: EdgeInsets.symmetric(
                  horizontal: (fontSize * 0.42).clamp(6.0, 18.0),
                  vertical: (fontSize * 0.18).clamp(3.0, 10.0),
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: bgAlpha),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  text,
                  key: const Key('player_subtitle_text'),
                  textAlign: settings.horizontalAlign.align,
                  style: TextStyle(
                    height: 1.32,
                    fontSize: fontSize,
                    color: settings.textColor.color,
                    fontWeight: FontWeight.w500,
                    shadows: const [
                      Shadow(
                        color: Colors.black,
                        offset: Offset(0, 1),
                        blurRadius: 3,
                      ),
                      Shadow(
                        color: Colors.black,
                        offset: Offset(0, 0),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
