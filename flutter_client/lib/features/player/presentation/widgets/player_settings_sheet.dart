import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/widgets/tv_focusable.dart';
import '../../domain/playback_mode.dart';
import '../../domain/player_models.dart';
import 'subtitle_settings_sections.dart';
import 'track_selector_sheet.dart';

/// Drill-down navigation levels inside [PlayerSettingsSheet].
enum PlayerSettingsLevel {
  root('Player Settings'),
  aspectRatio('Aspect Ratio'),
  audioTracks('Audio Tracks'),
  subtitles('Subtitles'),
  decoderMode('Decoder Mode'),
  mediaInfo('Media Info');

  final String title;
  const PlayerSettingsLevel(this.title);
}

/// Sleek dark frosted-glass (`#141822`) multi-level player settings sheet.
///
/// Supports mobile touch and 10-foot Android TV / Fire TV D-pad navigation via
/// [TvFocusable], animated drill-down transitions, breadcrumb back header, and
/// live state updates for:
/// - Aspect Ratio (`Fit`, `Fill / Crop`, `Stretch`)
/// - Audio Tracks (with codec & channel details)
/// - Subtitles (`Tracks`, `Size`, `Position`)
/// - Decoder Mode (`HW-DIRECT`, `HW-COMPAT`, `SW-CPU`)
/// - Media Info
class PlayerSettingsSheet extends ConsumerStatefulWidget {
  final BoxFit currentFit;
  final ValueChanged<BoxFit> onFitSelected;
  final List<PlayerAudioTrack> audioTracks;
  final PlayerAudioTrack currentAudioTrack;
  final ValueChanged<PlayerAudioTrack> onAudioTrackSelected;
  final List<PlayerSubtitleTrack> subtitleTracks;
  final PlayerSubtitleTrack currentSubtitleTrack;
  final ValueChanged<PlayerSubtitleTrack> onSubtitleTrackSelected;
  final DecoderMode currentDecoderMode;
  final ValueChanged<DecoderMode> onDecoderModeSelected;
  final String title;
  final String? filename;
  final PlaybackMode playbackMode;
  final String selectedQualityLabel;
  final VideoDimensions videoDimensions;
  final Duration position;
  final Duration duration;
  final Map<String, dynamic>? movieMeta;
  final PlayerSettingsLevel initialLevel;

  const PlayerSettingsSheet({
    super.key,
    required this.currentFit,
    required this.onFitSelected,
    required this.audioTracks,
    required this.currentAudioTrack,
    required this.onAudioTrackSelected,
    required this.subtitleTracks,
    required this.currentSubtitleTrack,
    required this.onSubtitleTrackSelected,
    required this.currentDecoderMode,
    required this.onDecoderModeSelected,
    required this.title,
    this.filename,
    this.playbackMode = PlaybackMode.unknown,
    this.selectedQualityLabel = 'HD',
    this.videoDimensions = VideoDimensions.zero,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.movieMeta,
    this.initialLevel = PlayerSettingsLevel.root,
  });

  /// Displays the multi-level player settings sheet.
  static Future<void> show({
    required BuildContext context,
    required BoxFit currentFit,
    required ValueChanged<BoxFit> onFitSelected,
    required List<PlayerAudioTrack> audioTracks,
    required PlayerAudioTrack currentAudioTrack,
    required ValueChanged<PlayerAudioTrack> onAudioTrackSelected,
    required List<PlayerSubtitleTrack> subtitleTracks,
    required PlayerSubtitleTrack currentSubtitleTrack,
    required ValueChanged<PlayerSubtitleTrack> onSubtitleTrackSelected,
    required DecoderMode currentDecoderMode,
    required ValueChanged<DecoderMode> onDecoderModeSelected,
    required String title,
    String? filename,
    PlaybackMode playbackMode = PlaybackMode.unknown,
    String selectedQualityLabel = 'HD',
    VideoDimensions videoDimensions = VideoDimensions.zero,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    Map<String, dynamic>? movieMeta,
    PlayerSettingsLevel initialLevel = PlayerSettingsLevel.root,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      isScrollControlled: true,
      builder: (ctx) => PlayerSettingsSheet(
        currentFit: currentFit,
        onFitSelected: onFitSelected,
        audioTracks: audioTracks,
        currentAudioTrack: currentAudioTrack,
        onAudioTrackSelected: onAudioTrackSelected,
        subtitleTracks: subtitleTracks,
        currentSubtitleTrack: currentSubtitleTrack,
        onSubtitleTrackSelected: onSubtitleTrackSelected,
        currentDecoderMode: currentDecoderMode,
        onDecoderModeSelected: onDecoderModeSelected,
        title: title,
        filename: filename,
        playbackMode: playbackMode,
        selectedQualityLabel: selectedQualityLabel,
        videoDimensions: videoDimensions,
        position: position,
        duration: duration,
        movieMeta: movieMeta,
        initialLevel: initialLevel,
      ),
    );
  }

  static String fitLabel(BoxFit fit) {
    switch (fit) {
      case BoxFit.cover:
        return 'Fill / Crop';
      case BoxFit.fill:
        return 'Stretch';
      default:
        return 'Fit';
    }
  }

  @override
  ConsumerState<PlayerSettingsSheet> createState() =>
      _PlayerSettingsSheetState();
}

class _PlayerSettingsSheetState extends ConsumerState<PlayerSettingsSheet> {
  late PlayerSettingsLevel _level;
  PlayerSettingsLevel _lastOpenedLevel = PlayerSettingsLevel.root;
  bool _navigatingForward = true;
  SubtitleSheetTab _subtitleTab = SubtitleSheetTab.tracks;

  late BoxFit _selectedFit;
  late PlayerAudioTrack _selectedAudio;
  late PlayerSubtitleTrack _selectedSubtitle;
  late DecoderMode _selectedDecoder;

  final Map<PlayerSettingsLevel, FocusNode> _rootRowNodes = {
    for (final lvl in PlayerSettingsLevel.values)
      if (lvl != PlayerSettingsLevel.root)
        lvl: FocusNode(debugLabel: 'root_${lvl.name}'),
  };
  final FocusNode _levelInitialFocusNode = FocusNode(
    debugLabel: 'settings_level_initial',
  );
  final FocusNode _headerBackFocusNode = FocusNode(
    debugLabel: 'settings_header_back',
  );

  static const List<DecoderMode> _decoderModes = [
    DecoderMode.hardwareDirect,
    DecoderMode.hardwareCopy,
    DecoderMode.software,
  ];

  @override
  void initState() {
    super.initState();
    _level = widget.initialLevel;
    _selectedFit = widget.currentFit;
    _selectedAudio = widget.currentAudioTrack;
    _selectedSubtitle = widget.currentSubtitleTrack;
    _selectedDecoder = widget.currentDecoderMode;
    HardwareKeyboard.instance.addHandler(_onHardwareKeyEvent);
    _scheduleLevelFocus(_level);
  }

  @override
  void didUpdateWidget(covariant PlayerSettingsSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.currentFit != oldWidget.currentFit) {
      _selectedFit = widget.currentFit;
    }
    if (widget.currentAudioTrack != oldWidget.currentAudioTrack) {
      _selectedAudio = widget.currentAudioTrack;
    }
    if (widget.currentSubtitleTrack != oldWidget.currentSubtitleTrack) {
      _selectedSubtitle = widget.currentSubtitleTrack;
    }
    if (widget.currentDecoderMode != oldWidget.currentDecoderMode) {
      _selectedDecoder = widget.currentDecoderMode;
    }
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKeyEvent);
    for (final node in _rootRowNodes.values) {
      node.dispose();
    }
    _levelInitialFocusNode.dispose();
    _headerBackFocusNode.dispose();
    super.dispose();
  }

  void _scheduleLevelFocus(PlayerSettingsLevel level) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _level != level) return;
      final FocusNode target;
      if (level == PlayerSettingsLevel.root) {
        target =
            _rootRowNodes[_lastOpenedLevel] ??
            _rootRowNodes[PlayerSettingsLevel.aspectRatio]!;
      } else if (level == PlayerSettingsLevel.mediaInfo) {
        target = _headerBackFocusNode;
      } else {
        target = _levelInitialFocusNode;
      }
      if (target.canRequestFocus) {
        target.requestFocus();
      }
    });
  }

  bool _onHardwareKeyEvent(KeyEvent event) {
    if (!mounted) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.escape ||
            event.logicalKey == LogicalKeyboardKey.goBack) &&
        _level != PlayerSettingsLevel.root) {
      _goBackToRoot();
      return true;
    }
    return false;
  }

  void _navigateTo(PlayerSettingsLevel next) {
    if (next != PlayerSettingsLevel.root) {
      _lastOpenedLevel = next;
    }
    setState(() {
      _navigatingForward = next != PlayerSettingsLevel.root;
      _level = next;
    });
    _scheduleLevelFocus(next);
  }

  void _goBackToRoot() {
    if (_level == PlayerSettingsLevel.root) return;
    _navigateTo(PlayerSettingsLevel.root);
  }

  String _formatDuration(Duration d) {
    final s = d.inSeconds;
    final hours = s ~/ 3600;
    final minutes = (s % 3600) ~/ 60;
    final seconds = s % 60;
    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  String _formatAudioTitle(PlayerAudioTrack track) {
    if (track.id == 'no') return 'Off';
    if (track.id == 'auto') return 'Auto (Default)';
    if (track.title.isNotEmpty) return track.title;
    return track.language != null
        ? 'Audio (${track.language})'
        : 'Track ${track.id}';
  }

  String? _formatAudioSubtitle(PlayerAudioTrack track) {
    final details = <String>[];
    if (track.channels != null && track.channels!.isNotEmpty) {
      details.add(track.channels!);
    }
    if (track.codec != null && track.codec!.isNotEmpty) {
      details.add(track.codec!.toUpperCase());
    }
    if (details.isEmpty) return null;
    return details.join(' • ');
  }

  String _formatSubtitleTitle(PlayerSubtitleTrack track) {
    if (track.id == 'no') return 'Off';
    if (track.id == 'auto') return 'Auto';
    return track.title.isNotEmpty ? track.title : 'Track ${track.id}';
  }

  List<PlayerSubtitleTrack> _getDeduplicatedSubtitles() {
    final list = <PlayerSubtitleTrack>[];
    final seen = <String>{};
    list.add(PlayerSubtitleTrack.no);
    seen.add('no');
    list.add(PlayerSubtitleTrack.auto);
    seen.add('auto');
    for (final t in widget.subtitleTracks) {
      if (t.id == 'no' || t.id == 'auto') continue;
      final key = t.id.trim().toLowerCase();
      if (seen.add(key)) {
        list.add(t);
      }
    }
    return list;
  }

  String _audioSummary() {
    final title = _formatAudioTitle(_selectedAudio);
    final meta = _formatAudioSubtitle(_selectedAudio);
    return meta != null ? '$title ($meta)' : title;
  }

  String _subtitleSummary() => _formatSubtitleTitle(_selectedSubtitle);

  String _resolutionText() {
    if (widget.videoDimensions.width > 0 && widget.videoDimensions.height > 0) {
      return '${widget.videoDimensions.width}×${widget.videoDimensions.height}';
    }
    final w = widget.movieMeta?['width'];
    final h = widget.movieMeta?['height'];
    if (w is num && h is num && w > 0 && h > 0) {
      return '${w.toInt()}×${h.toInt()}';
    }
    return widget.selectedQualityLabel;
  }

  @override
  Widget build(BuildContext context) {
    final screenSize = MediaQuery.sizeOf(context);
    final maxListHeight = (screenSize.height * 0.58).clamp(180.0, 440.0);

    return PopScope(
      canPop: _level == PlayerSettingsLevel.root,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _level != PlayerSettingsLevel.root) {
          _goBackToRoot();
        }
      },
      child: Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              (event.logicalKey == LogicalKeyboardKey.escape ||
                  event.logicalKey == LogicalKeyboardKey.goBack) &&
              _level != PlayerSettingsLevel.root) {
            _goBackToRoot();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: Align(
          alignment: Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(18),
              ),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                child: Container(
                  decoration: BoxDecoration(
                    color: const Color(0xEB141822),
                    borderRadius: const BorderRadius.vertical(
                      top: Radius.circular(18),
                    ),
                    border: const Border(
                      top: BorderSide(color: Color(0x38FFFFFF), width: 1),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.55),
                        blurRadius: 24,
                        offset: const Offset(0, -4),
                      ),
                    ],
                  ),
                  child: SafeArea(
                    top: false,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        // Drag handle pill
                        Center(
                          child: Container(
                            margin: const EdgeInsets.only(top: 10, bottom: 6),
                            width: 36,
                            height: 4,
                            decoration: BoxDecoration(
                              color: Colors.white24,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                        ),
                        // Header / Breadcrumb
                        _buildHeader(context),
                        const Divider(color: Color(0x1FFFFFFF), height: 1),
                        // Multi-level body with animated slide + fade
                        ConstrainedBox(
                          constraints: BoxConstraints(maxHeight: maxListHeight),
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 200),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, animation) {
                              final beginOffset = _navigatingForward
                                  ? const Offset(0.08, 0.0)
                                  : const Offset(-0.08, 0.0);
                              return FadeTransition(
                                opacity: animation,
                                child: SlideTransition(
                                  position: Tween<Offset>(
                                    begin: beginOffset,
                                    end: Offset.zero,
                                  ).animate(animation),
                                  child: child,
                                ),
                              );
                            },
                            child: SingleChildScrollView(
                              key: ValueKey(_level),
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: switch (_level) {
                                PlayerSettingsLevel.root => _buildRootLevel(),
                                PlayerSettingsLevel.aspectRatio =>
                                  _buildAspectRatioLevel(),
                                PlayerSettingsLevel.audioTracks =>
                                  _buildAudioTracksLevel(),
                                PlayerSettingsLevel.subtitles =>
                                  _buildSubtitlesLevel(),
                                PlayerSettingsLevel.decoderMode =>
                                  _buildDecoderModeLevel(),
                                PlayerSettingsLevel.mediaInfo =>
                                  _buildMediaInfoLevel(),
                              },
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final isRoot = _level == PlayerSettingsLevel.root;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        children: [
          if (isRoot)
            const Icon(
              Icons.settings_rounded,
              color: Color(0xFFFF334B),
              size: 20,
            )
          else
            TvFocusable(
              focusNode: _headerBackFocusNode,
              borderRadius: BorderRadius.circular(20),
              onPressed: _goBackToRoot,
              builder: (context, isFocused, child) {
                return Tooltip(
                  message: 'Back to Settings',
                  child: Container(
                    width: 36,
                    height: 36,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: isFocused
                          ? const Color(0x33FF334B)
                          : Colors.white10,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: isFocused
                            ? const Color(0xFFFF334B)
                            : Colors.white12,
                        width: isFocused ? 2.0 : 1.0,
                      ),
                    ),
                    child: const Icon(
                      Icons.arrow_back_rounded,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                );
              },
            ),
          const SizedBox(width: 10),
          Expanded(
            child: isRoot
                ? const Text(
                    'Player Settings',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  )
                : Row(
                    children: [
                      Flexible(
                        flex: 0,
                        child: Text(
                          'Settings',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.55),
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        child: Icon(
                          Icons.chevron_right_rounded,
                          color: Colors.white.withValues(alpha: 0.45),
                          size: 16,
                        ),
                      ),
                      Expanded(
                        child: Text(
                          _level.title,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
          ),
          ExcludeFocus(
            child: IconButton(
              tooltip: 'Close',
              icon: const Icon(
                Icons.close_rounded,
                color: Colors.white70,
                size: 20,
              ),
              constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildOptionTile({
    required Widget leading,
    required String title,
    String? subtitle,
    Widget? trailing,
    bool isSelected = false,
    bool autofocus = false,
    FocusNode? focusNode,
    required VoidCallback onPressed,
  }) {
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      borderRadius: BorderRadius.circular(12),
      onPressed: onPressed,
      builder: (context, isFocused, child) {
        return Container(
          constraints: const BoxConstraints(minHeight: 54),
          margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isFocused
                ? const Color(0x33FF334B)
                : (isSelected
                      ? Colors.white.withValues(alpha: 0.08)
                      : Colors.white.withValues(alpha: 0.03)),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isFocused
                  ? const Color(0xFFFF334B)
                  : (isSelected
                        ? const Color(0x4DFF334B)
                        : Colors.white.withValues(alpha: 0.06)),
              width: isFocused ? 2.5 : 1.0,
            ),
            boxShadow: isFocused
                ? const [
                    BoxShadow(
                      color: Color(0x99FF334B),
                      blurRadius: 14.0,
                      spreadRadius: 1.0,
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: isSelected
                            ? const Color(0xFFFF334B)
                            : Colors.white,
                        fontSize: 14.5,
                        fontWeight: isSelected || isFocused
                            ? FontWeight.bold
                            : FontWeight.w600,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    if (subtitle != null && subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.6),
                          fontSize: 12,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 8), trailing],
            ],
          ),
        );
      },
    );
  }

  Widget _buildRootLevel() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildOptionTile(
          focusNode: _rootRowNodes[PlayerSettingsLevel.aspectRatio],
          autofocus:
              _lastOpenedLevel == PlayerSettingsLevel.root ||
              _lastOpenedLevel == PlayerSettingsLevel.aspectRatio,
          leading: const Icon(
            Icons.aspect_ratio_rounded,
            color: Colors.white70,
            size: 21,
          ),
          title: 'Aspect Ratio',
          subtitle: PlayerSettingsSheet.fitLabel(_selectedFit),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: Colors.white54,
            size: 20,
          ),
          onPressed: () => _navigateTo(PlayerSettingsLevel.aspectRatio),
        ),
        _buildOptionTile(
          focusNode: _rootRowNodes[PlayerSettingsLevel.audioTracks],
          autofocus: _lastOpenedLevel == PlayerSettingsLevel.audioTracks,
          leading: const Icon(
            Icons.audiotrack_rounded,
            color: Colors.white70,
            size: 21,
          ),
          title: 'Audio Tracks',
          subtitle: _audioSummary(),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: Colors.white54,
            size: 20,
          ),
          onPressed: () => _navigateTo(PlayerSettingsLevel.audioTracks),
        ),
        _buildOptionTile(
          focusNode: _rootRowNodes[PlayerSettingsLevel.subtitles],
          autofocus: _lastOpenedLevel == PlayerSettingsLevel.subtitles,
          leading: const Icon(
            Icons.subtitles_rounded,
            color: Colors.white70,
            size: 21,
          ),
          title: 'Subtitles',
          subtitle: _subtitleSummary(),
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: Colors.white54,
            size: 20,
          ),
          onPressed: () => _navigateTo(PlayerSettingsLevel.subtitles),
        ),
        _buildOptionTile(
          focusNode: _rootRowNodes[PlayerSettingsLevel.decoderMode],
          autofocus: _lastOpenedLevel == PlayerSettingsLevel.decoderMode,
          leading: const Icon(
            Icons.memory_rounded,
            color: Colors.white70,
            size: 21,
          ),
          title: 'Decoder Mode',
          subtitle: _selectedDecoder.settingsBadge,
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: Colors.white54,
            size: 20,
          ),
          onPressed: () => _navigateTo(PlayerSettingsLevel.decoderMode),
        ),
        _buildOptionTile(
          focusNode: _rootRowNodes[PlayerSettingsLevel.mediaInfo],
          autofocus: _lastOpenedLevel == PlayerSettingsLevel.mediaInfo,
          leading: const Icon(
            Icons.info_outline_rounded,
            color: Colors.white70,
            size: 21,
          ),
          title: 'Media Info',
          subtitle: '${widget.selectedQualityLabel} • ${_resolutionText()}',
          trailing: const Icon(
            Icons.chevron_right_rounded,
            color: Colors.white54,
            size: 20,
          ),
          onPressed: () => _navigateTo(PlayerSettingsLevel.mediaInfo),
        ),
      ],
    );
  }

  Widget _buildAspectRatioLevel() {
    const options = [
      (
        fit: BoxFit.contain,
        title: 'Fit',
        subtitle: 'Original aspect ratio without cropping (Default)',
        icon: Icons.fit_screen_rounded,
      ),
      (
        fit: BoxFit.cover,
        title: 'Fill / Crop',
        subtitle: 'Fills screen edge-to-edge, cropping overflow',
        icon: Icons.crop_free_rounded,
      ),
      (
        fit: BoxFit.fill,
        title: 'Stretch',
        subtitle: 'Stretches video frame to match screen bounds',
        icon: Icons.aspect_ratio_rounded,
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: options.map((opt) {
        final isSelected = _selectedFit == opt.fit;
        return _buildOptionTile(
          focusNode: isSelected ? _levelInitialFocusNode : null,
          autofocus: isSelected,
          isSelected: isSelected,
          leading: Icon(
            opt.icon,
            color: isSelected ? const Color(0xFFFF334B) : Colors.white70,
            size: 21,
          ),
          title: opt.title,
          subtitle: opt.subtitle,
          trailing: isSelected
              ? const Icon(
                  Icons.check_rounded,
                  color: Color(0xFFFF334B),
                  size: 20,
                )
              : null,
          onPressed: () {
            setState(() => _selectedFit = opt.fit);
            widget.onFitSelected(opt.fit);
          },
        );
      }).toList(),
    );
  }

  Widget _buildAudioTracksLevel() {
    final displayTracks = widget.audioTracks.isEmpty
        ? [const PlayerAudioTrack(id: 'auto', title: 'Default Audio')]
        : widget.audioTracks;
    final hasMatch = displayTracks.any((t) => t.id == _selectedAudio.id);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int idx = 0; idx < displayTracks.length; idx++)
          () {
            final track = displayTracks[idx];
            final isSelected = _selectedAudio.id == track.id;
            final isAutofocus = isSelected || (!hasMatch && idx == 0);
            return _buildOptionTile(
              focusNode: isAutofocus ? _levelInitialFocusNode : null,
              autofocus: isAutofocus,
              isSelected: isSelected,
              leading: Icon(
                Icons.audiotrack_rounded,
                color: isSelected ? const Color(0xFFFF334B) : Colors.white70,
                size: 20,
              ),
              title: _formatAudioTitle(track),
              subtitle: _formatAudioSubtitle(track),
              trailing: isSelected
                  ? const Icon(
                      Icons.check_rounded,
                      color: Color(0xFFFF334B),
                      size: 20,
                    )
                  : null,
              onPressed: () {
                setState(() => _selectedAudio = track);
                widget.onAudioTrackSelected(track);
              },
            );
          }(),
      ],
    );
  }

  Widget _buildSubtitlesLevel() {
    final displayTracks = _getDeduplicatedSubtitles();
    final hasMatch = displayTracks.any((t) => t.id == _selectedSubtitle.id);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Sub-tabs: Tracks | Style | Position | Sync
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
          child: Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: const Color(0x1EFFFFFF),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: SubtitleSheetTab.values.map((tab) {
                final isTabActive = _subtitleTab == tab;
                return Expanded(
                  child: TvFocusable(
                    borderRadius: BorderRadius.circular(8),
                    onPressed: () => setState(() => _subtitleTab = tab),
                    builder: (context, isFocused, child) {
                      return Container(
                        height: 34,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          color: isTabActive
                              ? const Color(0xFFFF334B)
                              : (isFocused
                                    ? const Color(0x33FF334B)
                                    : Colors.transparent),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: isFocused && !isTabActive
                                ? const Color(0xFFFF334B)
                                : Colors.transparent,
                            width: isFocused ? 2.0 : 1.0,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: FittedBox(
                            fit: BoxFit.scaleDown,
                            child: Text(
                              tab.label,
                              maxLines: 1,
                              style: TextStyle(
                                color: isTabActive
                                    ? Colors.white
                                    : Colors.white70,
                                fontSize: 13,
                                fontWeight: isTabActive || isFocused
                                    ? FontWeight.bold
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                );
              }).toList(),
            ),
          ),
        ),
        switch (_subtitleTab) {
          SubtitleSheetTab.tracks => Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (int idx = 0; idx < displayTracks.length; idx++)
                () {
                  final track = displayTracks[idx];
                  final isSelected = _selectedSubtitle.id == track.id;
                  final isAutofocus = isSelected || (!hasMatch && idx == 0);
                  return _buildOptionTile(
                    focusNode: isAutofocus ? _levelInitialFocusNode : null,
                    autofocus: isAutofocus,
                    isSelected: isSelected,
                    leading: Icon(
                      track.id == 'no'
                          ? Icons.subtitles_off_rounded
                          : Icons.subtitles_rounded,
                      color: isSelected
                          ? const Color(0xFFFF334B)
                          : Colors.white70,
                      size: 20,
                    ),
                    title: _formatSubtitleTitle(track),
                    subtitle: track.isExternal
                        ? 'Local sidecar${track.language != null ? ' • ${track.language}' : ''}'
                        : (track.language != null
                              ? 'Language: ${track.language}'
                              : null),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (track.isExternal)
                          Container(
                            margin: const EdgeInsets.only(right: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.white12,
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Text(
                              'Local',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        if (isSelected)
                          const Icon(
                            Icons.check_rounded,
                            color: Color(0xFFFF334B),
                            size: 20,
                          ),
                      ],
                    ),
                    onPressed: () {
                      setState(() => _selectedSubtitle = track);
                      widget.onSubtitleTrackSelected(track);
                    },
                  );
                }(),
            ],
          ),
          SubtitleSheetTab.style => const SubtitleStyleSection(),
          SubtitleSheetTab.position => const SubtitlePositionSection(),
          SubtitleSheetTab.sync => const SubtitleSyncSection(),
        },
      ],
    );
  }

  Widget _buildDecoderModeLevel() {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: _decoderModes.map((mode) {
        final isSelected = _selectedDecoder == mode;
        return _buildOptionTile(
          focusNode: isSelected ? _levelInitialFocusNode : null,
          autofocus: isSelected,
          isSelected: isSelected,
          leading: Icon(
            mode == DecoderMode.software
                ? Icons.speed_rounded
                : Icons.memory_rounded,
            color: isSelected ? const Color(0xFFFF334B) : Colors.white70,
            size: 21,
          ),
          title: mode.settingsBadge,
          subtitle: '${mode.label} • ${mode.description}',
          trailing: isSelected
              ? const Icon(
                  Icons.check_rounded,
                  color: Color(0xFFFF334B),
                  size: 20,
                )
              : null,
          onPressed: () {
            setState(() => _selectedDecoder = mode);
            widget.onDecoderModeSelected(mode);
          },
        );
      }).toList(),
    );
  }

  Widget _buildMediaInfoLevel() {
    final codec = widget.movieMeta?['video_codec']?.toString();
    final audioCodec = widget.movieMeta?['audio_codec']?.toString();
    final container = widget.movieMeta?['container']?.toString();

    final rows = <(String, String)>[
      ('Title', widget.title),
      if (widget.filename != null && widget.filename!.isNotEmpty)
        ('Source File', widget.filename!),
      ('Playback Mode', widget.playbackMode.specLabel),
      ('Quality Tier', widget.selectedQualityLabel),
      ('Resolution', _resolutionText()),
      if (codec != null && codec.isNotEmpty)
        ('Video Codec', codec.toUpperCase()),
      if (audioCodec != null && audioCodec.isNotEmpty)
        ('Audio Codec', audioCodec.toUpperCase()),
      if (container != null && container.isNotEmpty)
        ('Container', container.toUpperCase()),
      ('Audio Track', _audioSummary()),
      ('Subtitles', _subtitleSummary()),
      ('Decoder Mode', _selectedDecoder.settingsBadge),
      ('Aspect Ratio', PlayerSettingsSheet.fitLabel(_selectedFit)),
      (
        'Position',
        '${_formatDuration(widget.position)} / ${_formatDuration(widget.duration)}',
      ),
    ];

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < rows.length; i++) ...[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 112,
                  child: Text(
                    rows[i].$1,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.55),
                      fontSize: 12,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    rows[i].$2,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            if (i < rows.length - 1) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}
