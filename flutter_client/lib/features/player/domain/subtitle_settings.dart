import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'player_models.dart';

/// Subtitle font size presets matching the web player.
enum SubtitleFontSize {
  small(0.75, 24.0, '75% (Small)'),
  normal(1.0, 32.0, '100% (Normal)'),
  medium(1.25, 40.0, '125% (Medium)'),
  large(1.5, 48.0, '150% (Large)'),
  huge(2.0, 64.0, '200% (Huge)');

  final double scale;
  final double size;
  final String label;
  const SubtitleFontSize(this.scale, this.size, this.label);
}

/// Subtitle vertical position presets matching the web player.
enum SubtitleVerticalPosition {
  lowered(
    EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 20.0),
    96,
    'Lowered Bottom (Default)',
  ),
  bottom(EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 48.0), 88, 'Bottom'),
  raised(EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 80.0), 78, 'Raised Bottom'),
  middle(EdgeInsets.fromLTRB(16.0, 0.0, 16.0, 0.0), 50, 'Center / Middle'),
  top(EdgeInsets.fromLTRB(16.0, 32.0, 16.0, 0.0), 10, 'Top');

  final EdgeInsets padding;

  /// Corresponding libmpv `sub-pos` percentage (0 = top, 100 = bottom) for
  /// bitmap/ASS tracks rendered natively inside the video frame.
  final int mpvSubPos;
  final String label;
  const SubtitleVerticalPosition(this.padding, this.mpvSubPos, this.label);
}

/// Subtitle horizontal alignment presets matching the web player.
enum SubtitleHorizontalAlign {
  center(TextAlign.center, 0.0, 'Center (Default)'),
  left(TextAlign.left, -1.0, 'Left (20%)'),
  right(TextAlign.right, 1.0, 'Right (80%)');

  final TextAlign align;
  final double alignmentX;
  final String label;
  const SubtitleHorizontalAlign(this.align, this.alignmentX, this.label);
}

/// Subtitle text color presets matching the web player.
enum SubtitleTextColor {
  white(Color(0xFFFFFFFF), 'White'),
  yellow(Color(0xFFFFFF00), 'Yellow'),
  cyan(Color(0xFF00E5FF), 'Cyan'),
  green(Color(0xFF00FF66), 'Green'),
  magenta(Color(0xFFFF4081), 'Magenta');

  final Color color;
  final String label;
  const SubtitleTextColor(this.color, this.label);
}

/// Subtitle background opacity presets matching the web player.
enum SubtitleBackgroundOpacity {
  none(0.0, '0% (None)'),
  low(0.25, '25%'),
  medium(0.50, '50%'),
  high(0.75, '75% (Default)'),
  solid(1.0, '100% (Solid)');

  final double alpha;
  final String label;
  const SubtitleBackgroundOpacity(this.alpha, this.label);
}

/// Immutable subtitle configuration state shared across Phone and TV.
class SubtitleSettings {
  static const double minDelaySeconds = -5.0;
  static const double maxDelaySeconds = 5.0;

  final SubtitleFontSize fontSize;
  final SubtitleVerticalPosition verticalPosition;
  final SubtitleHorizontalAlign horizontalAlign;
  final SubtitleTextColor textColor;
  final SubtitleBackgroundOpacity backgroundOpacity;
  final double delaySeconds;
  final bool subtitlesEnabled;
  final String? preferredLanguage;
  final Map<String, String> trackIdByFilename;

  const SubtitleSettings({
    this.fontSize = SubtitleFontSize.normal,
    this.verticalPosition = SubtitleVerticalPosition.lowered,
    this.horizontalAlign = SubtitleHorizontalAlign.center,
    this.textColor = SubtitleTextColor.white,
    this.backgroundOpacity = SubtitleBackgroundOpacity.high,
    this.delaySeconds = 0.0,
    this.subtitlesEnabled = true,
    this.preferredLanguage,
    this.trackIdByFilename = const {},
  });

  SubtitleSettings copyWith({
    SubtitleFontSize? fontSize,
    SubtitleVerticalPosition? verticalPosition,
    SubtitleHorizontalAlign? horizontalAlign,
    SubtitleTextColor? textColor,
    SubtitleBackgroundOpacity? backgroundOpacity,
    double? delaySeconds,
    bool? subtitlesEnabled,
    String? preferredLanguage,
    bool clearPreferredLanguage = false,
    Map<String, String>? trackIdByFilename,
  }) {
    return SubtitleSettings(
      fontSize: fontSize ?? this.fontSize,
      verticalPosition: verticalPosition ?? this.verticalPosition,
      horizontalAlign: horizontalAlign ?? this.horizontalAlign,
      textColor: textColor ?? this.textColor,
      backgroundOpacity: backgroundOpacity ?? this.backgroundOpacity,
      delaySeconds: delaySeconds ?? this.delaySeconds,
      subtitlesEnabled: subtitlesEnabled ?? this.subtitlesEnabled,
      preferredLanguage: clearPreferredLanguage
          ? null
          : (preferredLanguage ?? this.preferredLanguage),
      trackIdByFilename: trackIdByFilename ?? this.trackIdByFilename,
    );
  }

  /// Returns the persisted subtitle track ID for [filename], if any.
  String? savedTrackIdFor(String? filename) {
    if (filename == null || filename.isEmpty) return null;
    return trackIdByFilename[filename];
  }

  /// Human-readable sync status matching the web player's readout.
  String formatDelayLabel() {
    if (delaySeconds.abs() < 0.001) {
      return '0.00s (In Sync)';
    }
    if (delaySeconds > 0) {
      return '+${delaySeconds.toStringAsFixed(2)}s (Delayed)';
    }
    return '${delaySeconds.toStringAsFixed(2)}s (Advanced)';
  }

  /// Converts this configuration to media_kit_video's [SubtitleViewConfiguration].
  ///
  /// [PlayerSurface] passes `visible: false` because [PlayerSubtitleOverlay]
  /// renders text cues with true vertical/horizontal alignment and live styling.
  SubtitleViewConfiguration toConfiguration({bool visible = true}) {
    return SubtitleViewConfiguration(
      visible: visible,
      style: TextStyle(
        height: 1.4,
        fontSize: fontSize.size,
        letterSpacing: 0.0,
        wordSpacing: 0.0,
        color: textColor.color,
        fontWeight: FontWeight.normal,
        backgroundColor: Colors.black.withValues(
          alpha: backgroundOpacity.alpha,
        ),
      ),
      textAlign: horizontalAlign.align,
      padding: verticalPosition.padding,
    );
  }
}

/// Notifier managing persisted subtitle settings across sessions.
class SubtitleSettingsNotifier extends Notifier<SubtitleSettings> {
  static const _keySize = 'subtitle_font_size';
  static const _keyPos = 'subtitle_vertical_pos';
  static const _keyAlign = 'subtitle_horizontal_align';
  static const _keyColor = 'subtitle_text_color';
  static const _keyBgOpacity = 'subtitle_bg_opacity';
  static const _keyDelay = 'subtitle_delay_seconds';
  static const _keyEnabled = 'subtitle_enabled';
  static const _keyPreferredLang = 'subtitle_preferred_lang';
  static const _keyTrackByFile = 'subtitle_track_by_file';
  static const _maxSavedTracks = 200;

  final Set<String> _mutatedKeys = <String>{};
  Future<void>? _loadFuture;

  @override
  SubtitleSettings build() {
    _mutatedKeys.clear();
    _loadFuture = _load();
    return const SubtitleSettings();
  }

  /// Awaits initial SharedPreferences hydration so callers can read persisted
  /// subtitle track preferences before auto-selecting captions.
  Future<void> ensureLoaded() => _loadFuture ?? Future<void>.value();

  static double clampDelay(double seconds) {
    final rounded = (seconds * 100).round() / 100.0;
    final clamped = rounded.clamp(
      SubtitleSettings.minDelaySeconds,
      SubtitleSettings.maxDelaySeconds,
    );
    return clamped.abs() < 0.001 ? 0.0 : clamped;
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (!ref.mounted) return;

      final sizeName = prefs.getString(_keySize);
      final posName = prefs.getString(_keyPos);
      final alignName = prefs.getString(_keyAlign);
      final colorName = prefs.getString(_keyColor);
      final bgName = prefs.getString(_keyBgOpacity);
      final savedDelay = prefs.getDouble(_keyDelay) ?? 0.0;
      final savedEnabled = prefs.getBool(_keyEnabled) ?? true;
      final savedLang = prefs.getString(_keyPreferredLang);
      final savedTrackMap = _decodeTrackMap(prefs.getString(_keyTrackByFile));

      final size = SubtitleFontSize.values.firstWhere(
        (e) => e.name == sizeName,
        orElse: () => SubtitleFontSize.normal,
      );
      final pos = SubtitleVerticalPosition.values.firstWhere(
        (e) => e.name == posName,
        orElse: () => SubtitleVerticalPosition.lowered,
      );
      final align = SubtitleHorizontalAlign.values.firstWhere(
        (e) => e.name == alignName,
        orElse: () => SubtitleHorizontalAlign.center,
      );
      final color = SubtitleTextColor.values.firstWhere(
        (e) => e.name == colorName,
        orElse: () => SubtitleTextColor.white,
      );
      final bgOpacity = SubtitleBackgroundOpacity.values.firstWhere(
        (e) => e.name == bgName,
        orElse: () => SubtitleBackgroundOpacity.high,
      );

      state = state.copyWith(
        fontSize: _mutatedKeys.contains(_keySize) ? state.fontSize : size,
        verticalPosition: _mutatedKeys.contains(_keyPos)
            ? state.verticalPosition
            : pos,
        horizontalAlign: _mutatedKeys.contains(_keyAlign)
            ? state.horizontalAlign
            : align,
        textColor: _mutatedKeys.contains(_keyColor) ? state.textColor : color,
        backgroundOpacity: _mutatedKeys.contains(_keyBgOpacity)
            ? state.backgroundOpacity
            : bgOpacity,
        delaySeconds: _mutatedKeys.contains(_keyDelay)
            ? state.delaySeconds
            : clampDelay(savedDelay),
        subtitlesEnabled: _mutatedKeys.contains(_keyEnabled)
            ? state.subtitlesEnabled
            : savedEnabled,
        preferredLanguage: _mutatedKeys.contains(_keyPreferredLang)
            ? state.preferredLanguage
            : savedLang,
        trackIdByFilename: _mutatedKeys.contains(_keyTrackByFile)
            ? state.trackIdByFilename
            : savedTrackMap,
      );
    } catch (_) {}
  }

  static Map<String, String> _decodeTrackMap(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final result = <String, String>{};
        decoded.forEach((k, v) {
          if (k is String && v is String && k.isNotEmpty && v.isNotEmpty) {
            result[k] = v;
          }
        });
        return Map<String, String>.unmodifiable(result);
      }
    } catch (_) {}
    return const {};
  }

  Future<void> setSubtitlesEnabled(bool enabled) async {
    _mutatedKeys.add(_keyEnabled);
    state = state.copyWith(subtitlesEnabled: enabled);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keyEnabled, enabled);
    } catch (_) {}
  }

  /// Persists the user's explicit subtitle choice (Off, Auto, or a specific
  /// track ID scoped to [filename]).
  Future<void> recordTrackSelection(
    PlayerSubtitleTrack track, {
    String? filename,
  }) async {
    final nextMap = Map<String, String>.from(state.trackIdByFilename);
    bool nextEnabled = state.subtitlesEnabled;
    String? nextLang = state.preferredLanguage;

    if (track.id == 'no') {
      nextEnabled = false;
      _mutatedKeys.add(_keyEnabled);
    } else if (track.id == 'auto') {
      nextEnabled = true;
      _mutatedKeys.add(_keyEnabled);
      if (filename != null && filename.isNotEmpty) {
        nextMap.remove(filename);
        _mutatedKeys.add(_keyTrackByFile);
      }
    } else {
      nextEnabled = true;
      _mutatedKeys.add(_keyEnabled);
      if (filename != null && filename.isNotEmpty) {
        nextMap.remove(filename);
        nextMap[filename] = track.id;
        while (nextMap.length > _maxSavedTracks) {
          nextMap.remove(nextMap.keys.first);
        }
        _mutatedKeys.add(_keyTrackByFile);
      }
      final lang = track.language?.trim().toLowerCase();
      if (lang != null && lang.isNotEmpty && lang != 'und') {
        nextLang = lang;
        _mutatedKeys.add(_keyPreferredLang);
      }
    }

    state = state.copyWith(
      subtitlesEnabled: nextEnabled,
      preferredLanguage: nextLang,
      trackIdByFilename: Map<String, String>.unmodifiable(nextMap),
    );

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_keyEnabled, nextEnabled);
      await prefs.setString(_keyTrackByFile, jsonEncode(nextMap));
      if (nextLang != null && nextLang.isNotEmpty) {
        await prefs.setString(_keyPreferredLang, nextLang);
      }
    } catch (_) {}
  }

  Future<void> setFontSize(SubtitleFontSize size) async {
    _mutatedKeys.add(_keySize);
    state = state.copyWith(fontSize: size);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keySize, size.name);
    } catch (_) {}
  }

  Future<void> setVerticalPosition(SubtitleVerticalPosition pos) async {
    _mutatedKeys.add(_keyPos);
    state = state.copyWith(verticalPosition: pos);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyPos, pos.name);
    } catch (_) {}
  }

  Future<void> setHorizontalAlign(SubtitleHorizontalAlign align) async {
    _mutatedKeys.add(_keyAlign);
    state = state.copyWith(horizontalAlign: align);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyAlign, align.name);
    } catch (_) {}
  }

  Future<void> setTextColor(SubtitleTextColor color) async {
    _mutatedKeys.add(_keyColor);
    state = state.copyWith(textColor: color);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyColor, color.name);
    } catch (_) {}
  }

  Future<void> setBackgroundOpacity(SubtitleBackgroundOpacity opacity) async {
    _mutatedKeys.add(_keyBgOpacity);
    state = state.copyWith(backgroundOpacity: opacity);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_keyBgOpacity, opacity.name);
    } catch (_) {}
  }

  Future<void> setDelaySeconds(double seconds) async {
    final next = clampDelay(seconds);
    _mutatedKeys.add(_keyDelay);
    state = state.copyWith(delaySeconds: next);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_keyDelay, next);
    } catch (_) {}
  }

  Future<void> adjustDelaySeconds(double delta) =>
      setDelaySeconds(state.delaySeconds + delta);

  Future<void> resetDelay() => setDelaySeconds(0.0);
}

/// Global provider for subtitle style, position, alignment, and sync settings.
final subtitleSettingsProvider =
    NotifierProvider<SubtitleSettingsNotifier, SubtitleSettings>(
      SubtitleSettingsNotifier.new,
    );
