import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../domain/subtitle_settings.dart';

/// Isolated video rendering surface.
///
/// Keeps the native video texture isolated from overlay widget rebuilds.
/// Native `media_kit_video` `SubtitleView` is hidden here (`visible: false`)
/// so [PlayerSubtitleOverlay] can render text cues with true 5-level vertical
/// alignment, horizontal alignment, and live styling without double-rendering.
class PlayerSurface extends StatelessWidget {
  final VideoController controller;
  final BoxFit fit;
  final SubtitleSettings? subtitleSettings;

  const PlayerSurface({
    super.key,
    required this.controller,
    this.fit = BoxFit.contain,
    this.subtitleSettings,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      color: Colors.black,
      width: double.infinity,
      height: double.infinity,
      child: Center(
        child: IgnorePointer(
          child: Video(
            controller: controller,
            fit: fit,
            controls: NoVideoControls,
            subtitleViewConfiguration:
                subtitleSettings?.toConfiguration(visible: false) ??
                const SubtitleViewConfiguration(visible: false),
          ),
        ),
      ),
    );
  }
}
